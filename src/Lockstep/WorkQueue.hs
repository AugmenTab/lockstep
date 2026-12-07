{- | The canonical Work Queue in the database. Every change locks the project's
row (@SELECT … FOR UPDATE@) for the length of its transaction, so concurrent
changes to one project's queue are applied one at a time against the order
they actually find, and checks the unit's revision, so a change made from an
outdated page is refused rather than saved over newer work. The rules
themselves are 'Lockstep.Kernel.Queue''s.
-}
module Lockstep.WorkQueue
  ( Queue (..)
  , loadQueue
  , queueCards
  , queueEdges
  , unitsIn
  , nextEligible
  , findOwnedProject
  , findOwnedUnit
  , Outcome (..)
  , NewUnit (..)
  , createUnit
  , UnitEdit (..)
  , saveUnit
  , moveUnit
  , addDependency
  , removeDependency
  ) where

import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr

import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Identity (DependencyId, HumanId, ProjectId, WorkUnitId, WorkspaceId)
import Lockstep.Kernel.Queue
  ( Card (..)
  , Column (..)
  , DependencyKind
  , Edge
  , dependencyRefusal
  , firstEligible
  , moveRefusal
  , placeAt
  , renderDependencyRefusal
  , renderMoveRefusal
  )

-- | A project's units in queue order (by column, then position) and its dependencies.
data Queue
  = Queue
  { queueUnits :: [DB.Entity WorkUnit.WorkUnit]
  , queueDependencies :: [DB.Entity Dependency.Dependency]
  }

loadQueue :: O.MonadOrville m => ProjectId -> m Queue
loadQueue project = do
  units <-
    O.findEntitiesBy DB.workUnitTable $
      O.where_ (O.fieldEquals DB.workUnitProjectField project)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  dependencies <-
    O.findEntitiesBy DB.dependencyTable $
      O.where_ (O.fieldEquals DB.dependencyProjectField project)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  let
    order unit = (WorkUnit.workUnitColumn (DB.entity unit), WorkUnit.workUnitPosition (DB.entity unit))
  pure (Queue (L.sortOn order units) dependencies)

queueCards :: Queue -> [Card]
queueCards =
  fmap (\unit -> Card (DB.entityKey unit) (WorkUnit.workUnitColumn (DB.entity unit))) . queueUnits

queueEdges :: Queue -> [Edge]
queueEdges =
  fmap (Dependency.toEdge . DB.entity) . queueDependencies

-- | The column's units in order.
unitsIn :: Column -> Queue -> [DB.Entity WorkUnit.WorkUnit]
unitsIn column =
  L.filter ((== column) . WorkUnit.workUnitColumn . DB.entity) . queueUnits

-- | The Work Unit an Engineer would take next, from the full queue.
nextEligible :: Queue -> Maybe WorkUnitId
nextEligible queue =
  firstEligible (queueCards queue) (queueEdges queue)

-- | The project, if it belongs to the workspace.
findOwnedProject :: O.MonadOrville m => WorkspaceId -> ProjectId -> m (Maybe (DB.Entity Project.Project))
findOwnedProject workspace project = do
  found <- O.findEntity DB.projectTable project
  pure $ case found of
    Just p | Project.projectWorkspaceId (DB.entity p) == workspace -> Just p
    _ -> Nothing

-- | The unit and its project, if the project belongs to the workspace.
findOwnedUnit :: O.MonadOrville m => WorkspaceId -> WorkUnitId -> m (Maybe (DB.Entity Project.Project, DB.Entity WorkUnit.WorkUnit))
findOwnedUnit workspace unit = do
  found <- O.findEntity DB.workUnitTable unit
  case found of
    Nothing -> pure Nothing
    Just u -> fmap (\p -> (p, u)) <$> findOwnedProject workspace (WorkUnit.workUnitProjectId (DB.entity u))

