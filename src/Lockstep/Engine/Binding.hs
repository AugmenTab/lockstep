{- | What a run is bound to (R2-B7): the repository (folder, authorization,
Git directory, who allowed writing), the project's configuration, the Work
Unit as it was started and each prerequisite with the run that delivered it.
'currentBinding' reads all of it as it is now; the run records it when it
starts and 'bindingProblem' compares, so the Supervisor can refuse to go on
(or to write) once any of it changed.
-}
module Lockstep.Engine.Binding
  ( currentBinding
  , bindingProblem
  , runBindingProblem
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToText)
import Lockstep.Data.Planning qualified as Planning
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Engineering (Stage (..))
import Lockstep.Kernel.Identity (ProjectId, WorkUnitId)
import Lockstep.Kernel.Queue (prerequisiteSatisfied)

{- | The binding as it is now, or why there is none (the project, its
repository or the Work Unit is gone, the repository has no recognized Git
directory, or the plan revision governing a plan's unit is gone). The
requirements and decisions it is authorized under are its governing plan
revision's for a plan's unit (so a requirements revision approved since does
not silently change what approved work is for; a later plan revision approved
on it takes the unit over only explicitly), else the project's latest.
-}
currentBinding :: O.MonadOrville m => ProjectId -> WorkUnitId -> m (Either T.Text E.RunBinding)
currentBinding project unit = do
  p <- O.findEntity DB.projectTable project
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  repository <-
    case engineer of
      Nothing -> pure Nothing
      Just e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey e)))
  u <- O.findEntity DB.workUnitTable unit
  edges <- O.findEntitiesBy DB.dependencyTable (O.where_ (O.fieldEquals DB.dependencyUnitField unit))
  prerequisites <- traverse (prerequisiteOf . DB.entity) edges
  latestRequirements <-
    O.findFirstEntityBy DB.requirementsTable $
      O.where_ (O.andExpr (O.fieldEquals DB.requirementsProjectField project) (O.fieldEquals DB.requirementsStateField Planning.DocApproved))
        <> O.orderBy (O.orderByField DB.requirementsNumberField O.descendingOrder)
  agreed <-
    O.findEntitiesBy DB.decisionTable $
      O.where_ (O.andExpr (O.fieldEquals DB.decisionProjectField project) (O.fieldEquals DB.decisionStateField Planning.DecisionAccepted))
  -- A plan's unit is authorized by its governing plan revision, with the basis that revision was approved on.
  governing <- maybe (pure Nothing) (O.findEntity DB.planTable) (WorkUnit.governingPlan . DB.entity =<< u)
  let
    authority =
      case governing of
        Just plan ->
          ( Planning.planRequirements (DB.entity plan)
          , fromMaybe (fmap DB.entityKey agreed) (Planning.planDecisions (DB.entity plan))
          , Just (DB.entityKey plan)
          )
        Nothing -> (Planning.requirementsNumber . DB.entity =<< latestRequirements, fmap DB.entityKey agreed, Nothing)
  pure $ case (p, repository, u, authority) of
    (_, _, Just w, _)
      | Just _ <- WorkUnit.governingPlan (DB.entity w)
      , Nothing <- governing ->
          Left (T.pack "The approved plan revision this Work Unit belongs to no longer exists.")
    (Just found, Just r, Just w, (requirements, decisions, plan))
      | Just (Repository.GitIdentity git) <- Repository.repositoryGitIdentity (DB.entity r) ->
          Right
            E.RunBinding
              { E.bindingRepository = DB.entityKey r
              , E.bindingFolder = hostPathToText (Repository.repositoryPath (DB.entity r))
              , E.bindingGrant = Repository.grantToken (DB.entityKey r) (Repository.repositoryGrant (DB.entity r))
              , E.bindingGitIdentity = git
              , E.bindingWriter = Repository.repositoryWriteGrant (DB.entity r)
              , E.bindingConfiguration = Project.projectConfiguration (DB.entity found)
              , E.bindingTitle = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity w))
              , E.bindingDescription = WorkUnit.workUnitDescription (DB.entity w)
              , E.bindingAcceptance = WorkUnit.workUnitAcceptance (DB.entity w)
              , E.bindingPrerequisites = L.sortOn E.prerequisiteUnit prerequisites
              , E.bindingRequirements = requirements
              , E.bindingDecisions = L.sort decisions
              , E.bindingPlan = plan
              }
      | otherwise -> Left (T.pack "The project's repository has no recognized Git directory.")
    _ -> Left (T.pack "The project, its repository or the Work Unit no longer exists.")

