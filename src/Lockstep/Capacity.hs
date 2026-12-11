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
  , providerAccounts
  , mainAccount
  , engineerOf
  , engineersInOrder
  , effectiveAllocation
  , toVmAllocation
  , fromVmAllocation
  , activeStages
  , openInvocations
  , writingProjects
  , gateNow
  , claimRefusal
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
  , AccountUse (..)
  , accountUse
  , recordProviderLimit
  , clearProviderLimit
  , recordSignInNeeded
  , effectiveRoles
  , roleOrigin
  , overridableRoles
  , overrideFor
  , saveAccount
  , configureEngineer
  ) where

import Control.Applicative ((<|>))
import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Data.Traversable (for)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Vm qualified as Vm
import Lockstep.Kernel.Engineering (Role (..), Stage (..), roleLabel, usageTotal)
import Lockstep.Kernel.Identity (ProjectId, ProviderAccountId, RunId)
import Lockstep.Kernel.Queue (Edge, skippedAhead)
import Lockstep.Kernel.Schedule
  ( Allocation (..)
  , Candidate (..)
  , Decision (..)
  , Gate (..)
  , Limits
  , ProviderState (..)
  , ProviderWait (..)
  , Waiting (..)
  , Work (..)
  , addAllocation
  , admits
  , cooldownAfter
  , providerAdmits
  , reservedForVerifiers
  , schedule
  , strikesBeforePerson
  , waitingText
  )
import Lockstep.Projects (folderChangeWaiting)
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
      O.insertEntity DB.providerAccountTable (S.newAccount S.mainAccountName (T.pack "Claude subscription") now)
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

rowLock :: O.SelectOptions
rowLock =
  O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

providerAccounts :: O.MonadOrville m => m [DB.Entity S.ProviderAccount]
providerAccounts =
  O.findEntitiesBy DB.providerAccountTable (O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder))

mainAccount :: O.MonadOrville m => m (Maybe (DB.Entity S.ProviderAccount))
mainAccount =
  O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField S.mainAccountName))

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
stage: a potentially live writer is never just a waiting card).
-}
writingProjects :: O.MonadOrville m => m (Set.Set ProjectId)
writingProjects = do
  active <- O.findEntitiesBy DB.runTable (O.where_ activeStages)
  open <- O.findEntitiesBy DB.invocationTable (O.where_ openInvocations)
  owners <- traverse (O.findEntity DB.runTable . E.invocationRunId . DB.entity) open
  pure (Set.fromList (fmap (E.runProjectId . DB.entity) active <> fmap (E.runProjectId . DB.entity) (catMaybes owners)))

{- | What holds every new dispatch now: Pause all, an invocation whose end is
not confirmed (the shared provider's state is uncertain), or a folder change
waiting for running work to finish.
-}
gateNow :: O.MonadOrville m => FilePath -> S.InstallationLimit -> m Gate
gateNow stateDirectory limit = do
  unsettled <- O.findFirstEntityBy DB.invocationTable (O.where_ (O.fieldEquals E.invocationStateField E.InvocationUnsettled))
  draining <- folderChangeWaiting stateDirectory
  pure $ case () of
    _
      | S.limitPausedAll limit -> AllPaused
      | isJust unsettled -> ProviderUncertain
      | draining -> Draining
      | otherwise -> Open

{- | Why the project's Engineer may not start (or continue) a run now, or
Nothing: in the caller's transaction, folders and the project already locked;
it locks the installation's limits, so the answer holds until it commits. The
project's own writer, the gate, and the Engineers allowed at once and the
budget (the verifier slots reserved) beside every other writer.
-}
claimRefusal :: O.MonadOrville m => FilePath -> Allocation -> ProjectId -> m (Maybe T.Text)
claimRefusal stateDirectory vm project = do
  found <- lockInstallationLimit
  case found of
    Nothing -> pure (Just (T.pack "The installation's limits are not set up yet; try again in a moment."))
    Just row -> do
      let
        limit = DB.entity row
      gate <- gateNow stateDirectory limit
      writing <- writingProjects
      engineers <- O.findEntitiesBy DB.engineerTable mempty
      let
        sizeOf p = maybe vm (effectiveAllocation vm . DB.entity) (L.find ((== p) . Engineer.engineerProjectId . DB.entity) engineers)
        others = [sizeOf p | p <- Set.toList writing, p /= project]
      pure $ case gate of
        _ | Set.member project writing -> Just (T.pack "The Engineer is already working on a Work Unit of this project; one run writes in a repository at a time.")
        Open -> waitingText <$> admits (S.limitsOf vm limit) others (sizeOf project)
        closed -> Just (waitingText (GateClosed closed))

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
  , stateNext :: Maybe (DB.Entity WorkUnit.WorkUnit)
  -- ^ the Work Unit it takes next
  , stateSkipped :: [(DB.Entity WorkUnit.WorkUnit, [Edge])]
  -- ^ Ready work ahead of it, skipped because a prerequisite is not satisfied
  , stateAllocation :: Allocation
  , stateDecision :: Decision
  }

