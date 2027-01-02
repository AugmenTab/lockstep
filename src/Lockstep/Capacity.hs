{- | The installation's shared capacity, as the database records it: its
limits and Pause all, which projects hold their repository's writer, the
verifier slots' leases, and each provider account's admission (concurrency,
cooldown after a limit, allowance) and ledger. The rules are the kernel's
("Lockstep.Kernel.Schedule"); the Supervisor ("Lockstep.Engine") claims
through these, each claim in one transaction with the rows it decides on
locked, so two claims never both take the last of anything.
-}
module Lockstep.Capacity
  ( ensureInstallation
  , installationLimit
  , lockInstallationLimit
  , saveInstallationLimit
  , saveLimits
  , providerAccounts
  , mainAccount
  , engineerOf
  , engineersInOrder
  , effectiveAllocation
  , continuationSize
  , toVmAllocation
  , fromVmAllocation
  , activeStages
  , openInvocations
  , writingProjects
  , gateNow
  , conversationGate
  , Authority (..)
  , claimRefusal
  , hostRefusal
  , EngineerState (..)
  , ScheduleView (..)
  , loadSchedule
  , Installation (..)
  , loadInstallation
  , recordRefusal
  , claimLease
  , releaseLease
  , leases
  , admitInvocation
  , extendReservation
  , admitGated
  , lockAccount
  , lockRouteAccounts
  , recordIntegrationIncident
  , storedOutcome
  , engineeringRoles
  , AccountUse (..)
  , accountUse
  , Spend (..)
  , accountSpend
  , costOverrun
  , microsText
  , recordProviderLimit
  , releaseProviderHold
  , clearProviderLimit
  , recordSignInNeeded
  , beginAuthChange
  , publishAuthChange
  , closeAuthChange
  , settleSignIn
  , holdingDevelopment
  , developmentReleased
  , developmentHeld
  , effectiveSetting
  , effectiveRoles
  , overridableRoles
  , overrideFor
  , saveAccount
  , saveAccountOf
  , configurationProblems
  , recoverHold
  , closeExpectedAuthChange
  , addAccount
  , disconnectAccount
  , reconnectAccount
  , accountOf
  , accountNeedsPerson
  , configureEngineer
  , configureDefaults
  ) where

import Control.Applicative ((<|>))
import Control.Monad ((>=>))
import Crypto.Random (getRandomBytes)
import Data.Bifunctor (second)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing, listToMaybe)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Data.Traversable (for)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Notice (episodeText)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Vm qualified as Vm
import Lockstep.Engine.Machinery (RoleEnding (..))
import Lockstep.Events (ensureCounter)
import Lockstep.Kernel.Engineering (Policy (..), Role (..), Stage (..), activityLabel, defaultModel, defaultPolicy, parseModel, usageTotal)
import Lockstep.Kernel.Identity (ProjectId, ProviderAccountId, RunId, WorkspaceId, identityText)
import Lockstep.Kernel.Provider (AuthKind (..), AuthProgress (..), Options (..), Provider (..), authSupported, defaultModelFor, effortProblem, mergeOptions, modelProblem, noOptions, optionsProblem, providerLabel, runtimeNameValid)
import Lockstep.Kernel.Queue (Edge, skippedAhead)
import Lockstep.Kernel.Schedule
  ( Allocation (..)
  , Allowance (..)
  , AllowanceWait (..)
  , Candidate (..)
  , Decision (..)
  , Gate (..)
  , HostSize (..)
  , Limits (..)
  , ProviderState (..)
  , ProviderWait (..)
  , Waiting (..)
  , Work (..)
  , addAllocation
  , allocationLabel
  , claimAdmits
  , cooldownAfter
  , fitsWithin
  , largerAllocation
  , limitsProblem
  , noAllocation
  , providerAdmits
  , reserveAllowance
  , reservedForVerifiers
  , schedule
  , strikesBeforePerson
  , waitingText
  )
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Projects (folderChangeWaiting, openRunOwners)
import Lockstep.Skills (seedSkills)
import Lockstep.WorkQueue (Queue (..), loadQueue, nextEligible, queueCards, queueEdges)

-- Installation ----------------------------------------------------------------------

{- | The rows admission locks, made once: the installation's limits (the
kernel's defaults for VMs of this size), the main provider account (the
sign-in R2 connected) and the two verifier slots, free.
-}
ensureInstallation :: O.MonadOrville m => Allocation -> m ()
ensureInstallation vm =
  O.withTransaction $ do
    limit <- O.findFirstEntityBy DB.installationLimitTable (O.where_ (O.fieldEquals DB.limitScopeField S.installationScope))
    when (isNothing limit) $
      O.insertEntity DB.installationLimitTable (S.defaultInstallationLimit vm)
    main <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField S.mainAccountName))
    now <- liftIO Time.getCurrentTime
    when (isNothing main) $
      O.insertEntity DB.providerAccountTable (S.newAccount S.mainAccountName (T.pack "Claude subscription") ClaudeCode Subscription now)
    seedSkills
    ensureCounter
    for_ [1, 2] $ \slot -> do
      found <- O.findFirstEntityBy DB.verifierLeaseTable (O.where_ (O.fieldEquals DB.leaseSlotField slot))
      when (isNothing found) $
        O.insertEntity DB.verifierLeaseTable (S.VerifierLease slot Nothing Nothing S.LeaseFree now T.empty)

installationLimit :: O.MonadOrville m => m (Maybe (DB.Entity S.InstallationLimit))
installationLimit =
  O.findFirstEntityBy DB.installationLimitTable (O.where_ (O.fieldEquals DB.limitScopeField S.installationScope))

-- | The limits row, locked for the rest of the transaction: every claim of capacity takes this lock.
lockInstallationLimit :: O.MonadOrville m => m (Maybe (DB.Entity S.InstallationLimit))
lockInstallationLimit =
  O.findFirstEntityBy DB.installationLimitTable $
    O.where_ (O.fieldEquals DB.limitScopeField S.installationScope) <> rowLock

saveInstallationLimit :: O.MonadOrville m => (S.InstallationLimit -> S.InstallationLimit) -> m ()
saveInstallationLimit change =
  O.withTransaction $ do
    found <- lockInstallationLimit
    for_ found $ \row -> O.updateEntity DB.installationLimitTable (DB.entityKey row) (change (DB.entity row))

{- | A person's change of the installation's limits, its row locked as every
claim and every verifier grant locks it: refused when the limits cannot be
used ('limitsProblem'), or when what is held now does not fit the new budget,
counted as admission counts it: every development VM until its stop is
confirmed, every writing run's VM, and the verifier slots configured or in
use, whichever is more. So a verifier slot granted after the change is always
one the budget holds.
-}
saveLimits :: O.MonadOrville m => Allocation -> Maybe HostSize -> (S.InstallationLimit -> S.InstallationLimit) -> m (Either T.Text ())
saveLimits vm host change =
  O.withTransaction $ do
    found <- lockInstallationLimit
    case found of
      Nothing -> pure (Left (T.pack "Lockstep is still starting; try again in a moment."))
      Just row -> do
        let
          next = change (DB.entity row)
        limits <- heldLimits vm next
        writing <- writingRuns
        engineers <- engineersInOrder
        let
          development = L.foldl' addAllocation noAllocation (fmap (heldBy vm writing . DB.entity) engineers)
          held = addAllocation (reservedForVerifiers limits) development
        case limitsProblem host vm (S.limitsOf vm next) of
          Just problem -> pure (Left problem)
          Nothing
            | not (fitsWithin (limitBudget limits) held) ->
                pure
                  ( Left
                      ( T.pack "The work running now holds "
                          <> allocationLabel development
                          <> T.pack " of development VMs, and the verifier slots "
                          <> allocationLabel (reservedForVerifiers limits)
                          <> T.pack ": the new budget does not hold that. Change it once that work has finished, or stop it first."
                      )
                  )
            | otherwise -> Right () <$ O.updateEntity DB.installationLimitTable (DB.entityKey row) next

rowLock :: O.SelectOptions
rowLock =
  O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

providerAccounts :: O.MonadOrville m => m [DB.Entity S.ProviderAccount]
providerAccounts =
  O.findEntitiesBy DB.providerAccountTable (O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder))

mainAccount :: O.MonadOrville m => m (Maybe (DB.Entity S.ProviderAccount))
mainAccount =
  O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField S.mainAccountName))

accountOf :: O.MonadOrville m => ProviderAccountId -> m (Maybe (DB.Entity S.ProviderAccount))
accountOf =
  O.findEntity DB.providerAccountTable

{- | Whether what the account waits for only a person can do: it is gone or
disconnected, its sign-in was refused, it is held after repeated limits, or,
metered, it has no daily spending limit or an invocation's cost is unknown or
over its bound. A
rest after a limit, or all its invocations at once running, passes by itself.
-}
accountNeedsPerson :: O.MonadOrville m => ProviderAccountId -> m Bool
accountNeedsPerson key = do
  found <- accountOf key
  case found of
    Nothing -> pure True
    Just row -> do
      now <- liftIO Time.getCurrentTime
      let
        a = DB.entity row
        metered = S.accountAuth a == Metered
      unknownCost <- if metered then (\s -> spendUnknown s > 0 || spendOverrun s > 0) <$> accountSpend row now else pure False
      pure $
        not (S.accountConnected a)
          || isJust (S.accountSignInNeeded a)
          || isJust (S.accountHeldSince a)
          || (metered && (isNothing (S.accountSpendLimitMicros a) || unknownCost))

