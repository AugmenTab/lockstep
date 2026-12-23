{- | The canonical Work Queue in the database. Every change locks the project's
row (@SELECT … FOR UPDATE@) for the length of its transaction, so concurrent
changes to one project's queue are applied one at a time against the order
they actually find, and checks the unit's revision, so a change made from an
outdated page is refused rather than saved over newer work. The rules
themselves are 'Lockstep.Kernel.Queue''s.

Order: each column's positions are always 0, 1, 2, … with no gaps or
duplicates. Every change that takes a unit out of a column or puts one in
renumbers the columns involved, and each such change advances the project's
'QueueRevision'. A move names its place by an index on the board it was made
from, so it carries the queue revision it saw and is refused as stale when the
order has changed since.
-}
module Lockstep.WorkQueue
  ( Queue (..)
  , loadQueue
  , queueFrom
  , queueCards
  , queueEdges
  , unitsIn
  , nextEligible
  , findOwnedProject
  , findOwnedUnit
  , Outcome (..)
  , NewUnit (..)
  , createUnit
  , createUnitFrom
  , PlannedUnit (..)
  , PlannedChange (..)
  , applyPlan
  , planGraph
  , stagedBlocker
  , insertUnit
  , advanceQueue
  , lockProject
  , UnitEdit (..)
  , saveUnit
  , moveUnit
  , addDependency
  , removeDependency
  , engineeringMove
  ) where

import Control.Applicative ((<|>))
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Traversable (for)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr

import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Identity (DependencyId, HumanId, PlanId, ProjectId, WorkUnitId, WorkspaceId)
import Lockstep.Kernel.Plan (EntryKey, PlanDependency (..), PlanEntry (..), existingUnit, findCycle)
import Lockstep.Kernel.Queue
  ( Card (..)
  , Column (..)
  , DependencyKind
  , Edge (..)
  , dependencyRefusal
  , firstEligible
  , moveRefusal
  , placeAt
  , reachable
  , renderDependencyRefusal
  , renderMoveRefusal
  )

-- | A project's units in queue order (by column, then position), its dependencies and the order's revision.
data Queue
  = Queue
  { queueUnits :: [DB.Entity WorkUnit.WorkUnit]
  , queueDependencies :: [DB.Entity Dependency.Dependency]
  , queueRevision :: Project.QueueRevision
  }

loadQueue :: O.MonadOrville m => ProjectId -> m Queue
loadQueue project = do
  found <- O.findEntity DB.projectTable project
  units <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  dependencies <- O.findEntitiesBy DB.dependencyTable (O.where_ (O.fieldEquals DB.dependencyProjectField project))
  pure $ case found of
    Just p -> queueFrom p units dependencies
    Nothing -> Queue [] [] Project.initialQueueRevision

-- | The project's queue from its rows, in any order.
queueFrom :: DB.Entity Project.Project -> [DB.Entity WorkUnit.WorkUnit] -> [DB.Entity Dependency.Dependency] -> Queue
queueFrom project units dependencies =
  let
    order unit = (WorkUnit.workUnitColumn (DB.entity unit), WorkUnit.workUnitPosition (DB.entity unit), DB.entityInsertedAt unit)
  in
    Queue
      { queueUnits = L.sortOn order units
      , queueDependencies = L.sortOn DB.entityInsertedAt dependencies
      , queueRevision = Project.projectQueueRevision (DB.entity project)
      }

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
createUnit human =
  createUnitFrom (WorkUnit.DirectRequest human)