data Outcome
  = Applied
  | -- | The unit changed since the page was shown.
    Stale
  | -- | The change breaks a rule; the reason, for the person.
    Refused T.Text
  | Missing
  deriving (Eq)

data NewUnit
  = NewUnit
  { newTitle :: WorkUnit.WorkUnitTitle
  , newDescription :: T.Text
  , newAcceptance :: T.Text
  , newColumn :: Column
  }

-- | A direct request from the person, at the bottom of Backlog or Ready.
createUnit :: O.MonadOrville m => HumanId -> ProjectId -> NewUnit -> m (Either T.Text WorkUnitId)
createUnit human project new =
  if newColumn new /= Backlog && newColumn new /= Ready
    then pure (Left (T.pack "New work starts in Backlog or Ready."))
    else O.withTransaction $ do
      lockProject project
      queue <- loadQueue project
      created <-
        O.insertAndReturnEntity DB.workUnitTable $
          WorkUnit.WorkUnit
            { WorkUnit.workUnitProjectId = project
            , WorkUnit.workUnitTitle = newTitle new
            , WorkUnit.workUnitDescription = newDescription new
            , WorkUnit.workUnitAcceptance = newAcceptance new
            , WorkUnit.workUnitColumn = newColumn new
            , WorkUnit.workUnitPosition = WorkUnit.Position (fromIntegral (L.length (unitsIn (newColumn new) queue)))
            , WorkUnit.workUnitRevision = WorkUnit.initialRevision
            , WorkUnit.workUnitSource = WorkUnit.DirectRequest human
            }
      pure (Right (DB.entityKey created))

data UnitEdit
  = UnitEdit
  { editTitle :: WorkUnit.WorkUnitTitle
  , editDescription :: T.Text
  , editAcceptance :: T.Text
  , editColumn :: Column
  }

{- | Saves the editor: the text, and a change of column (to the bottom of the
new column) when the rules allow it. Only Backlog and Ready units are edited by
people in this release.
-}
saveUnit :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> UnitEdit -> m Outcome
saveUnit unit revision edit =
  withCurrentUnit unit revision $ \queue current -> do
    let
      from = WorkUnit.workUnitColumn (DB.entity current)
      to = editColumn edit
    if not (WorkUnit.editableColumn from)
      then pure (Refused (T.pack "Work in this column changes through engineering and review, which are not available yet."))
      else case moveRefusal from to of
        Just refusal -> pure (Refused (renderMoveRefusal refusal))
        Nothing -> do
          O.updateFields
            DB.workUnitTable
            ( O.setField DB.workUnitTitleField (editTitle edit)
                :| [ O.setField DB.workUnitDescriptionField (editDescription edit)
                   , O.setField DB.workUnitAcceptanceField (editAcceptance edit)
                   , O.setField WorkUnit.revisionField (WorkUnit.nextRevision revision)
                   ]
            )
            (Just (O.fieldEquals unitKeyField unit))
          when (from /= to) $
            reposition queue unit to (L.length (L.filter ((/= unit) . DB.entityKey) (unitsIn to queue)))
          pure Applied

{- | Moves the unit to the index within the column (clamped), if the rules
allow the change of column; within one column it is a change of priority.
-}
moveUnit :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> Column -> Int -> m Outcome
moveUnit unit revision to index =
  withCurrentUnit unit revision $ \queue current ->
    case moveRefusal (WorkUnit.workUnitColumn (DB.entity current)) to of
      Just refusal -> pure (Refused (renderMoveRefusal refusal))
      Nothing -> do
        reposition queue unit to index
        O.updateFields
          DB.workUnitTable
          (O.setField WorkUnit.revisionField (WorkUnit.nextRevision revision) :| [])
          (Just (O.fieldEquals unitKeyField unit))
        pure Applied