engineerOf :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Engineer.Engineer))
engineerOf project =
  O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))

-- | Every Engineer in the installation's priority order: by priority, then the one made first.
engineersInOrder :: O.MonadOrville m => m [DB.Entity Engineer.Engineer]
engineersInOrder =
  O.findEntitiesBy DB.engineerTable $
    O.orderBy (O.orderByField DB.engineerPriorityField O.ascendingOrder <> O.orderByField DB.insertedAtField O.ascendingOrder)

-- | The Engineer's development VM: its own size, or the installation's.
effectiveAllocation :: Allocation -> Engineer.Engineer -> Allocation
effectiveAllocation vm engineer =
  fromMaybe vm (Engineer.engineerAllocation engineer)

{- | The development VM a paused run goes on with, or is continued in a fresh
linked run with: the size it was claimed with (its Engineer's now, for a run
claimed before sizes were fixed), whatever its Engineer's size is now.
-}
continuationSize :: Allocation -> Engineer.Engineer -> E.Run -> Allocation
continuationSize vm engineer run =
  fromMaybe (effectiveAllocation vm engineer) (E.runAllocation run)

toVmAllocation :: Allocation -> Vm.VmAllocation
toVmAllocation (Allocation cpus memory disk) =
  Vm.VmAllocation cpus memory disk

fromVmAllocation :: Vm.VmAllocation -> Allocation
fromVmAllocation (Vm.VmAllocation cpus memory disk) =
  Allocation cpus memory disk

-- Writers ---------------------------------------------------------------------------

-- | The stages in which a run executes and holds its repository's writer.
activeStages :: Expr.BooleanExpr
activeStages =
  O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting])

-- | Invocations not known to have ended.
openInvocations :: Expr.BooleanExpr
openInvocations =
  O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled])

{- | The projects whose repository has a writer now: a run executing, or an
invocation of one of its runs not known to have ended (whatever its run's
stage: a potentially live writer is never just a waiting card). A
conversation's invocation (no run) only reads a commit's objects on the host,
so it is never a writer.
-}
writingProjects :: O.MonadOrville m => m (Set.Set ProjectId)
writingProjects =
  Map.keysSet <$> writingRuns

{- | Each project with a writer ('writingProjects'), and the development VM
size of its writing run (as it was claimed; for a run claimed before sizes
were fixed, Nothing).
-}
writingRuns :: O.MonadOrville m => m (Map.Map ProjectId (Maybe Allocation))
writingRuns = do
  active <- O.findEntitiesBy DB.runTable (O.where_ activeStages)
  owners <- openRunOwners
  pure (Map.fromListWith largerOf [(E.runProjectId r, E.runAllocation r) | r <- fmap DB.entity (active <> owners)])
 where
  largerOf a b = (largerAllocation <$> a <*> b) <|> a <|> b

{- | What the project holds now, dispatched or not: its development VM as it
was asked for (until its stop is confirmed) and its writing run's size (the
Engineer's size for a run claimed before sizes were fixed).
-}
heldBy :: Allocation -> Map.Map ProjectId (Maybe Allocation) -> Engineer.Engineer -> Allocation
heldBy vm writing engineer =
  largerAllocation
    (fromMaybe noAllocation (Engineer.engineerHeld engineer))
    ( case Map.lookup (Engineer.engineerProjectId engineer) writing of
        Just size -> fromMaybe (effectiveAllocation vm engineer) size
        Nothing -> noAllocation
    )

{- | The limits as admission applies them: the verifier slots reserved are
those configured, or as many as are held or unconfirmed now if more (a slot
taken away while in use still holds its VM until its stop is confirmed).
-}
heldLimits :: O.MonadOrville m => Allocation -> S.InstallationLimit -> m Limits
heldLimits vm limit = do
  rows <- leases
  let
    limits = S.limitsOf vm limit
    busy = L.length [l | l <- rows, S.leaseState (DB.entity l) /= S.LeaseFree]
  pure limits {limitVerifiers = max (limitVerifiers limits) busy}

-- | Engineering and background briefings also respect Pause all.
gateNow :: O.MonadOrville m => FilePath -> S.InstallationLimit -> m Gate
gateNow stateDirectory limit
  | S.limitPausedAll limit = pure AllPaused
  | otherwise = conversationGate stateDirectory

{- | User-requested replies and plan drafts still require a settled provider
and stable folder authorization, even when engineering is paused.
-}
conversationGate :: O.MonadOrville m => FilePath -> m Gate
conversationGate stateDirectory = do
  unsettled <- O.findFirstEntityBy DB.invocationTable (O.where_ (O.fieldEquals E.invocationStateField E.InvocationUnsettled))
  draining <- folderChangeWaiting stateDirectory
  pure $ case () of
    _
      | isJust unsettled -> ProviderUncertain
      | draining -> Draining
      | otherwise -> Open

-- | Who authorizes a claim, as the claim's transaction checks it again.
data Authority
  = {- | the scheduler, which proposed it under this revision of the Engineer's
    intent ('Engineer.engineerIntentRevision'): refused once its person has
    started, paused or stopped it since
    -}
    Scheduled Int32
  | {- | a person starting exactly this Work Unit themselves: authorized as if
    the Engineer were running, for this one run
    -}
    Manual

{- | Why the project's Engineer may not take this work now, or Nothing: in the
caller's transaction, folders and the project already locked; it locks the
installation's limits and the Engineer, so the answer holds until it commits.
Its current authorization ('Authority'); this computer's capacity, measured
by the launcher in the last 30 seconds, for the installation's limits; and
the scheduler's decision made again on the state as it is now
('claimAdmits'): the project's own writer, the gate, priority, the work it
would take, and the Engineers allowed at once and the budget, counting what
every development VM holds until its stop is confirmed and every verifier
slot in use.
-}
claimRefusal :: O.MonadOrville m => FilePath -> Allocation -> ProjectId -> Authority -> Work -> m (Maybe T.Text)
claimRefusal stateDirectory vm project authority work = do
  found <- lockInstallationLimit
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
  measured <- liftIO (Vm.readUsage stateDirectory)
  now <- liftIO Time.getCurrentTime
  case (found, engineer) of
    (Nothing, _) -> pure (Just (T.pack "The installation's limits are not set up yet; try again in a moment."))
    (_, Nothing) -> pure (Just (T.pack "The project has no Engineer."))
    (Just row, Just e) ->
      case authority of
        Scheduled revision
          | Engineer.engineerIntentRevision (DB.entity e) /= revision ->
              pure (Just (T.pack "Its person started, paused or stopped it since this was proposed; it is decided again."))
        _ -> do
          view <- scheduleOf stateDirectory vm (Just (project, authority))
          continued <-
            case work of
              ContinueRun key -> O.findEntity DB.runTable key
              StartUnit _ -> pure Nothing
          let
            size = maybe (effectiveAllocation vm (DB.entity e)) (continuationSize vm (DB.entity e) . DB.entity) continued
          pure $ case (hostRefusal measured now size (S.limitsOf vm (DB.entity row)), view) of
            (Just reason, _) -> Just reason
            (_, Nothing) -> Just (T.pack "The installation's limits are not set up yet; try again in a moment.")
            (Nothing, Just v)
              | Just reason <- L.find ((== project) . DB.entityKey . stateProject) (viewEngineers v) >>= stateIncident -> Just reason
            (Nothing, Just v) -> claimText <$> claimAdmits (viewLimits v) (viewGate v) (viewCandidates v) project work
 where
  claimText waiting =
    case waiting of
      Working -> T.pack "The project's Engineer is already working on a run; one run at a time writes in its repository."
      _ -> waitingText waiting

{- | Why no new VM may be started on this computer now, or Nothing: its
capacity was measured by the launcher in the last 30 seconds, and the
installation's limits fit what it can give while staying usable (its free
disk, measured now, already counts every development VM's disk that is kept).
-}
hostRefusal :: Maybe Vm.Measured -> Time.UTCTime -> Allocation -> Limits -> Maybe T.Text
hostRefusal measured now development limits =
  case (measured >>= recent, measured >>= hostOf) of
    (Just _, Just host) -> fmap (T.pack "Waiting: " <>) (limitsProblem (Just host) development limits)
    _ -> Just (T.pack "Waiting: this computer's capacity was not measured in the last 30 seconds, so no VM is started (is ./lockstep running?).")
 where
  recent m = L.find (\t -> Time.diffUTCTime now t < 30) (Vm.measuredAt m)
  hostOf m = HostSize <$> Vm.measuredCpus m <*> Vm.measuredMemoryMib m <*> Vm.measuredFreeDiskGib m