-- | A new unit from its source (a person's request, or the conversation), at the bottom of Backlog or Ready.
createUnitFrom :: O.MonadOrville m => WorkUnit.WorkSource -> ProjectId -> NewUnit -> m (Either T.Text WorkUnitId)
createUnitFrom source project new =
  if newColumn new /= Backlog && newColumn new /= Ready
    then pure (Left (T.pack "New work starts in Backlog or Ready."))
    else O.withTransaction $ do
      lockProject project
      queue <- loadQueue project
      created <- insertUnit queue source project new
      advanceQueue project queue
      pure (Right created)

-- | Inserts the unit at the bottom of its column, as the queue was loaded (the project locked).
insertUnit :: O.MonadOrville m => Queue -> WorkUnit.WorkSource -> ProjectId -> NewUnit -> m WorkUnitId
insertUnit queue source project new = do
  let
    positions = fmap (WorkUnit.workUnitPosition . DB.entity) (unitsIn (newColumn new) queue)
    WorkUnit.Position lastPosition = L.foldl' max (WorkUnit.Position (-1)) positions
  created <-
    O.insertAndReturnEntity DB.workUnitTable $
      WorkUnit.WorkUnit
        { WorkUnit.workUnitProjectId = project
        , WorkUnit.workUnitTitle = newTitle new
        , WorkUnit.workUnitDescription = newDescription new
        , WorkUnit.workUnitAcceptance = newAcceptance new
        , WorkUnit.workUnitColumn = newColumn new
        , WorkUnit.workUnitPosition = WorkUnit.Position (lastPosition + 1)
        , WorkUnit.workUnitRevision = WorkUnit.initialRevision
        , WorkUnit.workUnitSource = source
        , WorkUnit.workUnitAmendedBy = Nothing
        }
  pure (DB.entityKey created)

-- | One unit an approved plan revision puts in the queue, or changes there.
data PlannedUnit
  = PlannedUnit
  { plannedKey :: EntryKey
  , plannedTitle :: WorkUnit.WorkUnitTitle
  , plannedDescription :: T.Text
  , plannedAcceptance :: T.Text
  , plannedPrerequisites :: [(EntryKey, DependencyKind)]
  , plannedChange :: PlannedChange
  }

-- | What the revision does with its entry's unit.
data PlannedChange
  = -- | a new Work Unit
    PlannedNew
  | -- | the unit an earlier revision made, never started: changed to the entry (the caller checked)
    PlannedAmend WorkUnitId
  | {- | the unit an earlier revision made, as it is; when it was never
    started (True), the revision takes it as its own, so its approved basis
    governs it from now on; a unit started before keeps the one it was worked on under
    -}
    PlannedKeep WorkUnitId Bool

plannedUnitOf :: PlannedChange -> Maybe WorkUnitId
plannedUnitOf change =
  case change of
    PlannedNew -> Nothing
    PlannedAmend unit -> Just unit
    PlannedKeep unit _ -> Just unit

{- | Applies an approved plan revision to the queue, in the caller's
transaction with the project locked: each new entry becomes a Work Unit at
the bottom of the column given (in plan order), with the plan entry as its
source; each amended one gets the entry's text; and the prerequisites among
the plan's units become the plan's (a person's prerequisites on other units
are kept). The revision is recorded as governing each unit it amends, and
each it keeps that was never started ('WorkUnit.workUnitAmendedBy'): the
source that made a unit stays as it was. A unit that was started keeps its
governing revision: approving a later one never changes the authority of
work already done or under way. Refused, before anything is written, when
the plan's prerequisites with the queue's would form a cycle.
-}
applyPlan :: O.MonadOrville m => HumanId -> PlanId -> ProjectId -> Column -> [PlanEntry] -> [PlannedUnit] -> m (Either T.Text [WorkUnitId])
applyPlan human plan project column previous planned = do
  queue <- loadQueue project
  case planGraph queue previous planned of
    Left problem -> pure (Left problem)
    Right (obsolete, _) -> do
      made <-
        for planned $ \p ->
          case plannedChange p of
            PlannedAmend unit -> do
              O.updateFields
                DB.workUnitTable
                ( O.setField DB.workUnitTitleField (plannedTitle p)
                    :| [ O.setField DB.workUnitDescriptionField (plannedDescription p)
                       , O.setField DB.workUnitAcceptanceField (plannedAcceptance p)
                       , O.setField DB.workUnitAmendedByField (Just plan)
                       ]
                )
                (Just (O.fieldEquals unitKeyField unit))
              pure (plannedKey p, unit)
            PlannedKeep unit adopted -> do
              when adopted . void $
                O.updateFields DB.workUnitTable (O.setField DB.workUnitAmendedByField (Just plan) :| []) (Just (O.fieldEquals unitKeyField unit))
              pure (plannedKey p, unit)
            PlannedNew -> do
              -- Each in plan order at the bottom of the column: the queue is read again for the positions so far.
              now <- loadQueue project
              unit <- insertUnit now (WorkUnit.PlanSource human plan (plannedKey p)) project (NewUnit (plannedTitle p) (plannedDescription p) (plannedAcceptance p) column)
              pure (plannedKey p, unit)
      let
        unitOf key = existingUnit key <|> L.lookup key made
      for_ planned $ \p ->
        for_ (unitOf (plannedKey p)) $ \unit -> do
          let
            current = [d | d <- queueDependencies queue, Dependency.dependencyUnitId (DB.entity d) == unit, DB.entityKey d `L.elem` obsolete]
            target = [(u, kind) | (k, kind) <- plannedPrerequisites p, Just u <- [unitOf k]]
            stale = [d | d <- current, (Dependency.dependencyPrerequisiteId (DB.entity d), Dependency.dependencyKind (DB.entity d)) `L.notElem` target]
            missing = [t | t <- target, t `L.notElem` [(Dependency.dependencyPrerequisiteId (DB.entity d), Dependency.dependencyKind (DB.entity d)) | d <- queueDependencies queue, Dependency.dependencyUnitId (DB.entity d) == unit]]
          for_ stale (O.deleteEntity DB.dependencyTable . DB.entityKey)
          for_ missing $ \(prerequisite, kind) ->
            O.insertEntity DB.dependencyTable $
              Dependency.Dependency
                { Dependency.dependencyProjectId = project
                , Dependency.dependencyUnitId = unit
                , Dependency.dependencyPrerequisiteId = prerequisite
                , Dependency.dependencyKind = kind
                }
          case plannedChange p of
            PlannedAmend _ ->
              for_ (L.find ((== unit) . DB.entityKey) (queueUnits queue)) $ \before ->
                bumpRevision unit (WorkUnit.workUnitRevision (DB.entity before))
            _ -> pure ()
      after <- loadQueue project
      advanceQueue project after
      pure (Right (fmap snd made))

-- Only an exact link from the preceding approval can be removed. A changed
-- kind may be a manual override and requires explicit queue reconciliation.
planGraph :: Queue -> [PlanEntry] -> [PlannedUnit] -> Either T.Text ([DependencyId], Maybe T.Text)
planGraph queue previous planned
  | L.any unknown references = Left (T.pack "Unknown or ambiguous existing Work Unit. Use local keys for plan entries and project IDs for other work.")
  | L.any conflict recorded = Left (T.pack "A recorded prerequisite has a different kind. Review and reconcile the link in the queue.")
  | L.length pairs /= L.length (L.nub pairs) = Left (T.pack "Duplicate resolved prerequisite.")
  | Just _ <- findCycle graph = Left (T.pack "The plan's prerequisites, with those already recorded in the queue, would form a cycle. Remove the prerequisite in the queue or in the plan.")
  | otherwise = Right (obsolete, backlogBlocker queue Right starting graph)
 where
  local = [(plannedKey p, u) | p <- planned, Just u <- [plannedUnitOf (plannedChange p)]]
  node key = maybe (Left key) Right (existingUnit key <|> L.lookup key local)
  references = [u | p <- planned, (k, _) <- plannedPrerequisites p, Just u <- [existingUnit k]]
  external = Set.fromList [DB.entityKey u | u <- queueUnits queue, isNothing (WorkUnit.governingPlan (DB.entity u))]
  unknown u = Set.notMember u external
  recorded = fmap recordedEdge (queueDependencies queue)
  recordedEdge row =
    let
      d = DB.entity row
    in
      (DB.entityKey row, ((Right (Dependency.dependencyUnitId d), Right (Dependency.dependencyPrerequisiteId d)), Dependency.dependencyKind d))
  prior = [((node (entryKey p), node (dependsOn d)), dependsKind d) | p <- previous, d <- entryDependencies p]
  desired = [((node (plannedKey p), node k), kind) | p <- planned, (k, kind) <- plannedPrerequisites p]
  starting = [Left (plannedKey p) | p <- planned, PlannedNew <- [plannedChange p]]
  pairs = fmap fst desired
  conflict (_, (pair, kind)) = maybe False (/= kind) (L.lookup pair desired)
  obsolete = [i | (i, edge) <- recorded, edge `L.elem` prior, edge `L.notElem` desired]
  graph = Map.fromListWith (<>) [(a, [b]) | (a, b) <- pairs <> [pair | (i, (pair, _)) <- recorded, i `L.notElem` obsolete]]

-- An approval only moves new entries. An explicit staged start can also
-- select existing Backlog units. Both must cover the full prerequisite path.
stagedBlocker :: Queue -> [WorkUnitId] -> Maybe T.Text
stagedBlocker queue selected =
  backlogBlocker queue id selected (Map.fromListWith (<>) [(edgeUnit e, [edgePrerequisite e]) | e <- queueEdges queue])

backlogBlocker :: Ord a => Queue -> (WorkUnitId -> a) -> [a] -> Map.Map a [a] -> Maybe T.Text
backlogBlocker queue node selected graph =
  let
    required = reachable (\key -> Map.findWithDefault [] key graph) selected
    missing = [WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity row)) | row <- unitsIn Backlog queue, let
                                                                                                                       key = node (DB.entityKey row), Set.member key required, key `L.notElem` selected]
  in
    if L.null missing then Nothing else Just (T.pack "Required work remains in Backlog: " <> T.intercalate (T.pack ", ") missing <> T.pack ". Approve to Backlog, then select the prerequisites with the staged work or move them to Ready first.")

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
          when (from /= to) $ do
            reposition queue unit to (L.length (L.filter ((/= unit) . DB.entityKey) (unitsIn to queue)))
          advanceQueue (WorkUnit.workUnitProjectId (DB.entity current)) queue
          pure Applied