data ScheduleView
  = ScheduleView
  { viewLimit :: S.InstallationLimit
  , viewLimits :: Limits
  , viewGate :: Gate
  , viewEngineers :: [EngineerState]
  -- ^ in priority order
  , viewReserved :: Allocation
  -- ^ what the writers' development VMs and the verifier slots reserve
  , viewWorking :: Int
  }

{- | Every Engineer, in priority order, with what it does next and why it
waits, as the scheduler decides now ('schedule'). Nothing when the
installation is not set up yet.
-}
loadSchedule :: O.MonadOrville m => FilePath -> Allocation -> m (Maybe ScheduleView)
loadSchedule stateDirectory vm = do
  found <- installationLimit
  case found of
    Nothing -> pure Nothing
    Just row -> do
      let
        limit = DB.entity row
        limits = S.limitsOf vm limit
      gate <- gateNow stateDirectory limit
      writing <- writingProjects
      engineers <- engineersInOrder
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
        let
          runs = [r | r <- held, E.runProjectId (DB.entity r) == project]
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
                  , stateNext = next
                  , stateSkipped = skipped
                  , stateAllocation = effectiveAllocation vm (DB.entity e)
                  , stateDecision = Wait Working
                  }
            )
            p
      let
        candidate s =
          Candidate
            { candidateProject = DB.entityKey (stateProject s)
            , candidateIntent = Engineer.engineerIntent (DB.entity (stateEngineer s))
            , candidateWriting = stateWriting s
            , candidateWork =
                case [r | r <- stateRuns s, E.runStage (DB.entity r) == Paused] of
                  -- What was just refused is not proposed again at once, so it takes no capacity from others.
                  _ | isJust (refusedNow s) -> Nothing
                  r : _ -> Just (ContinueRun (DB.entityKey r))
                  [] -> StartUnit . DB.entityKey <$> stateNext s
            , candidateAllocation = stateAllocation s
            }
        decisions = schedule limits gate (fmap candidate states)
        refusedNow s =
          let
            engineer = DB.entity (stateEngineer s)
          in
            if maybe False (> now) (Engineer.engineerRefusedUntil engineer) then Just (Engineer.engineerRefusal engineer) else Nothing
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
        writers = [stateAllocation s | s <- states, stateWriting s]
      pure . Just $
        ScheduleView
          { viewLimit = limit
          , viewLimits = limits
          , viewGate = gate
          , viewEngineers = fmap decided states
          , viewReserved = L.foldl' addAllocation (reservedForVerifiers limits) writers
          , viewWorking = L.length writers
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

{- | A free verifier slot (of the first @slots@) for the run, under a new
lease, or Nothing while every one is held (or unconfirmed). The run's own
lease, if it holds one, is not given again.
-}
claimLease :: O.MonadOrville m => Int -> RunId -> m (Maybe (Int32, T.Text))
claimLease slots run =
  O.withTransaction $ do
    rows <-
      O.findEntitiesBy DB.verifierLeaseTable $
        O.where_ (O.fieldLessThanOrEqualTo DB.leaseSlotField (fromIntegral slots))
          <> O.orderBy (O.orderByField DB.leaseSlotField O.ascendingOrder)
          <> rowLock
    case L.find ((== S.LeaseFree) . S.leaseState . DB.entity) rows of
      Nothing -> pure Nothing
      Just free -> do
        token <- liftIO (TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString))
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
one.
-}
releaseLease :: O.MonadOrville m => Int32 -> T.Text -> Either T.Text () -> m Bool
releaseLease slot token stopped =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.verifierLeaseTable (O.where_ (O.fieldEquals DB.leaseSlotField slot) <> rowLock)
    case found of
      Just row | S.leaseToken (DB.entity row) == Just token -> do
        now <- liftIO Time.getCurrentTime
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
  }