-- The schedule ------------------------------------------------------------------------

-- | One Engineer as Home and the scheduler see it.
data EngineerState
  = EngineerState
  { stateProject :: DB.Entity Project.Project
  , stateEngineer :: DB.Entity Engineer.Engineer
  , stateRuns :: [DB.Entity E.Run]
  -- ^ its runs executing, waiting for a person, or paused, oldest first
  , stateWriting :: Bool
  , stateQueue :: Queue
  , stateContinuation :: Maybe (DB.Entity E.Run)
  , stateNext :: Maybe (DB.Entity WorkUnit.WorkUnit)
  -- ^ first eligible Ready unit, even when dispatch is held or a continuation takes precedence
  , stateSkipped :: [(DB.Entity WorkUnit.WorkUnit, [Edge])]
  -- ^ Ready work ahead of it, skipped because a prerequisite is not satisfied
  , stateAllocation :: Allocation
  , stateHeld :: Allocation
  -- ^ what it holds now: its development VM until its stop is confirmed, and its working run's size
  , stateIncident :: Maybe T.Text
  , stateDecision :: Decision
  }

data ScheduleView
  = ScheduleView
  { viewLimit :: S.InstallationLimit
  , viewLimits :: Limits
  -- ^ as admission applies them ('heldLimits')
  , viewGate :: Gate
  , viewEngineers :: [EngineerState]
  -- ^ in priority order
  , viewCandidates :: [Candidate]
  -- ^ as the scheduler decided on them, in the same order
  , viewReserved :: Allocation
  -- ^ what the development VMs and the verifier slots hold now
  , viewWorking :: Int
  }

{- | Every Engineer, in priority order, with what it does next and why it
waits, as the scheduler decides now ('schedule'). Nothing when the
installation is not set up yet.
-}
loadSchedule :: O.MonadOrville m => FilePath -> Allocation -> m (Maybe ScheduleView)
loadSchedule stateDirectory vm =
  scheduleOf stateDirectory vm Nothing

{- | 'loadSchedule', as a claim of the project decides it: its own last
refusal does not hold it back, and a person's own Start ('Manual') authorizes
it as running.
-}
scheduleOf :: O.MonadOrville m => FilePath -> Allocation -> Maybe (ProjectId, Authority) -> m (Maybe ScheduleView)
scheduleOf stateDirectory vm claimant = do
  found <- installationLimit
  case found of
    Nothing -> pure Nothing
    Just row -> do
      let
        limit = DB.entity row
      limits <- heldLimits vm limit
      gate <- gateNow stateDirectory limit
      writingSizes <- writingRuns
      let
        writing = Map.keysSet writingSizes
      engineers <- engineersInOrder
      accounts <- providerAccounts
      main <- mainAccount
      now <- liftIO Time.getCurrentTime
      held <-
        O.findEntitiesBy DB.runTable $
          O.where_ (O.fieldIn DB.runStageField (Planning :| [Implementing, Verifying, Reviewing, Accepting, Attention, Paused]))
            <> O.orderBy (O.orderByField DB.runStageSinceField O.ascendingOrder)
      states <- fmap catMaybes . for engineers $ \e -> do
        let
          project = Engineer.engineerProjectId (DB.entity e)
        p <- O.findEntity DB.projectTable project
        queue <- loadQueue project
        setting <- traverse (effectiveSetting . Project.projectWorkspaceId . DB.entity) p
        let
          runs = [r | r <- held, E.runProjectId (DB.entity r) == project]
          engineer = DB.entity e
          -- Explicit Stop withdraws prior answers. A fresh answer grants one run.
          allowed run = Engineer.engineerIntent engineer /= Schedule.Idle || isNothing (Engineer.engineerIntentBy engineer) || E.runAnswerRevision run == Just (Engineer.engineerIntentRevision engineer)
          configured = case (setting, main) of
            (Just settings, Just primary) -> effectiveRoles settings accounts (Just engineer) (DB.entityKey primary)
            _ -> []
          continuation = listToMaybe [r | r <- runs, E.runStage (DB.entity r) == Paused, allowed (DB.entity r)]
          bound = continuation >>= E.runRoles . DB.entity
          incident = listToMaybe [reason | config <- engineeringRoles (fromMaybe configured bound), a <- accounts, DB.entityKey a == S.configAccount config, Just reason <- [S.accountIncident (DB.entity a)]]
          next = nextEligible queue >>= \u -> L.find ((== u) . DB.entityKey) (queueUnits queue)
          skipped =
            [ (u, waits)
            | (key, waits) <- skippedAhead (queueCards queue) (queueEdges queue)
            , Just u <- [L.find ((== key) . DB.entityKey) (queueUnits queue)]
            ]
        pure $
          fmap
            ( \proj ->
                EngineerState
                  { stateProject = proj
                  , stateEngineer = e
                  , stateRuns = runs
                  , stateWriting = Set.member project writing
                  , stateQueue = queue
                  , stateContinuation = continuation
                  , stateNext = next
                  , stateSkipped = skipped
                  , stateAllocation = effectiveAllocation vm (DB.entity e)
                  , stateHeld = heldBy vm writingSizes (DB.entity e)
                  , stateIncident = incident
                  , stateDecision = Wait Working
                  }
            )
            p
      let
        claiming s = fmap fst claimant == Just (DB.entityKey (stateProject s))
        candidate s =
          Candidate
            { candidateProject = DB.entityKey (stateProject s)
            , candidateIntent =
                case claimant of
                  Just (_, Manual) | claiming s -> Schedule.Running
                  _ -> Engineer.engineerIntent (DB.entity (stateEngineer s))
            , candidateWriting = stateWriting s
            , candidateWork =
                case stateContinuation s of
                  -- What was just refused is not proposed again at once, so it takes no capacity from others.
                  _ | isJust (stateIncident s) -> Nothing
                  _ | isJust (refusedNow s) && not (claiming s) -> Nothing
                  Just r -> Just (ContinueRun (DB.entityKey r))
                  Nothing -> StartUnit . DB.entityKey <$> stateNext s
            , -- A continuation (answered, paused, recovered) goes on at the size its run was claimed with.
              candidateAllocation = maybe (stateAllocation s) (continuationSize vm (DB.entity (stateEngineer s)) . DB.entity) (stateContinuation s)
            , candidateHeld = stateHeld s
            }
        candidates = fmap candidate states
        decisions = schedule limits gate candidates
        refusedNow s =
          let
            engineer = DB.entity (stateEngineer s)
          in
            stateIncident s <|> if maybe False (> now) (Engineer.engineerRefusedUntil engineer) then Just (Engineer.engineerRefusal engineer) else Nothing
        decided s =
          let
            decision = fromMaybe (stateDecision s) (L.lookup (DB.entityKey (stateProject s)) decisions)
          in
            s
              { stateDecision =
                  case (decision, refusedNow s) of
                    (Wait NoEligibleWork, Just reason) -> Wait (Refused reason)
                    _ -> decision
              }
      pure . Just $
        ScheduleView
          { viewLimit = limit
          , viewLimits = limits
          , viewGate = gate
          , viewEngineers = fmap decided states
          , viewCandidates = candidates
          , viewReserved = L.foldl' addAllocation (reservedForVerifiers limits) (fmap stateHeld states)
          , viewWorking = L.length (L.filter stateWriting states)
          }

{- | Why the Engineer's last claim was refused (shown for, and not tried again
within, 15 seconds), or Nothing once one succeeded.
-}
recordRefusal :: O.MonadOrville m => ProjectId -> Maybe T.Text -> m ()
recordRefusal project refusal =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
    now <- liftIO Time.getCurrentTime
    for_ found $ \e ->
      O.updateEntity DB.engineerTable (DB.entityKey e) $
        (DB.entity e)
          { Engineer.engineerRefusal = fromMaybe T.empty refusal
          , Engineer.engineerRefusedUntil = Time.addUTCTime 15 now <$ refusal
          }

-- | The whole installation as the pages show it.
data Installation
  = Installation
  { installationSchedule :: ScheduleView
  , installationAccounts :: [(DB.Entity S.ProviderAccount, AccountUse)]
  , installationMeasured :: Maybe Vm.Measured
  -- ^ what the launcher measured, unless it measured nothing in the last 30 seconds
  , installationVm :: Allocation
  , installationNow :: Time.UTCTime
  }

loadInstallation :: O.MonadOrville m => FilePath -> Allocation -> m (Maybe Installation)
loadInstallation stateDirectory vm = do
  found <- loadSchedule stateDirectory vm
  accounts <- providerAccounts
  used <- traverse (\a -> fmap ((,) a) (accountUse a)) accounts
  measured <- liftIO (Vm.readUsage stateDirectory)
  now <- liftIO Time.getCurrentTime
  let
    recent m = maybe False (\t -> Time.diffUTCTime now t < 30) (Vm.measuredAt m)
    fresh = L.find recent (maybe [] pure measured)
  pure (fmap (\schedule' -> Installation schedule' used fresh vm now) found)

-- Verifier leases -----------------------------------------------------------------------