{- | Moves the unit to the index within the column (clamped), if the rules
allow the change of column; within one column it is a change of priority. The
index is a place on the board the person saw, so the move is stale unless the
queue still has the revision that board showed.
-}
moveUnit :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> Project.QueueRevision -> Column -> Int -> m Outcome
moveUnit unit revision seen to index =
  withCurrentUnit unit revision $ \queue current ->
    case moveRefusal (WorkUnit.workUnitColumn (DB.entity current)) to of
      Just refusal -> pure (Refused (renderMoveRefusal refusal))
      Nothing
        | queueRevision queue /= seen -> pure Stale
        | otherwise -> do
            reposition queue unit to index
            O.updateFields
              DB.workUnitTable
              (O.setField WorkUnit.revisionField (WorkUnit.nextRevision revision) :| [])
              (Just (O.fieldEquals unitKeyField unit))
            advanceQueue (WorkUnit.workUnitProjectId (DB.entity current)) queue
            pure Applied

{- | Records that the unit depends on the prerequisite, a unit of the same
project. Like its text, a unit's prerequisites change only while it waits in
Backlog or Ready: a run is bound to the prerequisites it started with (R2-B7).
-}
addDependency :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> WorkUnitId -> DependencyKind -> m Outcome
addDependency unit revision prerequisite kind =
  withCurrentUnit unit revision $ \queue current ->
    case dependencyRefusal (queueCards queue) (queueEdges queue) unit prerequisite of
      _ | not (WorkUnit.editableColumn (WorkUnit.workUnitColumn (DB.entity current))) -> pure (Refused engagedPrerequisites)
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
        advanceQueue (WorkUnit.workUnitProjectId (DB.entity current)) queue
        pure Applied