-- | Records that the unit depends on the prerequisite, a unit of the same project.
addDependency :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> WorkUnitId -> DependencyKind -> m Outcome
addDependency unit revision prerequisite kind =
  withCurrentUnit unit revision $ \queue current ->
    case dependencyRefusal (queueCards queue) (queueEdges queue) unit prerequisite of
      Just refusal -> pure (Refused (renderDependencyRefusal refusal))
      Nothing -> do
        O.insertEntity DB.dependencyTable $
          Dependency.Dependency
            { Dependency.dependencyProjectId = WorkUnit.workUnitProjectId (DB.entity current)
            , Dependency.dependencyUnitId = unit
            , Dependency.dependencyPrerequisiteId = prerequisite
            , Dependency.dependencyKind = kind
            }
        bumpRevision unit revision
        pure Applied

removeDependency :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> DependencyId -> m Outcome
removeDependency unit revision dependency =
  withCurrentUnit unit revision $ \queue _ ->
    case L.find (\d -> DB.entityKey d == dependency && Dependency.dependencyUnitId (DB.entity d) == unit) (queueDependencies queue) of
      Nothing -> pure Missing
      Just _ -> do
        O.deleteEntity DB.dependencyTable dependency
        bumpRevision unit revision
        pure Applied

-- Internals ----------------------------------------------------------------------

{- | Locks the unit's project, then runs the change against the queue as it is
now, if the unit still has the revision the page showed.
-}
withCurrentUnit ::
  O.MonadOrville m =>
  WorkUnitId ->
  WorkUnit.Revision ->
  (Queue -> DB.Entity WorkUnit.WorkUnit -> m Outcome) ->
  m Outcome
withCurrentUnit unit revision change =
  O.withTransaction $ do
    before <- O.findEntity DB.workUnitTable unit
    case before of
      Nothing -> pure Missing
      Just found -> do
        let
          project = WorkUnit.workUnitProjectId (DB.entity found)
        lockProject project
        queue <- loadQueue project
        case L.find ((== unit) . DB.entityKey) (queueUnits queue) of
          Nothing -> pure Missing
          Just current
            | WorkUnit.workUnitRevision (DB.entity current) /= revision -> pure Stale
            | otherwise -> change queue current

lockProject :: O.MonadOrville m => ProjectId -> m ()
lockProject project =
  void . O.findFirstEntityBy DB.projectTable $
    O.where_ (O.fieldEquals projectKeyField project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

-- | Places the unit in the column at the index and renumbers the column.
reposition :: O.MonadOrville m => Queue -> WorkUnitId -> Column -> Int -> m ()
reposition queue unit column index = do
  let
    others = fmap DB.entityKey (L.filter ((/= unit) . DB.entityKey) (unitsIn column queue))
    ordered = placeAt (max 0 (min index (L.length others))) unit others
    positionOf u = maybe (WorkUnit.Position (-1)) (WorkUnit.workUnitPosition . DB.entity) (L.find ((== u) . DB.entityKey) (queueUnits queue))
    columnOf u = WorkUnit.workUnitColumn . DB.entity <$> L.find ((== u) . DB.entityKey) (queueUnits queue)
  for_ (L.zip [0 :: Int32 ..] ordered) $ \(n, u) ->
    when (positionOf u /= WorkUnit.Position n || columnOf u /= Just column) $
      O.updateFields
        DB.workUnitTable
        (O.setField WorkUnit.positionField (WorkUnit.Position n) :| [O.setField WorkUnit.columnField column])
        (Just (O.fieldEquals unitKeyField u))

bumpRevision :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> m ()
bumpRevision unit revision =
  O.updateFields
    DB.workUnitTable
    (O.setField WorkUnit.revisionField (WorkUnit.nextRevision revision) :| [])
    (Just (O.fieldEquals unitKeyField unit))

projectKeyField :: O.FieldDefinition O.NotNull ProjectId
projectKeyField =
  O.coerceField DB.entityIdField

unitKeyField :: O.FieldDefinition O.NotNull WorkUnitId
unitKeyField =
  O.coerceField DB.entityIdField