{- | A free verifier slot for the run, under a new lease, or Nothing while as
many slots are in use (held, or not confirmed stopped) as the installation
configures, whichever slots those are: a slot still in use beyond a lowered
setting keeps what the budget reserves for it, so no other is given meanwhile.
The limits are locked first, as a claim and a change of the settings lock
them, so a grant and an edit never both rely on the same capacity.
-}
claimLease :: O.MonadOrville m => RunId -> m (Maybe (Int32, T.Text))
claimLease run =
  O.withTransaction $ do
    limit <- lockInstallationLimit
    rows <-
      O.findEntitiesBy DB.verifierLeaseTable $
        O.orderBy (O.orderByField DB.leaseSlotField O.ascendingOrder) <> rowLock
    let
      slots = maybe 1 (S.limitVerifierSlots . DB.entity) limit
      busy = L.length [l | l <- rows, S.leaseState (DB.entity l) /= S.LeaseFree]
      open = L.find (\l -> S.leaseState (DB.entity l) == S.LeaseFree && S.leaseSlot (DB.entity l) <= slots) rows
    case open of
      _ | busy >= fromIntegral slots -> pure Nothing
      Nothing -> pure Nothing
      Just free -> do
        owner <- O.findEntity DB.runTable run
        nonce <- liftIO (TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString))
        let
          -- Keep all 128 random bits. The launcher can select only the
          -- requesting project's store, even when slots are reassigned.
          token = maybe T.empty (T.filter (/= '-') . identityText . E.runProjectId . DB.entity) owner <> nonce
        now <- liftIO Time.getCurrentTime
        O.updateEntity DB.verifierLeaseTable (DB.entityKey free) $
          (DB.entity free)
            { S.leaseRun = Just run
            , S.leaseToken = Just token
            , S.leaseState = S.LeaseHeld
            , S.leaseSince = now
            , S.leaseDetail = T.empty
            }
        pure (Just (S.leaseSlot (DB.entity free), token))

{- | Ends the lease, if it is still this one (its slot and token): free once
its VM was confirmed stopped, otherwise unconfirmed, so nothing uses the slot
until it is. An older holder never releases a newer lease. Whether it was this
one. A confirmed stop is recorded on every invocation that worked under the
lease, as the proof that none of its processes is left in that VM: an
invocation still to be settled is then settled with the provider alone, and
nothing is ever ended in the slot's next VM, another lease's.
-}
releaseLease :: O.MonadOrville m => Int32 -> T.Text -> Either T.Text () -> m Bool
releaseLease slot token stopped =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.verifierLeaseTable (O.where_ (O.fieldEquals DB.leaseSlotField slot) <> rowLock)
    case found of
      Just row | S.leaseToken (DB.entity row) == Just token -> do
        now <- liftIO Time.getCurrentTime
        when (isRight stopped) $ do
          worked <- O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationLeaseField (Just token)) <> rowLock)
          for_ worked $ \i ->
            when (isNothing (E.invocationPlaceStopped (DB.entity i))) $
              O.updateEntity DB.invocationTable (DB.entityKey i) (DB.entity i) {E.invocationPlaceStopped = Just now}
        fmap (const True) . O.updateEntity DB.verifierLeaseTable (DB.entityKey row) $
          (DB.entity row)
            { S.leaseRun = either (const (S.leaseRun (DB.entity row))) (const Nothing) stopped
            , S.leaseToken = either (const (Just token)) (const Nothing) stopped
            , S.leaseState = either (const S.LeaseUnconfirmed) (const S.LeaseFree) stopped
            , S.leaseSince = now
            , S.leaseDetail = fromLeft T.empty stopped
            }
      _ -> pure False

leases :: O.MonadOrville m => m [DB.Entity S.VerifierLease]
leases =
  O.findEntitiesBy DB.verifierLeaseTable (O.orderBy (O.orderByField DB.leaseSlotField O.ascendingOrder))

-- Provider accounts ----------------------------------------------------------------------

-- | What an account has used and runs now.
data AccountUse
  = AccountUse
  { useRunning :: Int
  -- ^ its invocations not known to have ended
  , useKnown :: Int
  -- ^ tokens reported since its allowance began
  , useUnknown :: Int
  -- ^ its invocations since then whose whole usage is unknown
  , useInvocations :: Int
  , useReserved :: Int
  -- ^ tokens its running invocations reserved of its allowance
  , useUncovered :: Int
  {- ^ its running invocations that reserved nothing (admitted while it had no
  allowance): what they use is not covered by one set since
  -}
  , useSpend :: Spend
  -- ^ what it spent, reserved and spent unknown, today (a subscription account: nothing)
  }

{- | The account's ledger since its allowance began: only its own
invocations (each records the account it was sent on), the usage reported,
and how many ended without the provider reporting their whole usage (never
counted as zero: the ledger then says "at least"). An invocation counts in
the allowance during which it ended, so one still open when the allowance was
renewed is counted in the new one; one not known to have ended counts until
it is. Whether its whole usage is known is what was recorded of the report,
whatever its outcome ('E.usageComplete').
-}
accountUse :: O.MonadOrville m => DB.Entity S.ProviderAccount -> m AccountUse
accountUse account = do
  let
    since = S.accountAllowanceSince (DB.entity account)
    ours = O.fieldEquals DB.invocationAccountField (Just (DB.entityKey account))
  -- One statement, so what is running and what is charged are read as of one moment (an open invocation has not finished).
  invocations <-
    O.findEntitiesBy DB.invocationTable $
      O.where_ (O.andExpr ours (O.orExpr (O.fieldGreaterThanOrEqualTo DB.invocationFinishedField (Just since)) (O.orExpr (O.fieldIsNull DB.invocationFinishedField) openInvocations)))
  now <- liftIO Time.getCurrentTime
  spend <- accountSpend account now
  let
    running = [i | i <- invocations, E.invocationState (DB.entity i) `L.elem` [E.InvocationRunning, E.InvocationUnsettled]]
    usages = fmap (E.invocationUsage . DB.entity) invocations
  pure
    AccountUse
      { useRunning = L.length running
      , useKnown = L.sum (fmap usageTotal (catMaybes usages))
      , useUnknown = L.length [i | i <- invocations, E.invocationState (DB.entity i) /= E.InvocationRunning, not (E.usageComplete (DB.entity i))]
      , useInvocations = L.length invocations
      , useReserved = L.sum [fromIntegral (E.invocationReserved (DB.entity i)) | i <- running, E.invocationState (DB.entity i) == E.InvocationRunning]
      , useUncovered = L.length [i | i <- running, E.invocationState (DB.entity i) == E.InvocationRunning, E.invocationReserved (DB.entity i) <= 0]
      , useSpend = spend
      }

accountAllowance :: S.ProviderAccount -> AccountUse -> Allowance
accountAllowance account use =
  Allowance
    { allowanceTokens = fromIntegral <$> S.accountAllowance account
    , allowanceKnown = useKnown use
    , allowanceReserved = useReserved use
    , allowanceUnknown = useUnknown use
    }

{- | Cache reads can take a fresh-budget invocation beyond its initial
reservation. Claim only the shortfall from unreserved account capacity.
Serialize this with admission and settlement, including other extensions.
-}
extendReservation :: O.MonadOrville m => ProviderAccountId -> DB.Entity E.Invocation -> Int -> m Int32
extendReservation account invocation total =
  O.withTransaction $ do
    lockAccount account
    current <- O.findEntity DB.invocationTable (DB.entityKey invocation)
    found <- accountOf account
    let
      call = DB.entity (fromMaybe invocation current)
      held = E.invocationReserved call
      extra = min total (fromIntegral (maxBound :: Int32)) - fromIntegral held
    case found of
      Just row | extra > 0 && E.invocationState call == E.InvocationRunning -> do
        use <- accountUse row
        case reserveAllowance (accountAllowance (DB.entity row) use) extra of
          Right additional | additional > 0 -> do
            let
              reserved = held + fromIntegral additional
            O.updateEntity DB.invocationTable (DB.entityKey invocation) call {E.invocationReserved = reserved}
            pure reserved
          _ -> pure held
      _ -> pure held