{- | The account's ledger since its allowance began: only its own
invocations (each records the account it was sent on), the usage reported,
and how many ended without the provider reporting their whole usage (never
counted as zero: the ledger then says "at least").
-}
accountUse :: O.MonadOrville m => DB.Entity S.ProviderAccount -> m AccountUse
accountUse account = do
  invocations <-
    O.findEntitiesBy DB.invocationTable $
      O.where_
        ( O.andExpr
            (O.fieldEquals DB.invocationAccountField (Just (DB.entityKey account)))
            (O.fieldGreaterThanOrEqualTo DB.insertedAtField (S.accountAllowanceSince (DB.entity account)))
        )
  running <-
    O.findEntitiesBy DB.invocationTable $
      O.where_ (O.andExpr (O.fieldEquals DB.invocationAccountField (Just (DB.entityKey account))) openInvocations)
  let
    usages = fmap (E.invocationUsage . DB.entity) invocations
    incomplete i = E.invocationOutcome (DB.entity i) `L.elem` [E.OutcomeUsageUnknown, E.OutcomeUnsettled, E.OutcomeInterrupted, E.OutcomeCancelled] || isNothing (E.invocationUsage (DB.entity i))
  pure
    AccountUse
      { useRunning = L.length running
      , useKnown = L.sum (fmap usageTotal (catMaybes usages))
      , useUnknown = L.length [i | i <- invocations, E.invocationState (DB.entity i) /= E.InvocationRunning, incomplete i]
      , useInvocations = L.length invocations
      }

{- | Admits one invocation on the account, in one transaction with its row
locked: refused while its cooldown lasts, while as many of its invocations
run as it allows, or once its allowance (if the person set one) is used or
cannot be known; otherwise the invocation is recorded as running, so the next
admission counts it. Its key, or why it waits.
-}
admitInvocation :: O.MonadOrville m => ProviderAccountId -> E.Invocation -> m (Either T.Text (DB.Entity E.Invocation))
admitInvocation account invocation =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals accountKeyField account) <> rowLock)
    case found of
      Nothing -> pure (Left (T.pack "The provider account this run was configured with no longer exists."))
      Just row -> do
        now <- liftIO Time.getCurrentTime
        use <- accountUse row
        let
          a = DB.entity row
          state =
            ProviderState
              { providerConcurrency = fromIntegral (S.accountConcurrency a)
              , providerRunning = useRunning use
              , providerCooldownUntil = S.accountCooldownUntil a
              , providerSignInNeeded = isJust (S.accountSignInNeeded a)
              }
          overAllowance =
            case S.accountAllowance a of
              Just _ | useUnknown use > 0 -> Just (T.pack "Waiting: some of the account's usage is unknown, so what remains of its allowance cannot be established. Renew the allowance in Settings.")
              Just allowance | fromIntegral (useKnown use) >= allowance -> Just (T.pack "Waiting: the account's token allowance is used. Raise or renew it in Settings.")
              _ -> Nothing
        case (providerAdmits now state, overAllowance) of
          _ | not (S.accountConnected a) -> pure (Left (T.pack "Waiting: the account " <> S.accountLabel a <> T.pack " is not connected, so nothing is sent on it. Stop the run and choose a connected account in Settings."))
          (Left ProviderSignedOut, _) -> pure (Left (T.pack "Waiting: Claude's sign-in has expired. Sign in again in Settings, AI providers, then press Check again."))
          (Left (ProviderBusy n), _) -> pure (Left (T.pack ("Waiting for the provider: " <> show n <> " invocations of the account may run at once.")))
          (Left (ProviderCoolingDown until'), _) -> pure (Left (T.pack "Waiting: the provider said the account reached a limit; it is asked again after " <> T.pack (Time.formatTime Time.defaultTimeLocale "%H:%M UTC" until') <> T.pack "."))
          (_, Just reason) -> pure (Left reason)
          (Right (), Nothing) -> Right <$> O.insertAndReturnEntity DB.invocationTable invocation {E.invocationAccount = Just account}

