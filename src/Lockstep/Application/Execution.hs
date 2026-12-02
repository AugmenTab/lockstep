{- | Letting Lockstep work in a project, and handing it a bug (contract C-P4.1
X2–X8, X12). Allowing is one transaction under the C-P2.3 profile lock; handing
a bug over is one transaction under the task lock and then the profile lock, and
creates its C-P2.5 Work Order inside it. Every refusal writes nothing. Nothing
here schedules, claims, admits a Work Unit, runs a process or calls a provider.
-}
module Lockstep.Application.Execution
  ( bugFixDocument
  , Enablement (..)
  , ExecutionStatus (..)
  , Admission (..)
  , executionStatus
  , enableExecution
  , admitBug
  , AdmitOptions (..)
  , admitTask
  , findAdmission
  , kindGates
  ) where

import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.IO (FilePath)
import Text.Show (Show)

import Lockstep.Application.Command (IdempotencyKey, idempotencyKeyText)
import Lockstep.Application.Database (DatabaseRuntime, NotReadyReason, Readiness (..), checkReadiness, withDatabase)
import Lockstep.Application.Identity (newUuid)
import Lockstep.Application.Ledger (LedgerError (..), LedgerRefusal (RepositoryDefaultProfileUnset, TicketNotReady), NewWorkOrder (..), createWorkOrderIn)
import Lockstep.Application.ProfileDocument (GateDocument (..), decodeProfileDocument, encodeProfileDocument)
import Lockstep.Application.Profiles (sha256Hasher, storedDefinition)
import Lockstep.Application.ProjectChecks (ExpectedChecks (..))
import Lockstep.Application.Projects (ProjectFolders (..))
import Lockstep.Application.Repositories (ownershipHolds)
import Lockstep.Application.Tasks (TaskView (..), basisCandidates, findTaskWithProjectIn, fixFactOf)
import Lockstep.Effects.GitSupervisor (commitBasis)
import Lockstep.Kernel.Dispatch (FixFact (FixStopped))
import Lockstep.Kernel.Execution
  ( admissionBlock
  , admissionRequestText
  , bugFixDefinition
  , bugFixProfileId
  , enablementRequestText
  , insideProjectsFolder
  , missingBugChecks
  )
import Lockstep.Kernel.Identity (ProjectId (..), RepositoryId (..), TaskId (..), TicketId (..), WorkOrderId (..), identityText, parseIdentity)
import Lockstep.Kernel.Plan (WorkKind (..), parseWorkKind)
import Lockstep.Kernel.Policy (checksLost)
import Lockstep.Kernel.Profile
  ( Behaviour (..)
  , Gate
  , Hasher (..)
  , PathClass (PathDocs)
  , ProfileDefinition
  , ProfileId
  , ProfileRef (..)
  , RawProfile (..)
  , ResolutionInput (..)
  , WorkFacts
  , checkStronger
  , contentDigestText
  , definitionId
  , effectiveGates
  , gateApplies
  , gateId
  , mkClassTag
  , mkNonBehaviouralBasis
  , mkProfileDefinition
  , mkWorkFacts
  , profileIdText
  , profileRef
  , profileRefusalCode
  , resolveProfile
  )
import Lockstep.Kernel.Project (SetupState (Connected))
import Lockstep.Kernel.Transition (Principal (Human))
import Lockstep.Kernel.WorkOrder (WorkOrderKind (Engineering))
import Lockstep.Kernel.WorkPolicy (WorkPolicy (..), engineeringDefinition, engineeringRaw, kindClass, missingChecks, workPolicy)
import Lockstep.Persistence.Execution qualified as Store
import Lockstep.Persistence.Integrity (integrityViolation)
import Lockstep.Persistence.Plans qualified as Plans
import Lockstep.Persistence.Profiles qualified as Profiles
import Lockstep.Persistence.Projects qualified as Projects
import Lockstep.Persistence.Tasks qualified as Tasks

-- | The stored document of the built-in Bug Profile (X1); it decodes to 'Lockstep.Kernel.Execution.bugFixDefinition'.
bugFixDocument :: LBS.ByteString
bugFixDocument =
  LBS.fromStrict (TE.encodeUtf8 bugFixText)