{- | Admits one invocation on the account, in one transaction with its row
locked: refused while any invocation's end is not confirmed (the shared
provider's state is uncertain), while the account is held after repeated
limits, while its cooldown lasts, while as many of its invocations run as it
allows, or when its allowance (if the person set one) cannot be established
or is used or reserved by the invocations running now
('reserveAllowance'); otherwise the invocation is recorded as running with
what it reserves, so the next admission counts both. The initial reservation covers at most
what its run may still use (@runRemaining@). Its key, or why it waits.
-}
admitInvocation :: O.MonadOrville m => ProviderAccountId -> Int -> E.Invocation -> m (Either T.Text (DB.Entity E.Invocation))
admitInvocation account runRemaining invocation =
  O.withTransaction $ do
    incident <- lockRoute account invocation
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    case found of
      Nothing -> pure (Left (T.pack "The provider account this run was configured with no longer exists."))
      Just row -> do
        now <- liftIO Time.getCurrentTime
        use <- accountUse row
        unsettled <- O.findFirstEntityBy DB.invocationTable (O.where_ (O.fieldEquals E.invocationStateField E.InvocationUnsettled))
        let
          a = DB.entity row
          state =
            ProviderState
              { providerConcurrency = fromIntegral (S.accountConcurrency a)
              , providerRunning = useRunning use
              , providerCooldownUntil = S.accountCooldownUntil a
              , providerSignInNeeded = isJust (S.accountSignInNeeded a)
              , providerHeld = isJust (S.accountHeldSince a)
              , providerUncertain = isJust unsettled
              }
          allowance = accountAllowance a use
        spend <- accountSpend row now
        let
          cap = fromMaybe S.defaultInvocationCap (S.accountInvocationCapMicros a)
          metered = S.accountAuth a == Metered
          spendRefusal =
            case S.accountSpendLimitMicros a of
              _ | not metered -> Nothing
              Nothing -> Just (T.pack "Waiting: the metered account " <> S.accountLabel a <> T.pack " has no daily spending limit, so nothing is sent on it. Set one in Settings, AI providers.")
              Just _
                | spendOverrun spend > 0 ->
                    Just (T.pack "Waiting: an invocation of the metered account " <> S.accountLabel a <> T.pack " reported costing more than it was authorized to spend, so nothing more is sent on it. Authorize spending again in Settings, AI providers.")
              Just _
                | spendUnknown spend > 0 ->
                    Just (T.pack "Waiting: what an invocation of the metered account " <> S.accountLabel a <> T.pack " cost is unknown, so what remains of its spending limit cannot be established. Authorize spending again in Settings, AI providers.")
              Just limit
                | spendKnown spend + spendReserved spend + cap > limit ->
                    Just (T.pack "Waiting: the metered account " <> S.accountLabel a <> T.pack "'s daily spending limit is spent or reserved by its invocations running now (" <> microsText (spendKnown spend + spendReserved spend) <> T.pack " of " <> microsText limit <> T.pack "; each invocation may spend up to " <> microsText cap <> T.pack ").")
              Just _ -> Nothing
          admitted reserved =
            invocation
              { E.invocationAccount = Just account
              , E.invocationReserved = fromIntegral reserved
              , -- The account it was admitted on, as its row says now: its runtime is the only one that may run it.
                E.invocationRuntime = Just (S.accountName a)
              , E.invocationProvider = S.accountProvider a
              , E.invocationBudgetMicros = if metered then Just cap else Nothing
              }
        case (providerAdmits now state, reserveAllowance allowance runRemaining) of
          _ | Just reason <- incident -> pure (Left reason)
          _ | not (S.accountConnected a) -> pure (Left (T.pack "Waiting: the account " <> S.accountLabel a <> T.pack " is not connected, so nothing is sent on it. Connect it, or choose another account in Settings."))
          _ | Just reason <- spendRefusal -> pure (Left reason)
          (Left ProviderUnsettled, _) -> pure (Left (waitingText (GateClosed ProviderUncertain)))
          (Left ProviderHeld, _) -> pure (Left (T.pack "Waiting: the provider kept saying the account reached a limit, so Lockstep holds it. Release it in Settings, AI providers, once it has capacity again."))
          (Left ProviderSignedOut, _) -> pure (Left (T.pack "Waiting: " <> S.accountLabel a <> T.pack ": its sign-in has expired or is not confirmed with the method it is authorized for. Sign in in Settings, AI providers, then press Check again."))
          (Left (ProviderBusy n), _) -> pure (Left (T.pack ("Waiting for the provider: " <> show n <> " invocations of the account may run at once.")))
          (Left (ProviderCoolingDown until'), _) -> pure (Left (T.pack "Waiting: the provider said the account reached a limit; it is asked again after " <> T.pack (Time.formatTime Time.defaultTimeLocale "%H:%M UTC" until') <> T.pack "."))
          -- Usage the allowance does not cover yet (an invocation admitted before it was set) is not counted against it until that invocation ends.
          _
            | isJust (S.accountAllowance a) && useUncovered use > 0 ->
                pure (Left (T.pack "Waiting: an invocation admitted before the account's token allowance was set is still running, and what it uses is not covered by the allowance; nothing more is sent on the account until it ends."))
          (_, Left AllowanceUnknown) -> pure (Left (T.pack "Waiting: some of the account's usage is unknown, so what remains of its allowance cannot be established. Renew the allowance in Settings."))
          (_, Left AllowanceUsed) -> pure (Left (T.pack "Waiting: the account's token allowance is used, or reserved by its invocations running now. Raise or renew it in Settings."))
          (Right (), Right reserved) -> Right <$> O.insertAndReturnEntity DB.invocationTable (admitted reserved)

-- | What a metered account spent and reserved today (UTC), in millionths of a dollar.
data Spend
  = Spend
  { spendKnown :: Int64
  -- ^ what its invocations that ended today said they cost
  , spendReserved :: Int64
  -- ^ the bound of each of its invocations not known to have ended
  , spendUnknown :: Int
  {- ^ its metered invocations that ended without saying what they cost,
  since its spending was last authorized
  -}
  , spendOverrun :: Int
  {- ^ its metered invocations that said they cost more than their bound,
  since its spending was last authorized ('costOverrun')
  -}
  }

{- | Why an invocation's reported cost broke its authority: it said it cost
more than the bound it was sent with (the CLI's own spending bound, which the
provider may overshoot). Nothing for an unbounded or unreported one. Every
metered activity applies it alike: the answer is not used, the cost is
recorded as reported, and nothing more is sent on the account until a person
authorizes spending again ('spendOverrun').
-}
costOverrun :: E.Invocation -> Maybe Int64 -> Maybe T.Text
costOverrun invocation reported =
  case (E.invocationBudgetMicros invocation, reported) of
    (Just bound, Just cost)
      | cost > bound ->
          Just
            ( T.pack "It reported costing "
                <> microsText cost
                <> T.pack ", more than the "
                <> microsText bound
                <> T.pack " it was authorized to spend, so its answer was not used; nothing more is sent on the account until spending is authorized again in Settings, AI providers."
            )
    _ -> Nothing

accountSpend :: O.MonadOrville m => DB.Entity S.ProviderAccount -> Time.UTCTime -> m Spend
accountSpend account now = do
  let
    day = Time.UTCTime (Time.utctDay now) 0
    since = S.accountAllowanceSince (DB.entity account)
    ours = O.fieldEquals DB.invocationAccountField (Just (DB.entityKey account))
  rows <-
    fmap DB.entity
      <$> O.findEntitiesBy
        DB.invocationTable
        (O.where_ (O.andExpr ours (O.orExpr (O.fieldGreaterThanOrEqualTo DB.invocationFinishedField (Just (min day since))) (O.orExpr (O.fieldIsNull DB.invocationFinishedField) openInvocations))))
  let
    open i = E.invocationState i `L.elem` [E.InvocationRunning, E.InvocationUnsettled]
    endedAfter t i = not (open i) && maybe False (>= t) (E.invocationFinishedAt i)
  pure
    Spend
      { spendKnown = L.sum [c | i <- rows, endedAfter day i, Just c <- [E.invocationCostMicros i]]
      , spendReserved = L.sum [b | i <- rows, open i, Just b <- [E.invocationBudgetMicros i]]
      , spendUnknown = L.length [i | i <- rows, endedAfter since i, isJust (E.invocationBudgetMicros i), isNothing (E.invocationCostMicros i)]
      , spendOverrun = L.length [i | i <- rows, endedAfter since i, isJust (costOverrun i (E.invocationCostMicros i))]
      }

-- | Millionths of a dollar, as a person reads them.
microsText :: Int64 -> T.Text
microsText micros =
  let
    cents = (micros + 9999) `div` 10000
    (whole, part) = cents `divMod` 100
  in
    T.pack ("$" <> show whole <> "." <> (if part < 10 then "0" else "") <> show part)

{- | 'admitInvocation' for a call that no run's own boundaries hold (a
conversation reply or a Bard briefing): the applicable gate is decided at the claim
itself, in the same transaction, after the account's row is locked and with
the installation's limits locked: a call that waited for the account (another
admission or a settlement held it) is decided on the gate as it is when it
would be admitted, never as it was before it waited. Rows are locked in the
order every other path takes them (the account, then the limits); refused,
nothing is recorded or reserved.
-}
admitGated :: O.MonadOrville m => FilePath -> ProviderAccountId -> Int -> E.Invocation -> m (Either T.Text (DB.Entity E.Invocation))
admitGated stateDirectory account runRemaining invocation =
  O.withTransaction $ do
    lockRouteAccounts account invocation
    found <- lockInstallationLimit
    case found of
      Nothing -> pure (Left (T.pack "Waiting: the installation's limits are not set up yet."))
      Just row -> do
        gate <-
          if E.invocationRole invocation == Conversation && isJust (E.invocationMessage invocation) && isNothing (E.invocationRunId invocation)
            then conversationGate stateDirectory
            else gateNow stateDirectory (DB.entity row)
        case gate of
          Open -> admitInvocation account runRemaining invocation
          closed -> pure (Left (waitingText (GateClosed closed)))