removeDependency :: O.MonadOrville m => WorkUnitId -> WorkUnit.Revision -> DependencyId -> m Outcome
removeDependency unit revision dependency =
  withCurrentUnit unit revision $ \queue current ->
    case L.find (\d -> DB.entityKey d == dependency && Dependency.dependencyUnitId (DB.entity d) == unit) (queueDependencies queue) of
      Nothing -> pure Missing
      Just _
        | not (WorkUnit.editableColumn (WorkUnit.workUnitColumn (DB.entity current))) -> pure (Refused engagedPrerequisites)
        | otherwise -> do
            O.deleteEntity DB.dependencyTable dependency
            bumpRevision unit revision
            advanceQueue (WorkUnit.workUnitProjectId (DB.entity current)) queue
            pure Applied

engagedPrerequisites :: T.Text
engagedPrerequisites =
  T.pack "A Work Unit's prerequisites change only while it waits in Backlog or Ready; the Engineer works on this one with those it had when it started."

{- | Moves a unit to the end of a column for the Supervisor: engineering
taking it (In progress), a question (Needs attention), technical acceptance
(In review), the person's acceptance (Done) or a correction (Ready). These
are the moves 'moveRefusal' keeps from people; the Supervisor makes them only
from its own recorded transitions. Runs in the caller's transaction.
-}
engineeringMove :: O.MonadOrville m => WorkUnitId -> Column -> m ()
engineeringMove unit column = do
  before <- O.findEntity DB.workUnitTable unit
  for_ before $ \found -> do
    let
      project = WorkUnit.workUnitProjectId (DB.entity found)
    lockProject project
    -- Read again with the project locked (R2-B8): the revision bumped is the one now stored.
    queue <- loadQueue project
    for_ (L.find ((== unit) . DB.entityKey) (queueUnits queue)) $ \current -> do
      reposition queue unit column (L.length (L.filter ((/= unit) . DB.entityKey) (unitsIn column queue)))
      bumpRevision unit (WorkUnit.workUnitRevision (DB.entity current))
      advanceQueue project queue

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