{- | The built-in Bug Profile document, through the Profile document schema.
Its bytes are those the stored rows and their digests hold (checked by the
lockstep-compliance suite).
-}
bugFixText :: T.Text
bugFixText =
  encodeProfileDocument
    (T.pack "lockstep-bug-fix")
    1
    [ gate "bug-reproduction" ["reproduction"] ["deterministic-command"] True
    , gate "bug-requirements" ["impact-assessment", "requirements-basis"] ["digest-check"] False
    , gate "bug-regression-test" ["frozen-tests"] ["deterministic-command", "digest-check"] False
    , gate "bug-verification" ["regression-evidence", "verification-record"] ["deterministic-command"] False
    , gate "bug-review" ["review-record"] ["independent-review"] False
    ]
 where
  gate :: String -> [String] -> [String] -> Bool -> GateDocument
  gate name artifacts verifiers exceptionPath =
    GateDocument
      { gateDocumentId = T.pack name
      , gateDocumentStage = T.pack "before-acceptance"
      , gateDocumentArtifacts = fmap T.pack artifacts
      , gateDocumentKinds = Just [T.pack "engineering"]
      , gateDocumentClasses = Just [T.pack "bug"]
      , gateDocumentVerifiers = fmap T.pack verifiers
      , gateDocumentApproval = T.pack "supervisor"
      , gateDocumentExceptionPath = Just exceptionPath
      }

-- | The built-in definition, decoded from the stored document.
bugFixStored :: Maybe ProfileDefinition
bugFixStored =
  either (const Nothing) Just (decodeProfileDocument bugFixDocument)
    >>= either (const Nothing) Just . mkProfileDefinition

-- | A project Lockstep may work in (X4): who allowed what, where, under which checks.
data Enablement
  = Enablement
  { enablementProject :: T.Text
  , enablementRepository :: RepositoryId
  , enablementEngineer :: T.Text
  , enablementFolder :: T.Text
  , enablementChecks :: T.Text
  , enablementChecksVersion :: Int
  , enablementChecksDigest :: T.Text
  , enablementActor :: T.Text
  , enablementAt :: T.Text
  }
  deriving (Eq, Show)

-- | X8: whether Lockstep may work in a project, and why not.
data ExecutionStatus
  = NeedsFolder
  | FolderReadOnly
  | NotEnabled (Maybe ProfileId)
  | Enabled Enablement
  deriving (Eq, Show)

-- | A bug handed to Lockstep (X6).
data Admission
  = Admission
  { admissionTask :: T.Text
  , admissionProject :: T.Text
  , admissionWorkOrder :: T.Text
  , admissionEffectiveDigest :: T.Text
  , admissionActor :: T.Text
  , admissionAt :: T.Text
  }
  deriving (Eq, Show)

actor :: T.Text
actor =
  T.pack "application-session"

whenReady :: DatabaseRuntime -> IO (Either NotReadyReason a) -> IO (Either NotReadyReason a)
whenReady runtime action = do
  readiness <- checkReadiness (Just runtime)
  case readiness of
    NotReady reason -> pure (Left reason)
    Ready _ -> action

sha256Text :: T.Text -> T.Text
sha256Text text =
  case sha256Hasher of
    Hasher f -> contentDigestText (f text)

refuse :: String -> Either T.Text a
refuse =
  Left . T.pack

enablementOf :: Store.EnablementRow -> Enablement
enablementOf row =
  Enablement
    { enablementProject = identityText (Store.enablementRowProject row)
    , enablementRepository = Store.enablementRowRepository row
    , enablementEngineer = Store.enablementRowEngineer row
    , enablementFolder = Store.enablementRowFolder row
    , enablementChecks = profileIdText (Store.enablementRowProfile row)
    , enablementChecksVersion = fromIntegral (Store.enablementRowProfileVersion row)
    , enablementChecksDigest = Store.enablementRowProfileDigest row
    , enablementActor = Store.enablementRowActor row
    , enablementAt = Store.enablementRowAt row
    }