-- | A prerequisite as it is now: how it must be satisfied, and its last accepted run while it is.
prerequisiteOf :: O.MonadOrville m => Dependency.Dependency -> m E.Prerequisite
prerequisiteOf dependency = do
  let
    unit = Dependency.dependencyPrerequisiteId dependency
    kind = Dependency.dependencyKind dependency
  found <- O.findEntity DB.workUnitTable unit
  accepted <-
    O.findFirstEntityBy DB.runTable $
      O.where_ (O.andExpr (O.fieldEquals DB.runUnitField unit) (O.fieldEquals DB.runStageField Accepted))
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)
  let
    satisfied = maybe False (prerequisiteSatisfied kind . WorkUnit.workUnitColumn . DB.entity) found
  pure
    E.Prerequisite
      { E.prerequisiteUnit = unit
      , E.prerequisiteKind = kind
      , E.prerequisiteRun = if satisfied then fmap DB.entityKey accepted else Nothing
      , E.prerequisiteResult = if satisfied then E.runAccepted . DB.entity =<< accepted else Nothing
      }

{- | What changed from the recorded binding to the current one, for a
person, or Nothing. A prerequisite that is no longer satisfied (corrected,
say) has no delivering run, so it differs too. The requirements and decisions
the run started with are not compared (R4): a revision approved later governs
the work started after it, never what an authorized run is doing. A plan's
unit is governed by its plan revision, which a later revision takes over only
before the unit was ever started ('Lockstep.WorkQueue.applyPlan'); were it to
change under a run anyway, the run would no longer be on what authorized it.
-}
bindingProblem :: E.RunBinding -> E.RunBinding -> Maybe T.Text
bindingProblem recorded now =
  (\reason -> T.pack "What this run was started on changed: " <> T.pack reason <> T.pack ". Nothing more of it is accepted; start the Work Unit again.")
    <$> L.find (const True) [reason | (False, reason) <- rules]
 where
  config = E.bindingConfiguration
  same f = f recorded == f now
  rules =
    [ (same E.bindingRepository && same E.bindingFolder && same E.bindingGrant, "the project's folder was changed or authorized again")
    , (same E.bindingGitIdentity, "the folder holds another Git directory")
    , (same E.bindingWriter, "the permission to write in the repository was changed")
    , (same (configBaseBranch . config) && same (configKind . config) && same (configRepository . config) && same (configCloneSource . config), "the project's repository settings changed")
    , (same (configBuildCommand . config) && same (configTestCommand . config), "the project's build or test command changed")
    , (same (configConstraints . config), "the project's constraints changed")
    , (same (configEnvironment . config) && same (configProvider . config) && same (configDelivery . config), "the project's Engineer settings changed")
    , (same E.bindingTitle && same E.bindingDescription && same E.bindingAcceptance, "the Work Unit changed")
    , (same (fmap E.prerequisiteUnit . E.bindingPrerequisites) && same (fmap E.prerequisiteKind . E.bindingPrerequisites), "the Work Unit's prerequisites changed")
    , (same E.bindingPrerequisites, "a prerequisite was corrected, or delivered by another run")
    , (maybe True (const (same E.bindingPlan)) (E.bindingPlan recorded), "the approved plan revision that governs the Work Unit changed")
    ]

-- | The run's binding checked against now: why it may not go on, or Nothing.
runBindingProblem :: O.MonadOrville m => E.Run -> m (Maybe T.Text)
runBindingProblem run =
  case E.runBinding run of
    Nothing -> pure (Just (T.pack "This run was started before runs were bound to what they work on, so it cannot go on. Stop it and start the Work Unit again."))
    Just recorded -> do
      now <- currentBinding (E.runProjectId run) (E.runUnitId run)
      pure $ case now of
        Left reason -> Just reason
        Right current -> bindingProblem recorded current