{- | The account's row, locked for the rest of the caller's transaction, as
admission locks it: settling an invocation of the account (and recovering
one), and its policy after a limit, take it first, so an admission sees an
invocation either running with its reservation or ended with its usage, never
neither, and a limit's hold is in force before its slot is free.
-}
lockAccount :: O.MonadOrville m => ProviderAccountId -> m ()
lockAccount account =
  void (O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock))

{- | Lock both accounts before the run or installation limits, even when
admission selects the fallback. All callers take them in the same order.
-}
lockRouteAccounts :: O.MonadOrville m => ProviderAccountId -> E.Invocation -> m ()
lockRouteAccounts selected invocation =
  for_ (L.nub (L.sort [fromMaybe selected (E.invocationAccount invocation), selected])) lockAccount

-- Keep the configured primary on the pending record until admission replaces
-- it with the actual runtime. A fallback cannot race past a new primary hold.
lockRoute :: O.MonadOrville m => ProviderAccountId -> E.Invocation -> m (Maybe T.Text)
lockRoute selected invocation = do
  let
    primary = fromMaybe selected (E.invocationAccount invocation)
  lockRouteAccounts selected invocation
  configured <- accountOf primary
  chosen <- accountOf selected
  pure $ case configured of
    Nothing -> Just (T.pack "The configured account no longer exists. Choose another in Settings.")
    Just row -> S.accountIncident (DB.entity row) <|> (chosen >>= S.accountIncident . DB.entity)

engineeringRoles :: [S.RoleConfig] -> [S.RoleConfig]
engineeringRoles = L.filter (\c -> S.configRole c `L.elem` [Planner, Implementer, Reviewer])

-- If the guest has not settled yet, recovery will see this invocation
-- again. Persist publication in the same transaction, even if the person
-- releases the account before the guest can be confirmed stopped.
storedOutcome :: RoleEnding -> E.InvocationOutcome -> E.InvocationOutcome
storedOutcome (RoleIntegration _ _) E.OutcomeUnsettled = E.OutcomeIntegration
storedOutcome _ outcome = outcome

-- Called inside settlement with the account already locked. Publication
-- shares the installation lock taken before the claim's schedule snapshot.
recordIntegrationIncident :: O.MonadOrville m => Maybe ProviderAccountId -> RoleEnding -> m ()
recordIntegrationIncident account ending =
  case ending of
    RoleIntegration diagnostic _ -> for_ account $ \key -> do
      void lockInstallationLimit
      now <- liftIO Time.getCurrentTime
      saveAccountOf key $ \a ->
        a
          { S.accountIncident = Just (diagnostic <> T.pack ". Check the runtime and bridge in Settings before releasing this account.")
          , S.accountHeldSince = Just now
          }
    _ -> pure ()

accountKeyField :: O.FieldDefinition O.NotNull ProviderAccountId
accountKeyField =
  O.coerceField DB.entityIdField

{- | The provider said the account reached a rate or usage limit: it rests
(5, 15, then 60 minutes) before anything is sent on it again; after that many
limits in a row, from whichever runs ('strikesBeforePerson'), it is held:
nothing is sent on it by any run, already running or not, until a person
releases it ('releaseProviderHold'). Whether it is held now.
-}
recordProviderLimit :: O.MonadOrville m => ProviderAccountId -> T.Text -> m Bool
recordProviderLimit account said =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    case found of
      Nothing -> pure True
      Just row -> do
        now <- liftIO Time.getCurrentTime
        let
          a = DB.entity row
          strikes = S.accountStrikes a + 1
          held = fromIntegral strikes >= strikesBeforePerson
        O.updateEntity DB.providerAccountTable (DB.entityKey row) $
          a
            { S.accountStrikes = strikes
            , S.accountCooldownUntil = Just (cooldownAfter (fromIntegral strikes) now)
            , S.accountLastLimit = T.take 600 said
            , S.accountHeldSince = S.accountHeldSince a <|> (if held then Just now else Nothing)
            }
        pure held

{- | A person releases the account held after repeated limits: it may be asked
again at once, its limits in a row counted afresh.
-}
releaseProviderHold :: O.MonadOrville m => m ()
releaseProviderHold =
  saveAccount (\a -> if isJust (S.accountIncident a) then a else a {S.accountHeldSince = Nothing, S.accountStrikes = 0, S.accountCooldownUntil = Nothing})

{- | An invocation on the account ended otherwise: the limits in a row start
again (a hold stays until a person releases it).
-}
clearProviderLimit :: O.MonadOrville m => ProviderAccountId -> m ()
clearProviderLimit account =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    for_ found $ \row ->
      when (S.accountStrikes (DB.entity row) /= 0) $
        O.updateEntity DB.providerAccountTable (DB.entityKey row) (DB.entity row) {S.accountStrikes = 0}

-- | The provider refused the account's sign-in: nothing is sent on it until a person has signed in again.
recordSignInNeeded :: O.MonadOrville m => ProviderAccountId -> m ()
recordSignInNeeded account =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    for_ found $ \row -> do
      now <- liftIO Time.getCurrentTime
      O.updateEntity DB.providerAccountTable (DB.entityKey row) (DB.entity row) {S.accountSignInNeeded = Just now}

{- | A person changes the account's credentials: a sign-in or a sign-out,
named (its invocation in the exchange). Its authority is made durable first:
decided with the account's row locked as admission locks it, it is recorded
as the account's last ('S.accountAuthChange'), open, with its sign-in gate
set, and committed, before anything is published ('publishAuthChange').
Refused while any invocation on the account may still run (its CLI may be
using the credentials), and while the last sign-in or sign-out is not closed
('closeAuthChange'): two never run at once. From then on nothing is admitted
on the account until a check made after this one was closed confirms the
method it is authorized for ('settleSignIn').
-}
beginAuthChange :: O.MonadOrville m => ProviderAccountId -> T.Text -> m (Either T.Text ())
beginAuthChange account name =
  O.withTransaction $ do
    found <- lockedAccount account
    case found of
      Nothing -> pure (Left (T.pack "That account no longer exists."))
      Just row -> do
        let
          stored = DB.entity row
        open <- O.findFirstEntityBy DB.invocationTable (O.where_ (O.andExpr (O.fieldEquals DB.invocationAccountField (Just account)) openInvocations))
        case open of
          Just _ ->
            pure (Left (T.pack "Work is running on the account " <> S.accountLabel stored <> T.pack " (or its end is not confirmed yet). Its sign-in is changed only once that has ended, so no credentials change under a running invocation; pause its work or wait, then try again."))
          Nothing
            | not (authClosed stored) ->
                pure (Left (T.pack "A sign-in or sign-out of the account " <> S.accountLabel stored <> T.pack " is still running, or its end is not confirmed yet; another begins only once it has ended. Wait a moment and try again."))
            | otherwise -> do
                now <- liftIO Time.getCurrentTime
                Right ()
                  <$ O.updateEntity
                    DB.providerAccountTable
                    (DB.entityKey row)
                    stored
                      { S.accountSignInNeeded = S.accountSignInNeeded stored <|> Just now
                      , S.accountAuthChange = Just name
                      , S.accountAuthClosedAt = Nothing
                      }

{- | Publishes the sign-in or sign-out of that name ('publish': its request in
the exchange), with the account's row locked, and only while it is the
account's last and still open: one begun after it, or closed as abandoned
('closeAuthChange'), is never published late. Nothing is recorded here; its
authority was committed when it began. A failure, or an interruption after
its request was written, leaves it open (and the gate set): it is then
closed only once its end is confirmed.
-}
publishAuthChange :: O.MonadOrville m => ProviderAccountId -> T.Text -> (T.Text -> IO (Either T.Text ())) -> m (Either T.Text ())
publishAuthChange account name publish =
  O.withTransaction $ do
    found <- lockedAccount account
    case found of
      Just row
        | S.accountAuthChange (DB.entity row) == Just name && not (authClosed (DB.entity row)) -> liftIO (publish name)
      _ -> pure (Left (T.pack "That sign-in or sign-out was given up before it was handed over; start it again."))

{- | Closes the account's last sign-in or sign-out if it may be closed, with
the account's row locked (so it is not being published at that moment), and
says which it is and whether it is closed. One whose request is not there was
never published, or was removed once it had ended: closed (abandoned, it is
never published late). One published is closed only once its receipt
confirms it ended; until then it may run, and stays open.
-}
closeAuthChange :: O.MonadOrville m => ProviderAccountId -> (T.Text -> IO AuthProgress) -> m (Maybe T.Text, Bool)
closeAuthChange account = closeExpectedAuthChange account Nothing