admissionOf :: Store.AdmissionRow -> Admission
admissionOf row =
  Admission
    { admissionTask = identityText (Store.admissionRowTask row)
    , admissionProject = identityText (Store.admissionRowProject row)
    , admissionWorkOrder = identityText (Store.admissionRowWorkOrder row)
    , admissionEffectiveDigest = Store.admissionRowEffectiveDigest row
    , admissionActor = Store.admissionRowActor row
    , admissionAt = Store.admissionRowAt row
    }

{- | X3 for a stored project row: its folder is one the service may see now, directly inside the projects folder or
an added folder. Owner decision 2026-12-02: a folder the owner added is the owner's project, not read-only.
-}
writable :: ProjectFolders -> Projects.ProjectRow -> Bool
writable folders row =
  case Projects.rowFolder row of
    Just folder -> inRoot folder || folder `elem` fmap T.pack (foldersAdded folders)
    Nothing -> False
 where
  inRoot folder = maybe False (\root -> insideProjectsFolder (T.pack root) folder) (foldersRoot folders)

-- | A connected project's folder, Engineer and repository; Nothing when it is not connected.
connection :: Projects.ProjectRow -> O.Orville (Maybe (T.Text, T.Text, RepositoryId))
connection row =
  case (Projects.rowSetup row, Projects.rowFolder row, Projects.rowEngineerName row) of
    (Connected, Just folder, Just engineer) -> fmap (\repository -> (folder, engineer, repository)) <$> Store.projectRepository (Projects.rowId row)
    _ -> pure Nothing

{- | X2: which bug checks the current checks of a repository lack, resolved as
C-P2.5 @createWorkOrder@ would for engineering work classed @bug@. A stored
document that does not reproduce counts as lacking all of them.
-}
missingFor :: Maybe ProfileDefinition -> Maybe [ProfileDefinition] -> [T.Text]
missingFor current catalogDefinitions =
  case (current, catalogDefinitions) of
    (Just definition, Just catalog) -> either (const (missingBugChecks [])) missingBugChecks (kindGates BugFix definition catalog)
    _ -> missingBugChecks []

-- | C-P6.6 G4: the facts of engineering work of this kind, as its Work Order is created with them.
kindFacts :: WorkKind -> Either T.Text WorkFacts
kindFacts kind =
  case (mkClassTag (kindClass kind), workPolicy kind) of
    (Nothing, _) -> Left (T.pack "kind-invalid")
    (Just tag, policy)
      | policyNonBehavioural policy ->
          case mkNonBehaviouralBasis documentationRationale (T.pack "operator") of
            Nothing -> Left (T.pack "kind-invalid")
            Just basis -> either (Left . profileRefusalCode) Right (mkWorkFacts Human Engineering [tag] [PathDocs] (NonBehavioural basis))
      | otherwise -> either (Left . profileRefusalCode) Right (mkWorkFacts Human Engineering [tag] [] BehaviourChanging)

-- | Why a documentation Work Order is non-behavioural.
documentationRationale :: T.Text
documentationRationale =
  T.pack "documentation work, as its approved plan unit says"

-- | The checks a Profile applies to work of this kind (resolved against the catalog), or why it cannot be resolved.
kindGates :: WorkKind -> ProfileDefinition -> [ProfileDefinition] -> Either T.Text [Gate]
kindGates kind definition catalog = do
  facts <- kindFacts kind
  effective <- either (Left . profileRefusalCode) Right (resolveProfile sha256Hasher (ResolutionInput definition catalog [] facts))
  pure (L.filter (gateApplies facts) (effectiveGates effective))

-- | A Profile a plan unit names: the catalog's latest, else a built-in one.
namedDefinition :: [ProfileDefinition] -> T.Text -> Maybe ProfileDefinition
namedDefinition catalog name =
  case L.find ((== name) . profileIdText . definitionId) catalog of
    Just d -> Just d
    Nothing ->
      L.find
        ((== name) . profileIdText . definitionId)
        (rights [engineeringDefinition, bugFixDefinition, mkProfileDefinition basicRaw])
 where
  basicRaw = engineeringRaw {rawProfileId = T.pack "lockstep-basic", rawAllowsNonBehavioural = Nothing, rawGates = []}