accountKeyField :: O.FieldDefinition O.NotNull ProviderAccountId
accountKeyField =
  O.coerceField DB.entityIdField

{- | The provider said the account reached a rate or usage limit: it rests
(5, 15, then 60 minutes) before anything is sent on it again. Whether a
person must now be asked (that many limits in a row).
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
        O.updateEntity DB.providerAccountTable (DB.entityKey row) a {S.accountStrikes = strikes, S.accountCooldownUntil = Just (cooldownAfter (fromIntegral strikes) now), S.accountLastLimit = T.take 600 said}
        pure (fromIntegral strikes >= strikesBeforePerson)

-- | An invocation on the account ended otherwise: the limits in a row start again.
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

-- | Changes the main account's limits, its row locked as admission locks it.
saveAccount :: O.MonadOrville m => (S.ProviderAccount -> S.ProviderAccount) -> m ()
saveAccount change =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.providerAccountTable (O.where_ (O.fieldEquals DB.accountNameField S.mainAccountName) <> rowLock)
    for_ found $ \row ->
      O.updateEntity DB.providerAccountTable (DB.entityKey row) (change (DB.entity row))

-- | One Engineer's own models and development VM size, its row locked; its next run uses them.
configureEngineer :: O.MonadOrville m => ProjectId -> Maybe [S.RoleOverride] -> Maybe Allocation -> m ()
configureEngineer project overrides size =
  O.withTransaction $ do
    found <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project) <> rowLock)
    for_ found $ \e ->
      O.updateEntity DB.engineerTable (DB.entityKey e) (DB.entity e) {Engineer.engineerOverrides = overrides, Engineer.engineerAllocation = size}

-- Model configuration ---------------------------------------------------------------------

{- | Each activity's model, effort and account for a run of the Engineer: its
own override, else the installation's for the activity, else the
installation's default (and the main account).
-}
effectiveRoles :: E.ProviderSetting -> Engineer.Engineer -> ProviderAccountId -> [S.RoleConfig]
effectiveRoles setting engineer main =
  fmap resolve overridableRoles
 where
  resolve role =
    let
      own = overrideFor role (Engineer.engineerOverrides engineer)
      installation = overrideFor role (E.settingRoles setting)
    in
      S.RoleConfig
        { S.configRole = role
        , S.configModel = fromMaybe (E.settingModel setting) ((own >>= S.overrideModel) <|> (installation >>= S.overrideModel))
        , S.configEffort = (own >>= S.overrideEffort) <|> (installation >>= S.overrideEffort) <|> E.settingEffort setting
        , S.configAccount = fromMaybe main ((own >>= S.overrideAccount) <|> (installation >>= S.overrideAccount))
        }

-- | The activities a model can be chosen for.
overridableRoles :: [Role]
overridableRoles =
  [Planner, Implementer, Reviewer]

overrideFor :: Role -> Maybe [S.RoleOverride] -> Maybe S.RoleOverride
overrideFor role =
  (>>= L.find ((== role) . S.overrideRole))

-- | Where an activity's model comes from, for a person.
roleOrigin :: E.ProviderSetting -> Maybe Engineer.Engineer -> Role -> T.Text
roleOrigin setting engineer role
  | isJust (engineer >>= overrideFor role . Engineer.engineerOverrides) = T.pack "This Engineer's override"
  | isJust (overrideFor role (E.settingRoles setting)) = T.pack "Installation default for " <> T.toLower (roleLabel role)
  | otherwise = T.pack "Installation default"