closeExpectedAuthChange :: O.MonadOrville m => ProviderAccountId -> Maybe T.Text -> (T.Text -> IO AuthProgress) -> m (Maybe T.Text, Bool)
closeExpectedAuthChange account expected progress =
  O.withTransaction $ do
    found <- lockedAccount account
    case found of
      Nothing -> pure (Nothing, False)
      Just row | isJust expected && expected /= S.accountAuthChange (DB.entity row) -> pure (S.accountAuthChange (DB.entity row), False)
      Just row -> do
        let
          stored = DB.entity row
        case S.accountAuthChange stored of
          Nothing -> pure (Nothing, True)
          Just name
            | authClosed stored -> pure (Just name, True)
            | otherwise -> do
                now <- liftIO Time.getCurrentTime
                seen <- liftIO (progress name)
                case seen of
                  AuthRunning -> pure (Just name, False)
                  _ -> (Just name, True) <$ O.updateEntity DB.providerAccountTable (DB.entityKey row) stored {S.accountAuthClosedAt = Just now}

-- | Whether the account's last sign-in or sign-out is closed (none begun: yes).
authClosed :: S.ProviderAccount -> Bool
authClosed stored =
  isNothing (S.accountAuthChange stored) || isJust (S.accountAuthClosedAt stored)

lockedAccount :: O.MonadOrville m => ProviderAccountId -> m (Maybe (DB.Entity S.ProviderAccount))
lockedAccount account =
  O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)

{- | What a sign-in check said, applied with the account's row locked. The
check was made after the sign-in or sign-out named first was closed (Nothing:
before any was begun): the gate is lifted only when the CLI was confirmed
signed in with the method the account is authorized for, and that one is
still the account's last and closed, so a check that began before a later
sign-in or sign-out never lifts the gate that one set. A check that did not
confirm the sign-in sets the gate (or it stays).
-}
settleSignIn :: O.MonadOrville m => ProviderAccountId -> Maybe T.Text -> Bool -> m ()
settleSignIn account after confirmed = do
  now <- liftIO Time.getCurrentTime
  saveAccountOf account $ \a ->
    a
      { S.accountSignInNeeded =
          if confirmed && S.accountAuthChange a == after && authClosed a
            then Nothing
            else S.accountSignInNeeded a <|> (if confirmed then Nothing else Just now)
      }

-- | Changes the main account's limits, its row locked as admission locks it.
saveAccount :: O.MonadOrville m => (S.ProviderAccount -> S.ProviderAccount) -> m ()
saveAccount change =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField S.mainAccountName) <> rowLock)
    for_ found $ \row ->
      O.updateEntity DB.providerAccountTable (DB.entityKey row) (change (DB.entity row))

{- | Changes one account, its row locked as admission locks it: what an
admission or settlement decides on it is decided before or after, never
during. Its name, provider and identity never change.
-}
saveAccountOf :: O.MonadOrville m => ProviderAccountId -> (S.ProviderAccount -> S.ProviderAccount) -> m ()
saveAccountOf account change =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    for_ found $ \row ->
      let
        before = DB.entity row
        after = change before
      in
        O.updateEntity DB.providerAccountTable (DB.entityKey row) after {S.accountName = S.accountName before, S.accountProvider = S.accountProvider before}

-- Only recovery attempts contend on this advisory lock. Do not hold an
-- account or installation row across the CLI calls. Compare both generations
-- again under the account lock before applying either result.
recoverHold :: O.MonadOrville m => ProviderAccountId -> T.Text -> T.Text -> IO (Either T.Text Bool) -> IO Bool -> m (Either T.Text ())
recoverHold key episode auth status ready =
  O.withTransaction $ do
    -- identityText is the canonical rendering of a typed UUID.
    acquired <-
      O.executeAndDecode
        O.SelectQuery
        (RawSql.fromString ("SELECT pg_try_advisory_xact_lock(4380003, hashtext('" <> T.unpack (identityText key) <> "')) AS acquired"))
        (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.booleanField "acquired")))
    before <- accountOf key
    let
      matches a = (episodeText <$> S.accountHeldSince a) == Just episode && fromMaybe T.empty (S.accountAuthChange a) == auth && authClosed a
      stale = Left (T.pack "The hold or sign-in changed. Check the current account and try again.")
    case before of
      _ | acquired /= [True] -> pure (Left (T.pack "This account is already being checked."))
      Just row | matches (DB.entity row) -> do
        let
          incident = S.accountIncident (DB.entity row)
        signed <- if isJust incident then liftIO status else pure (Right True)
        working <- if isJust incident && signed == Right True then liftIO ready else pure (isNothing incident)
        current <- lockedAccount key
        case current of
          Just c | matches (DB.entity c) && S.accountIncident (DB.entity c) == incident -> do
            case signed of
              Left reason -> pure (Left reason)
              Right ok -> do
                when (isJust incident) (settleSignIn key (S.accountAuthChange (DB.entity c)) ok)
                if not ok
                  then pure (Left (T.pack "Confirm sign-in before releasing the integration hold."))
                  else
                    if not working
                      then pure (Left (T.pack "The Codex configuration or tool bridge check failed. The account remains held."))
                      else Right () <$ releaseHoldOf key
          _ -> pure stale
      _ -> pure stale

-- | Called only after the generation check under the account lock.
releaseHoldOf :: O.MonadOrville m => ProviderAccountId -> m ()
releaseHoldOf account =
  saveAccountOf account (\a -> a {S.accountIncident = Nothing, S.accountHeldSince = Nothing, S.accountStrikes = 0, S.accountCooldownUntil = Nothing})

{- | A new account record: its runtime name (fixed: its credentials volume,
runtime and exchange folder), its label, provider and how it pays. It is not
signed in: its runtime starts once it is recorded, and a person signs in with
the CLI's own flow. Nothing is sent on it until a check has confirmed that
sign-in, with the method it is authorized for ('settleSignIn'). A metered
account sends nothing until a person sets its daily spending limit.
-}
addAccount :: O.MonadOrville m => T.Text -> T.Text -> Provider -> AuthKind -> m (Either T.Text ProviderAccountId)
addAccount name label provider auth =
  O.withTransaction $ do
    existing <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField name))
    now <- liftIO Time.getCurrentTime
    let
      cleanLabel = T.strip label
    case authSupported provider auth of
      Left reason -> pure (Left reason)
      Right ()
        | not (runtimeNameValid name) -> pure (Left (T.pack "The account's short name must be lowercase letters and digits, starting with a letter, at most 24 (for example claude2 or codexwork)."))
        | isJust existing -> pure (Left (T.pack "Another account already has the short name " <> name <> T.pack "."))
        | T.null cleanLabel || T.length cleanLabel > 80 -> pure (Left (T.pack "Give the account a label of at most 80 characters."))
        -- Not signed in: nothing is admitted on it until a check confirms the sign-in it is authorized for.
        | otherwise -> Right . DB.entityKey <$> O.insertAndReturnEntity DB.providerAccountTable (S.newAccount name cleanLabel provider auth now) {S.accountSignInNeeded = Just now}

{- | A person disconnects the account: nothing more is admitted on it (work
configured with it waits, saying why; nothing is moved to another account).
What runs on it now ends as it would; its runtime is stopped only once none of
its invocations may still run, and its credentials are kept until a person
signs it out. Its history and attribution are kept.
-}
disconnectAccount :: O.MonadOrville m => ProviderAccountId -> m ()
disconnectAccount account = do
  now <- liftIO Time.getCurrentTime
  saveAccountOf account (\a -> a {S.accountDisconnectedAt = S.accountDisconnectedAt a <|> Just now})

reconnectAccount :: O.MonadOrville m => ProviderAccountId -> m ()
reconnectAccount account =
  saveAccountOf account (\a -> a {S.accountDisconnectedAt = Nothing})

{- | The project's development VM is being asked for at this size: reserved
from now (before it starts) until 'developmentReleased'. While a VM held at
another size is still there, the larger of the two is reserved.
-}
holdingDevelopment :: O.MonadOrville m => ProjectId -> Allocation -> m ()
holdingDevelopment project size =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
    for_ found $ \e ->
      O.updateEntity DB.engineerTable (DB.entityKey e) (DB.entity e) {Engineer.engineerHeld = Just (maybe size (largerAllocation size) (Engineer.engineerHeld (DB.entity e)))}

-- | The launcher confirmed the project's development VM stopped: it holds nothing now.
developmentReleased :: O.MonadOrville m => ProjectId -> m ()
developmentReleased project =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
    for_ found $ \e ->
      O.updateEntity DB.engineerTable (DB.entityKey e) (DB.entity e) {Engineer.engineerHeld = Nothing}

-- | The development VM held now for the project, at the size it was asked for.
developmentHeld :: O.MonadOrville m => ProjectId -> m (Maybe Allocation)
developmentHeld project =
  (>>= Engineer.engineerHeld . DB.entity) <$> engineerOf project

-- | One Engineer's own models and development VM size, its row locked; its next run uses them.
configureEngineer :: O.MonadOrville m => ProjectId -> Maybe [S.RoleOverride] -> Maybe Allocation -> m ()
configureEngineer project = configureDefaults project Nothing

configureDefaults :: O.MonadOrville m => ProjectId -> Maybe [S.RoleOverride] -> Maybe [S.RoleOverride] -> Maybe Allocation -> m ()
configureDefaults project defaults overrides size =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
    for_ found $ \e ->
      O.updateEntity DB.engineerTable (DB.entityKey e) (DB.entity e) {Engineer.engineerDefaults = defaults, Engineer.engineerOverrides = overrides, Engineer.engineerAllocation = size}