{- | C-P6.6 G4, in its order: the repository's checks hold the kind's floor;
the unit's named Profile holds it; the repository's checks hold every check of
the named Profile. Nothing when the hand-over may go on.
-}
kindRefusal :: WorkKind -> Maybe T.Text -> Maybe ProfileDefinition -> [ProfileDefinition] -> Maybe T.Text
kindRefusal kind named current catalog =
  case fmap (\d -> kindGates kind d catalog) current of
    Nothing -> Just (missingCode kind)
    Just (Left _) -> Just (missingCode kind)
    Just (Right repositoryGates)
      | not (L.null (missingChecks kind repositoryGates)) -> Just (missingCode kind)
      | otherwise ->
          case named of
            Nothing -> Nothing
            Just name ->
              case fmap (\d -> kindGates kind d catalog) (namedDefinition catalog name) of
                Nothing -> Just (T.pack "profile-unknown")
                Just (Left _) -> Just (T.pack "profile-too-weak")
                Just (Right namedGates)
                  | not (L.null (missingChecks kind namedGates)) -> Just (T.pack "profile-too-weak")
                  -- Update 2 R6.4: each of the named Profile's checks is held by value, as it is or more strongly.
                  | not (L.all (heldBy repositoryGates) namedGates) -> Just (T.pack "profile-checks-missing")
                  | otherwise -> Nothing
 where
  missingCode k = T.pack (if k == BugFix then "bug-checks-missing" else "kind-checks-missing")
  heldBy gates g =
    L.any (\r -> gateId r == gateId g && isRight (checkStronger g r)) gates

-- | The repository's current checks: the default's id and its latest stored row.
currentChecks :: RepositoryId -> O.Orville (Maybe ProfileId, Maybe Profiles.ProfileRow)
currentChecks repository = do
  currentId <- Profiles.repositoryDefault repository
  row <- maybe (pure Nothing) (`Profiles.findProfile` Nothing) currentId
  pure (currentId, row)

expectedText :: ExpectedChecks -> T.Text
expectedText expected =
  case expected of
    ExpectNothing -> T.pack "none"
    ExpectProfile p -> p

expectationMet :: Maybe ProfileId -> ExpectedChecks -> Bool
expectationMet current expected =
  case (current, expected) of
    (Nothing, ExpectNothing) -> True
    (Just c, ExpectProfile e) -> profileIdText c == e
    _ -> False

executionStatus :: DatabaseRuntime -> ProjectFolders -> T.Text -> IO (Either NotReadyReason (Maybe ExecutionStatus))
executionStatus runtime folders rawId =
  case parseIdentity rawId of
    Nothing -> pure (Right Nothing)
    Just pid ->
      whenReady runtime . withDatabase runtime $ do
        found <- Projects.findProjectById pid
        case found of
          Nothing -> pure Nothing
          Just row -> do
            linked <- connection row
            enablement <- Store.findEnablementByProject pid
            case (linked, enablement) of
              (_, Just e) -> pure (Just (Enabled (enablementOf e)))
              (Nothing, Nothing) -> pure (Just NeedsFolder)
              (Just (_, _, repository), Nothing)
                | not (writable folders row) -> pure (Just FolderReadOnly)
                | otherwise -> Just . NotEnabled <$> Profiles.repositoryDefault repository