{- | Places the unit in the column at the index, and renumbers both the
column it left (if another) and the column it joined, so each stays 0, 1, 2, …
-}
reposition :: O.MonadOrville m => Queue -> WorkUnitId -> Column -> Int -> m ()
reposition queue unit column index = do
  let
    keysIn c = fmap DB.entityKey (L.filter ((/= unit) . DB.entityKey) (unitsIn c queue))
    others = keysIn column
    joined = placeAt (max 0 (min index (L.length others))) unit others
    left =
      [ (c, keysIn c)
      | Just u <- [L.find ((== unit) . DB.entityKey) (queueUnits queue)]
      , let
          c = WorkUnit.workUnitColumn (DB.entity u)
      , c /= column
      ]
    stored u = L.find ((== u) . DB.entityKey) (queueUnits queue)
    renumber (c, keys) =
      for_ (L.zip [0 :: Int32 ..] keys) $ \(n, u) ->
        when (fmap (\s -> (WorkUnit.workUnitPosition (DB.entity s), WorkUnit.workUnitColumn (DB.entity s))) (stored u) /= Just (WorkUnit.Position n, c)) $
          O.updateFields
            DB.workUnitTable
            (O.setField WorkUnit.positionField (WorkUnit.Position n) :| [O.setField WorkUnit.columnField c])
            (Just (O.fieldEquals unitKeyField u))
  for_ ((column, joined) : left) renumber

-- | Records a change to the order (the project row is already locked).
advanceQueue :: O.MonadOrville m => ProjectId -> Queue -> m ()
advanceQueue project queue =
  O.updateFields
    DB.projectTable
    (O.setField Project.queueRevisionField (Project.nextQueueRevision (queueRevision queue)) :| [])
    (Just (O.fieldEquals projectKeyField project))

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