-- Model configuration ---------------------------------------------------------------------

-- | The workspace's provider setting, or the defaults until the owner saves one.
effectiveSetting :: O.MonadOrville m => WorkspaceId -> m E.ProviderSetting
effectiveSetting workspace = do
  found <- O.findFirstEntityBy DB.providerSettingTable (O.where_ (O.fieldEquals DB.providerWorkspaceField workspace))
  pure (maybe defaults DB.entity found)
 where
  defaults =
    E.ProviderSetting
      { E.settingWorkspaceId = workspace
      , E.settingModel = defaultModel
      , E.settingEffort = Nothing
      , E.settingAttempts = fromIntegral (policyAttempts defaultPolicy)
      , E.settingSupersessions = fromIntegral (policySupersessions defaultPolicy)
      , E.settingUnreadable = fromIntegral (policyUnreadable defaultPolicy)
      , E.settingTokens = fromIntegral (policyTokens defaultPolicy)
      , E.settingRoles = Nothing
      }

{- | Each activity's account, model, effort and options for a run of the
Engineer (or for the installation, with no Engineer): its own override, else
the installation's for the activity, else the installation's default (and the
main account), each part separately; options merge part by part, the more
specific first.

A model or effort chosen at the level that chose the account, or a more
specific one, is an explicit choice for that account: it is kept as chosen,
and if the provider does not offer it, 'configurationProblems' refuses it (at
save and at the claim), never silently replacing it. Only one inherited from a
more general level than the account's (chosen there for another provider) is
substituted: the provider's own default model, or the CLI's default effort,
and the origin says so.

A fallback is the most specific level's choice: an account, or explicitly
none ('S.FallbackOff'), which overrides one inherited. Each configuration says
where it came from.
-}
effectiveRoles :: E.ProviderSetting -> [DB.Entity S.ProviderAccount] -> Maybe Engineer.Engineer -> ProviderAccountId -> [S.RoleConfig]
effectiveRoles setting accounts engineer main =
  fmap resolve overridableRoles
 where
  resolve role =
    let
      own = engineer >>= overrideFor role . Engineer.engineerOverrides
      installation = overrideFor role (E.settingRoles setting)
      defaults = engineer >>= Engineer.engineerDefaults >>= listToMaybe
      -- The level a part was chosen at: 3 the Engineer's, 1 the installation's for the activity, 0 its default.
      levelOf :: (S.RoleOverride -> Maybe a) -> Maybe (Int, a)
      levelOf part = ((,) 3 <$> (own >>= part)) <|> ((,) 2 <$> (defaults >>= part)) <|> ((,) 1 <$> (installation >>= part))
      accountLevel = maybe 0 fst (levelOf S.overrideAccount)
      account = maybe main snd (levelOf S.overrideAccount)
      provider = maybe ClaudeCode (S.accountProvider . DB.entity) (L.find ((== account) . DB.entityKey) accounts)
      (modelLevel, chosen) = fromMaybe (0, E.settingModel setting) (levelOf S.overrideModel)
      (model, substituted) =
        case modelProblem provider chosen of
          Just _ | modelLevel < accountLevel -> (fromMaybe chosen (parseModel (defaultModelFor provider)), True)
          _ -> (chosen, False)
      chosenEffort = fmap (second Just) (levelOf S.overrideEffort)
      (effortLevel, wanted) = fromMaybe (0, E.settingEffort setting) chosenEffort
      (effort, effortDropped) =
        case wanted of
          Just e | isJust (effortProblem provider e) && effortLevel < accountLevel -> (Nothing, True)
          _ -> (wanted, False)
      merged = mergeOptions (fromMaybe noOptions (own >>= S.overrideOptions)) (mergeOptions (fromMaybe noOptions (defaults >>= S.overrideOptions)) (fromMaybe noOptions (installation >>= S.overrideOptions)))
      optionLevel part = maybe 0 fst (levelOf (S.overrideOptions >=> part))
      dropOutput = provider == Codex && isJust (optionOutputTokens merged) && optionLevel optionOutputTokens < accountLevel
      dropVerbosity = provider == ClaudeCode && isJust (optionVerbosity merged) && optionLevel optionVerbosity < accountLevel
      options =
        merged
          { optionOutputTokens = if dropOutput then Nothing else optionOutputTokens merged
          , optionVerbosity = if dropVerbosity then Nothing else optionVerbosity merged
          }
      source label level =
        T.pack (label <> " from ") <> case level of
          3 -> T.pack "This project's setting"
          2 -> T.pack "Engineer default"
          1 -> T.pack "Installation default for " <> T.toLower (activityLabel role)
          _ -> T.pack "Installation default"
      guidance o = if T.null (T.strip (optionGuidance o)) then Nothing else Just ()
      origin =
        T.intercalate (T.pack " · ") $
          [source "Account" accountLevel, source "Model" modelLevel, source "Effort" effortLevel, source "Fallback" (maybe 0 fst (levelOf S.overrideFallback))]
            <> [source label level | (label, level) <- [("Context", optionLevel optionContextTokens), ("Compaction", optionLevel optionCompactTokens), ("Output", optionLevel optionOutputTokens), ("Verbosity", optionLevel optionVerbosity), ("Guidance", optionLevel guidance)], level > 0]
            <> [T.pack "Inherited Claude output limit omitted because Codex does not support it" | dropOutput]
            <> [T.pack "Inherited Codex verbosity omitted because Claude Code does not support it" | dropVerbosity]
      fallback =
        case snd <$> levelOf S.overrideFallback of
          Just (S.FallbackTo other) -> Just other
          _ -> Nothing
    in
      S.RoleConfig
        { S.configRole = role
        , S.configModel = model
        , S.configEffort = effort
        , S.configAccount = account
        , S.configOptions = if options == noOptions then Nothing else Just options
        , S.configOrigin =
            Just
              ( origin
                  <> (if substituted then T.pack "; the inherited model is not offered by " <> providerLabel provider <> T.pack ", so its default " <> defaultModelFor provider <> T.pack " is used" else T.empty)
                  <> (if effortDropped then T.pack "; the inherited effort is not offered by " <> providerLabel provider <> T.pack ", so the CLI's default is used" else T.empty)
              )
        , S.configFallback = fallback
        , -- The Skills are given by 'Lockstep.Skills.withSkills', where they are known.
          S.configInstructions = Nothing
        , S.configSkills = Nothing
        }

{- | Why an activity's configuration cannot be sent as it is, whether or not
its account is connected now: its account is gone, or its provider does not
offer its model, effort or options; or its fallback is not one it may use (gone,
the activity's own account, another provider's, metered, or not offering the
model).
-}
configurationProblems :: [DB.Entity S.ProviderAccount] -> S.RoleConfig -> [T.Text]
configurationProblems accounts config =
  case L.find ((== S.configAccount config) . DB.entityKey) accounts of
    Nothing -> [activity <> T.pack ": its account no longer exists."]
    Just a ->
      let
        provider = S.accountProvider (DB.entity a)
      in
        [ activity <> T.pack " (" <> providerLabel provider <> T.pack "): " <> p
        | Just p <-
            [ modelProblem provider (S.configModel config)
            , S.configEffort config >>= effortProblem provider
            , S.configOptions config >>= optionsProblem provider (S.configModel config)
            ]
        ]
          <> fallbackProblems provider
 where
  activity = activityLabel (S.configRole config)
  fallbackProblems provider =
    case S.configFallback config of
      Nothing -> []
      Just other ->
        case L.find ((== other) . DB.entityKey) accounts of
          Nothing -> [activity <> T.pack ": its fallback account no longer exists."]
          Just f
            | other == S.configAccount config -> [activity <> T.pack ": its fallback must be another account than its own."]
            | S.accountProvider (DB.entity f) /= provider ->
                [activity <> T.pack ": its fallback " <> S.accountLabel (DB.entity f) <> T.pack " is a " <> providerLabel (S.accountProvider (DB.entity f)) <> T.pack " account; only one of " <> providerLabel provider <> T.pack " can take its work."]
            | S.accountAuth (DB.entity f) /= Subscription ->
                [activity <> T.pack ": its fallback " <> S.accountLabel (DB.entity f) <> T.pack " is metered; only a subscription account may be a fallback (nothing is spent without its own authorization)."]
            | otherwise ->
                [activity <> T.pack ": its fallback " <> S.accountLabel (DB.entity f) <> T.pack ": " <> p | Just p <- [modelProblem (S.accountProvider (DB.entity f)) (S.configModel config)]]

-- | The activities a model can be chosen for (the conversation's since R4, the Bard's since R5).
overridableRoles :: [Role]
overridableRoles =
  [Conversation, Planner, Implementer, Reviewer, Bard]

overrideFor :: Role -> Maybe [S.RoleOverride] -> Maybe S.RoleOverride
overrideFor role =
  (>>= L.find ((== role) . S.overrideRole))