-- | X4, in its order; a refusal writes nothing.
enableExecution :: DatabaseRuntime -> ProjectFolders -> IdempotencyKey -> T.Text -> ExpectedChecks -> IO (Either NotReadyReason (Either T.Text Enablement))
enableExecution runtime folders key rawId expected =
  whenReady runtime $
    case parseIdentity rawId of
      Nothing -> pure (Right (refuse "unknown-project"))
      Just pid ->
        withDatabase runtime . O.withTransaction $ do
          Profiles.lockProfiles
          found <- Projects.findProjectById pid
          case found of
            Nothing -> pure (refuse "unknown-project")
            Just row -> do
              linked <- connection row
              case linked of
                Nothing -> pure (refuse "project-has-no-folder")
                Just (folder, engineer, repository)
                  | not (writable folders row) -> pure (refuse "folder-read-only")
                  | otherwise -> do
                      let
                        keyText = idempotencyKeyText key
                        digest = sha256Text (enablementRequestText (identityText pid) (expectedText expected))
                      byKey <- Store.findEnablementByKey keyText
                      existing <- Store.findEnablementByProject pid
                      case (byKey, existing) of
                        (Just e, _)
                          | Store.enablementRowProject e == pid && Store.enablementRowDigest e == digest -> pure (Right (enablementOf e))
                          | otherwise -> pure (refuse "key-conflict")
                        (Nothing, Just _) -> pure (refuse "already-enabled")
                        (Nothing, Nothing) -> do
                          owned <- ownershipHolds repository engineer (T.unpack folder)
                          case owned of
                            Left code -> pure (Left code)
                            Right () -> do
                              (currentId, currentRow) <- currentChecks repository
                              catalogRows <- Profiles.latestProfiles
                              if not (expectationMet currentId expected)
                                then pure (refuse "checks-changed")
                                else do
                                  chosen <- decideChecks currentRow catalogRows
                                  case chosen of
                                    Left code -> pure (Left code)
                                    Right (checksRow, switch) -> do
                                      when switch $ do
                                        Profiles.insertRepositoryProfile repository (Profiles.profileRowId checksRow)
                                        _ <- Profiles.insertProfileDecision (setDecision engineer repository checksRow)
                                        pure ()
                                      Store.insertEnablement
                                        Store.EnablementRow
                                          { Store.enablementRowKey = keyText
                                          , Store.enablementRowDigest = digest
                                          , Store.enablementRowProject = pid
                                          , Store.enablementRowRepository = repository
                                          , Store.enablementRowEngineer = engineer
                                          , Store.enablementRowFolder = folder
                                          , Store.enablementRowProfile = Profiles.profileRowId checksRow
                                          , Store.enablementRowProfileVersion = Profiles.profileRowVersion checksRow
                                          , Store.enablementRowProfileDigest = Profiles.profileRowDigest checksRow
                                          , Store.enablementRowActor = actor
                                          , Store.enablementRowAt = T.empty
                                          }
                                      stored <- Store.findEnablementByProject pid
                                      pure (maybe (refuse "unknown-project") (Right . enablementOf) stored)
 where
  setDecision engineer repository checksRow =
    Profiles.NewProfileDecision
      { Profiles.profileDecisionOperation = T.pack "repository-set-profile"
      , Profiles.profileDecisionProfile = Just (profileIdText (Profiles.profileRowId checksRow))
      , Profiles.profileDecisionVersion = Just (Profiles.profileRowVersion checksRow)
      , Profiles.profileDecisionDigest = Just (Profiles.profileRowDigest checksRow)
      , Profiles.profileDecisionEngineer = Just engineer
      , Profiles.profileDecisionRepository = Just repository
      , Profiles.profileDecisionOutcome = T.pack "accepted"
      , Profiles.profileDecisionRefusal = Nothing
      }

{- | X4's choice of checks: the current ones when they already hold every bug
check (no switch); else the Bug Profile, registered as version 1 if absent,
when switching to it loses no check and it holds every bug check; else
@bug-checks-missing@. The result is the row in force and whether to switch.
-}
decideChecks :: Maybe Profiles.ProfileRow -> [Profiles.ProfileRow] -> O.Orville (Either T.Text (Profiles.ProfileRow, Bool))
decideChecks currentRow catalogRows = do
  -- The built-in Bug Profile's own id is @lockstep-bug-fix@ ('bugFixProfileId').
  registered <- join <$> traverse (\d -> Profiles.findProfile (definitionId d) Nothing) bugFixStored
  -- A stored document that does not reproduce aborts the transaction (never "checks missing").
  catalog <- Just <$> traverse storedDefinition catalogRows
  currentDefinition <- traverse storedDefinition currentRow
  registeredDefinition <- traverse storedDefinition registered
  let
    -- The Bug Profile as it would be in force: the registered latest version, else the built-in one.
    candidate =
      case (registered, registeredDefinition) of
        (Just row, Just d) -> Just (Just row, d)
        _ -> fmap (\d -> (Nothing, d)) bugFixStored
    losesNothing bugDefinition =
      isNothing currentRow || maybe False (\d -> L.null (checksLost (Just d) bugDefinition)) currentDefinition
  case (currentRow, currentDefinition) of
    (Just row, Just _)
      | L.null (missingFor currentDefinition catalog) -> pure (Right (row, False))
    _ ->
      case candidate of
        Just (stored, bugDefinition)
          | losesNothing bugDefinition
          , L.null (missingFor (Just bugDefinition) (fmap (bugDefinition :) catalog)) -> do
              -- Written only now, when the switch is certain: a refusal writes nothing.
              row <- maybe registerBugFix (pure . Just) stored
              pure (maybe (refuse "bug-checks-missing") (\r -> Right (r, True)) row)
        _ -> pure (refuse "bug-checks-missing")

-- | Registers the built-in document as version 1, with its C-P2.3 decision row.
registerBugFix :: O.Orville (Maybe Profiles.ProfileRow)
registerBugFix =
  case bugFixStored of
    Nothing -> pure Nothing
    Just definition -> do
      let
        digest = contentDigestText (refDigest (profileRef sha256Hasher definition))
        row = Profiles.ProfileRow (definitionId definition) 1 digest (TE.decodeUtf8 (LBS.toStrict bugFixDocument))
      Profiles.insertProfile row
      _ <-
        Profiles.insertProfileDecision
          Profiles.NewProfileDecision
            { Profiles.profileDecisionOperation = T.pack "profile-add"
            , Profiles.profileDecisionProfile = Just bugFixProfileId
            , Profiles.profileDecisionVersion = Just 1
            , Profiles.profileDecisionDigest = Just digest
            , Profiles.profileDecisionEngineer = Nothing
            , Profiles.profileDecisionRepository = Nothing
            , Profiles.profileDecisionOutcome = T.pack "accepted"
            , Profiles.profileDecisionRefusal = Nothing
            }
      pure (Just row)

-- | X6, in its order; a refusal writes nothing.
admitBug :: DatabaseRuntime -> ProjectFolders -> IdempotencyKey -> T.Text -> Int -> IO (Either NotReadyReason (Either T.Text Admission))
admitBug runtime folders key rawId expected = do
  {- Update 2 R6.2: a unit of the project's effective plan is handed over as the kind of work its approved unit
  names, under the Profile it names, whether it is the first hand-over or a rework (R-P6.7-3) and whoever starts it,
  exactly as the scheduler's hand-over ('Lockstep.Application.Dispatch'). A task outside the effective plan keeps
  the kind it was last handed over with; a plain task is a bug fix (C-P4.1). -}
  previous <-
    maybe
      (pure (Right Nothing))
      (\tid -> withDatabase runtime (curry Just <$> Store.findAdmissionByTask tid <*> effectiveUnitOf tid))
      (parseIdentity rawId)
  case fmap (fmap governed) previous of
    Left reason -> pure (Left reason)
    Right (Just (Left code)) -> whenReady runtime (pure (Right (Left code)))
    Right (Just (Right options)) -> run options
    Right Nothing -> run personOptions
 where
  run options =
    fmap (fmap fst) <$> admitTask runtime folders options key rawId expected
  governed (latest, unit) =
    case (unit, latest) of
      (Just u, _) ->
        maybe
          (Left (T.pack "unknown-work-kind"))
          (\kind -> Right personOptions {admitKind = kind, admitProfile = Just (Plans.unitRowProfile u)})
          (parseWorkKind (Plans.unitRowWorkKind u))
      (Nothing, Just a) -> Right personOptions {admitKind = Store.admissionRowWorkKind a}
      (Nothing, Nothing) -> Right personOptions

-- | The unit of the project's effective plan revision whose task this is, if any.
effectiveUnitOf :: TaskId -> O.Orville (Maybe Plans.UnitRow)
effectiveUnitOf tid = do
  row <- Tasks.findTaskRow tid
  effective <- maybe (pure Nothing) (Plans.effectiveRevision . Tasks.rowProjectId) row
  units <- maybe (pure []) (Plans.revisionUnits . Plans.revisionRowId) effective
  pure (L.find ((== tid) . Plans.unitRowTask) units)

{- | Who hands a task over, and what else its hand-over checks and writes
inside its transaction (C-P6.5 S4): a guard run after the locks, whose
refusal writes nothing, and a write given the new Work Order.
-}
data AdmitOptions
  = AdmitOptions
  { admitActor :: T.Text
  , admitGuard :: O.Orville (Either T.Text ())
  , admitAfter :: WorkOrderId -> O.Orville ()
  , admitKind :: WorkKind
  -- ^ C-P6.6 G4: the kind of work, which sets its class and the checks it needs.
  , admitProfile :: Maybe T.Text
  -- ^ The Profile a plan unit names: a floor the repository's checks must hold.
  }

-- | A person's hand-over, in the application (X6): a bug fix.
personOptions :: AdmitOptions
personOptions =
  AdmitOptions {admitActor = actor, admitGuard = pure (Right ()), admitAfter = const (pure ()), admitKind = BugFix, admitProfile = Nothing}

{- | X6 with its options; the admission and whether this call made it (a key
replayed gives the recorded admission, not made now).
-}
admitTask :: DatabaseRuntime -> ProjectFolders -> AdmitOptions -> IdempotencyKey -> T.Text -> Int -> IO (Either NotReadyReason (Either T.Text (Admission, Bool)))
admitTask runtime folders options key rawId expected
  | expected < 0 || expected > 2147483647 = pure (Right (refuse "revision-out-of-range"))
  | otherwise =
      whenReady runtime $ do
        u <- newUuid
        let
          keyText = idempotencyKeyText key
          parsed = parseIdentity rawId
          -- A key replays only the request it recorded, and a recorded request names a task identity.
          digest = (\t -> sha256Text (admissionRequestText (identityText t) expected)) <$> parsed
        withDatabase runtime . O.withTransaction $ do
          Tasks.lockTasks
          Profiles.lockProfiles
          byKey <- Store.findAdmissionByKey keyText
          case (byKey, parsed, digest) of
            (Just a, _, _)
              | Just (Store.admissionRowDigest a) == digest -> pure (Right (admissionOf a, False))
              | otherwise -> pure (refuse "key-conflict")
            (Nothing, Just tid, Just requestDigest) -> do
              guarded <- admitGuard options
              found <- findTaskWithProjectIn tid
              case (guarded, found) of
                (Left code, _) -> pure (Left code)
                (_, Nothing) -> pure (refuse "unknown-task")
                (_, Just (Left code)) -> pure (Left code)
                (Right (), Just (Right (projectId, task))) -> do
                  project <- Projects.findProjectById projectId
                  enablement <- Store.findEnablementByProject projectId
                  -- C-P6.7 V6: a task is handed over again only once its latest fix has stopped.
                  latest <- Store.findAdmissionByTask tid
                  live <- maybe (pure False) (const ((/= FixStopped) <$> fixFactOf tid)) latest
                  case (project, enablement, live) of
                    (Nothing, _, _) -> pure (refuse "unknown-task")
                    (_, Nothing, _) -> pure (refuse "execution-not-enabled")
                    (_, _, True) -> pure (refuse "already-admitted")
                    (Just row, Just e, False)
                      | taskTicketRevision task /= expected -> pure (refuse "stale-revision")
                      | Just code <- admissionBlock (taskReadinessOf task) -> pure (Left code)
                      | not (writable folders row) -> pure (refuse "folder-read-only")
                      | otherwise -> fmap (\a -> (a, True)) <$> handOver u keyText requestDigest tid task e
            _ -> pure (refuse "unknown-task")
 where
  -- A task and its Ticket share one UUID (C-P3.6 K2).
  ticketOf (TaskId t) =
    TicketId t
  handOver u keyText digest tid task enablement = do
    owned <- ownershipHolds (Store.enablementRowRepository enablement) (Store.enablementRowEngineer enablement) (T.unpack (Store.enablementRowFolder enablement))
    -- Update 2 R6.1: the predecessors' exact accepted commits must be known and in the repository, else nothing is handed over.
    based <- either (pure . Left) (const (basisHolds (T.unpack (Store.enablementRowFolder enablement)) tid)) owned
    case based of
      Left code -> pure (Left code)
      Right () -> do
        (_, currentRow) <- currentChecks (Store.enablementRowRepository enablement)
        catalogRows <- Profiles.latestProfiles
        currentDefinition <- traverse storedDefinition currentRow
        catalog <- traverse storedDefinition catalogRows
        let
          kind = admitKind options
          documentation = policyNonBehavioural (workPolicy kind)
        case kindRefusal kind (admitProfile options) currentDefinition catalog of
          Just code -> pure (Left code)
          Nothing -> do
            created <-
              createWorkOrderIn
                u
                NewWorkOrder
                  { newTicket = ticketOf tid
                  , newEngineer = Store.enablementRowEngineer enablement
                  , newKind = Engineering
                  , newPriority = taskPriority task
                  , newDependencies = []
                  , newClasses = [kindClass kind]
                  , newPathClasses = [T.pack "docs" | documentation]
                  , newNonBehavioural = if documentation then Just documentationRationale else Nothing
                  }
            case created of
              Left (LedgerRefusedBy TicketNotReady) -> pure (refuse "task-not-ready")
              Left (LedgerRefusedBy RepositoryDefaultProfileUnset) -> pure (refuse "bug-checks-missing")
              Left (LedgerRefusedBy _) -> pure (refuse "admission-refused")
              -- A stored ticket or profile that does not reproduce: abort, never a refusal.
              Left (LedgerCorrupt message) -> integrityViolation (T.unpack message)
              Right workOrder -> do
                -- The work order was created in this transaction with its digest; none is an integrity violation, and the creation rolls back.
                effective <- maybe (integrityViolation "a work order created in this transaction has no effective digest") pure =<< Store.workOrderEffectiveDigest workOrder
                Store.insertAdmission
                  Store.AdmissionRow
                    { Store.admissionRowKey = keyText
                    , Store.admissionRowDigest = digest
                    , Store.admissionRowTask = tid
                    , Store.admissionRowProject = Store.enablementRowProject enablement
                    , Store.admissionRowWorkOrder = workOrder
                    , Store.admissionRowEffectiveDigest = effective
                    , Store.admissionRowActor = admitActor options
                    , Store.admissionRowAt = T.empty
                    , Store.admissionRowWorkKind = admitKind options
                    }
                admitAfter options workOrder
                -- Inserted just above in this transaction: not finding it is a violation that rolls everything back.
                stored <- maybe (integrityViolation "an admission inserted in this transaction cannot be read back") pure =<< Store.findAdmissionByTask tid
                pure (Right (admissionOf stored))

{- | Update 2 R6.1, at the hand-over: the task's fix could be built now. Its
basis candidates are established ('basisCandidates'), and every accepted
commit it would build on is a commit of the repository
(@prerequisite-basis-missing@ otherwise). The basis stage checks them again.
-}
basisHolds :: FilePath -> TaskId -> O.Orville (Either T.Text ())
basisHolds folder tid = do
  inherited <- basisCandidates tid
  case inherited of
    Left code -> integrityViolation ("task " <> T.unpack (identityText tid) <> " does not replay: " <> T.unpack code)
    Right (Left code) -> pure (Left code)
    Right (Right bases) -> do
      present <- liftIO (traverse (commitBasis folder . snd) bases)
      pure (if L.all isRight present then Right () else Left (T.pack "prerequisite-basis-missing"))

findAdmission :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Maybe Admission))
findAdmission runtime rawId =
  case parseIdentity rawId of
    Nothing -> pure (Right Nothing)
    Just tid -> whenReady runtime (withDatabase runtime (fmap admissionOf <$> Store.findAdmissionByTask tid))
