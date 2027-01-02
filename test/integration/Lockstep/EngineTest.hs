{-# LANGUAGE OverloadedStrings #-}

{- | The Supervisor end to end, against the real service, database and Git,
and the real guest executor on local directories ("Lockstep.Support.Engine");
only the roles' answers are scripted.
-}
module Lockstep.EngineTest
  ( tests
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar_, newEmptyMVar, newMVar, putMVar, takeMVar, withMVar)
import Control.Monad (forever, unless)
import Control.Monad.Trans.Resource (runResourceT)
import Data.Aeson ((.:))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (parseMaybe)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List qualified as L
import Data.Maybe (catMaybes, fromMaybe, isJust, isNothing, listToMaybe, maybeToList)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Data.Traversable (for)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import System.Directory (copyFile, createDirectory, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, doesPathExist, listDirectory, makeAbsolute, removeFile, removePathForcibly, renameDirectory, renameFile)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (FilePath)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createSymbolicLink, fileMode, getFileStatus, intersectFileModes, nullFileMode, ownerExecuteMode, readSymbolicLink, setFileMode)
import System.Posix.Signals (nullSignal, signalProcessGroup)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Show (show)
import UnliftIO.Async (concurrently, wait, withAsync)
import UnliftIO.Exception (finally, throwString, tryAny)

import Lockstep.Bard (BardScope (..), BardView (..), Covered (..), acknowledgeBriefing, askBriefing, briefingCovers, briefingOf, legacyRefusal, loadBard, sourceLimit)
import Lockstep.BrowserSmokeTest qualified as Browser
import Lockstep.Capacity
  ( AccountUse (..)
  , Authority (..)
  , EngineerState (..)
  , ScheduleView (..)
  , Spend (..)
  , accountNeedsPerson
  , accountOf
  , accountSpend
  , accountUse
  , addAccount
  , admitInvocation
  , beginAuthChange
  , claimLease
  , configureEngineer
  , developmentHeld
  , disconnectAccount
  , engineerOf
  , engineersInOrder
  , fromVmAllocation
  , leases
  , loadSchedule
  , lockAccount
  , mainAccount
  , publishAuthChange
  , recoverHold
  , releaseLease
  , releaseProviderHold
  , saveAccount
  , saveAccountOf
  , saveInstallationLimit
  , saveLimits
  , settleSignIn
  )
import Lockstep.Conversation (ThreadView (..), historyBefore, loadThread)
import Lockstep.Data.Bard (Briefing (..), BriefingCover (..), BriefingState (..), Checkpoint (..), EventKind (..), ProjectEvent (..))
import Lockstep.Data.CloneSource (cloneSourceToText)
import Lockstep.Data.Conversation (Message (..), Proposal (..), ReplyState (..), Thread (..), replyOpen, replyStateText)
import Lockstep.Data.Dependency qualified as Dependency
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathFromText)
import Lockstep.Data.Human (ProgressNotices (..))
import Lockstep.Data.Notice (Notice (..), NoticeKind (..), episodeText, noticeKindText)
import Lockstep.Data.Planning (Decision (..), Plan (..), PlanDocument (..), Requirements (..))
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Review (Delivery (..), ReviewComment (..), ReviewMark (..))
import Lockstep.Data.Roles qualified as Roles
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.CommitView (CommitView (viewAuthorized, viewCommit), viewTool)
import Lockstep.Effects.Process (cancelRun, newCancel, runDirect)
import Lockstep.Effects.Provider (Ending (..), Stream (..), prepareLogout, runtimeRoot, streamFrom)
import Lockstep.Effects.Vm (defaultAllocation, developmentSpec, developmentVm, requestVms, transferArtifact, vmNameText)
import Lockstep.Engine (Decided (..), UsageConsent (..), acceptGroup, acceptWork, cancelUnit, controlEngineer, correctWork, effectiveSetting, movePriority, pauseAll, pauseEngineer, requestStop, resumeAll, resumeRun, saveSetting, startRun, stopEngineer)
import Lockstep.Engine.Machinery (Checkpoint (..), Place (..))
import Lockstep.Engine.Machinery qualified as M
import Lockstep.Events (currentBoundary, eventsBetween, recordEvent)
import Lockstep.Foundation.Filesystem (directoryIdentity)
import Lockstep.Kernel.Engineering (ContractCheck (..), Reported (..), Role (..), Stage (..), Usage (..), modelText, noUsage, parseModel, stageText, usageTotal)
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
import Lockstep.Kernel.Identity (BriefingId, DeliveryId (..), DependencyId (..), HumanId (..), MessageId (..), NoticeId (..), PlanId (..), ProjectId (..), RequirementsId (..), RunId, WorkUnitId, identityText, uuidFromWords)
import Lockstep.Kernel.Inventory (InventoryEntry (..), excluded, included)
import Lockstep.Kernel.Provider (AuthKind (..), AuthProgress (..), Options (..), Provider (..), mainRuntime, noOptions)
import Lockstep.Kernel.Queue (Column (..), DependencyKind (..))
import Lockstep.Kernel.Review (FileChange (..), MarkState (..), Side (..), fileIdentity, markState)
import Lockstep.Kernel.Runner (Limits (..), RunSpec (..), runnerEnvironment)
import Lockstep.Kernel.Schedule (Allocation (..))
import Lockstep.Kernel.Schedule qualified as Schedule
import Lockstep.Notices (InboxEntry (..), loadInbox, outstandingCount, recordAttention)
import Lockstep.Planning (Documents (..), loadDocuments)
import Lockstep.Projects (ProjectView (..), lockFolders, recheckProjectFolder)
import Lockstep.ProviderAccount (authProgress, exchangeOf, runtimeOf)
import Lockstep.Review (CommentInput (..), Result (..), Shown (..), addComment, loadResult, toggleMark)
import Lockstep.Runs (artifactDirectory, artifactPath, sha256Hex, verifiedArtifact)
import Lockstep.Session (Owner (..), findOwner, mintLaunchGrant)
import Lockstep.Settings (saveNotifications)
import Lockstep.Support.Engine
  ( ContractSpec (..)
  , Fixture (..)
  , Step
  , answering
  , answeringCostly
  , answeringUnmetered
  , contract
  , contractJson
  , fixtureMachinery
  , holdAt
  , implementerJson
  , newFixture
  , promptsTo
  , providerFailure
  , releaseHold
  , reviewJson
  , ruledJson
  , script
  , throughExchange
  , unreadableAnswer
  , unsettledEnd
  , waitingForCancel
  , workspace
  , writing
  )
import Lockstep.Support.Project (addDependency, createProject, describeSetup, eligible, loadView, projectPath, revisionOf, setupForm, setupState, unitNamed, waitForSetup)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, desiredFolders, get, git, header, measureHost, openSession, post, runLauncher, withService, withServiceUsing)
import Lockstep.WorkQueue (Outcome (..), Queue (..), UnitEdit (..), moveUnit, saveUnit)

tests :: TestTree
tests =
  testGroup
    "Supervisor (engine)"
    [ testCase "two Work Units are engineered in turn, each on the last accepted result, and the owner's checkout is never touched" twoUnits
    , testCase "mixed verdicts reject once with the outage first" (mixedVerdicts True)
    , testCase "mixed verdicts reject once with the outage last" (mixedVerdicts False)
    , testCase "confirmed tampering rejects the candidate immediately" confirmedTampering
    , testCase "unavailable cleanup retries the saved candidate" (unavailableVerifier True)
    , testCase "unavailable integrity inspection retries the saved candidate" (unavailableVerifier False)
    , testCase "a persistent wrapped outage preserves the candidate and its attempts" wrappedOutage
    , testCase "a temporary registry outage rechecks the same candidate" (registryFailure False)
    , testCase "a persistent mirror failure holds the candidate without spending an attempt" (registryFailure True)
    , testCase "failed checks, a changed protected test, a file outside the scope, a review asking for changes and unreadable answers are retried with their feedback; exhausted attempts ask a person, who resumes" retries
    , testCase "a Contract defect is answered by a revision that justifies every change, planned on exactly the basis" contractDefect
    , testCase "a revision that drops an obligation binds only once a person approves it" revisionApproval
    , testCase "a check that can never fail, a behavior check that already passes before the work or fails for another reason than the missing behavior, and a skipped project check are refused; the project's own checks bind" contractRules
    , testCase "artifact stream rejects an unreadable output once and delivers the verified snapshot" readableArtifact
    , testCase "artifact stream retries interruption and corruption without reimplementation, then publishes over 64 MiB" streamedArtifact
    , testCase "artifact stream refuses an oversized deliverable without charging an attempt" oversizedArtifact
    , testCase "a check cannot change the candidate it verifies; generated files are listed, never committed, and the artifact is kept by its digest" generatedFiles
    , testCase "Stop cancels the running invocation; nothing is accepted and the Work Unit is Ready again" stopRun
    , testCase "two Engineers work at the same time and go on by themselves; blocked work is skipped and keeps its place" continuous
    , testCase "a question does not hold up its Engineer; answered, its work goes on in a fresh run on the head as it is" questionsAside
    , testCase "the provider account's concurrency and its limits hold invocations back, visibly, without asking a person" providerSlots
    , testCase "an expired sign-in holds every Engineer, spending no Work Unit, until a person has signed in again" signInExpires
    , testCase "only the project's first eligible Ready Work Unit starts, one run at a time in a project, and no more projects than Engineers allowed at once" startRules
    , testCase "cached account reservations cover concurrent in-flight reports" (cachedAccounts True)
    , testCase "cached account reservations cover concurrent final-only reports" (cachedAccounts False)
    , testCase "review outage retains the charged attempt and allowance across Resume" reviewRetry
    , testCase "review exhaustion allows an owner renewal through verification" reviewRenewal
    , testCase "a provider failure, the token allowance and an answer without usage ask a person" attention
    , testCase "Stopped dispatch still reports unconfirmed process termination until the writer settles" stoppedUnconfirmed
    , testCase "an invocation whose end cannot be confirmed blocks every dispatch until it is" quarantine
    , testCase "a run whose Work Unit changes while it works ends without writing" bindingChanges
    , testCase "a repository replaced by a clone sharing its commits, before the write or before acceptance, is never written to" replacedRepository
    , testCase "the first write: a repository replaced before the first Start, or a branch of Lockstep's name it did not make, is never written or taken over" firstWrite
    , testCase "a protected test beneath a basis link is refused before anything is written; what one check leaves does not reach the next, but what it declares does" treeAndLeftovers
    , testCase "while a run works, its project's settings, its Work Unit and its prerequisites cannot change; the name can" guardedChanges
    , testCase "simultaneous Starts in two projects and a Start racing a folder change: one wins, never both; an answered run waits while another has the only place" startRaces
    , testCase "after a restart an interrupted run waits for a person and resumes; an interrupted acceptance is finished from the branch" recovery
    , testCase "after a restart a running Engineer goes on by itself from where it was, and no verifier slot stays held" restartContinues
    , testCase "the service stops while an invocation really runs: once it starts again, the invocation is cancelled through the provider, its processes end, and the run waits for a person" liveInterruption
    , testCase "cancelling one of two invocations at once ends every process of it and none of the other's" invocationsApart
    , testCase "a receipt that does not say every process ended, or cannot be read, keeps the invocation quarantined and its usage unknown" receiptsAreProof
    , testCase "a project whose commands run a program its VM lacks asks a person before any model call; the Planner is told what the VMs have" readinessCheck
    , testCase "PR7 review N3b: a first toolchain unit records its pins with no test-first red; the next unit's tests run in containers only through a protected runner, red then green; a check running the tests in the candidate's image is refused" containerFirstUse
    , testCase "through the pages: Start, the live run, Pause and the answer that resumes it, the evidence, the artifact, correcting and accepting" throughThePages
    , testCase "a decision about a result that is no longer current is refused; correcting a prerequisite reopens what was accepted on top of it, which is then revalidated without a model call" decisions
    , testCase "an adopted repository is only read until its owner allows writes; then only Lockstep's branch changes, and revoking stops the Engineer again" adoptedWrites
    , testCase "B1: a claim proposed before a Pause or a Stop is refused once its folder answer comes: no run, no Git write, no model call" staleClaims
    , testCase "Cancel waiting for a writer and concurrent Stop both commit before another claim" cancelAndStop
    , testCase "Stop fences old controls and queued continuations through restart without taking waiting questions" stoppedContinuations
    , testCase "B1: a priority move half done when a Stop commits never undoes the Stop" priorityVersusStop
    , testCase "B1: a cancel made during the last allowed check stands when the check then fails" cancelThenLateFailure
    , testCase "B1: two claims race for the only place: the higher-priority Engineer's wins, whichever was proposed first" priorityClaims
    , testCase "B1: cancelling work and accepting its result: whichever comes first wins, and the other is refused" cancelVersusAcceptance
    , testCase "B2: a Reviewer settled after its verifier slot was given to another lease settles with the provider alone; the new lease's VM, check and outputs are untouched" slotReuse
    , testCase "B2: with the real launcher, from empty state: a slot's first lease, a second slot and a VM reserved before a restart are confirmed stopped" launcherFirstUse
    , testCase "B3: a run keeps the size it was claimed with; a VM is reserved until its stop is confirmed; slots in use and settings edits are counted at the claim; an unmeasured host refuses" heldCapacity
    , testCase "B3: a continuation is admitted at the size it goes on with, not its Engineer's new one" continuationCapacity
    , testCase "B4: revalidation keeps only unchanged obligations, and a correction reopens what was accepted after it without a declared edge" revalidationObligations
    , testCase "B4: a correction that changes an earlier result's files reopens it, whenever it was accepted, and holds its dependents" earlierResultReopened
    , testCase "B4: what depends on a reopened earlier result is reopened with it, and nothing starts on the chain until it is valid" reopenedChainHeld
    , testCase "B4: a revalidation whose Contract was revised goes on, on a moved head, against that revision, never the older accepted one" revisedRevalidationContinued
    , testCase "B5: the account's allowance is reserved under its lock; partial usage is recorded; a renewal counts what still runs" allowanceReservation
    , testCase "B5: limits from competing runs hold the account until its person releases it" holdAfterLimits
    , testCase "B5: settlement, its usage and a fourth limit's hold wait for the account's lock and are recorded together" settlementUnderAccountLock
    , testCase "B5: an allowance set while an uncapped call runs: no other call is admitted until that call's usage is counted" capSetWhileRunning
    , testCase "B5: while an invocation's end is not confirmed, other active runs still verify but send nothing" uncertaintyGate
    , testCase "R4: the Engineer answers a conversation from the project's commit, read-only, with no run; its proposals are recorded only by the person; a reply is cancelled and sent again" talksAndRecords
    , testCase "Phase C review: reply admission lets engineering publish a shared provider hold" replyProviderHold
    , testCase "Phase C review: multipart queue and routing stay frozen through settlement" frozenPlan
    , testCase "Phase C review: convert a long indexed reply, assemble five phases and reject missing or conflicting parts" convertedPlan
    , testCase "Phase C review: Approve and start requires retained Backlog closure" retainedFoundation
    , testCase "Phase C review: scoped graph, manual links, prior kinds and stale approval" graphReview
    , testCase "requirements capture at the limit can be approved unchanged" (captureAtLimit "")
    , testCase "requirements capture trims an existing draft before checking the limit" (captureAtLimit "Existing")
    , testCase "requirements capture one character over preserves the full reply for conversion" captureOverflow
    , testCase "An oversized discussion keeps its full reply and converts from a legacy failure" oversizedDiscussion
    , testCase "Phase C review: real proposal and plan bounds" planBounds
    , testCase "Phase D cross-thread plans and unsaved requirements survive dock actions" crossThreadPlans
    , testCase "Phase D workspace journey stages a reviewed chain, starts its first unit and stops" workspaceJourney
    , testCase "42 linked units stage together from one guided plan" completePlan
    , testCase "R4: a plan proposed from the approved requirements is queued only on approval, with its prerequisites; a revision amends the linked units without duplicating them" plansIntoTheQueue
    , testCase "R4: the Inbox answers a question bound to its moment, keeps each person's read state, and records the answer" inboxAnswers
    , testCase "R4: a remote repository is cloned only from a public HTTPS address; a clone that fails leaves its folder empty and says why" cloneIntake
    , testCase "R4: Approve & start puts the plan's work in Ready and the one scheduler starts its first unit" approveAndStart
    , testCase "an unindexed capture prevents replay of its reply after upgrade" legacyCapture
    , testCase "the Work Units a reply proposed are added to Ready and started in one step, in the reply's order" addsAndStartsFromTheConversation
    , testCase "R4: a reply in progress when the service restarts is interrupted, never resent by itself; the thread is kept" conversationRestart
    , testCase "R4: an adopted folder without Git is reviewed before anything is written; version control starts only as allowed, with what was reviewed" nonGitAdoption
    , testCase "R4 B1: a late plan never replaces a draft changed after it was asked for; a plan from revised requirements is approved only once confirmed against the revision shown" delayedProposal
    , testCase "R4 B1: work keeps the plan revision it was approved under; a revision approved while a unit runs amends only waiting units, whose later claims bind it" plansGovernTheirWork
    , testCase "R4 B2: a cancel while an answer or a plan settles, or while the provider refuses, ends the reply; nothing of it is used and its usage is kept" replyPublication
    , testCase "R4 B2: a service stop between a plan's settlement and its publication interrupts it; no draft is made" publicationInterrupted
    , testCase "Pause all wins blocked Planner admission and holds queued Bard work" pauseAdmission
    , testCase "R4 B2: a send racing a retry takes one; a pause during admission still allows the reply" conversationRaces
    , testCase "R4 B3: a conversation reads only the authorized repository: a replacement, even with the same objects, is refused; another project's run goes on" conversationReadGuard
    , testCase "R4 B3: a reply waiting while its repository's setup fails is refused, with no read and no model call" failedSetupRefusesReads
    , testCase "R4 B3: a result's review reads exactly the reviewed commit and is told so" reviewReadsItsCommit
    , testCase "R4 B5: a review entry is open only for the unit's latest result, through correction and revalidation; counts and read state follow" reviewNoticesFollowTheResult
    , testCase "R4 B5: a question's entry is answered only by its own moment; duplicates, superseded entries and unknown-usage consent are recorded exactly" questionReceipts
    , testCase "R4: an existing repository takes direct work on Lockstep's branch, and a conversation reads the accepted result" existingProjectWork
    , testCase "R4 B2: a reply sent again by itself keeps one allowance across attempts; used up or unknown, it is not resent; Send again starts anew" replyAllowanceAcrossAttempts
    , testCase "R4 B2: a reply's admission takes the folders' lock first: a folder change committed meanwhile holds it" admissionAfterFolderChange
    , testCase "R4 B3: a Git directory replaced after the launcher answered is never confirmed by that answer" confirmationAfterTheAnswer
    , testCase "R4 B3: a repository swapped in between a tool's authorization and its read is not answered from" readCheckedBeforeAnswer
    , testCase "R4 B4: a clone's checkout through setup and Try again: a diverged index is refused and left; restored, files as committed, no filter run" cloneCheckoutThroughSetup
    , testCase "R5: results are accepted together or not at all; the Bard briefs from what was recorded up to its boundary, and a check-in moves only to it" togetherAndBriefed
    , testCase "R5: each project's work goes to its configured account's runtime; one account resting holds only its own work; a fallback is explicit; an edit or a disconnection moves nothing" accountsApart
    , testCase "R5: metered spending needs a daily limit, carries its bound, counts what it cost, and stops at an unknown cost until authorized again" meteredAuthority
    , testCase "R5 review B1: a new account sends nothing until its method is confirmed; another method is held for a person; credentials change only while nothing runs on it" signInAuthority
    , testCase "R5 review B2: the Bard's admission waits for a folder publication, its admitted call is never settled by the idle loop, and it keeps to what it reserved" bardShared
    , testCase "Phase B review: account-local device login, clipboard, replacement, expiry and Claude code in Chromium" signInBrowser
    , testCase "Phase B review: stdio service and guest executor authority" bridgeAuthority
    , testCase "Phase B review: interrupted integration receipt is published once before guest settlement" (interruptedIncident False)
    , testCase "Phase B review: late interrupted integration receipt is consumed despite an earlier unsettled transition" (interruptedIncident True)
    , testCase "Phase B review: account incident holds 41 Ready units across restart, recovery and Stop" incidentQueue
    , testCase "Phase B review: saved Engineer defaults, explicit review and read-only Planner proposal" savedRouting
    , testCase "R5 review B2: Codex usage is final only when every turn reported it validly; otherwise the answer is unused and the account waits, while another account's work goes on" codexUsageHonest
    , testCase "R5 review B3: a reply, a plan and a briefing follow the same fallback policy as a run; explicit Off, an invalid fallback or an explicit incompatible model makes it wait, saying why" fallbackEverywhere
    , testCase "R5 review B5: a briefing gives whole events that fit and covers only those, says what it left out, never covers a late commit; first check-ins at once, failed and cancelled briefings, and all projects with per-project checkpoints and sources; a briefing saved before covers were kept is readable but never checked in" bardBoundaries
    , testCase "R5 review 2 B1: through Settings, a check from before a sign-out never lifts its gate, nothing is admitted while it runs, a new sign-in ends it first, and a code goes only to the sign-in the page named" authChangeIdentity
    , testCase "R5 review 3 B1: a sign-in change's authority is committed before it is handed over; interrupted before or after publication, it survives a restart, holds the account, is never published late, and only its confirmed end or abandonment lets a check lift the gate" authHandoffDurable
    , testCase "R5 review 2 B2: a refusal before the CLI started is known to have used and cost nothing when settled after a stop; one that started stays unknown" recoveredRefusal
    , testCase "R5 review 2 B2: a metered invocation that reports costing more than its bound is not used, and holds its account until spending is authorized again, for a run and a briefing alike; another account's work goes on" costOverrunHeld
    , testCase "R5 review B4: marks and feedback bind the exact result and file shown; a delivery is offered (again) only while its result is current and accepted, and its receipt is the person's word" reviewBoundAndDelivered
    ]

-- Harness ----------------------------------------------------------------------------------

data Setup
  = Setup
  { setupService :: Service
  , setupFixture :: Fixture
  , setupCookie :: BS.ByteString
  , setupFoldersHeld :: MVar Bool
  {- ^ whether the launcher's answers about folders are held back; the
  watcher holds it while it answers, so a test that holds the answers waits
  for one already being given (R5 review: the R4 B3 interleaving)
  -}
  , setupMeasuring :: IORef Bool
  }

withEngine :: (Setup -> Assertion) -> Assertion
withEngine = withMachinery id

withMachinery :: (M.Machinery -> M.Machinery) -> (Setup -> Assertion) -> Assertion
withMachinery adjust action =
  withSystemTempDirectory "lockstep-vms" $ \root -> do
    -- The role accounts must reach their workspaces through it, as through /srv/lockstep in a VM.
    setFileMode root 0o755
    fixture <- newFixture (root <> "/vms")
    held <- newMVar False
    measuring <- newIORef True
    withServiceUsing (const (pure (adjust (fixtureMachinery fixture)))) $ \service ->
      {- The launcher's watcher, as ./lockstep runs it: each new request about
      the folders is answered (unless the test holds the answers back), and
      this computer is measured (unless the test stops that). -}
      withAsync (forever (watch service held measuring)) $ \_ -> do
        cookie <- openSession service
        action (Setup service fixture cookie held measuring)
 where
  watch service held measuring = do
    measures <- readIORef measuring
    when measures (measureHost service)
    withMVar held $ \holding ->
      unless holding (void (tryAny (applyFolders service)))
    threadDelay 300000

{- | From now on the launcher's answers about folders are held back (False:
answered again). Holding them waits for an answer already being given to be
finished: once this returns, no answer is given until they are released.
-}
holdFolderAnswers :: Setup -> Bool -> IO ()
holdFolderAnswers setup holding =
  modifyMVar_ (setupFoldersHeld setup) (const (pure holding))

-- | The answer about the project's folder its repository waits for now (a new one once a claim asks again).
awaiting :: Setup -> ProjectId -> IO Repository.MountGeneration
awaiting setup project =
  Repository.repositoryAwaits . DB.entity . viewRepository <$> loadView (setupService setup) project

-- | A new project with a ready repository, and its folder.
readyProject :: Setup -> String -> IO (ProjectId, FilePath)
readyProject setup name =
  readyProjectWith setup name []

-- | 'readyProject' with more setup fields (the project's build and test commands).
readyProjectWith :: Setup -> String -> [(String, String)] -> IO (ProjectId, FilePath)
readyProjectWith setup name extra = do
  let
    service = setupService setup
    location = serviceHome service <> "/" <> name
  project <- createProject service (setupCookie setup) ([("name", name), ("kind", "new"), ("repository", "create"), ("location", location)] <> extra)
  state <- waitForSetup service project
  case state of
    Repository.SetupReady -> pure (project, location)
    Repository.SetupFailed reason -> assertFailure ("the repository is not ready: " <> T.unpack reason)
    other -> assertFailure ("the repository is " <> describeSetup other)

-- | That the repository's setup finished ready; otherwise why not.
assertReady :: String -> Repository.SetupState -> Assertion
assertReady what state =
  case state of
    Repository.SetupReady -> pure ()
    Repository.SetupFailed reason -> assertFailure (what <> ": it failed: " <> T.unpack reason)
    other -> assertFailure (what <> ": it is " <> describeSetup other)

addUnit :: Setup -> ProjectId -> String -> IO WorkUnitId
addUnit setup project title = do
  _ <- post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/work") [("title", title), ("column", "ready")]
  unitNamed (setupService setup) project title

orville :: Setup -> O.Orville a -> IO a
orville setup =
  O.runOrville (servicePool (setupService setup))

owner :: Setup -> IO Owner
owner setup =
  orville setup findOwner >>= maybe (assertFailure "no owner") pure

start :: Setup -> ProjectId -> WorkUnitId -> IO (Either T.Text RunId)
start setup project unit = do
  o <- owner setup
  orville setup $
    startRun (serviceState (setupService setup)) (fromVmAllocation defaultAllocation) Manual (DB.entityKey (ownerHuman o)) (DB.entityKey (ownerWorkspace o)) project unit

started :: Setup -> ProjectId -> WorkUnitId -> IO RunId
started setup project unit =
  start setup project unit >>= either (assertFailure . ("the run did not start: " <>) . T.unpack) pure

-- | Moves the unit to the top of Ready, as its person would before starting it.
toTopOfReady :: Setup -> WorkUnitId -> Assertion
toTopOfReady setup unit = do
  found <- orville setup (O.findEntity DB.workUnitTable unit) >>= maybe (assertFailure "no such Work Unit") (pure . DB.entity)
  project <- orville setup (O.findEntity DB.projectTable (WorkUnit.workUnitProjectId found)) >>= maybe (assertFailure "no such project") (pure . DB.entity)
  moved <- orville setup (moveUnit unit (WorkUnit.workUnitRevision found) (Project.projectQueueRevision project) Ready 0)
  case moved of
    Applied -> pure ()
    Stale -> assertFailure "the move was stale"
    Refused reason -> assertFailure ("the move was refused: " <> T.unpack reason)
    Missing -> assertFailure "the Work Unit is missing"

-- | Starts the run once admission allows it (the launcher's answer about a changed folder may still be coming), waiting up to 10 s.
startedWhenAdmitted :: Setup -> ProjectId -> WorkUnitId -> IO RunId
startedWhenAdmitted setup project unit =
  go (100 :: Int)
 where
  go remaining = do
    result <- start setup project unit
    case result of
      Right key -> pure key
      Left reason
        | remaining <= 0 -> assertFailure ("the run did not start: " <> T.unpack reason)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | Whether the run was refused because Lockstep may only read the repository.
refusedReadOnly :: Either T.Text RunId -> Bool
refusedReadOnly =
  either ("may only read" `T.isInfixOf`) (const False)

-- | Whether the refusal is the installation's limit of Engineers working at once.
refusedForSlot :: Either T.Text a -> Bool
refusedForSlot =
  either ("Waiting for an Engineer slot" `T.isInfixOf`) (const False)

-- | From now on this many Engineers may work at once.
engineersAtOnce :: Setup -> Int32 -> IO ()
engineersAtOnce setup n =
  orville setup (saveInstallationLimit (\l -> l {S.limitEngineers = n}))

-- | The person starts the project's Engineer, from its page.
controlFields :: Setup -> ProjectId -> IO [(String, String)]
controlFields setup project = do
  revision <- intentOf setup project
  pure [("revision", show revision)]

intentOf :: Setup -> ProjectId -> IO Int32
intentOf setup project = do
  current <- orville setup (engineerOf project)
  maybe (assertFailure "missing Engineer") (pure . Engineer.engineerIntentRevision . DB.entity) current

startsEngineer :: Setup -> ProjectId -> Assertion
startsEngineer setup project = do
  begun <- post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/engineering/start") =<< controlFields setup project
  assertEqual "Start is answered with the Overview" 303 (replyStatus begun)

-- | The unit's runs, oldest first.
runsOf :: Setup -> WorkUnitId -> IO [DB.Entity E.Run]
runsOf setup unit =
  orville setup (O.findEntitiesBy DB.runTable (O.where_ (O.fieldEquals DB.runUnitField unit) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))

-- | The person accepts the result, as from its review page.
accepts :: Setup -> WorkUnitId -> Decided -> IO (Either T.Text ())
accepts setup unit decided = do
  o <- owner setup
  orville setup (acceptWork (DB.entityKey (ownerHuman o)) unit decided)

-- | The person asks for a correction of the result.
corrects :: Setup -> WorkUnitId -> Decided -> T.Text -> IO (Either T.Text ())
corrects setup unit decided correction = do
  o <- owner setup
  orville setup (correctWork (DB.entityKey (ownerHuman o)) unit decided correction)

resumeWith :: Setup -> RunId -> T.Text -> IO (Either T.Text ())
resumeWith setup key answer =
  resumeConsenting setup key answer KeepUsageGate

resumeConsenting :: Setup -> RunId -> T.Text -> UsageConsent -> IO (Either T.Text ())
resumeConsenting setup key answer consent = do
  o <- owner setup
  -- Answered from a page that shows the question as it is now.
  found <- orville setup (O.findEntity DB.runTable key)
  case found of
    Nothing -> pure (Left "no such run")
    Just r -> do
      revision <- intentOf setup (E.runProjectId (DB.entity r))
      orville setup (resumeRun (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)) key revision (E.runStageSince (DB.entity r)) answer consent)

{- | Resumes the run, trying again for up to 10 s while the folder's answer is
still coming (as a person told to wait a moment would).
-}
resume :: Setup -> RunId -> T.Text -> Assertion
resume setup key answer =
  resuming setup key answer KeepUsageGate

-- | 'resume', the person authorizing a new allowance although some of the run's usage is unknown.
resumeAuthorized :: Setup -> RunId -> T.Text -> Assertion
resumeAuthorized setup key answer =
  resuming setup key answer AuthorizeDespiteUnknown

resuming :: Setup -> RunId -> T.Text -> UsageConsent -> Assertion
resuming setup key answer consent =
  go (100 :: Int)
 where
  go remaining = do
    result <- resumeConsenting setup key answer consent
    case result of
      Right () -> pure ()
      Left reason
        | "Wait a moment" `T.isInfixOf` reason && remaining > 0 -> threadDelay 100000 >> go (remaining - 1)
        | otherwise -> assertFailure ("the run did not resume: " <> T.unpack reason)

runOf :: Setup -> RunId -> IO E.Run
runOf setup key =
  orville setup (O.findEntity DB.runTable key) >>= maybe (assertFailure "the run is gone") (pure . DB.entity)

-- | Waits (up to 60 s) for the run to reach the stage; fails at once if it ends in another.
reaches :: Setup -> RunId -> Stage -> IO E.Run
reaches setup key stage =
  go (600 :: Int)
 where
  go remaining = do
    run <- runOf setup key
    let
      now = E.runStage run
      ended = now `L.elem` [Accepted, Attention, Stopped, Failed]
    case () of
      _
        | now == stage -> pure run
        | ended -> assertFailure ("the run reached " <> T.unpack (stageText now) <> " instead of " <> T.unpack (stageText stage) <> ": " <> T.unpack (E.runMessage run) <> "\nIts last feedback: " <> T.unpack (E.runFeedback run))
        | remaining <= 0 -> assertFailure ("the run is still " <> T.unpack (stageText now))
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | Waits (up to 10 s) for the condition.
until' :: String -> IO Bool -> Assertion
until' =
  untilWithin 10

-- | Waits (up to this many seconds) for the condition.
untilWithin :: Int -> String -> IO Bool -> Assertion
untilWithin seconds description =
  untilWithinShowing seconds description (pure "")

-- | As 'untilWithin'; on a timeout, what the state is then is reported too.
untilWithinShowing :: Int -> String -> IO String -> IO Bool -> Assertion
untilWithinShowing seconds description state check =
  go (seconds * 10)
 where
  go remaining = do
    ok <- check
    case () of
      _
        | ok -> pure ()
        | remaining <= 0 -> state >>= \now -> assertFailure ("timed out waiting for: " <> description <> now)
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

columnOf :: Setup -> WorkUnitId -> IO Column
columnOf setup unit =
  orville setup (O.findEntity DB.workUnitTable unit) >>= maybe (assertFailure "the unit is gone") (pure . WorkUnit.workUnitColumn . DB.entity)

developmentHead :: FilePath -> IO T.Text
developmentHead path =
  git path ["rev-parse", "refs/heads/lockstep/development"]

-- | The owner's side of the repository: HEAD, its branch, the status and every ref but Lockstep's.
checkout :: FilePath -> IO [T.Text]
checkout path = do
  headCommit <- git path ["rev-parse", "HEAD"]
  branch <- git path ["symbolic-ref", "HEAD"]
  status <- git path ["status", "--porcelain=v1", "--untracked-files=all"]
  refs <- git path ["for-each-ref", "--format=%(refname) %(objectname)"]
  pure ([headCommit, branch, status] <> L.filter (not . T.isPrefixOf "refs/heads/lockstep/") (T.lines refs))

{- | A Contract with one check (bash) that must fail before the work, one
protected test file, and the files the Implementer may change.
-}
simpleContract :: T.Text -> T.Text -> T.Text -> [T.Text] -> Step
simpleContract name command testFile scope =
  answering (contractJson (contract [(name, command)] [(testFile, "# protected test of " <> name <> "\n")] scope))

candidate :: [(FilePath, T.Text)] -> Step
candidate files =
  writing files (implementerJson "candidate" "")

accept :: Step
accept =
  answering (reviewJson "accept" [])

-- | Records whether each path exists in the role's workspace, then takes the step.
seeing :: IORef [(FilePath, Bool)] -> [FilePath] -> Step -> Step
seeing seen paths next directory cancel = do
  for_ paths $ \p -> do
    present <- doesFileExist (directory <> "/" <> p)
    atomicModifyIORef' seen (\s -> (s <> [(p, present)], ()))
  next directory cancel

-- | Runs the action as the role works (as a person would act meanwhile), then takes the step.
meanwhile :: IO () -> Step -> Step
meanwhile action next directory cancel =
  action >> next directory cancel

checksOf :: Setup -> RunId -> IO [E.CheckResult]
checksOf setup key =
  fmap DB.entity <$> orville setup (O.findEntitiesBy DB.checkResultTable (O.where_ (O.fieldEquals DB.checkRunField key)))

contractsOf :: Setup -> RunId -> IO [E.ContractRevision]
contractsOf setup key =
  L.sortOn E.contractRevision . fmap DB.entity <$> orville setup (O.findEntitiesBy DB.contractTable (O.where_ (O.fieldEquals DB.contractRunField key)))

-- | What a decision form posts: the run and the result revision the page showed.
decision :: RunId -> CommitId -> [(String, String)]
decision key result =
  [("run", T.unpack (identityText key)), ("result", T.unpack (commitIdText result))]

acceptedOf :: E.Run -> IO CommitId
acceptedOf run =
  maybe (assertFailure "the run accepted nothing") pure (E.runAccepted run)

-- Cases -------------------------------------------------------------------------------------

twoUnits :: Assertion
twoUnits =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Cumulative"
    first <- addUnit setup project "Greeting"
    second <- addUnit setup project "Farewell"
    before <- checkout path
    script
      (setupFixture setup)
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello && test -f tests/greeting.sh" "tests/greeting.sh" ["hello.txt"])
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    one <- started setup project first
    accepted <- reaches setup one Accepted
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun one)))
    assertEqual
      "the Reviewer is recorded with the attempt it reviewed"
      [(Planner, 0), (Implementer, 1), (Reviewer, 1)]
      (L.sortOn (fromEnum . fst) (fmap ((\i -> (E.invocationRole i, E.invocationAttempt i)) . DB.entity) invocations))
    tip <- developmentHead path
    assertEqual "the development branch holds the accepted candidate" (fmap commitIdText (E.runAccepted accepted)) (Just tip)
    shown <- git path ["show", "refs/heads/lockstep/development:hello.txt"]
    assertEqual "the candidate's file is committed" "hello" shown
    protected <- git path ["show", "refs/heads/lockstep/development:tests/greeting.sh"]
    assertBool "the protected test is committed" ("protected test" `T.isInfixOf` protected)
    assertEqual "the Work Unit waits for the person" InReview =<< columnOf setup first
    firstChecks <- checksOf setup one
    assertEqual
      "the behavior check failed before the work, then passed on the candidate"
      [(E.CheckFailedFirst, 0), (E.CheckPassed, 1)]
      (L.sortOn snd [(E.checkOutcome c, E.checkAttempt c) | c <- firstChecks])
    -- The second unit builds on the first: its Planner sees the first's accepted file, its check needs it.
    seen <- newIORef []
    script
      (setupFixture setup)
      [ (Planner, seeing seen ["hello.txt", "tests/greeting.sh"] (simpleContract "farewell" "test -f hello.txt && test \"$(cat bye.txt)\" = bye" "tests/farewell.sh" ["bye.txt"]))
      , (Implementer, candidate [("bye.txt", "bye")])
      , (Reviewer, accept)
      ]
    two <- started setup project second
    secondRun <- reaches setup two Accepted
    assertEqual "the second Planner saw what the first unit added" [("hello.txt", True), ("tests/greeting.sh", True)] =<< readIORef seen
    assertEqual "the second run started from the first's result" (Just (E.runBasis secondRun)) (E.runAccepted accepted)
    parent <- git path ["rev-parse", "refs/heads/lockstep/development^"]
    assertEqual "the second result's parent is the first" tip parent
    after <- checkout path
    assertEqual "the owner's HEAD, branch, status and refs are untouched" before after
    verifiers <- readIORef (fixtureVerifiers (setupFixture setup))
    assertEqual "each test-first run and each candidate had a fresh verifier" 4 verifiers
    tools <- readIORef (fixtureTools (setupFixture setup))
    assertBool "the Planner and the Reviewer may only read" (L.all ((== ["read", "list", "search"]) . snd) (L.filter ((/= Implementer) . fst) tools))
    assertBool "the Implementer may write" (L.all (("write" `L.elem`) . snd) (L.filter ((== Implementer) . fst) tools))
    result <- acceptedOf accepted
    done <- accepts setup first (Decided one result)
    assertEqual "the person accepts the first" (Right ()) done
    assertEqual "accepted work is Done" Done =<< columnOf setup first

mixedVerdicts :: Bool -> Assertion
mixedVerdicts outageFirst =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Mixed"
    unit <- addUnit setup project "Answer"
    let
      outage = ("registry", "if grep -q 41 answer.txt; then echo 'Unexpected response 403 for http://mirror.invalid/package/x' >&2; exit 1; fi")
      wrong = ("answer", "grep -q 42 answer.txt || { echo 'Expected: connection refused'; exit 1; }")
      commands = if outageFirst then [outage, wrong] else [wrong, outage]
      fixture = setupFixture setup
    script
      fixture
      [ (Planner, answering (contractJson (contract commands [] ["answer.txt"])))
      , (Implementer, candidate [("answer.txt", "41")])
      , (Implementer, candidate [("answer.txt", "42")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    result <- reaches setup key Accepted
    assertEqual "one charge per candidate" 2 (E.runAttempts result)
    assertEqual "no verifier retry" 2 =<< readIORef (fixtureVerifiers fixture)
    checks <- checksOf setup key
    assertEqual "both receipts retained" [("answer", E.CheckFailed), ("registry", E.CheckError)] (L.sortOn fst [(E.checkName c, E.checkOutcome c) | c <- checks, E.checkAttempt c == 1])
    prompts <- promptsTo fixture Implementer
    case prompts of
      [_, feedback] -> assertBool "both diagnostics delivered" (T.isInfixOf "Expected: connection refused" feedback && T.isInfixOf "Unexpected response 403" feedback)
      _ -> assertFailure "expected exactly one correction"

confirmedTampering :: Assertion
confirmedTampering = do
  first <- newIORef True
  let
    inspect machinery place = do
      changed <- atomicModifyIORef' first (\pending -> (False, pending))
      if changed then pure (Right ["answer.txt"]) else M.intactIn machinery place
  withMachinery (\m -> m {M.intactIn = inspect m}) $ \setup -> do
    (project, _) <- readyProject setup "Tampering"
    unit <- addUnit setup project "Answer"
    let
      fixture = setupFixture setup
    script
      fixture
      [ (Planner, answering (contractJson (contract [("answer", "test -f answer.txt")] [] ["answer.txt"])))
      , (Implementer, candidate [("answer.txt", "41")])
      , (Implementer, candidate [("answer.txt", "42")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    result <- reaches setup key Accepted
    assertEqual "tampering charged once" 2 (E.runAttempts result)
    assertEqual "no verifier retry" 2 =<< readIORef (fixtureVerifiers fixture)
    prompts <- promptsTo fixture Implementer
    assertBool "tampering reported for correction" (L.any (T.isInfixOf "changed the candidate's own files") prompts)

unavailableVerifier :: Bool -> Assertion
unavailableVerifier cleanup = do
  first <- newIORef True
  let
    interrupt action = do
      unavailable <- atomicModifyIORef' first (\pending -> (False, pending))
      if unavailable then pure (Left "verifier disconnected") else action
    adjust machinery
      | cleanup = machinery {M.cleanIn = \place keep -> interrupt (M.cleanIn machinery place keep)}
      | otherwise = machinery {M.intactIn = interrupt . M.intactIn machinery}
  withMachinery adjust $ \setup -> do
    (project, _) <- readyProject setup "Unavailable"
    unit <- addUnit setup project "Answer"
    let
      fixture = setupFixture setup
      commands = [("exists", "test -f answer.txt"), ("answer", "grep -q 42 answer.txt")]
    script
      fixture
      [ (Planner, answering (contractJson (contract commands [] ["answer.txt"])))
      , (Implementer, candidate [("answer.txt", "42")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    result <- reaches setup key Accepted
    assertEqual "fresh verifier" 2 =<< readIORef (fixtureVerifiers fixture)
    assertEqual "one implementation" 1 . L.length =<< promptsTo fixture Implementer
    assertEqual "only the successful verification charged" 1 (E.runAttempts result)
    checks <- checksOf setup key
    assertEqual "stopped before the second check and restarted" ["answer", "exists", "exists"] (L.sort (fmap E.checkName checks))
    assertBool "same candidate throughout" (L.all (\c -> E.checkAttempt c == 1 && Just (E.checkCandidate c) == E.runCandidate result) checks)

-- Exercise Make's actual exit status and stderr without relying on a network.
wrappedOutage :: Assertion
wrappedOutage =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Wrapped"
    unit <- addUnit setup project "Dependencies"
    let
      fixture = setupFixture setup
      diagnostic = "curl: (7) Failed to connect to 127.0.0.1 port 33027 after 0 ms: Could not connect to server"
      recipe = "deps:\n\t@echo '" <> diagnostic <> "' >&2; exit 7\n"
    script
      fixture
      [ (Planner, answering (contractJson (contract [("dependencies", "make deps")] [] ["Makefile"])))
      , (Implementer, candidate [("Makefile", recipe)])
      ]
    key <- started setup project unit
    result <- reaches setup key Attention
    checks <- checksOf setup key
    assertEqual "three verification executions" 3 (L.length checks)
    assertEqual "three fresh leases" 3 =<< readIORef (fixtureVerifiers fixture)
    assertEqual "one implementation" 1 . L.length =<< promptsTo fixture Implementer
    assertEqual "no attempt charged" 0 (E.runAttempts result)
    assertEqual "resume verification" (Just Verifying) (E.runResumeStage result)
    assertBool "curl diagnostic retained" (diagnostic `T.isInfixOf` E.runMessage result)
    for_ checks $ \receipt -> do
      assertEqual "same candidate" (E.runCandidate result) (Just (E.checkCandidate receipt))
      assertEqual "Make exited 2" (Just 2) (E.checkExit receipt)
      assertEqual "transport failure" E.CheckError (E.checkOutcome receipt)
      assertBool "Make propagated curl exit 7" ("] Error 7" `T.isInfixOf` E.checkStderr receipt)

-- The external marker models a registry recovering between clean verifiers.
registryFailure :: Bool -> Assertion
registryFailure persistent =
  withSystemTempDirectory "registry" $ \registry -> do
    setFileMode registry 0o777
    withEngine $ \setup -> do
      (project, _) <- readyProject setup "Registry"
      unit <- addUnit setup project "Answer"
      let
        response = "Unexpected response 403 for http://mirror.invalid/package/data-fix-0.3.4.tar.gz"
        outage = if persistent then "test -f answer.txt" else "test -f answer.txt && mkdir " <> T.pack registry <> "/first"
        command = "if " <> outage <> "; then echo '" <> response <> "' >&2; exit 1; fi; test \"$(cat answer.txt)\" = 42"
      script (setupFixture setup) $
        [ (Planner, simpleContract "answer" command "tests/answer.sh" ["answer.txt"])
        , (Implementer, candidate [("answer.txt", "42")])
        ]
          <> [(Reviewer, accept) | not persistent]
      key <- started setup project unit
      result <- reaches setup key (if persistent then Attention else Accepted)
      checks <- L.filter ((> 0) . E.checkAttempt) <$> checksOf setup key
      assertEqual "the failed operations are retained" (if persistent then 3 else 2) (L.length checks)
      assertEqual "only one implementation" 1 . L.length =<< promptsTo (setupFixture setup) Implementer
      assertEqual "only a conclusive verification charges the candidate" (if persistent then 0 else 1) (E.runAttempts result)
      assertBool "same input throughout" (L.all (\check -> Just (E.checkCandidate check) == E.runCandidate result) checks)
      when persistent $ do
        assertEqual "resumes verification" (Just Verifying) (E.runResumeStage result)
        assertBool "diagnostic is prominent" (response `T.isInfixOf` T.take 300 (E.runMessage result))
        assertBool "the provider charges remain" (E.runTokens result > 0)
        grant <- orville setup . mintLaunchGrant =<< owner setup
        shot <- planningShot "mirror-failure"
        question <- planningShot "verification-retry"
        let
          open label path = Browser.step "open" [Browser.str "label" label, Browser.str "url" ("http://127.0.0.1:" <> show (servicePort (setupService setup)) <> path)]
          waitFor label expression = Browser.step "wait_for" [Browser.str "label" label, Browser.str "expression" expression]
        void $
          Browser.drive
            [ Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1000 :: Int)]
            , open "session" ("/session/new#" <> T.unpack grant)
            , waitFor "session ready" "location.hash === ''"
            , open "evidence" (projectPath project <> "/runs/" <> T.unpack (identityText key) <> "#evidence")
            , waitFor "failure" "document.body.innerText.includes('No implementation attempt charged')"
            , shot
            , open "question" (projectPath project <> "#questions")
            , waitFor "retry" "document.body.innerText.includes('Resume retries verification')"
            , question
            ]

retries :: Assertion
retries =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Retries"
    unit <- addUnit setup project "Answer"
    let
      check = "test -f answer.txt || { echo 'answer missing'; exit 1; }; test \"$(cat answer.txt)\" = 42"
      plan = (contract [("answer", check)] [("tests/answer.sh", "# protected test of answer\n")] ["answer.txt", "NOTES"]) {specFailsWith = Just "answer missing"}
    script
      (setupFixture setup)
      [ (Planner, unreadableAnswer)
      , (Planner, answering (contractJson plan))
      , -- 1: the check fails in the verifier
        (Implementer, candidate [("answer.txt", "41")])
      , -- 2: changes the protected test
        (Implementer, candidate [("answer.txt", "42"), ("tests/answer.sh", "exit 0\n")])
      , -- 3: right, but the review asks for changes; no attempt is left
        (Implementer, candidate [("tests/answer.sh", "# protected test of answer\n"), ("answer.txt", "42")])
      , (Reviewer, answering (reviewJson "accept" ["the answer needs a comment"]))
      , -- after the person resumes: a file outside the scope, then right
        (Implementer, candidate [("answer.txt", "42"), ("elsewhere.txt", "not asked for")])
      , (Implementer, implementerAfterScope)
      , (Reviewer, unreadableAnswer)
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    assertBool ("a person is asked after the last attempt: " <> T.unpack (E.runMessage waiting)) ("every attempt allowed" `T.isInfixOf` E.runMessage waiting)
    assertEqual "the Work Unit needs attention" NeedsAttention =<< columnOf setup unit
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "the Planner is told its answer could not be used" (L.any ("could not be used" `T.isInfixOf`) (L.drop 1 planner))
    implementer <- promptsTo (setupFixture setup) Implementer
    case implementer of
      [_, afterChecks, afterProtected] -> do
        assertBool "attempt 2 is told the checks failed, with the exit status" ("Independent verification failed" `T.isInfixOf` afterChecks && "exit status 1" `T.isInfixOf` afterChecks)
        assertBool "attempt 3 is told it changed a protected test" ("protected tests" `T.isInfixOf` afterProtected)
      other -> assertFailure ("expected three Implementer attempts, got " <> show (L.length other))
    checks <- checksOf setup key
    assertEqual "one silent failure, immediately charged once" [(E.CheckFailed, Just 1, "", "")] [(E.checkOutcome c, E.checkExit c, E.checkStdout c, E.checkStderr c) | c <- checks, E.checkAttempt c == 1]
    assertBool "the failed check is recorded with its real exit status" (L.any (\c -> E.checkExit c == Just 1 && E.checkOutcome c == E.CheckFailed) checks)
    resume setup key "Add a short note, then it is fine."
    accepted <- reaches setup key Accepted
    resumed <- promptsTo (setupFixture setup) Implementer
    assertBool "the resumed attempt is given the person's answer" (L.any ("Add a short note" `T.isInfixOf`) resumed)
    assertBool "the attempt after it is told a file was outside the scope" (L.any ("outside the Contract's scope: elsewhere.txt" `T.isInfixOf`) resumed)
    notes <- git path ["show", "refs/heads/lockstep/development:NOTES"]
    assertEqual "the accepted result is the resumed attempt's" "42 is the answer" notes
    tree <- git path ["ls-tree", "-r", "--name-only", "refs/heads/lockstep/development"]
    assertBool "the file outside the scope is not committed" (not ("elsewhere.txt" `T.isInfixOf` tree))
    assertEqual "the protected test is the Contract's" "# protected test of answer" =<< git path ["show", "refs/heads/lockstep/development:tests/answer.sh"]
    assertBool "the run used tokens" (E.runTokens accepted > 0)
 where
  -- The workspace still holds the refused attempt's file: the Implementer removes it.
  implementerAfterScope directory cancel = do
    removeFile (directory <> "/elsewhere.txt")
    candidate [("answer.txt", "42"), ("NOTES", "42 is the answer")] directory cancel

contractDefect :: Assertion
contractDefect =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Defect"
    unit <- addUnit setup project "Feature"
    seen <- newIORef []
    let
      first = contract [("a", "false")] [("tests/a.sh", "a\n")] ["feature.txt"]
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson first))
      , (Implementer, writing [("scratch.txt", "left by the attempt")] (implementerJson "contract-defect" "check a can never pass: it runs false"))
      , -- a revision that drops check a without a word is refused; the Planner sees only the basis
        (Planner, seeing seen ["scratch.txt", "tests/a.sh"] (answering (contractJson first {specChecks = [("b", "test -d tests")]})))
      , (Planner, answering (contractJson first {specChecks = [("a", "test -f feature.txt"), ("b", "test -d tests")], specSupersessions = [("a", "false can never pass; the check now looks for the feature")]}))
      , (Implementer, candidate [("feature.txt", "on")])
      , -- an accepting review that does not rule on the refinement cannot be used; the Reviewer is asked again
        (Reviewer, accept)
      , -- one that finds the refinement changes the intent asks a person, though it accepts
        (Reviewer, answering (ruledJson [(1, False, "the check no longer shows the defect's case")]))
      ]
    key <- started setup project unit
    rejected <- reaches setup key Attention
    assertBool
      ("a refinement the Reviewer did not uphold goes to a person: " <> T.unpack (E.runMessage rejected))
      ("do not keep the Work Unit's intent: 1. " `T.isInfixOf` E.runMessage rejected && "no longer shows the defect's case" `T.isInfixOf` E.runMessage rejected)
    assertEqual "the refused revision and the review without rulings counted as unreadable answers" 2 (E.runUnreadable rejected)
    script (setupFixture setup) [(Reviewer, answering (ruledJson [(1, True, "the check now looks for the feature, as the unit intends")]))]
    resume setup key "Review it again."
    run <- reaches setup key Accepted
    assertEqual "one supersession" 1 (E.runSupersessions run)
    assertEqual "the revising Planner saw no leftover of the attempt and no protected test of the old Contract" [("scratch.txt", False), ("tests/a.sh", False)] =<< readIORef seen
    contracts <- contractsOf setup key
    assertEqual "two Contract revisions are kept" [1, 2] (fmap E.contractRevision contracts)
    case L.find ((== 2) . E.contractRevision) contracts of
      Just revised -> do
        assertBool "the revision records why" ("can never pass" `T.isInfixOf` E.contractReason revised)
        assertBool "the refinement is kept for the Reviewer's scrutiny" ("its command changes" `T.isInfixOf` E.contractScrutiny revised)
        assertBool "it bound without a person" (not (E.contractPending revised))
      Nothing -> assertFailure "no revision 2"
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "the unjustified change was refused" (L.any ("without a recorded justification: a" `T.isInfixOf`) planner)
    reviewer <- promptsTo (setupFixture setup) Reviewer
    assertBool "the Reviewer is shown the refinement" (L.any ("its command changes" `T.isInfixOf`) reviewer)
    assertEqual "the revised work is accepted" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

revisionApproval :: Assertion
revisionApproval =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Approval"
    unit <- addUnit setup project "Feature"
    let
      first = contract [("a", "test -f feature.txt"), ("b", "test -f other.txt")] [("tests/a.sh", "a\n")] ["feature.txt"]
      dropped = first {specChecks = [("a", "test -f feature.txt")], specSupersessions = [("b", "other.txt is not part of this Work Unit")]}
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson first))
      , (Implementer, answering (implementerJson "contract-defect" "check b needs other.txt, which is outside the scope"))
      , (Planner, answering (contractJson dropped))
      ]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    assertBool ("a person must approve: " <> T.unpack (E.runMessage waiting)) ("binds only once you approve" `T.isInfixOf` E.runMessage waiting)
    assertEqual "the revision waits" (Just 2) (E.runPendingRevision waiting)
    page <- get (setupService setup) (Just (setupCookie setup)) (projectPath project)
    assertBool "the page offers the approval" ("Approve" `T.isInfixOf` replyBody page)
    assertBool "of exactly this run's revision 2" (L.all (`T.isInfixOf` replyBody page) ["name=\"run\" value=\"" <> identityText key <> "\"", "name=\"contract_revision\" value=\"2\""])
    pending <- contractsOf setup key
    assertEqual "the pending revision is kept, not bound" [(1, False), (2, True)] (fmap (\c -> (E.contractRevision c, E.contractPending c)) pending)
    script
      (setupFixture setup)
      [ (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    -- An approval that does not name the revision waiting now (a stale page) approves nothing.
    displayed <- controlFields setup project
    let
      approve = post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/engineering/approve")
      thisRun = ("run", T.unpack (identityText key))
      thisEpisode = ("episode", T.unpack (episodeText (E.runStageSince waiting)))
      -- The same run and revision, but a question asked at another moment (R4): it answers nothing.
      otherEpisode = ("episode", T.unpack (episodeText (Time.addUTCTime 1 (E.runStageSince waiting))))
    for_ [[], [thisRun], [thisRun, thisEpisode, ("contract_revision", "1")], [("run", T.unpack (identityText unit)), thisEpisode, ("contract_revision", "2")], [thisRun, ("contract_revision", "2")], [thisRun, otherEpisode, ("contract_revision", "2")]] $ \fields -> do
      stale <- approve (displayed <> fields)
      assertEqual ("a stale approval is refused: " <> show fields) 409 (replyStatus stale)
      still <- runOf setup key
      assertEqual "the revision still waits" (Just 2) (E.runPendingRevision still)
    person <- DB.entityKey . ownerHuman <$> owner setup
    orville setup (stopEngineer person project)
    let
      valid = [thisRun, thisEpisode, ("contract_revision", "2")]
    assertEqual "an old approval grants no execution" 409 . replyStatus =<< approve (displayed <> valid)
    assertEqual "the same Contract still waits" (Just 2) . E.runPendingRevision =<< runOf setup key
    current <- controlFields setup project
    approved <- approve (current <> valid)
    assertEqual "approving answers with the Overview" 303 (replyStatus approved)
    _ <- reaches setup key Accepted
    contracts <- contractsOf setup key
    o <- owner setup
    assertEqual
      "the revision binds, recorded with who approved it"
      [(2, False, Just (DB.entityKey (ownerHuman o)))]
      [(E.contractRevision c, E.contractPending c, E.contractApprovedBy c) | c <- contracts, E.contractRevision c == 2]
    assertEqual "the work is accepted under it" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

contractRules :: Assertion
contractRules =
  withEngine $ \setup -> do
    (project, path) <- readyProjectWith setup "Rules" [("test", "test -d tests")]
    unit <- addUnit setup project "Feature"
    -- Four Contracts are refused before the good one: the Planner may be asked again that often.
    o <- owner setup
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingUnreadable = 4}
    let
      good = contract [("feature", "test -f feature.txt")] [("tests/feature.sh", "f\n")] ["feature.txt"]
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson good {specChecks = [("feature", "test -f feature.txt || true")], specFailsWith = Just "not done: feature"}))
      , (Planner, answering (contractJson good {specChecks = [("feature", "test -f tests/feature.sh")]}))
      , (Planner, answering (contractJson good {specFailsWith = Just "error"}))
      , -- It fails before the work, but because a tool is missing, not because the feature is.
        (Planner, answering (contractJson good {specChecks = [("feature", "no-such-tool --check && test -f feature.txt")], specFailsWith = Just "not done: feature"}))
      , (Planner, answering (contractJson good))
      , (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    _ <- reaches setup key Accepted
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "a check that cannot fail is refused" (L.any ("every check must be able to fail" `T.isInfixOf`) planner)
    assertBool "a behavior check that passes before the work is refused" (L.any ("already pass on the project before the work" `T.isInfixOf`) planner)
    assertBool "a behavior check stating only a general failure is refused" (L.any ("must say how it fails while the behavior is missing: feature" `T.isInfixOf`) planner)
    assertBool "a behavior check that fails for another reason is refused" (L.any ("not with the failure they state" `T.isInfixOf`) planner)
    assertBool "and the Planner is shown what it printed" (L.any ("no-such-tool" `T.isInfixOf`) planner)
    checks <- checksOf setup key
    assertBool "the passing-first check is recorded" (L.any ((== E.CheckPassedFirst) . E.checkOutcome) checks)
    assertBool "the check that failed otherwise is recorded so" (L.any ((== E.CheckFailedOtherwise) . E.checkOutcome) checks)
    assertBool "the bound Contract's check failed first as it states" (L.any ((== E.CheckFailedFirst) . E.checkOutcome) checks)
    assertBool
      "the project's configured test binds, though the Planner did not name it"
      (L.any (\c -> E.checkName c == "project test" && E.checkOutcome c == E.CheckPassed) checks)
    contracts <- contractsOf setup key
    assertBool "the bound Contract holds the project's check" (L.all (L.elem "project test" . fmap checkName . Roles.contractChecks . E.contractBody) contracts)
    assertEqual "the work is accepted" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

artifactBuild :: Setup -> String -> Bool -> IO (ProjectId, RunId)
artifactBuild setup size succeeds = do
  (project, _) <- readyProject setup "Package"
  unit <- addUnit setup project "Binary"
  let
    spec = (contract [("build", "truncate -s " <> T.pack size <> " deliverable.bin")] [] ["hello.txt"]) {specArtifact = Just "deliverable.bin"}
  script (setupFixture setup) $
    [(Planner, answering (contractJson spec)), (Implementer, candidate [("hello.txt", "package")])]
      <> [(Reviewer, accept) | succeeds]
  key <- started setup project unit
  pure (project, key)

readableArtifact :: Assertion
readableArtifact =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Readable"
    unit <- addUnit setup project "Package"
    let
      fixture = setupFixture setup
      build = "truncate -s 131072 output.bin && chmod $(cat mode.txt) output.bin"
      spec = (contract [("build", build)] [] ["mode.txt"]) {specArtifact = Just "output.bin"}
    script
      fixture
      [ (Planner, answering (contractJson spec))
      , (Implementer, candidate [("mode.txt", "000")])
      , (Implementer, candidate [("mode.txt", "600")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    run <- reaches setup key Accepted
    accepted <- acceptedOf run
    assertEqual "one rejection and one correction" 2 (E.runAttempts run)
    assertEqual "no redundant verification" 2 =<< readIORef (fixtureVerifiers fixture)
    checks <- checksOf setup key
    assertEqual "both builds succeeded once" [(1, E.CheckPassed), (2, E.CheckPassed)] (L.sortOn fst [(E.checkAttempt c, E.checkOutcome c) | c <- checks])
    prompts <- promptsTo fixture Implementer
    case prompts of
      [_, feedback] -> assertBool "specific correction" (T.isInfixOf "output.bin" feedback && T.isInfixOf "readable by" feedback)
      _ -> assertFailure "expected one correction"
    receipts <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.artifactTable (O.where_ (O.fieldEquals DB.artifactRunField key)))
    case receipts of
      [artifact] -> do
        assertEqual "only the readable correction produced a receipt" (2, accepted) (E.artifactAttempt artifact, E.artifactCandidate artifact)
        assertEqual "accepted for delivery" (Right ()) =<< accepts setup unit (Decided key accepted)
        snapshotDelivery setup project artifact
      _ -> assertFailure "expected one artifact receipt"

snapshotDelivery :: Setup -> ProjectId -> E.Artifact -> Assertion
snapshotDelivery setup project artifact = do
  let
    service = setupService setup
    cookie = Just (setupCookie setup)
    directory = serviceState service
    key = E.artifactRunId artifact
    page = projectPath project <> "/runs/" <> T.unpack (identityText key)
    digest = E.artifactSha256 artifact
    original = BS.replicate 131072 0
    changed = BS.replicate 65536 0 <> BS.replicate 65536 1
    download = get service cookie (page <> "/artifact")
    snapshotOpen = do
      fds <- listDirectory "/proc/self/fd"
      paths <- for fds $ \fd -> tryAny (readSymbolicLink ("/proc/self/fd/" <> fd))
      pure (L.any (\path -> T.isInfixOf (identityText key) path && T.isInfixOf ".download" path) [T.pack path | Right path <- paths])
  file <- maybe (assertFailure "invalid digest") pure (artifactPath directory key digest)
  prepared <- post service cookie (page <> "/deliveries") [("delivery_kind", "artifact"), ("result", T.unpack (commitIdText (E.artifactCandidate artifact)))]
  assertEqual "artifact delivery prepared" 303 (replyStatus prepared)
  delivery <- orville setup (O.findEntitiesBy DB.deliveryTable mempty) >>= maybe (assertFailure "no delivery") pure . listToMaybe
  let
    deliveryKey = DB.entityKey delivery
    deliver = get service cookie (projectPath project <> "/deliveries/" <> T.unpack (identityText deliveryKey))
    latest = orville setup (O.findEntity DB.deliveryTable deliveryKey) >>= maybe (assertFailure "missing delivery") (pure . DB.entity)
  for_ [download, deliver] $ \request -> do
    response <- request
    assertEqual "verified download" 200 (replyStatus response)
    assertEqual "exact bytes" digest (sha256Hex (TE.encodeUtf8 (replyBody response)))
  offered <- latest
  assertEqual "receipt matches the offered bytes" (Just digest, Just 131072) (deliverySha256 offered, deliveryBytes offered)
  runResourceT $ do
    result <- verifiedArtifact directory artifact
    liftIO $ case result of
      Left reason -> assertFailure (T.unpack reason)
      Right body -> do
        BS.writeFile file changed
        assertEqual "in-place mutation before consumption cannot change the snapshot" digest (sha256Hex (LBS.toStrict body))
  assertEqual "same-size corruption refused on run" 404 . replyStatus =<< download
  assertEqual "same-size corruption refused on delivery" 409 . replyStatus =<< deliver
  assertEqual "no new offer" (Just 1) . deliveryOffers =<< latest
  BS.writeFile file original
  orville setup (O.updateEntity DB.deliveryTable deliveryKey offered {deliverySha256 = Just (sha256Hex changed)})
  assertEqual "offer refused after snapshot" 409 . replyStatus =<< deliver
  assertEqual "refused offer closed the snapshot" False =<< snapshotOpen
  interrupted <- tryAny $ runResourceT $ do
    result <- verifiedArtifact directory artifact
    case result of
      Left _ -> pure ()
      Right _ -> do
        opened <- liftIO snapshotOpen
        when opened (throwString "simulated disconnect")
  assertBool "interrupted an open snapshot" (either (const True) (const False) interrupted)
  assertEqual "disconnect closed the snapshot" False =<< snapshotOpen
  assertEqual "no snapshot left behind" [T.unpack digest] =<< listDirectory (artifactDirectory directory key)

streamedArtifact :: Assertion
streamedArtifact = do
  count <- newIORef (0 :: Int)
  let
    fault machinery =
      machinery
        { M.fetchFrom = \slot path output -> do
            n <- atomicModifyIORef' count (\i -> (i + 1, i))
            case n of
              0 -> transferArtifact "/bin/sh" ["-c", "printf 0000000000000100partial; exit 255"] output
              1 -> transferArtifact "/bin/sh" ["-c", "printf '0000000000000001x%064d' 0"] output
              _ -> M.fetchFrom machinery slot path output
        }
  withMachinery fault $ \setup -> do
    (project, key) <- artifactBuild setup "67108865" True
    run <- reaches setup key Accepted
    assertEqual "one implementation" 1 . L.length =<< promptsTo (setupFixture setup) Implementer
    assertEqual "one attempt" 1 (E.runAttempts run)
    assertEqual "both broken transfers retried" 3 =<< readIORef count
    let
      service = setupService setup
      directory = artifactDirectory (serviceState service) key
      digest = "91990977345985aaf03af1358f4f989d7eaf985b58529efb72f613c588f6599a"
      download = get service (Just (setupCookie setup)) (projectPath project <> "/runs/" <> T.unpack (identityText key) <> "/artifact")
    assertEqual "no incomplete files" [digest] =<< listDirectory directory
    saved <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.artifactTable (O.where_ (O.fieldEquals DB.artifactRunField key)))
    assertEqual "only the complete receipt" [(67108865, T.pack digest, E.runAccepted run, 1)] [(E.artifactSize a, E.artifactSha256 a, Just (E.artifactCandidate a), E.artifactContract a) | a <- saved]
    response <- download
    assertEqual "large download" 200 (replyStatus response)
    assertEqual "download digest" (T.pack digest) (sha256Hex (TE.encodeUtf8 (replyBody response)))
    BS.writeFile (directory <> "/" <> digest) "tampered"
    assertEqual "corrupt storage refused" 404 . replyStatus =<< download

oversizedArtifact :: Assertion
oversizedArtifact =
  withEngine $ \setup -> do
    (_, key) <- artifactBuild setup "2147483649" False
    run <- reaches setup key Attention
    assertEqual "no charge" 0 (E.runAttempts run)
    assertEqual "resumes verification" (Just Verifying) (E.runResumeStage run)
    assertBool "specific policy" ("2 GiB" `T.isInfixOf` E.runMessage run)
    assertEqual "no rewrite" 1 . L.length =<< promptsTo (setupFixture setup) Implementer
    assertEqual "no partial" [] =<< listDirectory (artifactDirectory (serviceState (setupService setup)) key)

generatedFiles :: Assertion
generatedFiles =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Generated"
    unit <- addUnit setup project "Package"
    script
      (setupFixture setup)
      [
        ( Planner
        , answering
            ( contractJson
                (contract [("build", "mkdir -p build && cp hello.txt build/hello.out"), ("tamper", "echo changed > hello.txt; rm -f .gitignore; test -f build/hello.out")] [] ["hello.txt", ".gitignore"])
                  { specArtifact = Just "build/hello.out"
                  }
            )
        )
      , (Implementer, candidate [("hello.txt", "packaged"), (".gitignore", "build/\n")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    run <- reaches setup key Accepted
    assertBool ("the generated directory is listed: " <> T.unpack (E.runOutputs run)) ("build/" `T.isInfixOf` E.runOutputs run)
    tree <- git path ["ls-tree", "-r", "--name-only", "refs/heads/lockstep/development"]
    assertBool "no generated file is committed" (not ("build/" `T.isInfixOf` tree))
    assertEqual "the check could not change the candidate" "packaged" =<< git path ["show", "refs/heads/lockstep/development:hello.txt"]
    assertEqual "the artifact's name" (Just "hello.out") (E.runArtifact run)
    artifacts <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.artifactTable (O.where_ (O.fieldEquals DB.artifactRunField key)))
    case artifacts of
      [a] -> do
        assertEqual "the artifact is bound to the verified candidate" (E.runAccepted run) (Just (E.artifactCandidate a))
        assertEqual "and to the Contract revision" 1 (E.artifactContract a)
        file <- maybe (assertFailure "no path for the artifact") pure (artifactPath (serviceState (setupService setup)) key (E.artifactSha256 a))
        kept <- BS.readFile file
        assertEqual "the artifact is what the check built" "packaged" (TE.decodeUtf8 kept)
        assertEqual "it is kept by its digest" (E.artifactSha256 a) (sha256Hex kept)
      other -> assertFailure ("one artifact was expected, not " <> show (L.length other))

stopRun :: Assertion
stopRun =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Stopping"
    unit <- addUnit setup project "Long"
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- started setup project unit
    until' "the Planner to be invoked" (readIORef planning)
    basis <- developmentHead path
    orville setup (requestStop key)
    run <- reaches setup key Stopped
    assertBool "nothing is accepted" (isNothing (E.runAccepted run))
    assertEqual "the development branch did not move" basis =<< developmentHead path
    assertEqual "the Work Unit is Ready again" Ready =<< columnOf setup unit
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertEqual "the invocation was cancelled" [E.OutcomeCancelled] (fmap (E.invocationOutcome . DB.entity) invocations)

startRules :: Assertion
startRules =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Rules"
    (other, _) <- readyProject setup "Other"
    first <- addUnit setup project "First"
    second <- addUnit setup project "Second"
    elsewhere <- addUnit setup other "Elsewhere"
    -- A folder is only added while nothing executes, so the third project comes first.
    (third, _) <- readyProject setup "Third"
    thirdUnit <- addUnit setup third "Waiting"
    notFirst <- start setup project second
    assertBool "a unit behind another Ready unit is refused" (either ("first Ready" `T.isInfixOf`) (const False) notFirst)
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- started setup project first
    until' "the Planner to be invoked" (readIORef planning)
    again <- start setup project second
    assertBool "a second run of the project is refused" (either ("already working" `T.isInfixOf`) (const False) again)
    planningOther <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planningOther)]
    otherKey <- started setup other elsewhere
    until' "the other project's Planner to work beside it" (readIORef planningOther)
    assertEqual "the first still works" Planning . E.runStage =<< runOf setup key
    full <- start setup third thirdUnit
    assertBool ("a third is refused: two Engineers may work at once: " <> show full) (refusedForSlot full)
    for_ [key, otherKey] $ \k -> do
      orville setup (requestStop k)
      reaches setup k Stopped

signInBrowser :: Assertion
signInBrowser =
  withEngine $ \setup -> withInvoker authStandIn $ withCodex $ do
    for_ [holdStatus, holdLogin, holdLogout, statusSaid, codeGiven] removePathForcibly
    BS.writeFile statusSaid signedIn'
    account <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    o <- owner setup
    grant <- orville setup (mintLaunchGrant o)
    let
      browser = Browser.step
      str = Browser.str
      check label expression = browser "wait_for" [str "label" label, str "expression" expression]
      evaluate label expression = browser "eval" [str "label" label, str "expression" (expression <> ";true")]
      open label path = browser "open" [str "label" label, str "url" ("http://127.0.0.1:" <> show (servicePort (setupService setup)) <> path)]
      begin label = evaluate label "q('#provider-account-codex form[action$=\"/sign-in\"] button').click()"
      steps =
        [ open "session" ("/session/new#" <> T.unpack grant)
        , check "session_ready" "location.hash === ''"
        , open "providers" "/settings/providers"
        , evaluate "clipboard" "window.q=s=>document.querySelector(s);window.copies=0;Object.defineProperty(navigator,'clipboard',{value:{writeText:t=>{if(t!==q('.device-code pre').textContent)throw Error('wrong selection');copies++;return copies===1?Promise.reject(Error()):new Promise(r=>window.confirmCopy=r)}}});window.neighbor=q('input[name=account_label]');neighbor.value='unsaved';window.scrollTo(0,180);window.offset=scrollY"
        , begin "device"
        , check "denied_selectable" "copies===1 && q('.copy-result').textContent.includes('manually') && getComputedStyle(q('.device-code pre')).userSelect!=='none'"
        , evaluate "same_attempt" "window.old=q('.device-code').dataset.attempt;htmx.trigger(q('.device-code'),'htmx:load',{elt:q('.device-code')});q('.copy-device').click()"
        , check "unconfirmed" "copies===2 && !q('.copy-result').textContent.includes('Copied')"
        , evaluate "confirm" "confirmCopy()"
        , check "confirmed" "q('.copy-result').textContent==='Copied'"
        , begin "replacement"
        , check "another_attempt" "copies===3 && q('.device-code').dataset.attempt!==old"
        , evaluate "stale_completion" "let form=q('#provider-status-codex form');let i=document.createElement('input');i.type='hidden';i.name='sign_in';i.value=old;form.append(i);form.requestSubmit()"
        , check "local_refusal" "q('#provider-account-codex .setting-result').textContent.includes('replaced') && copies===3 && q('#provider-gate-codex').textContent.includes('Sign-in not confirmed')"
        , check "auto_completed" "q('#provider-status-codex').textContent.includes('Yes') && !q('#provider-gate-codex').textContent.includes('Sign-in not confirmed') && !q('.device-code')"
        , check "local_swap" "!q('.htmx-settling,.htmx-swapping,.htmx-request') && neighbor.isConnected && neighbor.value==='unsaved' && scrollY===offset && !!q('[hx-history=false]')"
        , begin "expires"
        , check "waiting" "copies===4"
        , check "expired" "!q('.device-code') && q('#provider-gate-codex').textContent.includes('Sign-in not confirmed') && q('#provider-status-codex button').textContent.includes('Check again')"
        , evaluate "claude" "q('#provider-account form[action$=\"/sign-in\"] button').click()"
        , check "manual" "!q('.htmx-settling,.htmx-swapping,.htmx-request') && !!q('#provider-account input[name=code]')"
        , evaluate "submit" "let field=q('#provider-account input[name=code]');field.value='fixture';field.form.requestSubmit()"
        , check "sent" "!q('#provider-account input[name=code]') && !!q('#provider-account-codex') && neighbor.isConnected"
        , browser "errors" [str "label" "page_error"]
        ]
    observed <- Browser.drive steps
    assertEqual "no page errors" [] [problem | ("page_error", problem) <- observed]
    for_ steps $ \step ->
      case step of
        Aeson.Object fields | parseMaybe (.: "op") fields == Just ("wait_for" :: T.Text) ->
          case parseMaybe (.: "label") fields of
            Nothing -> assertFailure "unlabelled sign-in condition"
            Just label -> assertEqual label ["true"] [value | (name, value) <- observed, name == label]
        _ -> pure ()
    assertEqual "manual code reached only Claude" "fixture" =<< BS.readFile codeGiven
    assertBool "expired login leaves the gate closed" . isJust . (>>= S.accountSignInNeeded . DB.entity) =<< orville setup (accountOf account)

bridgeAuthority :: Assertion
bridgeAuthority =
  withEngine $ \setup -> withCodex $ do
    (project, _) <- readyProject setup "Bridge"
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn codex Nothing True)
    orville setup (configureEngineer project (Just [S.RoleOverride role Nothing Nothing (Just codex) Nothing Nothing | role <- [Conversation, Planner, Implementer, Reviewer]]) Nothing)
    let
      responses :: [(T.Text, Aeson.Value)]
      responses =
        [ ("empty", engineerAnswer "Empty." [])
        , ("plan", contractJson (contract [("done", "grep -q fixture-marker done.txt")] [("tests/done.sh", "# protected\n")] ["done.txt"]))
        , ("implement", implementerJson "candidate" "")
        , ("review", reviewJson "accept" [])
        , ("accepted", engineerAnswer "Done." [])
        ]
      converse submission = do
        _ <- talkTo setup project "send" [("body", "Inspect this commit"), ("submission", submission)]
        reply <- lastReply =<< replied setup project ProjectThread
        assertEqual (T.unpack (messageDetail (DB.entity reply))) (replyText ReplyAnswered) (stateIn reply)
    BS.writeFile (codexTest <> "/signed") ""
    BS.writeFile (codexTest <> "/answers") (BS.intercalate "\n" (fmap (LBS.toStrict . Aeson.encode) responses))
    throughExchange (setupFixture setup)
    converse "empty"
    unit <- addUnit setup project "Guest operations"
    key <- started setup project unit
    _ <- reaches setup key Accepted
    assertEqual "one settled invocation per role" [Planner, Implementer, Reviewer] . fmap E.invocationRole =<< invocationsIn setup key
    converse "accepted"
    BS.writeFile (codexTest <> "/foreign") ""
    denied <- addUnit setup project "Foreign operation"
    refused <- started setup project denied
    _ <- reaches setup refused Attention
    assertBool "foreign call settled once" . (== [E.InvocationSettled]) . fmap E.invocationState =<< invocationsIn setup refused
    incident <- orville setup (accountOf codex)
    assertBool "trusted receipt reached the account" (maybe False (T.isInfixOf "unauthorized MCP server codex") (incident >>= S.accountIncident . DB.entity))

savedRouting :: Assertion
savedRouting =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Saved routing"
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    review <- orville setup (addAccount "review" "Review" ClaudeCode Subscription) >>= either (assertFailure . T.unpack) pure
    for_ [codex, review] $ \a -> orville setup (settleSignIn a Nothing True)
    orville setup (saveAccount (\a -> a {S.accountSignInNeeded = Just (S.accountAllowanceSince a)}))
    let
      fixture = setupFixture setup
      save = post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/engineer")
      fields = [("default_account", T.unpack (identityText codex)), ("account_reviewer", T.unpack (identityText review)), ("account_conversation", T.unpack (identityText review))]
    assertEqual "saved" 303 . replyStatus =<< save fields
    preview <- get (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/settings")
    for_ ["Account from Engineer default", "Account from This project", "Work Codex", "Review", "gpt-6.3-astra"] $ \part ->
      assertBool "saved routing shown" (part `T.isInfixOf` replyBody preview)
    missing <- save [("default_account", "00000000-0000-0000-0000-000000000000")]
    assertBool "missing account refused" (replyStatus missing >= 400)
    approvesRequirements setup project "# Routing\n\nPrint a greeting."
    script fixture [(Conversation, answering (Aeson.object ["summary" Aeson..= ("One unit." :: T.Text), "units" Aeson..= [planUnitJson "one" "1" "Print it" []]]))]
    _ <- talkTo setup project "ask-plan" [("submission", "route-plan")]
    plan <- lastReply =<< replied setup project ProjectThread
    calls <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey plan)))))
    assertEqual "Planner account even though the conversation uses Review" [Just codex] (fmap (E.invocationAccount . DB.entity) calls)
    assertEqual "plan tools" [["read", "list", "search"]] . fmap snd =<< readIORef (fixtureTools fixture)
    assertBool "plan diagnostic" (L.all (T.isInfixOf "Planner routing" . E.invocationDetail . DB.entity) calls)
    script fixture [(Conversation, answering (engineerAnswer "Ready." []))]
    _ <- talkTo setup project "send" [("body", "Ready?"), ("submission", "route-reply")]
    ordinary <- lastReply =<< replied setup project ProjectThread
    chat <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey ordinary)))))
    assertEqual "conversation override" [Just review] (fmap (E.invocationAccount . DB.entity) chat)
    unit <- addUnit setup project "Go"
    script fixture [(Planner, providerFailure "Which greeting?")]
    key <- started setup project unit
    frozen <- reaches setup key Attention
    assertEqual "clear overrides" 303 . replyStatus =<< save []
    script fixture [(Planner, simpleContract "done" "test -f done.txt" "tests/done.sh" ["done.txt"]), (Implementer, candidate [("done.txt", "done")]), (Reviewer, accept)]
    now <- Time.getCurrentTime
    orville setup (saveAccountOf codex (\a -> a {S.accountIncident = Just "Frozen route held", S.accountHeldSince = Just now}))
    resume setup key "Use hello"
    _ <- reaches setup key Paused
    let
      previewHold = do
        scheduled <- orville setup (loadSchedule (serviceState (setupService setup)) (fromVmAllocation defaultAllocation))
        pure [stateIncident s | v <- maybeToList scheduled, s <- viewEngineers v, DB.entityKey (stateProject s) == project]
    assertEqual "paused binding gates dispatch despite cleared overrides" [Just "Frozen route held"] =<< previewHold
    assertEqual "held continuation did not call" 1 . L.length =<< invocationsIn setup key
    current <- orville setup (accountOf codex) >>= maybe (assertFailure "missing account") (pure . DB.entity)
    for_ (S.accountHeldSince current) $ \stamp ->
      assertEqual "release exactly this hold" (Right ()) =<< orville setup (recoverHold codex (episodeText stamp) "" (pure (Right True)) (pure True))
    accepted <- reaches setup key Accepted
    assertEqual "bindings preserved" (fmap (fmap S.configAccount) (E.runRoles frozen)) (fmap (fmap S.configAccount) (E.runRoles accepted))
    assertEqual "saved accounts at dispatch" (fmap Just [codex, codex, codex, review]) . fmap E.invocationAccount =<< invocationsIn setup key

-- Interrupt the service with the Planner still in flight. Its invoker can
-- have settled before the guest, or supply the receipt on a later pass.
interruptedIncident :: Bool -> Assertion
interruptedIncident late =
  withExchangeOf root . withEngine $ \setup -> do
    (project, _) <- readyProject setup "Interrupted bridge"
    first <- addUnit setup project "Interrupted"
    next <- addUnit setup project "Still ready"
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn codex Nothing True)
    orville setup (configureEngineer project (Just [S.RoleOverride Planner Nothing Nothing (Just codex) Nothing Nothing]) Nothing)
    let
      fixture = setupFixture setup
      service = setupService setup
      restart = serviceRestart service >> void (applyFolders service)
      confirming yes = atomicModifyIORef' (fixtureConfirms fixture) (const (yes, ()))
      account = orville setup (accountOf codex) >>= maybe (assertFailure "missing account") (pure . DB.entity)
    confirming False
    planning <- newIORef False
    script fixture [(Planner, waitingForCancel planning)]
    key <- started setup project first
    until' "Planner dispatched" (readIORef planning)
    let
      onlyCall = do
        calls <- invocationsIn setup key
        case calls of
          [call] -> pure call
          _ -> assertFailure "expected one invocation"
    initial <- onlyCall
    let
      directory = root <> "/" <> T.unpack (E.invocationExchange initial)
      publish = do
        BS.writeFile (directory <> "/receipt") "{\"outcome\":\"integration-failed\",\"detail\":\"fixture bridge diagnostic\",\"settled\":true}"
        renameFile (directory <> "/receipt") (directory <> "/exit.json")
      checkCall state = do
        call <- onlyCall
        assertEqual "same invocation" (E.invocationExchange initial) (E.invocationExchange call)
        assertBool "guest state independent of incident" (E.invocationState call == state)
        assertEqual "durable publication" E.OutcomeIntegration (E.invocationOutcome call)
        assertEqual "diagnostic recorded once" 1 (T.count "fixture bridge diagnostic" (E.invocationDetail call))
        assertEqual "no invented usage" (Just E.UsageNone) (E.invocationReported call)
        assertBool "run usage remains unknown" . E.runUsageUnknown =<< runOf setup key
    createDirectoryIfMissing True directory
    unless late publish
    restart
    when late $ do
      assertEqual "initial recovery has no receipt" E.OutcomeUnsettled . E.invocationOutcome =<< onlyCall
      assertEqual "no speculative hold" Nothing . S.accountIncident =<< account
      publish
      restart
    checkCall E.InvocationUnsettled
    held <- account
    stamp <- maybe (assertFailure "receipt was lost") (pure . episodeText) (S.accountHeldSince held)
    assertBool "account explains the failure" (maybe False (T.isInfixOf "fixture bridge diagnostic") (S.accountIncident held))
    restart
    assertEqual "another recovery preserves the hold generation" (S.accountHeldSince held) . S.accountHeldSince =<< account
    when late $
      assertEqual "acknowledge while guest remains unconfirmed" (Right ()) =<< orville setup (recoverHold codex stamp "" (pure (Right True)) (pure True))
    confirming True
    restart
    checkCall E.InvocationSettled
    if late
      then assertEqual "acknowledged receipt stays consumed" Nothing . S.accountIncident =<< account
      else do
        assertEqual "unchanged hold after confirmation" (S.accountHeldSince held) . S.accountHeldSince =<< account
        refused <- start setup project next
        assertEqual "account still blocks dispatch after the global gate opens" (S.accountIncident held) (either Just (const Nothing) refused)
    assertEqual "next unit untouched" Ready =<< columnOf setup next
    assertBool "no other claim" . L.null =<< runsOf setup next
 where
  root = runtimeRoot "codex"

incidentQueue :: Assertion
incidentQueue =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Incident"
    (other, _) <- readyProject setup "Independent"
    question <- addUnit setup other "Question"
    first <- addUnit setup project "First"
    rest <- for [2 .. 42 :: Int] $ \n -> addUnit setup project ("Ready " <> show n)
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn codex Nothing True)
    o <- owner setup
    let
      fixture = setupFixture setup
      service = setupService setup
      route role = S.RoleOverride role Nothing Nothing (Just codex) Nothing Nothing
      status = orville setup (accountOf codex) >>= maybe (assertFailure "missing Codex") (pure . DB.entity)
      untouched = for_ rest $ \u -> do
        assertEqual "Ready" Ready =<< columnOf setup u
        assertBool "never claimed" . L.null =<< runsOf setup u
      release stamp check = orville setup (recoverHold codex stamp "" (pure (Right True)) check)
      stampOf a = maybe (assertFailure "missing hold") (pure . episodeText) (S.accountHeldSince a)
    orville setup (configureEngineer project (Just (fmap route [Planner, Implementer, Reviewer])) Nothing)
    orville setup (configureEngineer other (Just (fmap route [Bard, Conversation])) Nothing)
    script fixture [(Planner, \_ _ -> pure (M.RoleResult (M.RoleIntegration "Codex bridge startup failed" Nothing) ReportedNone [] Nothing))]
    startsEngineer setup project
    untilWithin 60 "incident" (isJust . S.accountIncident <$> status)
    rows <- runsOf setup first
    key <- maybe (assertFailure "missing first run") (pure . DB.entityKey) (listToMaybe rows)
    _ <- reaches setup key Attention
    held <- status
    stamp <- stampOf held
    untouched
    script fixture [(Planner, providerFailure "Which words? Codex integration failure: example")]
    independent <- started setup other question
    _ <- reaches setup independent Attention
    decisionUnit <- addUnit setup other "Real question"
    script fixture [(Planner, simpleContract "done" "test -f done.txt" "tests/done.sh" ["done.txt"]), (Implementer, answering (implementerJson "decision-needed" "Should this be translated?"))]
    decisionRun <- started setup other decisionUnit
    _ <- reaches setup decisionRun Attention
    more <- addUnit setup other "Unrelated work"
    script fixture [(Planner, simpleContract "more" "test -f more.txt" "tests/more.sh" ["more.txt"]), (Implementer, candidate [("more.txt", "more")]), (Reviewer, accept)]
    nextRun <- started setup other more
    _ <- reaches setup nextRun Accepted
    assertEqual "prose is not an incident" Nothing . S.accountIncident . DB.entity =<< theAccount setup
    serviceRestart service
    void (applyFolders service)
    view <- orville setup (loadSchedule (serviceState service) (fromVmAllocation defaultAllocation)) >>= maybe (assertFailure "no schedule") pure
    assertEqual "preview" [S.accountIncident held] [stateIncident s | s <- viewEngineers view, DB.entityKey (stateProject s) == project]
    for_ (L.take 1 rest) $ \unit -> do
      refused <- start setup project unit
      assertEqual "manual claim" (S.accountIncident held) (either Just (const Nothing) refused)
    prior <- invocationsIn setup key
    assertEqual "one call" 1 (L.length prior)
    for_ prior $ \call -> do
      refused <- orville setup (admitInvocation codex 10000 call)
      assertEqual "queued invocation" (S.accountIncident held) (either Just (const Nothing) refused)
    assertBool "broken bridge" . either (const True) (const False) =<< release stamp (pure False)
    entered <- newEmptyMVar
    done <- newEmptyMVar
    withAsync (release stamp (putMVar entered () >> takeMVar done)) $ \pending -> do
      takeMVar entered
      assertBool "duplicate rejected" . either (const True) (const False) =<< release stamp (assertFailure "duplicate probe")
      orville setup (stopEngineer (DB.entityKey (ownerHuman o)) project)
      now <- Time.getCurrentTime
      orville setup (saveAccountOf codex (\a -> a {S.accountIncident = Just "Replacement", S.accountHeldSince = Just now}))
      putMVar done True
      assertBool "replaced while checking" . either (const True) (const False) =<< wait pending
    newer <- status
    assertEqual "replacement kept" (Just "Replacement") (S.accountIncident newer)
    fresh <- stampOf newer
    assertEqual "recover current generation" (Right ()) =<< release fresh (pure True)
    assertEqual "Stop stands" (Just Schedule.Idle) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf project)
    assertEqual "no renewal" (S.accountAllowanceSince held) . S.accountAllowanceSince =<< status
    assertBool "unknown usage retained" . E.runUsageUnknown =<< runOf setup key
    assertEqual "nothing resent" 1 . L.length =<< invocationsIn setup key
    untouched

-- Both invocations have 10,000 fresh tokens. Only the first can also
-- cover 20,000 cached reads without spending the other's reservation.
cachedAccounts :: Bool -> Assertion
cachedAccounts streaming =
  withEngine $ \setup -> do
    (a, _) <- readyProject setup "First"
    (b, _) <- readyProject setup "Second"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    o <- owner setup
    now <- Time.getCurrentTime
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingTokens = 10000}
      saveAccount (\account -> account {S.accountConcurrency = 2, S.accountAllowance = Just 30600, S.accountAllowanceSince = now})
    working <- newIORef False
    release <- newIORef False
    let
      usage = Usage 100 200 300 20000
      use = theAccount setup >>= orville setup . accountUse
      report limited _ cancel = do
        when streaming $ assertEqual "in-flight account limit" limited =<< cancel (Just usage)
        pure (M.RoleResult (M.RoleFailed "after cache read") (ReportedFinal usage) [] Nothing)
    script (setupFixture setup) [(Planner, heldUntil working release (report True)), (Planner, report False)]
    keyA <- started setup a unitA
    until' "A holds its reservation" (readIORef working)
    keyB <- started setup b unitB
    completed <- reaches setup keyB Attention
    assertBool "B fits the account" (T.isInfixOf "after cache read" (E.runMessage completed))
    charged <- use
    assertEqual "B paid in full while A remains covered" (20600, 10000) (useKnown charged, useReserved charged)
    atomicModifyIORef' release (const (True, ()))
    refused <- reaches setup keyA Attention
    assertBool "A exceeded its account reservation" (T.isInfixOf "than the 10000 it reserved" (E.runMessage refused))
    for_ [completed, refused] $ \run -> do
      assertEqual "full lifetime usage" 20600 (E.runTokens run)
      assertEqual "only fresh usage against run" (Just 600) (E.runAllowanceUsed run)
    assertEqual "both full reports recorded" 41200 . useKnown =<< use

reviewRetry :: Assertion
reviewRetry = do
  starts <- newIORef (0 :: Int)
  let
    acquire machinery slot token = do
      n <- atomicModifyIORef' starts (\i -> (i + 1, i + 1))
      if n >= 2 && n <= 4 then pure (Left "verifier offline") else M.acquireVerifier machinery slot token
  withMachinery (\m -> m {M.acquireVerifier = acquire m}) $ \setup -> do
    (project, _) <- readyProject setup "Retry"
    unit <- addUnit setup project "Answer"
    o <- owner setup
    working <- newIORef False
    release <- newIORef False
    let
      fixture = setupFixture setup
      pause _ _ = do
        orville setup (pauseEngineer (DB.entityKey (ownerHuman o)) project)
        pure (M.RoleResult M.RoleCancelled (ReportedFinal (Usage 100 200 300 20000)) [] Nothing)
      counters run = (E.runAttempts run, E.runAllowanceUsed run, E.runLimitTokens run, E.runTokens run, E.runCandidate run)
    script
      fixture
      [ (Planner, answering (contractJson (contract [("exists", "test -f answer.txt")] [] ["answer.txt"])))
      , (Implementer, candidate [("answer.txt", "42")])
      , (Reviewer, pause)
      , (Reviewer, heldUntil working release accept)
      ]
    key <- started setup project unit
    paused <- reaches setup key Paused
    assertEqual "review already charged" (1, Nothing, Just Verifying) (E.runAttempts paused, E.runPendingAttempt paused, E.runResumeStage paused)
    startsEngineer setup project
    outage <- reaches setup key Attention
    assertEqual "all three starts failed" 4 =<< readIORef starts
    assertEqual "charged work retained" (counters paused, Just 1) (counters outage, E.runPendingAttempt outage)
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingTokens = 10000}
    resume setup key ""
    untilWithin 30 "resumed review" (readIORef working)
    assertEqual "unchanged before review" (counters paused) . counters =<< runOf setup key
    checks <- checksOf setup key
    assertEqual "both receipts on the original attempt" [1, 1] (fmap E.checkAttempt checks)
    atomicModifyIORef' release (const (True, ()))
    done <- reaches setup key Accepted
    assertEqual "charged once" 1 (E.runAttempts done)
    assertEqual "no rewrite" 1 . L.length =<< promptsTo fixture Implementer

reviewRenewal :: Assertion
reviewRenewal =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Renew"
    unit <- addUnit setup project "Answer"
    o <- owner setup
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingTokens = 10000}
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson (contract [("exists", "test -f answer.txt")] [] ["answer.txt"])))
      , (Implementer, candidate [("answer.txt", "42")])
      , (Reviewer, answeringCostly 11000 (reviewJson "accept" []))
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    exhausted <- reaches setup key Attention
    assertEqual "Reviewer renewal, not outage" (Just Verifying, Nothing) (E.runResumeStage exhausted, E.runPendingAttempt exhausted)
    resume setup key ""
    done <- reaches setup key Accepted
    assertEqual "fresh allowance pays for review" (Just 1200) (E.runAllowanceUsed done)
    assertEqual "lifetime usage retained" (E.runTokens exhausted + 1200) (E.runTokens done)

attention :: Assertion
attention =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Attention"
    unit <- addUnit setup project "Thing"
    script (setupFixture setup) [(Planner, providerFailure "You are not signed in.")]
    key <- started setup project unit
    run <- reaches setup key Attention
    assertBool "the provider's failure is shown" ("not signed in" `T.isInfixOf` E.runMessage run)
    assertEqual "a person must act" NeedsAttention =<< columnOf setup unit
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    -- An answer whose usage the provider did not report is not used.
    script (setupFixture setup) [(Planner, answeringUnmetered (contractJson (contract [("ok", "test -f ok.txt")] [] ["ok.txt"])))]
    unmetered <- started setup project unit
    unknown <- reaches setup unmetered Attention
    assertBool ("unknown usage stops the run: " <> T.unpack (E.runMessage unknown)) ("did not report the invocation's whole usage" `T.isInfixOf` E.runMessage unknown)
    assertBool "its answer is not used" . L.null =<< contractsOf setup unmetered
    assertBool "the run records that its usage is unknown" (E.runUsageUnknown unknown)
    -- Unknown usage stays unknown: a plain Resume is refused and nothing is sent to the model.
    asked <- L.length <$> promptsTo (setupFixture setup) Planner
    plain <- resumeWith setup unmetered ""
    assertBool ("a plain Resume is refused: " <> show plain) (either ("usage is unknown" `T.isInfixOf`) (const False) plain)
    assertEqual "nothing was dispatched" asked . L.length =<< promptsTo (setupFixture setup) Planner
    -- The person authorizes usage again: only then does the run go on.
    script (setupFixture setup) [(Planner, providerFailure "after the authorization")]
    resumeAuthorized setup unmetered ""
    authorized <- reaches setup unmetered Attention
    assertBool ("then the Planner is asked again: " <> T.unpack (E.runMessage authorized)) ("after the authorization" `T.isInfixOf` E.runMessage authorized)
    assertEqual "once" (asked + 1) . L.length =<< promptsTo (setupFixture setup) Planner
    unmeteredInvocations <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun unmetered)))
    assertEqual
      "the first invocation's usage is still recorded as unknown"
      [(E.OutcomeUsageUnknown, Nothing)]
      [(E.invocationOutcome i, E.invocationInputTokens i) | i <- unmeteredInvocations, E.invocationOutcome i == E.OutcomeUsageUnknown]
    orville setup (requestStop unmetered)
    _ <- reaches setup unmetered Stopped
    -- The smallest allowance, and an answer that costs more than it.
    o <- owner setup
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingTokens = 10000}
    let
      cached _ cancel = do
        let
          usage = Usage 100 200 300 20000
        assertBool "cached reads do not trip the run limit" . not =<< cancel (Just usage)
        pure (M.RoleResult (M.RoleFailed "after cache read") (ReportedFinal usage) [] Nothing)
    script (setupFixture setup) [(Planner, cached)]
    cachedKey <- started setup project unit
    cachedRun <- reaches setup cachedKey Attention
    assertBool "full report accepted" ("after cache read" `T.isInfixOf` E.runMessage cachedRun)
    assertEqual "all reported tokens retained" 20600 (E.runTokens cachedRun)
    assertEqual "run counts fresh input, output and writes" (Just 600) (E.runAllowanceUsed cachedRun)
    now <- Time.getCurrentTime
    orville setup (saveAccount (\account -> account {S.accountAllowance = Just 1000000, S.accountAllowanceSince = now}))
    script (setupFixture setup) [(Planner, cached)]
    resume setup cachedKey ""
    resumed <- reaches setup cachedKey Attention
    assertBool "ample account accepts the full report" (T.isInfixOf "after cache read" (E.runMessage resumed))
    assertEqual "full account charge" 20600 . useKnown =<< (theAccount setup >>= orville setup . accountUse)
    assertEqual "resumption retains both reports" 41200 (E.runTokens resumed)
    assertEqual "new allowance starts at zero" (Just 600) (E.runAllowanceUsed resumed)
    orville setup (requestStop cachedKey)
    _ <- reaches setup cachedKey Stopped
    script (setupFixture setup) [(Planner, answeringCostly 20000 (contractJson (contract [("ok", "test -f ok.txt")] [] ["ok.txt"])))]
    again <- started setup project unit
    limited <- reaches setup again Attention
    assertBool ("the allowance stops the run: " <> T.unpack (E.runMessage limited)) ("token allowance" `T.isInfixOf` E.runMessage limited)
    assertEqual "its usage is counted" 20000 (E.runTokens limited)
    assertBool "an answer past the allowance is not used" . L.null =<< contractsOf setup again
    -- Resumed without more allowance than a fresh one, nothing is dispatched past it.
    before <- L.length <$> promptsTo (setupFixture setup) Planner
    orville setup (requestStop again)
    _ <- reaches setup again Stopped
    after <- L.length <$> promptsTo (setupFixture setup) Planner
    assertEqual "no invocation after the allowance" before after

stoppedUnconfirmed :: Assertion
stoppedUnconfirmed =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Held writer"
    unit <- addUnit setup project "Unsettled"
    working <- newIORef False
    release <- newIORef False
    let
      fixture = setupFixture setup
      confirming yes = atomicModifyIORef' (fixtureConfirms fixture) (const (yes, ()))
      page = get (setupService setup) (Just (setupCookie setup))
      pending = "Dispatch stopped. Process termination unconfirmed."
    confirming False
    script fixture [(Planner, heldUntil working release unsettledEnd)]
    key <- started setup project unit
    until' "Planner to start" (readIORef working)
    human <- DB.entityKey . ownerHuman <$> owner setup
    orville setup (stopEngineer human project)
    atomicModifyIORef' release (const (True, ()))
    void (reaches setup key Stopped)
    for_ [projectPath project, "/engineers"] $ \path -> do
      response <- page path
      assertBool "the run stopped but its process has no receipt" (T.isInfixOf pending (replyBody response))
      assertBool "no Start while the writer is held" (not (T.isInfixOf "Start the Engineer" (replyBody response)))
    confirming True
    untilWithin 45 "Start after settlement" (T.isInfixOf "Start the Engineer" . replyBody <$> page (projectPath project))

quarantine :: Assertion
quarantine =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Quarantine"
    (other, _) <- readyProject setup "Bystander"
    unit <- addUnit setup project "Thing"
    elsewhere <- addUnit setup other "Elsewhere"
    let
      fixture = setupFixture setup
      confirming yes = atomicModifyIORef' (fixtureConfirms fixture) (const (yes, ()))
    confirming False
    script fixture [(Planner, unsettledEnd)]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    assertBool ("a person is told: " <> T.unpack (E.runMessage waiting)) ("could not be confirmed ended" `T.isInfixOf` E.runMessage waiting)
    invocations <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertBool "the invocation is quarantined" (fmap E.invocationState invocations == [E.InvocationUnsettled])
    assertBool "it has no end time" (L.all (isNothing . E.invocationFinishedAt) invocations)
    blocked <- start setup other elsewhere
    assertBool "no run starts anywhere while it is unconfirmed" (either ("could not be confirmed ended" `T.isInfixOf`) (const False) blocked)
    -- Another project's folder may be changed, but the change (which restarts the service) is not applied meanwhile.
    let
      service = setupService setup
      movedTo = serviceHome service <> "/Bystander moved"
    published <- desiredFolders service
    moved <- post service (Just (setupCookie setup)) (projectPath other <> "/configuration") (setupForm [("name", "Bystander"), ("kind", "new"), ("repository", "create"), ("location", movedTo)])
    assertEqual "the change is saved" 303 (replyStatus moved)
    threadDelay 1500000
    assertEqual "the folders are not changed while the invocation is unconfirmed" published =<< desiredFolders service
    -- Its usage is unknown too: without the person's authorization it does not even resume.
    assertBool "a plain Resume is refused" . either ("usage is unknown" `T.isInfixOf`) (const False) =<< resumeWith setup key ""
    -- Resumed while the end still cannot be confirmed: the run is held, and nothing is dispatched.
    resumeAuthorized setup key ""
    untilWithin 40 "its end to be asked for again" (not . L.null <$> readIORef (fixtureEnded fixture))
    assertEqual "the run still waits for the end" Paused . E.runStage =<< runOf setup key
    assertEqual "the Planner was invoked once" 1 . L.length =<< promptsTo fixture Planner
    ended <- readIORef (fixtureEnded fixture)
    assertBool "only that invocation's end" (L.all (`L.elem` fmap E.invocationExchange invocations) ended)
    -- Once the end is confirmed it is settled; what it used since the last authorization is not known, so the person authorizes again.
    script fixture [(Planner, providerFailure "a later failure")]
    confirming True
    confirmed <- reaches setup key Attention
    settled <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertBool "the quarantined invocation is settled" (L.all ((== E.InvocationSettled) . E.invocationState) settled)
    assertBool ("its unreported usage asks for authorization again: " <> T.unpack (E.runMessage confirmed)) ("authorize usage again" `T.isInfixOf` E.runMessage confirmed)
    assertEqual "nothing was dispatched meanwhile" 1 . L.length =<< promptsTo fixture Planner
    resumeAuthorized setup key ""
    _ <- reaches setup key Attention
    assertEqual "the Planner was dispatched again only then" 2 . L.length =<< promptsTo fixture Planner
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    until' "the folder change to be applied once nothing executes" (L.any (\(_, _, p) -> p == T.pack movedTo) <$> desiredFolders service)
    assertReady "the moved repository is set up" =<< waitForSetup service other
    assertBool "the other project may start now" . isRight =<< startOther setup other elsewhere
 where
  startOther setup other elsewhere = do
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    result <- start setup other elsewhere
    for_ result $ \k -> do
      until' "the other Planner to be invoked" (readIORef planning)
      orville setup (requestStop k)
      void (reaches setup k Stopped)
    pure result

bindingChanges :: Assertion
bindingChanges =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Binding"
    unit <- addUnit setup project "Feature"
    let
      edit =
        orville setup $ do
          found <- O.findEntity DB.workUnitTable unit
          for_ found $ \u -> O.updateEntity DB.workUnitTable unit (DB.entity u) {WorkUnit.workUnitAcceptance = "- something else entirely"}
    script
      (setupFixture setup)
      [ (Planner, simpleContract "feature" "test -f feature.txt" "tests/feature.sh" ["feature.txt"])
      , (Implementer, meanwhile edit (candidate [("feature.txt", "on")]))
      ]
    key <- started setup project unit
    run <- untilEnded setup key
    assertEqual ("the run fails: " <> T.unpack (E.runMessage run)) Failed (E.runStage run)
    assertBool "it says what changed" ("What this run was started on changed" `T.isInfixOf` E.runMessage run)
    assertEqual "no candidate was written" Nothing (E.runCandidate run)
    assertEqual "the development branch did not move" (commitIdText (E.runBasis run)) =<< developmentHead path
    assertEqual "the Work Unit is Ready again" Ready =<< columnOf setup unit
 where
  untilEnded setup key = go setup key (600 :: Int)
  go setup key remaining = do
    run <- runOf setup key
    if E.runStage run `L.elem` [Accepted, Attention, Stopped, Failed] || remaining <= 0
      then pure run
      else threadDelay 100000 >> go setup key (remaining - 1)

{- | Puts a clone's Git directory in place of the repository's (the original
is kept aside): it shares every commit, and has Lockstep's branch where the
original has it, so only its identity tells them apart.
-}
replaceGitDirectory :: FilePath -> FilePath -> IO ()
replaceGitDirectory path aside = do
  let
    clone = path <> "-clone"
  branch <- developmentHead path
  _ <- git path ["clone", "-q", path, clone]
  _ <- git clone ["update-ref", "refs/heads/lockstep/development", T.unpack branch]
  renameDirectory (path <> "/.git") aside
  renameDirectory (clone <> "/.git") (path <> "/.git")

-- | Whether the Git directory holds the object (a blob of exactly these bytes).
holdsBlob :: FilePath -> T.Text -> IO Bool
holdsBlob gitDirectory contents = do
  let
    probe = gitDirectory <> "-probe"
  BS.writeFile probe (TE.encodeUtf8 contents)
  blob <- git gitDirectory ["hash-object", "--no-filters", probe]
  objects <- git gitDirectory ["--git-dir", gitDirectory, "cat-file", "--batch-all-objects", "--batch-check=%(objectname)"]
  pure (blob `L.elem` T.lines objects)

replacedRepository :: Assertion
replacedRepository =
  withEngine $ \setup -> do
    let
      service = setupService setup
    -- Replaced after Start was admitted, while the Implementer works: the write is refused.
    (project, path) <- readyProject setup "Swapped"
    unit <- addUnit setup project "Feature"
    let
      aside = serviceHome service <> "/swapped-original.git"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "feature" "test -f feature.txt" "tests/feature.sh" ["feature.txt"])
      , (Implementer, meanwhile (replaceGitDirectory path aside) (candidate [("feature.txt", "swapped work")]))
      ]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    assertBool ("the write is refused: " <> T.unpack (E.runMessage waiting)) ("may not be written now" `T.isInfixOf` E.runMessage waiting)
    assertEqual "no candidate" Nothing (E.runCandidate waiting)
    let
      basis = commitIdText (E.runBasis waiting)
    assertEqual "the replacement's branch did not move" basis =<< developmentHead path
    assertEqual "the original's branch did not move" basis =<< git path ["--git-dir", aside, "rev-parse", "refs/heads/lockstep/development"]
    assertBool "nothing of the candidate was written in the replacement" . not =<< holdsBlob (path <> "/.git") "swapped work"
    assertBool "nor in the original" . not =<< holdsBlob aside "swapped work"
    until' "the project to say its folder holds another repository" $ do
      state <- setupState service project
      pure $ case state of
        Repository.SetupFailed reason -> "different repository" `T.isInfixOf` reason
        _ -> False
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    -- Replaced after the candidate was written, while the Reviewer works: the branch is not moved.
    (later, laterPath) <- readyProject setup "Swapped later"
    laterUnit <- addUnit setup later "Feature"
    let
      laterAside = serviceHome service <> "/swapped-later-original.git"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "feature" "test -f feature.txt" "tests/feature.sh" ["feature.txt"])
      , (Implementer, candidate [("feature.txt", "later work")])
      , (Reviewer, meanwhile (replaceGitDirectory laterPath laterAside) accept)
      ]
    laterKey <- started setup later laterUnit
    notAccepted <- reaches setup laterKey Attention
    assertBool ("the acceptance is refused: " <> T.unpack (E.runMessage notAccepted)) ("was not accepted" `T.isInfixOf` E.runMessage notAccepted)
    assertEqual "nothing is accepted" Nothing (E.runAccepted notAccepted)
    let
      laterBasis = commitIdText (E.runBasis notAccepted)
    assertEqual "the replacement's branch did not move" laterBasis =<< developmentHead laterPath
    assertEqual "the original's branch did not move" laterBasis =<< git laterPath ["--git-dir", laterAside, "rev-parse", "refs/heads/lockstep/development"]
    orville setup (requestStop laterKey)
    _ <- reaches setup laterKey Stopped
    pure ()

{- | The first write of a project's development branch (R2-B7) is bound to the
folder as the launcher measures it at that Start, and to Lockstep's own
record: a clone sharing the history put in place before the first Start gets
no branch (nor does the original kept aside), and a branch of Lockstep's name
that Lockstep did not make is refused even where it points at the very commit
Lockstep would start from.
-}
firstWrite :: Assertion
firstWrite =
  withEngine $ \setup -> do
    let
      service = setupService setup
      lockstepRefs path = git path ["for-each-ref", "--format=%(refname)", "refs/heads/lockstep/"]
    -- Replaced before the first Start.
    (project, path) <- readyProject setup "First swapped"
    unit <- addUnit setup project "Feature"
    let
      clone = path <> "-clone"
      aside = serviceHome service <> "/first-swapped-original.git"
    _ <- git path ["clone", "-q", path, clone]
    renameDirectory (path <> "/.git") aside
    renameDirectory (clone <> "/.git") (path <> "/.git")
    refused <- start setup project unit
    assertBool ("the first Start is refused: " <> show refused) (either (const True) (const False) refused)
    assertEqual "the replacement gets no branch" "" =<< lockstepRefs path
    assertEqual "nor the original" "" =<< git path ["--git-dir", aside, "for-each-ref", "--format=%(refname)", "refs/heads/lockstep/"]
    assertEqual "nothing was sent to the model" [] =<< promptsTo (setupFixture setup) Planner
    until' "the project to say its folder holds another repository" $ do
      state <- setupState service project
      pure $ case state of
        Repository.SetupFailed reason -> "different repository" `T.isInfixOf` reason
        _ -> False
    -- A branch of Lockstep's name that Lockstep did not make, at the commit it would start from.
    (foreign', foreignPath) <- readyProject setup "First foreign"
    foreignUnit <- addUnit setup foreign' "Feature"
    tip <- git foreignPath ["rev-parse", "HEAD"]
    _ <- git foreignPath ["update-ref", "refs/heads/lockstep/development", T.unpack tip]
    for_ [1 :: Int, 2] $ \_ -> do
      taken <- start setup foreign' foreignUnit
      assertBool ("a foreign branch is refused: " <> show taken) (either ("no record of making" `T.isInfixOf`) (const False) taken)
      assertEqual "it is left where it was" tip =<< developmentHead foreignPath
    recorded <- Repository.repositoryDevelopmentHead . DB.entity . viewRepository <$> loadView service foreign'
    assertEqual "Lockstep records no branch of its own" Nothing recorded
    assertEqual "nothing was sent to the model" [] =<< promptsTo (setupFixture setup) Planner

{- | R2-B4, through the engine. The basis holds a link @tests@ to a sentinel
directory outside the workspace, and the Contract a protected test
@tests/a.sh@: test first refuses the Contract before any workspace is
restored, and the sentinel is unchanged. Then, between checks, what an
earlier check left beside the candidate is removed, but what it declares it
builds for later checks.
-}
treeAndLeftovers :: Assertion
treeAndLeftovers =
  withEngine $ \setup -> do
    let
      service = setupService setup
      outside = serviceHome service <> "/sentinel-outside"
    createDirectory outside
    BS.writeFile (outside <> "/sentinel") "untouched\n"
    (project, path) <- readyProject setup "Linked"
    unit <- addUnit setup project "Feature"
    createSymbolicLink outside (path <> "/tests")
    _ <- git path ["add", "tests"]
    _ <- git path ["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "commit", "-q", "-m", "a link out of the repository"]
    let
      through = contract [("feature", "test -f feature.txt")] [("tests/a.sh", "exit 0\n")] ["feature.txt"]
      leaving =
        (contract [("feature", "test -f feature.txt"), ("leave", "echo x > stray.txt && mkdir -p build && echo out > build/o"), ("after", "test ! -e stray.txt && test -f build/o")] [("checks/feature.sh", "exit 0\n")] ["feature.txt"])
          { specOutputs = [("leave", ["build/"])]
          }
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson through))
      , (Planner, answering (contractJson leaving))
      , (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    key <- startedWhenAdmitted setup project unit
    done <- reaches setup key Accepted
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "the Planner is told the protected test cannot be put in place" (L.any (\p -> "the protected tests cannot be put in place" `T.isInfixOf` p && "do not fit the project's files" `T.isInfixOf` p && "tests/a.sh" `T.isInfixOf` p) planner)
    assertEqual "the sentinel directory holds only its file" ["sentinel"] =<< listDirectory outside
    assertEqual "the sentinel is unchanged" "untouched\n" =<< BS.readFile (outside <> "/sentinel")
    checks <- checksOf setup key
    assertBool
      ("the later check saw the declared output and not the leftover: " <> show (fmap (\c -> (E.checkName c, E.checkOutcome c)) checks))
      (L.any (\c -> E.checkName c == "after" && E.checkOutcome c == E.CheckPassed) checks)
    assertEqual "the work is accepted" "on" =<< git path ["show", T.unpack (maybe "" commitIdText (E.runAccepted done)) <> ":feature.txt"]

guardedChanges :: Assertion
guardedChanges =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
    (project, location) <- readyProject setup "Guarded"
    first <- addUnit setup project "First"
    other <- addUnit setup project "Other"
    let
      form name test = setupForm [("name", name), ("kind", "new"), ("repository", "create"), ("location", location), ("test", test)]
      configure = post service cookie (projectPath project <> "/configuration")
      testCommand = configTestCommand . Project.projectConfiguration . DB.entity . viewProject <$> loadView service project
    unchanged <- testCommand
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- started setup project first
    until' "the Planner to be invoked" (readIORef planning)
    -- The project's settings the run is bound to.
    changed <- configure (form "Guarded" "make test")
    assertEqual "changing the test command is refused" 409 (replyStatus changed)
    assertBool "the person is told why" ("Stop that run before changing them" `T.isInfixOf` replyBody changed)
    assertEqual "the test command is unchanged" unchanged =<< testCommand
    renamed <- configure (form "Guarded and renamed" "")
    assertEqual "renaming is allowed" 303 (replyStatus renamed)
    -- The Work Unit's prerequisites.
    linked <- addDependency service (setupCookie setup) first other
    assertBool "adding a prerequisite to the running unit is refused" (replyStatus linked /= 303)
    edges <- orville setup (O.findEntitiesBy DB.dependencyTable (O.where_ (O.fieldEquals DB.dependencyUnitField first)))
    assertBool "no prerequisite was added" (L.null edges)
    -- The Work Unit itself.
    current <- orville setup (O.findEntity DB.workUnitTable first) >>= maybe (assertFailure "the unit is gone") pure
    let
      unitNow = DB.entity current
    edited <-
      orville setup . saveUnit first (WorkUnit.workUnitRevision unitNow) $
        UnitEdit
          { editTitle = WorkUnit.workUnitTitle unitNow
          , editDescription = "something else"
          , editAcceptance = "- something else entirely"
          , editColumn = InProgress
          }
    assertBool "editing the running unit is refused" (edited /= Applied)
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    -- Once the run ended, all of it may change.
    afterwards <- configure (form "Guarded and renamed" "make test")
    assertEqual "the setting is saved once no run works" 303 (replyStatus afterwards)
    assertEqual "the test command changed" "make test" =<< testCommand
    relinked <- addDependency service (setupCookie setup) first other
    assertEqual "the prerequisite is added once no run works" 303 (replyStatus relinked)

startRaces :: Assertion
startRaces =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
    (a, _) <- readyProject setup "Racing"
    (b, _) <- readyProject setup "Racer"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    -- Simultaneous Starts in two projects, for the one place there is: exactly one run.
    engineersAtOnce setup 1
    for_ [1 :: Int .. 3] $ \_ -> do
      planning <- newIORef False
      script (setupFixture setup) [(Planner, waitingForCancel planning)]
      (left, right) <- concurrently (start setup a unitA) (start setup b unitB)
      case (left, right) of
        (Right key, Left _) -> assertBool "the other is refused for want of a place" (refusedForSlot right) >> stopped setup planning key
        (Left _, Right key) -> assertBool "the other is refused for want of a place" (refusedForSlot left) >> stopped setup planning key
        _ -> assertFailure ("exactly one Start must win: " <> show (fmap identityText left, fmap identityText right))
    -- A Start racing a change of the project's folder: one of them, never both.
    for_ [1 :: Int .. 3] $ \i -> do
      planning <- newIORef False
      script (setupFixture setup) [(Planner, waitingForCancel planning)]
      let
        location = serviceHome service <> "/Racing-" <> show i
        moved = setupForm [("name", "Racing"), ("kind", "new"), ("repository", "create"), ("location", location)]
      (begun, change) <- concurrently (start setup a unitA) (post service cookie (projectPath a <> "/configuration") moved)
      case begun of
        Right key -> do
          assertEqual "the folder change is refused while the run works" 409 (replyStatus change)
          stopped setup planning key
        Left _ -> do
          assertEqual "the folder change won" 303 (replyStatus change)
          assertReady "the moved repository is set up" =<< waitForSetup service a
          -- The Planner step was not used: take it back.
          atomicModifyIORef' (fixtureSteps (setupFixture setup)) (\s -> (L.drop 1 s, ()))
    -- An answered run waits, Paused, while another project's run has the only place; then it goes on by itself.
    script (setupFixture setup) [(Planner, providerFailure "not now")]
    waiting <- startedWhenAdmitted setup a unitA
    _ <- reaches setup waiting Attention
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    working <- started setup b unitB
    until' "the other Planner to be invoked" (readIORef planning)
    resume setup waiting ""
    threadDelay 3000000
    assertEqual "it waits while the other works" Paused . E.runStage =<< runOf setup waiting
    script (setupFixture setup) [(Planner, providerFailure "again")]
    orville setup (requestStop working)
    _ <- reaches setup working Stopped
    _ <- reaches setup waiting Attention
    orville setup (requestStop waiting)
    _ <- reaches setup waiting Stopped
    pure ()
 where
  -- The winning run is planning; it is stopped, so the next round starts from nothing running.
  stopped setup planning key = do
    until' "the Planner to be invoked" (readIORef planning)
    orville setup (requestStop key)
    void (reaches setup key Stopped)

throughThePages :: Assertion
throughThePages =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Pages"
    unit <- addUnit setup project "Packaged"
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
      page = projectPath project
      unitPage = "/work/" <> T.unpack (identityText unit)
      shows' reply text = assertBool ("the page shows " <> show text) (text `T.isInfixOf` replyBody reply)
    planning <- newIORef False
    release <- newIORef False
    script
      (setupFixture setup)
      [ (Planner, heldUntil planning release (answering (contractJson (contract [("build", "mkdir -p build && cp hello.txt build/hello.out && grep -q packaged build/hello.out")] [("tests/hello.sh", "# protected\n")] ["hello.txt", ".gitignore"]) {specArtifact = Just "build/hello.out"})))
      , -- The provider reports none of its usage, so a person must authorize more.
        (Implementer, answeringUnmetered (implementerJson "candidate" ""))
      ]
    idle <- get service cookie page
    shows' idle "Start the Engineer"
    startsEngineer setup project
    until' "the Planner to be invoked" (readIORef planning)
    runs <- runsOf setup unit
    key <- case runs of
      [r] -> pure (DB.entityKey r)
      _ -> assertFailure ("one run was expected, not " <> show (L.length runs))
    working <- get service cookie page
    for_ ["Planning for", "Running for", "Pause", "Stop", "every 2s"] (shows' working)
    -- Starting a working Engineer again changes nothing.
    startsEngineer setup project
    assertEqual "still one run" 1 . L.length =<< runsOf setup unit
    -- Pause lets the invocation under way finish, and the run waits there.
    paused <- post service cookie (page <> "/engineering/pause") =<< controlFields setup project
    assertEqual "Pause is answered with the Overview" 303 (replyStatus paused)
    pausing <- get service cookie page
    shows' pausing "Pausing once what it is doing now ends"
    atomicModifyIORef' release (const (True, ()))
    held <- reaches setup key Paused
    assertBool "its usage stays known" (not (E.runUsageUnknown held))
    waitingToGoOn <- get service cookie page
    for_ ["Paused", "Continue"] (shows' waitingToGoOn)
    threadDelay 2500000
    assertEqual "it goes nowhere while it is paused" Paused . E.runStage =<< runOf setup key
    continued <- post service cookie (page <> "/engineering/continue") =<< controlFields setup project
    assertEqual "Continue is answered with the Overview" 303 (replyStatus continued)
    unknown <- reaches setup key Attention
    assertBool ("its usage is unknown: " <> T.unpack (E.runMessage unknown)) (E.runUsageUnknown unknown)
    waiting <- get service cookie page
    for_ ["Answer and resume", "Needs your attention", "Authorize a new allowance although some usage is unknown"] (shows' waiting)
    unauthorized <- post service cookie (page <> "/engineering/resume") [("answer", "Go on")]
    assertEqual "Resume without the authorization is refused" 409 (replyStatus unauthorized)
    shows' unauthorized "usage is unknown"
    script
      (setupFixture setup)
      [ (Implementer, candidate [("hello.txt", "packaged"), (".gitignore", "build/\n")])
      , (Reviewer, accept)
      ]
    displayed <- controlFields setup project
    resumed <- post service cookie (page <> "/engineering/resume") (displayed <> [("run", T.unpack (identityText key)), ("episode", T.unpack (episodeText (E.runStageSince unknown))), ("answer", "Package hello.txt as hello.out"), ("renew_usage", "on")])
    assertEqual "Resume is answered with the Overview" 303 (replyStatus resumed)
    accepted <- reaches setup key Accepted
    result <- acceptedOf accepted
    told <- promptsTo (setupFixture setup) Implementer
    assertBool "the Implementer is told the person's answer" (L.any ("Package hello.txt as hello.out" `T.isInfixOf`) told)
    -- Every page of continuous engineering, as the owner sees it.
    for_ [("/", "Engineers working"), ("/engineers", "Pages Engineer"), ("/settings/resources", "Shared resource limits"), ("/settings/providers", "limits and use"), ("/settings/models", "For each activity"), (page <> "/settings", "Save Engineer configuration")] $ \(at, text) -> do
      reply <- get service cookie at
      assertEqual at 200 (replyStatus reply)
      shows' reply text
    review <- get service cookie (page <> "/review")
    for_ ["Revision 1", "tests/hello.sh", "passed", "build/", "Download hello.out", "+packaged", "Accept: move to Done", "Planner", "Reviewer", commitIdText result] (shows' review)
    artifact <- get service cookie (page <> "/runs/" <> T.unpack (identityText key) <> "/artifact")
    assertEqual "the artifact is downloaded" 200 (replyStatus artifact)
    assertEqual "the artifact is what the check built" "packaged" (replyBody artifact)
    other <- get service cookie (page <> "/runs/" <> T.unpack (identityText unit) <> "/artifact")
    assertEqual "no other run's artifact" 404 (replyStatus other)
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson (contract [("loud", "grep -q HELLO hello.txt")] [("tests/loud.sh", "# loud\n")] ["hello.txt"])))
      , (Implementer, candidate [("hello.txt", "HELLO")])
      , (Reviewer, accept)
      ]
    corrected <- post service cookie (unitPage <> "/decision/correct") (decision key result <> [("correction", "Say hello louder")])
    assertEqual "the correction is answered with the queue" 303 (replyStatus corrected)
    refused <- post service cookie (unitPage <> "/decision/accept") (decision key result)
    assertEqual "work that is not In review cannot be accepted" 409 (replyStatus refused)
    -- The Engineer is running: it takes the corrected work by itself.
    untilWithin 30 "the Engineer to take the corrected work" ((== 2) . L.length <$> runsOf setup unit)
    second <- runsOf setup unit
    secondKey <- case L.filter ((/= key) . DB.entityKey) second of
      [r] -> DB.entityKey r <$ reaches setup (DB.entityKey r) Accepted
      _ -> assertFailure "the corrected unit did not start again"
    secondResult <- acceptedOf =<< runOf setup secondKey
    corrections <- promptsTo (setupFixture setup) Planner
    assertBool "the Planner is told the correction" (L.any ("Say hello louder" `T.isInfixOf`) corrections)
    stale <- post service cookie (unitPage <> "/decision/accept") (decision key result)
    assertEqual "accepting the earlier result is refused" 409 (replyStatus stale)
    assertEqual "the unit still waits" InReview =<< columnOf setup unit
    done <- post service cookie (unitPage <> "/decision/accept") (decision secondKey secondResult)
    assertEqual "accepting is answered with the queue" 303 (replyStatus done)
    assertEqual "accepted work is Done" Done =<< columnOf setup unit

decisions :: Assertion
decisions =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Decisions"
    base <- addUnit setup project "Base"
    upper <- addUnit setup project "Upper"
    linked <- addDependency (setupService setup) (setupCookie setup) upper base
    assertEqual "the dependency is added" 303 (replyStatus linked)
    script
      (setupFixture setup)
      [ (Planner, simpleContract "base" "test -f base.txt" "tests/base.sh" ["base.txt"])
      , (Implementer, candidate [("base.txt", "base")])
      , (Reviewer, accept)
      ]
    baseRun <- started setup project base
    baseResult <- acceptedOf =<< reaches setup baseRun Accepted
    script
      (setupFixture setup)
      [ (Planner, simpleContract "upper" "test -f base.txt && test -f upper.txt" "tests/upper.sh" ["upper.txt"])
      , (Implementer, candidate [("upper.txt", "upper")])
      , (Reviewer, accept)
      ]
    upperRun <- started setup project upper
    upperResult <- acceptedOf =<< reaches setup upperRun Accepted
    wrong <- accepts setup upper (Decided upperRun baseResult)
    assertBool "a decision about another result is refused" (either ("no longer the one waiting" `T.isInfixOf`) (const False) wrong)
    wrongRun <- accepts setup upper (Decided baseRun upperResult)
    assertBool "a decision about another run is refused" (either ("no longer the one waiting" `T.isInfixOf`) (const False) wrongRun)
    assertEqual "the unit still waits" InReview =<< columnOf setup upper
    done <- accepts setup upper (Decided upperRun upperResult)
    assertEqual "the right decision is taken" (Right ()) done
    corrected <- corrects setup base (Decided baseRun baseResult) "The base must say more."
    assertEqual "the prerequisite is corrected" (Right ()) corrected
    assertEqual "it is Ready again" Ready =<< columnOf setup base
    assertEqual "what was accepted on top of it is reopened" Ready =<< columnOf setup upper
    twice <- corrects setup base (Decided baseRun baseResult) "Again."
    assertBool "a second correction of the same result is refused" (either (const True) (const False) twice)
    -- The prerequisite accepted again, what stands on it is revalidated: its own checks, on the new head, and no model call.
    script
      (setupFixture setup)
      [ (Planner, simpleContract "base" "test \"$(cat base.txt)\" = more" "tests/more.sh" ["base.txt"])
      , (Implementer, candidate [("base.txt", "more")])
      , (Reviewer, accept)
      ]
    baseAgain <- started setup project base
    newHead <- acceptedOf =<< reaches setup baseAgain Accepted
    upperAgain <- started setup project upper
    revalidated <- reaches setup upperAgain Accepted
    claimIncludes setup upperAgain ["revalidates", "StartUnit", "Technical", "InReview", "verdictSatisfied = True"]
    assertEqual "it revalidates the accepted run" (Just upperRun) (E.runRevalidates revalidated)
    assertEqual "nothing changed: the head is its result" (Just newHead) (E.runAccepted revalidated)
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun upperAgain)))
    assertEqual "no role was invoked" 0 (L.length invocations)
    assertBool "its checks ran again" . L.any (\c -> E.checkName c == "upper" && E.checkOutcome c == E.CheckPassed) =<< checksOf setup upperAgain
    assertEqual "it waits for the person again" InReview =<< columnOf setup upper

claimIncludes :: Setup -> RunId -> [T.Text] -> Assertion
claimIncludes setup key expected = do
  notices <- orville setup (O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticeRunField (Just key))))
  let
    bodies = fmap (noticeBody . DB.entity) notices
  assertBool ("expected one claim containing " <> show expected <> " in " <> show bodies) (L.any (\body -> L.all (`T.isInfixOf` body) expected) bodies)

{- | Two Engineers, started once, work at the same time and go on by
themselves: each role waits until the other project's is working too, so the
test passes only if they overlap. Work whose prerequisite is not finished is
skipped, keeping its place, and the page says so.
-}
continuous :: Assertion
continuous =
  withEngine $ \setup -> do
    (left, leftPath) <- readyProject setup "Left"
    (right, rightPath) <- readyProject setup "Right"
    blocked <- addUnit setup left "Blocked"
    first <- addUnit setup left "First"
    second <- addUnit setup left "Second"
    only <- addUnit setup right "Only"
    _ <- post (setupService setup) (Just (setupCookie setup)) (projectPath left <> "/work") [("title", "Later"), ("column", "backlog")]
    later <- unitNamed (setupService setup) left "Later"
    linked <- addDependency (setupService setup) (setupCookie setup) blocked later
    assertEqual "the dependency is added" 303 (replyStatus linked)
    working <- newIORef (0 :: Int)
    let
      -- Each unit adds the next file its project lacks.
      next directory = do
        present <- doesFileExist (directory <> "/one.txt")
        pure (if present then "two" else "one" :: T.Text)
      plan directory cancel = do
        atomicModifyIORef' working (\n -> (n + 1, ()))
        untilWithin 30 "the other Engineer to work at the same time" ((>= 2) <$> readIORef working)
        name <- next directory
        simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"] directory cancel
      implement directory cancel = do
        name <- next directory
        candidate [(T.unpack name <> ".txt", name)] directory cancel
    script (setupFixture setup) (L.concat (L.replicate 3 [(Planner, plan), (Implementer, implement), (Reviewer, accept)]))
    startsEngineer setup left
    startsEngineer setup right
    let
      described unit = do
        column <- columnOf setup unit
        runs <- runsOf setup unit
        pure $ case L.reverse runs of
          r : _ -> "\n  " <> show column <> ", its last run " <> T.unpack (stageText (E.runStage (DB.entity r))) <> ": " <> T.unpack (E.runMessage (DB.entity r)) <> " (waiting: " <> T.unpack (E.runWaiting (DB.entity r)) <> ")"
          [] -> "\n  " <> show column <> ", no run"
      -- What each Implementer was told: a retry carries what the attempt before it came to.
      told = L.concatMap (\p -> "\n  Implementer told: …" <> T.unpack (T.takeEnd 700 p)) <$> promptsTo (setupFixture setup) Implementer
      state = do
        units <- traverse described [first, second, only]
        prompts <- told
        pure (L.concat units <> prompts)
    untilWithinShowing 120 "all the eligible work to be accepted" state $
      L.all (== InReview) <$> traverse (columnOf setup) [first, second, only]
    assertEqual "the blocked work keeps its place" Ready =<< columnOf setup blocked
    page <- get (setupService setup) (Just (setupCookie setup)) (projectPath left)
    assertBool "the page says it is skipped, and for what" ("Blocked is skipped until Later is finished" `T.isInfixOf` replyBody page)
    for_ [(leftPath, "two"), (rightPath, "one")] $ \(path, name) ->
      assertEqual "each project's work is on its own branch" name =<< git path ["show", "refs/heads/lockstep/development:" <> T.unpack name <> ".txt"]
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable mempty)
    assertBool "every invocation is attributed to the account" (L.all (isJust . E.invocationAccount . DB.entity) invocations)

{- | A run that waits for a person's answer does not hold up its Engineer: it
takes the next work. Answered, the first work goes on in a fresh run on the
head as it is by then, told the answer; the run that asked is kept.
-}
questionsAside :: Assertion
questionsAside =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Questions"
    dependent <- addUnit setup project "Dependent"
    asking <- addUnit setup project "Asking"
    going <- addUnit setup project "Going"
    let
      service = setupService setup
    assertEqual "preview before the dependency" (Just dependent) =<< eligible service project
    revision <- revisionOf service dependent
    linked <- post service (Just (setupCookie setup)) ("/work/" <> T.unpack (identityText dependent) <> "/dependencies") [("revision", revision), ("prerequisite", T.unpack (identityText asking)), ("dependency_kind", "human-approval")]
    assertEqual "link saved" 303 (replyStatus linked)
    assertEqual "preview now skips the dependent" (Just asking) =<< eligible service project
    let
      work name =
        [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
        , (Implementer, candidate [(T.unpack name <> ".txt", name)])
        , (Reviewer, accept)
        ]
    script (setupFixture setup) ((Planner, providerFailure "Which words?") : work "going")
    startsEngineer setup project
    untilWithin 60 "the next work to be accepted meanwhile" ((== InReview) <$> columnOf setup going)
    assertEqual "the question still waits" NeedsAttention =<< columnOf setup asking
    assertEqual "dependent stays in Ready" Ready =<< columnOf setup dependent
    independent <- runsOf setup going
    for_ independent $ \r -> claimIncludes setup (DB.entityKey r) ["Scheduled at intent revision", "StartUnit", identityText going, identityText dependent, identityText asking, "HumanApproval", "No prerequisites recorded"]
    asked <- runsOf setup asking
    key <- case asked of
      [r] -> pure (DB.entityKey r)
      _ -> assertFailure ("one run was expected, not " <> show (L.length asked))
    script (setupFixture setup) (work "asking")
    resume setup key "Use plain words."
    untilWithin 60 "the answered work to be accepted" ((== InReview) <$> columnOf setup asking)
    runs <- runsOf setup asking
    assertEqual "a fresh run continues the one that asked" [(Stopped, Nothing), (Accepted, Just key)] (fmap ((\r -> (E.runStage r, E.runContinues r)) . DB.entity) runs)
    for_ (L.drop 1 runs) $ \r -> claimIncludes setup (DB.entityKey r) ["ContinueRun", identityText key, identityText asking, commitIdText (E.runBasis (DB.entity r))]
    assertEqual "human approval still needed" [] . fmap DB.entityKey =<< runsOf setup dependent
    assertBool "its Planner is told the answer" . L.any ("Use plain words." `T.isInfixOf`) =<< promptsTo (setupFixture setup) Planner
    tree <- git path ["ls-tree", "-r", "--name-only", "refs/heads/lockstep/development"]
    assertBool "both results are there" (L.all (`T.isInfixOf` tree) ["going.txt", "asking.txt"])

{- | The account's own limits: with one invocation at once, a second run says
it waits for the provider; after the provider says a limit was reached,
nothing more is sent and the run says so, without asking a person.
-}
providerSlots :: Assertion
providerSlots =
  withEngine $ \setup -> do
    (a, _) <- readyProject setup "One"
    (b, _) <- readyProject setup "Two"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 1}))
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning), (Planner, providerFailure "You have hit your usage limit.")]
    first <- started setup a unitA
    until' "the first Planner to be invoked" (readIORef planning)
    second <- started setup b unitB
    until' "the second to wait for the provider" (("Waiting for the provider" `T.isInfixOf`) . E.runWaiting <$> runOf setup second)
    assertEqual "only one was invoked" 1 . L.length =<< promptsTo (setupFixture setup) Planner
    orville setup (requestStop first)
    _ <- reaches setup first Stopped
    until' "the second to rest after the limit" (("reached a limit" `T.isInfixOf`) . E.runWaiting <$> runOf setup second)
    threadDelay 3000000
    assertEqual "nothing more was sent" 2 . L.length =<< promptsTo (setupFixture setup) Planner
    assertEqual "no person is asked" Planning . E.runStage =<< runOf setup second
    orville setup (requestStop second)
    void (reaches setup second Stopped)

{- | The provider refuses the sign-in: the run waits (saying so) instead of
asking about its Work Unit, the Engineer's other work stays in Ready, and
once its person has signed in and pressed Check again the run goes on.
-}
signInExpires :: Assertion
signInExpires =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Signed out"
    first <- addUnit setup project "First"
    second <- addUnit setup project "Second"
    script (setupFixture setup) [(Planner, providerFailure "It said: Failed to authenticate. API Error: 401 OAuth access token has expired. Re-authenticate to continue.")]
    startsEngineer setup project
    until' "the run to wait for the sign-in" (L.any (("sign-in has expired" `T.isInfixOf`) . E.runWaiting . DB.entity) <$> runsOf setup first)
    threadDelay 3000000
    assertEqual "nothing more was sent" 1 . L.length =<< promptsTo (setupFixture setup) Planner
    assertEqual "no person is asked about the work" InProgress =<< columnOf setup first
    assertEqual "the next Work Unit is not spent" Ready =<< columnOf setup second
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    orville setup (saveAccount (\account -> account {S.accountSignInNeeded = Nothing}))
    until' "the Planner to be asked again" (readIORef planning)
    runs <- runsOf setup first
    for_ runs $ \r -> do
      orville setup (requestStop (DB.entityKey r))
      void (reaches setup (DB.entityKey r) Stopped)

{- | The service stops while a running Engineer's candidate is being verified:
started again, it finishes the work by itself (its person started it before),
and the verifier slot its run held is free again.
-}
restartContinues :: Assertion
restartContinues =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Restarted"
    unit <- addUnit setup project "Slow"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "slow" "sleep 4; test -f slow.txt" "tests/slow.sh" ["slow.txt"])
      , (Implementer, candidate [("slow.txt", "slow")])
      , (Reviewer, accept)
      ]
    startsEngineer setup project
    untilWithin 10 "the run to start" (not . L.null <$> runsOf setup unit)
    key <-
      runsOf setup unit >>= \found -> case found of
        [r] -> pure (DB.entityKey r)
        _ -> assertFailure "one run was expected"
    untilWithin 30 "the candidate to be verified" ((== Verifying) . E.runStage <$> runOf setup key)
    threadDelay 1500000
    serviceRestart (setupService setup)
    untilWithin 60 "the run to go on by itself" ((== Accepted) . E.runStage <$> runOf setup key)
    assertEqual "each role worked once" [1, 1, 1] =<< for [Planner, Implementer, Reviewer] (fmap L.length . promptsTo (setupFixture setup))
    assertEqual "the Work Unit waits for the person" InReview =<< columnOf setup unit
    until' "every verifier slot to be free" (L.all ((== S.LeaseFree) . S.leaseState . DB.entity) <$> orville setup leases)

-- | Says it is working, then waits until it is released, before taking the step.
heldUntil :: IORef Bool -> IORef Bool -> Step -> Step
heldUntil working release next directory cancel = do
  atomicModifyIORef' working (const (True, ()))
  untilWithin 30 "the role to be released" (readIORef release)
  next directory cancel

recovery :: Assertion
recovery =
  withEngine $ \setup -> do
    let
      service = setupService setup
    (project, path) <- readyProject setup "Recovery"
    unit <- addUnit setup project "Survive"
    let
      -- The launcher answers the service's new request about the same folders, as its watcher does.
      restart = serviceRestart service >> void (applyFolders service)
      -- One unit's work: a file named for it.
      work name =
        script
          (setupFixture setup)
          [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
          , (Implementer, candidate [(T.unpack name <> ".txt", name)])
          , (Reviewer, accept)
          ]
      changeUnit changed acceptance =
        orville setup $ do
          found <- O.findEntity DB.workUnitTable changed
          for_ found $ \u -> O.updateEntity DB.workUnitTable changed (DB.entity u) {WorkUnit.workUnitAcceptance = acceptance}
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- started setup project unit
    until' "the Planner to be invoked" (readIORef planning)
    serviceRestart service
    -- The launcher answers the service's new request about the same folders, as its watcher does.
    _ <- applyFolders service
    run <- runOf setup key
    assertEqual "the interrupted run waits for a person" Attention (E.runStage run)
    assertEqual "it resumes where it was" (Just Planning) (E.runResumeStage run)
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertEqual "the interrupted invocation is recorded" [E.OutcomeInterrupted] (fmap (E.invocationOutcome . DB.entity) invocations)
    assertBool "and settled" (fmap (E.invocationState . DB.entity) invocations == [E.InvocationSettled])
    ended <- readIORef (fixtureEnded (setupFixture setup))
    assertEqual "its end was confirmed" (fmap (E.invocationExchange . DB.entity) invocations) ended
    -- The provider reported none of its usage: that stays unknown after the restart, and only the person's authorization resumes it.
    assertBool "the run records that its usage is unknown" (E.runUsageUnknown run)
    assertBool "a plain Resume is refused" . either ("usage is unknown" `T.isInfixOf`) (const False) =<< resumeWith setup key ""
    -- The service stops in the acceptance transaction, the branch moved but not yet recorded.
    work "ok"
    holdAt (setupFixture setup) AfterBranchMove
    resumeAuthorized setup key ""
    held <- heldAt setup key
    candidateCommit <- maybe (assertFailure "no candidate") (pure . commitIdText) (E.runCandidate held)
    assertEqual "the branch moved" candidateCommit =<< developmentHead path
    restart
    finished <- reaches setup key Accepted
    assertEqual "the acceptance is recorded from the branch" (Just candidateCommit) (fmap commitIdText (E.runAccepted finished))
    view <- loadView service project
    assertEqual "the repository's development head is the candidate" (Just candidateCommit) (fmap commitIdText (Repository.repositoryDevelopmentHead (DB.entity (viewRepository view))))
    -- The service stops in the acceptance transaction before moving the branch: it is moved after the restart.
    second <- addUnit setup project "Second"
    work "two"
    holdAt (setupFixture setup) BeforeBranchMove
    secondKey <- started setup project second
    secondHeld <- heldAt setup secondKey
    assertEqual "the branch did not move yet" (commitIdText (E.runBasis secondHeld)) =<< developmentHead path
    restart
    secondDone <- reaches setup secondKey Accepted
    assertEqual "the branch was moved to the candidate" (fmap commitIdText (E.runAccepted secondDone)) . Just =<< developmentHead path
    -- Stopped before the move, with the Work Unit changed meanwhile: nothing is accepted, the run ends.
    third <- addUnit setup project "Third"
    work "three"
    holdAt (setupFixture setup) BeforeBranchMove
    thirdKey <- started setup project third
    thirdHeld <- heldAt setup thirdKey
    changeUnit third "- changed while it was accepted"
    restart
    unbound <- untilNotAccepting setup thirdKey
    assertEqual ("a changed Work Unit is not accepted: " <> T.unpack (E.runMessage unbound)) Failed (E.runStage unbound)
    assertEqual "the branch was not moved" (commitIdText (E.runBasis thirdHeld)) =<< developmentHead path
    -- Stopped after the move, with the Work Unit changed meanwhile: nothing is recorded, a person decides.
    work "four"
    holdAt (setupFixture setup) AfterBranchMove
    fourthKey <- started setup project third
    fourthHeld <- heldAt setup fourthKey
    changeUnit third "- changed again while it was accepted"
    restart
    waiting <- untilNotAccepting setup fourthKey
    assertEqual ("a person decides: " <> T.unpack (E.runMessage waiting)) Attention (E.runStage waiting)
    assertBool "told what changed" ("What this run was started on changed" `T.isInfixOf` E.runMessage waiting)
    assertEqual "nothing is recorded" Nothing (E.runAccepted waiting)
    assertEqual "the repository's development head is still the basis" (Just (E.runBasis fourthHeld)) . Repository.repositoryDevelopmentHead . DB.entity . viewRepository =<< loadView service project
    orville setup (requestStop fourthKey)
    _ <- reaches setup fourthKey Stopped
    -- Stopped after the move, the folder then holding a clone with the moved branch: it is not taken for the repository.
    (replaced, replacedPath) <- readyProject setup "Recovery replaced"
    fifth <- addUnit setup replaced "Fifth"
    work "five"
    holdAt (setupFixture setup) AfterBranchMove
    fifthKey <- started setup replaced fifth
    fifthHeld <- heldAt setup fifthKey
    replaceGitDirectory replacedPath (serviceHome service <> "/recovery-original.git")
    restart
    unconfirmed <- untilNotAccepting setup fifthKey
    assertEqual ("a person decides: " <> T.unpack (E.runMessage unconfirmed)) Attention (E.runStage unconfirmed)
    assertEqual "nothing is recorded" Nothing (E.runAccepted unconfirmed)
    assertEqual "the recorded development head is still the basis" (Just (E.runBasis fifthHeld)) . Repository.repositoryDevelopmentHead . DB.entity . viewRepository =<< loadView service replaced
    orville setup (requestStop fifthKey)
    _ <- reaches setup fifthKey Stopped
    -- Stopped before the move, the folder then gone: nothing moves while it is; once it is back and set up again, the run is accepted.
    (moving, movingPath) <- readyProject setup "Recovery moved"
    sixth <- addUnit setup moving "Sixth"
    work "six"
    holdAt (setupFixture setup) BeforeBranchMove
    sixthKey <- started setup moving sixth
    sixthHeld <- heldAt setup sixthKey
    renameDirectory movingPath (movingPath <> "-away")
    restart
    away <- untilNotAccepting setup sixthKey
    assertEqual ("a person is asked: " <> T.unpack (E.runMessage away)) Attention (E.runStage away)
    assertEqual "nothing is recorded" Nothing (E.runAccepted away)
    until' "the project to say its folder is not there" $ do
      state <- setupState service moving
      pure $ case state of
        Repository.SetupFailed reason -> "not there" `T.isInfixOf` reason
        _ -> False
    renameDirectory (movingPath <> "-away") movingPath
    assertEqual "the branch did not move" (commitIdText (E.runBasis sixthHeld)) =<< developmentHead movingPath
    retried <- post service (Just (setupCookie setup)) (projectPath moving <> "/repository/retry") []
    assertEqual "the setup is tried again" 303 (replyStatus retried)
    assertReady "the folder is the project's again" =<< waitForSetup service moving
    resume setup sixthKey ""
    sixthDone <- reaches setup sixthKey Accepted
    assertEqual "then the branch is moved to the candidate" (fmap commitIdText (E.runAccepted sixthDone)) . Just =<< developmentHead movingPath
 where
  -- The run, once the Supervisor is held at the armed checkpoint (it is then accepting).
  heldAt setup key = do
    waitHeld setup (600 :: Int)
    run <- runOf setup key
    assertEqual "it is accepting" Accepting (E.runStage run)
    pure run
  waitHeld setup remaining = do
    held <- readIORef (fixtureHeld (setupFixture setup))
    case () of
      _
        | held -> pure ()
        | remaining <= 0 -> assertFailure "the Supervisor did not reach the checkpoint"
        | otherwise -> threadDelay 100000 >> waitHeld setup (remaining - 1)
  untilNotAccepting setup key = go setup key (600 :: Int)
  go setup key remaining = do
    run <- runOf setup key
    if E.runStage run /= Accepting || remaining <= 0
      then pure run
      else threadDelay 100000 >> go setup key (remaining - 1)

adoptedWrites :: Assertion
adoptedWrites =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = setupCookie setup
      path = serviceHome service <> "/Adopted"
    -- The owner's repository: a commit, an uncommitted change and an untracked file.
    createDirectory path
    _ <- git path ["init", "-q", "-b", "main"]
    BS.writeFile (path <> "/README") "the owner's file\n"
    _ <- git path ["add", "README"]
    _ <- git path ["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "commit", "-q", "-m", "the owner's commit"]
    BS.writeFile (path <> "/README") "the owner's uncommitted change\n"
    BS.writeFile (path <> "/scratch.txt") "the owner's untracked file\n"
    project <- createProject service cookie [("name", "Adopted"), ("kind", "existing"), ("repository", "local"), ("location", path)]
    state <- waitForSetup service project
    case state of
      Repository.SetupReady -> pure ()
      Repository.SetupFailed reason -> assertFailure ("the adopted repository is not ready: " <> T.unpack reason)
      other -> assertFailure ("the adopted repository is " <> describeSetup other)
    first <- addUnit setup project "Greeting"
    assertBool "a read-only repository is refused" . refusedReadOnly =<< start setup project first
    settings <- get service (Just cookie) (projectPath project <> "/settings")
    assertBool "the settings offer the write permission" ("Allow Lockstep to write its own branch" `T.isInfixOf` replyBody settings)
    before <- checkout path
    allowed <- post service (Just cookie) (projectPath project <> "/repository/write") [("allow_write", "on")]
    assertEqual "allowing writes answers with the settings" 303 (replyStatus allowed)
    granted <- loadView service project
    assertBool "the permission is recorded with who gave it" (Repository.writable (DB.entity (viewRepository granted)))
    -- The launcher applies the change of access, as its watcher does.
    _ <- applyFolders service
    seen <- newIORef []
    script
      (setupFixture setup)
      [ (Planner, seeing seen ["README", "scratch.txt"] (simpleContract "greeting" "test \"$(cat hello.txt)\" = hello" "tests/greeting.sh" ["hello.txt"]))
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    key <- startedWhenAdmitted setup project first
    _ <- reaches setup key Accepted
    assertEqual "the Planner saw the adopted commit, not the owner's untracked file" [("README", True), ("scratch.txt", False)] =<< readIORef seen
    shown <- git path ["show", "refs/heads/lockstep/development:hello.txt"]
    assertEqual "the accepted work is on Lockstep's branch" "hello" shown
    after <- checkout path
    assertEqual "the owner's HEAD, branch, status and refs are untouched" before after
    readme <- BS.readFile (path <> "/README")
    assertEqual "the owner's uncommitted change is kept" "the owner's uncommitted change\n" readme
    present <- doesFileExist (path <> "/hello.txt")
    assertBool "nothing is written into the owner's checkout" (not present)
    revoked <- post service (Just cookie) (projectPath project <> "/repository/write") []
    assertEqual "revoking answers with the settings" 303 (replyStatus revoked)
    _ <- applyFolders service
    second <- addUnit setup project "Farewell"
    assertBool "after revoking, the Engineer is refused again" . refusedReadOnly =<< start setup project second

{- | The service stops while a role's invocation really runs: the real
invoker (@runtime/provider/invoker@) runs a stand-in CLI that starts a child
in its process group and waits on another, as a long model call does (in this
test's own container; nothing reaches a model provider). Nothing cancels the
invocation as the service stops, as when its process is killed. When the
service starts again, the invocation is cancelled through the provider, every
process of its group ends, and the run waits for a person.
-}
liveInterruption :: Assertion
liveInterruption =
  {- The stand-in answers the invoker's sign-in check (R5 review B1: a run is
  sent only once the CLI says it is signed in with the account's method) as a
  subscription sign-in, as the real CLI signed in on claude.ai does. -}
  withEngine $ \setup -> withInvoker "#!/bin/sh\nif [ \"$1\" = auth ]; then echo '{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}'; exit 0; fi\nsleep 300 &\nsleep 301\n" $ do
    (project, _) <- readyProject setup "Live"
    unit <- addUnit setup project "Feature"
    throughExchange (setupFixture setup)
    key <- started setup project unit
    (name, group) <- startedInvocation
    assertBool "the CLI's process group runs" =<< groupAlive group
    serviceRestart (setupService setup)
    _ <- applyFolders (setupService setup)
    run <- reaches setup key Attention
    assertEqual "it resumes where it was" (Just Planning) (E.runResumeStage run)
    until' "every process of the CLI's group to end" (not <$> groupAlive group)
    ending <- BS.readFile (exchangeRoot <> "/" <> name <> "/exit.json")
    assertBool ("the provider says it was cancelled: " <> show ending) ("\"cancelled\"" `BS.isInfixOf` ending)
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertEqual "the interrupted invocation is recorded" [E.OutcomeInterrupted] (fmap (E.invocationOutcome . DB.entity) invocations)
    assertBool "and settled" (fmap (E.invocationState . DB.entity) invocations == [E.InvocationSettled])
    assertEqual "it is the one that ran" [T.pack name] (fmap (E.invocationExchange . DB.entity) invocations)

{- | Two invocations at once, each of whose CLI starts a process in a session
of its own (it leaves the CLI's process group): cancelling one ends all of
it, and nothing of the other.
-}
invocationsApart :: Assertion
invocationsApart =
  withInvoker "#!/bin/sh\nsetsid sleep 300 &\necho $! > escaped\nsleep 301\n" $ do
    for_ ["one", "two"] $ \name -> do
      createDirectory (exchangeRoot <> "/" <> name)
      BS.writeFile (exchangeRoot <> "/" <> name <> "/request.json") "{\"v\": 1, \"kind\": \"status\", \"timeout_seconds\": 300}"
    one <- escapedFrom "one"
    two <- escapedFrom "two"
    BS.writeFile (exchangeRoot <> "/one/cancel") ""
    untilWithin 30 "the first to be settled" (doesFileExist (exchangeRoot <> "/one/exit.json"))
    assertBool "nothing of the first is left" . not =<< alive one
    threadDelay 1000000
    assertBool "the other's process still runs" =<< alive two
    assertBool "the other did not end" . not =<< doesFileExist (exchangeRoot <> "/two/exit.json")
    BS.writeFile (exchangeRoot <> "/two/cancel") ""
    untilWithin 30 "the other to be settled" (doesFileExist (exchangeRoot <> "/two/exit.json"))
    assertBool "nothing of the other is left" . not =<< alive two
 where
  alive pid = doesFileExist ("/proc/" <> pid <> "/stat")
  escapedFrom name = do
    let
      file = "/tmp/work/" <> name <> "/escaped"
      recorded = either (const "") (T.strip . TE.decodeUtf8) <$> tryAny (BS.readFile file)
    until' ("the process of " <> name) (not . T.null <$> recorded)
    T.unpack <$> recorded

{- | Only a settled receipt confirms an invocation ended (R2-B6). Here the test
plays the provider by hand: its receipt says the CLI exited but not that its
processes are gone, then it is unreadable. Either way the invocation stays
quarantined, its usage unknown, and a Resume dispatches nothing. Once the
receipt says it settled, the Supervisor confirms the end by itself and the
run goes on.
-}
receiptsAreProof :: Assertion
receiptsAreProof =
  withExchange . withEngine $ \setup -> do
    (project, _) <- readyProject setup "Receipts"
    unit <- addUnit setup project "Feature"
    throughExchange (setupFixture setup)
    key <- started setup project unit
    let
      receipt name = BS.writeFile (exchangeRoot <> "/" <> T.unpack name <> "/exit.json")
      invocationsOf = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
      quarantined description = do
        waiting <- reaches setup key Attention
        assertBool (description <> ": a person is told: " <> T.unpack (E.runMessage waiting)) ("could not be confirmed ended" `T.isInfixOf` E.runMessage waiting)
        assertBool (description <> ": the invocation stays quarantined") . (== [E.InvocationUnsettled]) . fmap E.invocationState =<< invocationsOf
        assertBool (description <> ": its usage is unknown") (E.runUsageUnknown waiting)
    first <- requested setup key invocationsOf []
    receipt first "{\"outcome\": \"exited\", \"code\": 0}"
    quarantined "a receipt that does not say it settled"
    receipt first "{\"outcome\": "
    resumeAuthorized setup key ""
    threadDelay 5000000
    assertEqual "an unreadable receipt: the run is held" Paused . E.runStage =<< runOf setup key
    assertBool "an unreadable receipt: the invocation stays quarantined" . (== [E.InvocationUnsettled]) . fmap E.invocationState =<< invocationsOf
    receipt first "{\"outcome\": \"cancelled\", \"settled\": true}"
    -- Settled now, but it reported no usage: what it used since the last authorization is not known.
    renewed <- reaches setup key Attention
    assertBool ("settled without usage, it asks for authorization again: " <> T.unpack (E.runMessage renewed)) ("authorize usage again" `T.isInfixOf` E.runMessage renewed)
    assertBool "the invocation is settled" . (== [E.InvocationSettled]) . fmap E.invocationState =<< invocationsOf
    assertBool "its usage is unknown" (E.runUsageUnknown renewed)
    resumeAuthorized setup key ""
    second <- requested setup key invocationsOf [first]
    receipt second "{\"outcome\": \"refused\", \"detail\": \"no model here\", \"settled\": true}"
    _ <- reaches setup key Attention
    assertBool "once the end is confirmed, every invocation is settled" . L.all ((== E.InvocationSettled) . E.invocationState) =<< invocationsOf
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    pure ()

{- | R5 review 2 (B2): a metered invocation's reported cost is held to the
bound it was sent with, by every activity alike. A Planner that says it cost
\$0.65 against a $0.10 bound: its answer is not used, its cost is recorded as
reported, and the run waits for a person, saying why. Nothing more is sent on
the account (a briefing waits) until the person authorizes spending again,
while another account's work goes on. Authorized again, a briefing that also
passes its bound fails the same way, and the account is held again.
-}
costOverrunHeld :: Assertion
costOverrunHeld =
  withEngine $ \setup -> do
    console <- orville setup (addAccount "console" "Console" ClaudeCode Metered) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn console Nothing True)
    orville setup (saveAccountOf console (\a -> a {S.accountSpendLimitMicros = Just 5000000, S.accountInvocationCapMicros = Just 100000}))
    (project, _) <- readyProject setup "Overrun"
    (other, _) <- readyProject setup "Elsewhere"
    orville setup (configureEngineer project (Just (fmap (\role -> S.RoleOverride role Nothing Nothing (Just console) Nothing Nothing) [Planner, Implementer, Reviewer, Bard])) Nothing)
    unit <- addUnit setup project "Paid"
    otherUnit <- addUnit setup other "Free"
    o <- owner setup
    let
      fixture = setupFixture setup
      human = DB.entityKey (ownerHuman o)
      costing micros step directory cancel = (\r -> r {M.roleCostMicros = Just micros}) <$> step directory cancel
      consoleCalls = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationAccountField (Just console)) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))
      overruns = do
        now <- Time.getCurrentTime
        orville setup (accountOf console) >>= maybe (assertFailure "no account") (fmap spendOverrun . orville setup . (`accountSpend` now))
    script fixture [(Planner, costing 650000 (simpleContract "paid" "test -f paid.txt" "tests/paid.sh" ["paid.txt"]))]
    r <- started setup project unit
    waiting <- reaches setup r Attention
    assertBool ("the run says why: " <> T.unpack (E.runMessage waiting)) ("costing $0.65, more than the $0.10 it was authorized to spend" `T.isInfixOf` E.runMessage waiting)
    planned <- consoleCalls
    assertEqual "its cost is recorded as reported, over its bound" [(E.OutcomeOverLimit, Just 100000, Just 650000)] (fmap (\i -> (E.invocationOutcome i, E.invocationBudgetMicros i, E.invocationCostMicros i)) planned)
    assertEqual "its answer was not used: nothing was implemented" 0 . L.length =<< promptsTo fixture Implementer
    assertEqual "the account counts the overrun" 1 =<< overruns
    assertBool "and needs a person" =<< orville setup (accountNeedsPerson console)
    -- Nothing more is sent on it: a briefing on it waits.
    script fixture [(Bard, costing 300000 (answering (briefed "Costly.")))]
    briefing <- orville setup (askBriefing human (OneProject project) T.empty) >>= either (assertFailure . T.unpack) pure
    -- Another account's work goes on meanwhile.
    script
      fixture
      [ (Planner, simpleContract "free" "test -f free.txt" "tests/free.sh" ["free.txt"])
      , (Implementer, candidate [("free.txt", "free")])
      , (Reviewer, accept)
      ]
    elsewhere <- started setup other otherUnit
    void (reaches setup elsewhere Accepted)
    assertEqual "nothing more was sent on the held account" 1 . L.length =<< consoleCalls
    assertEqual "the briefing waits" (Just BriefingQueued) . fmap briefingState =<< briefingNow setup briefing
    -- The person authorizes spending again: the briefing is sent, and passes its bound too.
    now <- Time.getCurrentTime
    orville setup (saveAccountOf console (\a -> a {S.accountAllowanceSince = now}))
    untilWithin 60 "the briefing to end" ((== Just BriefingFailed) . fmap briefingState <$> briefingNow setup briefing)
    failed <- briefingNow setup briefing >>= maybe (assertFailure "the briefing is gone") pure
    assertBool ("the briefing says why: " <> T.unpack (briefingDetail failed)) ("more than the $0.10 it was authorized to spend" `T.isInfixOf` briefingDetail failed)
    assertEqual "its answer is not used" Nothing (briefingOutput failed)
    briefed' <- L.drop 1 <$> consoleCalls
    assertEqual "the Bard's cost is recorded as reported" [(Bard, E.OutcomeOverLimit, Just 300000)] (fmap (\i -> (E.invocationRole i, E.invocationOutcome i, E.invocationCostMicros i)) briefed')
    assertEqual "the account is held again" 1 =<< overruns

{- | R5 review 2 (B1): a sign-in change has an identity, through the real
Settings actions, the real invoker and a stand-in CLI held where the test
says. A check held with the old credentials' answer while a sign-out begins
never lifts the gate that sign-out set; nothing is admitted on the account
while it runs, and Check again is refused until it has ended. A new sign-in
first ends the sign-out still running, confirmed, and begins only then. A code
goes only to the sign-in the page named, while it is the account's current
one; that sign-in's own check, after it ended, lifts the gate, and the work
waiting on the account goes on.
-}
authChangeIdentity :: Assertion
authChangeIdentity =
  withEngine $ \setup -> withInvoker authStandIn $ do
    for_ [holdStatus, holdLogin, holdLogout, statusSaid, codeGiven] removePathForcibly
    account <- DB.entityKey <$> theAccount setup
    (project, _) <- readyProject setup "Credentials"
    unit <- addUnit setup project "Held"
    let
      fixture = setupFixture setup
      act name = post (setupService setup) (Just (setupCookie setup)) ("/settings/accounts/" <> T.unpack (identityText account) <> "/" <> name)
      gate = (>>= S.accountSignInNeeded . DB.entity) <$> orville setup (accountOf account)
      lastChange = (>>= S.accountAuthChange . DB.entity) <$> orville setup (accountOf account)
      says = BS.writeFile statusSaid
      hold file = BS.writeFile file ""
      -- The invoker publishes started.json before the CLI reads its answer.
      -- Wait for that read, otherwise changing the answer races the first CLI.
      statusAsked = doesFileExist statusRead
    says signedIn'
    first <- act "status" []
    assertEqual "a check with nothing changing is answered" 303 (replyStatus first)
    assertBool "and confirms the sign-in" . isNothing =<< gate
    {- Two checks at once: the first, told it is signed out, is held while a
    second, told it is signed in, is answered and lifts the gate. Let go, the
    first reads its own answer, not the second's, and holds the account. -}
    says signedOut'
    removePathForcibly statusRead
    BS.writeFile holdStatus signedOut'
    withAsync (act "status" []) $ \outCheck -> do
      until' "the first check's status to run" statusAsked
      says signedIn'
      inCheck <- act "status" []
      assertEqual "the second check is answered while the first is held" 303 (replyStatus inCheck)
      assertBool "and its answer lifts the gate" . isNothing =<< gate
      removePathForcibly holdStatus
      void (wait outCheck)
    assertBool "the first check's own answer, signed out, holds the account" . isJust =<< gate
    again <- act "status" []
    assertEqual "checked again" 303 (replyStatus again)
    assertBool "the sign-in is confirmed again" . isNothing =<< gate
    -- A check held with the old credentials' answer, while a sign-out begins.
    removePathForcibly statusRead
    BS.writeFile holdStatus signedIn'
    withAsync (act "status" []) $ \oldCheck -> do
      until' "the old check's status to run" statusAsked
      hold holdLogout
      withAsync (act "sign-out" []) $ \signingOut -> do
        until' "the sign-out to be begun" (isJust <$> lastChange)
        logout <- lastChange >>= maybe (assertFailure "no sign-out recorded") pure
        says signedOut'
        assertBool "the sign-out holds the account" . isJust =<< gate
        removePathForcibly holdStatus
        old <- wait oldCheck
        assertEqual "the old check is answered" 303 (replyStatus old)
        assertBool "but its answer, from before the sign-out, does not lift the gate" . isJust =<< gate
        -- Nothing is admitted on the account while the sign-out runs.
        script
          fixture
          [ (Planner, simpleContract "held" "test -f held.txt" "tests/held.sh" ["held.txt"])
          , (Implementer, candidate [("held.txt", "held")])
          , (Reviewer, accept)
          ]
        r <- started setup project unit
        until' "the run to wait for the sign-in" (("sign-in has expired or is not confirmed" `T.isInfixOf`) . E.runWaiting <$> runOf setup r)
        threadDelay 2000000
        assertEqual "nothing was sent" 0 . L.length =<< promptsTo fixture Planner
        refused <- act "status" []
        assertEqual "Check again is refused while the sign-out runs" 409 (replyStatus refused)
        assertBool ("saying why: " <> T.unpack (replyBody refused)) ("still running" `T.isInfixOf` replyBody refused)
        -- A new sign-in ends the sign-out first, confirmed, then begins.
        hold holdLogin
        signingIn <- act "sign-in" []
        assertEqual "the sign-in is begun" 303 (replyStatus signingIn)
        signIn <- lastChange >>= maybe (assertFailure "no sign-in recorded") pure
        assertBool "it is a new one" (signIn /= logout && "signin-" `T.isPrefixOf` signIn)
        -- An invocation's folder is removed only once its receipt says it ended; the sign-out was still held, so it was cancelled.
        assertBool "the held sign-out was ended, confirmed, before the sign-in began" . not =<< doesDirectoryExist (exchangeRoot <> "/" <> T.unpack logout)
        assertBool "it was still held: only its cancellation ended it" =<< doesFileExist holdLogout
        void (wait signingOut)
        assertBool "the account is still held" . isJust =<< gate
        -- A code goes only to the sign-in the page named, while it is the current one.
        for_ [logout, "signin-0000000000000000"] $ \other -> do
          wrong <- act "code" [("code", "123456"), ("sign_in", T.unpack other)]
          assertEqual ("a code for " <> T.unpack other <> " is refused") 409 (replyStatus wrong)
        assertBool "and nothing reached the CLI" . not =<< doesFileExist codeGiven
        -- The right one: the sign-in ends, its own check confirms it, and the gate lifts.
        says signedIn'
        removePathForcibly holdLogin
        right <- act "code" [("code", "123456"), ("sign_in", T.unpack signIn)]
        assertEqual "the code for the current sign-in is taken" 303 (replyStatus right)
        assertEqual "the CLI was given it" "123456" =<< BS.readFile codeGiven
        assertBool "a check after that sign-in ended lifts the gate" . isNothing =<< gate
        until' "the work waiting on the account to go on" (not . L.null <$> promptsTo fixture Planner)
        orville setup (requestStop r)
        void (reaches setup r Stopped)

-- The stand-in CLI's controls, for the sign-in tests: what its status says, and what holds it.
holdStatus, holdLogin, holdLogout, statusSaid, statusRead, codeGiven :: FilePath
holdStatus = "/tmp/lockstep-hold-status"
holdLogin = "/tmp/lockstep-hold-login"
holdLogout = "/tmp/lockstep-hold-logout"
statusSaid = "/tmp/lockstep-status"
statusRead = "/tmp/lockstep-status-read"
codeGiven = "/tmp/lockstep-login-code"

signedIn', signedOut' :: BS.ByteString
signedIn' = "{\"loggedIn\": true, \"authMethod\": \"claude.ai\"}"
signedOut' = "{\"loggedIn\": false, \"authMethod\": \"none\"}"

{- | A stand-in CLI for the sign-in tests: its status answers what was said
when it was asked, held while that is the answer being held; its sign-in reads
a code; each waits while held.
-}
authStandIn :: BS.ByteString
authStandIn =
  "#!/bin/sh\n\
  \if [ \"$1\" = auth ]; then\n\
  \  case \"$2\" in\n\
  \    status)\n\
  \      said=$(cat /tmp/lockstep-status)\n\
  \      touch /tmp/lockstep-status-read\n\
  \      while [ \"$(cat /tmp/lockstep-hold-status 2>/dev/null)\" = \"$said\" ]; do sleep 0.1; done\n\
  \      echo \"$said\"; exit 0 ;;\n\
  \    login)\n\
  \      echo 'Open https://claude.ai/oauth/authorize?code=true and paste the code'\n\
  \      read code\n\
  \      printf '%s' \"$code\" > /tmp/lockstep-login-code\n\
  \      while [ -f /tmp/lockstep-hold-login ]; do sleep 0.1; done\n\
  \      exit 0 ;;\n\
  \    logout)\n\
  \      while [ -f /tmp/lockstep-hold-logout ]; do sleep 0.1; done\n\
  \      exit 0 ;;\n\
  \  esac\n\
  \fi\n\
  \sleep 300 &\n\
  \sleep 301\n"

{- | R5 review 3 (B1): a sign-in or sign-out's authority is durable before it
is handed over. One begun and committed but interrupted before its request
was published survives a restart as the account's open last one, holding the
account; a check made before it never lifts its gate. Check again closes it as
abandoned and only then may lift the gate, and its late publication is refused,
so it never starts late. One interrupted after its request was published,
before the action returned, survives a restart too: while it may run, Check
again and another sign-in or sign-out are refused, nothing is admitted on the
account, and a stale check never lifts the gate. A person's new sign-in ends
it, confirmed, before it begins; its own check lifts the gate, and the work
waiting on the account goes on.
-}
authHandoffDurable :: Assertion
authHandoffDurable =
  withEngine $ \setup -> withInvoker authStandIn $ do
    for_ [holdStatus, holdLogin, holdLogout, statusSaid, codeGiven] removePathForcibly
    entity <- theAccount setup
    (project, _) <- readyProject setup "Handoff"
    unit <- addUnit setup project "Waiting"
    let
      account = DB.entityKey entity
      runtime = runtimeOf entity
      service = setupService setup
      fixture = setupFixture setup
      act name = post service (Just (setupCookie setup)) ("/settings/accounts/" <> T.unpack (identityText account) <> "/" <> name)
      stored = orville setup (accountOf account) >>= maybe (assertFailure "the account is gone") (pure . DB.entity)
      gate = S.accountSignInNeeded <$> stored
      change = (\a -> (S.accountAuthChange a, S.accountAuthClosedAt a)) <$> stored
      published name = doesFileExist (exchangeRoot <> "/" <> T.unpack name <> "/request.json")
      restart = serviceRestart service >> void (applyFolders service)
      failed = either (const True) (const False)
    BS.writeFile statusSaid signedIn'
    confirmed <- act "status" []
    assertEqual "the sign-in is confirmed first" 303 (replyStatus confirmed)
    assertBool "nothing holds the account" . isNothing =<< gate
    -- Interrupted before publication: begun and committed, never handed over.
    assertEqual "a sign-in is begun" (Right ()) =<< orville setup (beginAuthChange account "signin-unpublished")
    restart
    assertEqual "after a restart it is the account's last, open" (Just "signin-unpublished", Nothing) =<< change
    assertBool "and it holds the account" . isJust =<< gate
    orville setup (settleSignIn account Nothing True)
    assertBool "a check made before it does not lift the gate" . isJust =<< gate
    checked <- act "status" []
    assertEqual "Check again is answered" 303 (replyStatus checked)
    assertBool "it is closed, as abandoned" . isJust . snd =<< change
    assertBool "and only then does the check lift the gate" . isNothing =<< gate
    late <- newIORef (0 :: Int)
    lateLaunch <- orville setup (publishAuthChange account "signin-unpublished" (const (Right () <$ atomicModifyIORef' late (\n -> (n + 1, ())))))
    assertBool "its late publication is refused" (failed lateLaunch)
    assertEqual "nothing was handed over late" 0 =<< readIORef late
    assertBool "and no request of it appeared" . not =<< published "signin-unpublished"
    -- Interrupted after publication: the sign-out's request is written, then the action fails before it returns.
    BS.writeFile holdLogout ""
    assertEqual "a sign-out is begun" (Right ()) =<< orville setup (beginAuthChange account "signout-interrupted")
    interrupted <- tryAny (orville setup (publishAuthChange account "signout-interrupted" (\name -> prepareLogout (exchangeOf runtime name) >> throwString "interrupted after publication")))
    assertBool "the handoff was interrupted" (failed interrupted)
    until' "the sign-out's CLI to run" (doesFileExist (exchangeRoot <> "/signout-interrupted/started.json"))
    restart
    assertEqual "after a restart it is the account's last, open" (Just "signout-interrupted", Nothing) =<< change
    assertBool "and it holds the account" . isJust =<< gate
    orville setup (settleSignIn account (Just "signin-unpublished") True)
    assertBool "a check made before it does not lift the gate" . isJust =<< gate
    refused <- act "status" []
    assertEqual "Check again is refused while it may run" 409 (replyStatus refused)
    assertBool ("saying why: " <> T.unpack (replyBody refused)) ("still running" `T.isInfixOf` replyBody refused)
    another <- orville setup (beginAuthChange account "signin-another")
    assertBool ("another sign-in or sign-out is refused while it may run: " <> show another) (either ("is still running" `T.isInfixOf`) (const False) another)
    assertBool "and none was published" . not =<< published "signin-another"
    script
      fixture
      [ (Planner, simpleContract "waiting" "test -f waiting.txt" "tests/waiting.sh" ["waiting.txt"])
      , (Implementer, candidate [("waiting.txt", "waiting")])
      , (Reviewer, accept)
      ]
    r <- started setup project unit
    until' "the run to wait for the sign-in" (("sign-in has expired or is not confirmed" `T.isInfixOf`) . E.runWaiting <$> runOf setup r)
    threadDelay 2000000
    assertEqual "nothing is sent on the account while it may run" 0 . L.length =<< promptsTo fixture Planner
    -- A person's new sign-in ends it, confirmed, then begins; its own check lifts the gate.
    signingIn <- act "sign-in" []
    assertEqual "the sign-in is begun" 303 (replyStatus signingIn)
    signIn <- change >>= maybe (assertFailure "no sign-in recorded") pure . fst
    assertBool "it is a new one" ("signin-" `T.isPrefixOf` signIn && signIn /= "signin-unpublished")
    assertEqual "the interrupted sign-out ended, confirmed, before it began" AuthEnded =<< authProgress runtime "signout-interrupted"
    assertBool "it was still held: only its cancellation ended it" =<< doesFileExist holdLogout
    right <- act "code" [("code", "123456"), ("sign_in", T.unpack signIn)]
    assertEqual "the code for the current sign-in is taken" 303 (replyStatus right)
    assertBool "its own check, once it ended, lifts the gate" . isNothing =<< gate
    until' "the work waiting on the account to go on" (not . L.null <$> promptsTo fixture Planner)
    orville setup (requestStop r)
    void (reaches setup r Stopped)

-- | The run's invocation that is not one of these, once its request is in the exchange (up to 60 s).
requested :: Setup -> RunId -> IO [E.Invocation] -> [T.Text] -> IO T.Text
requested =
  requestedIn exchangeRoot

-- | 'requested', in the exchange folder of another account's runtime.
requestedIn :: FilePath -> Setup -> RunId -> IO [E.Invocation] -> [T.Text] -> IO T.Text
requestedIn root setup key invocationsOf known = do
  let
    look = do
      names <- L.filter (`L.notElem` known) . fmap E.invocationExchange <$> invocationsOf
      case names of
        name : _ -> do
          present <- doesFileExist (root <> "/" <> T.unpack name <> "/request.json")
          pure (if present then Just name else Nothing)
        [] -> pure Nothing
    go remaining = do
      found <- look
      case found of
        Just name -> pure name
        Nothing
          | remaining <= (0 :: Int) -> do
              run <- runOf setup key
              assertFailure ("no request of an invocation after " <> show (L.length known) <> " others; the run is " <> T.unpack (stageText (E.runStage run)) <> ": " <> T.unpack (E.runMessage run))
          | otherwise -> threadDelay 100000 >> go (remaining - 1)
  go 600

{- | R5 review 2 (B2): a request the invoker refused before starting the CLI
used and cost nothing, and that is known whether the service settles it as it
runs or after a stop. Here the service stops while the request waits; the
test plays the provider and confirms the refusal (no start record) once the
restarted service asks: the invocation is settled with a final zero and a
known zero cost, and nothing waits on its usage or cost. One the CLI had
started, refused with nothing reported, is settled with its usage and cost
unknown, and the metered account waits for a person.
-}
recoveredRefusal :: Assertion
recoveredRefusal =
  withExchangeOf consoleRoot . withEngine $ \setup -> do
    console <- orville setup (addAccount "console" "Console" ClaudeCode Metered) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn console Nothing True)
    orville setup (saveAccountOf console (\a -> a {S.accountSpendLimitMicros = Just 1000000, S.accountInvocationCapMicros = Just 400000}))
    (project, _) <- readyProject setup "Refused"
    orville setup (configureEngineer project (Just (fmap (\role -> S.RoleOverride role Nothing Nothing (Just console) Nothing Nothing) [Planner, Implementer, Reviewer])) Nothing)
    unit <- addUnit setup project "Feature"
    throughExchange (setupFixture setup)
    key <- started setup project unit
    let
      invocationsOf = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))
      invocationNamed name = invocationsOf >>= maybe (assertFailure "the invocation is gone") pure . L.find ((== name) . E.invocationExchange)
      directory name = consoleRoot <> "/" <> T.unpack name
      -- Once the restarted service asks for it to be cancelled, the provider says it refused it.
      refuseWhenAsked name = do
        until' "the service to ask for the request's end" (doesFileExist (directory name <> "/cancel"))
        BS.writeFile (directory name <> "/exit.json") "{\"outcome\": \"refused\", \"detail\": \"sign-in: the CLI is not logged in\", \"settled\": true}"
      restartRefusing name =
        withAsync (refuseWhenAsked name) $ \refusing -> do
          serviceRestart (setupService setup)
          void (applyFolders (setupService setup))
          wait refusing
      spend = do
        now <- Time.getCurrentTime
        orville setup (accountOf console) >>= maybe (assertFailure "no account") (\a -> orville setup (accountSpend a now))
    first <- requestedIn consoleRoot setup key invocationsOf []
    restartRefusing first
    settled <- until' "the refused request to be settled" ((== E.InvocationSettled) . E.invocationState <$> invocationNamed first) >> invocationNamed first
    assertEqual "a refusal before the CLI started used nothing, and that is known" (Just E.UsageFinal, Just 0) (E.invocationReported settled, E.invocationCostMicros settled)
    assertBool "the run's usage is known" . not . E.runUsageUnknown =<< runOf setup key
    assertEqual "nothing of the account's spending is unknown" 0 . spendUnknown =<< spend
    -- Asked again: this time the CLI had started (its start record) before the refusal.
    resumeAuthorized setup key ""
    second <- requestedIn consoleRoot setup key invocationsOf [first]
    BS.writeFile (directory second <> "/started.json") "{\"pid\": 1}"
    restartRefusing second
    unknown <- until' "the started request to be settled" ((== E.InvocationSettled) . E.invocationState <$> invocationNamed second) >> invocationNamed second
    assertEqual "one that started and reported nothing: its usage and cost are unknown, never zero" (Just E.UsageNone, Nothing) (E.invocationReported unknown, E.invocationCostMicros unknown)
    assertEqual "and the metered account waits for a person" 1 . spendUnknown =<< spend
    assertBool "the account needs a person" =<< orville setup (accountNeedsPerson console)

{- | A project whose test command runs a program its VM does not have (here
flutter): the run asks a person before any model call, saying what is
missing and how to provide it. A project whose commands run what the VM has
is planned, and its Planner is told the VMs reach package registries, have
Docker, and which toolchains they have directly.
-}
readinessCheck :: Assertion
readinessCheck =
  withEngine $ \setup -> do
    (missing, _) <- readyProjectWith setup "Missing tools" [("test", "flutter test")]
    first <- addUnit setup missing "Feature"
    key <- started setup missing first
    waiting <- reaches setup key Attention
    assertBool ("the missing program is named: " <> T.unpack (E.runMessage waiting)) ("does not have flutter" `T.isInfixOf` E.runMessage waiting)
    assertBool "and how to provide it" ("./lockstep vm-image" `T.isInfixOf` E.runMessage waiting)
    assertEqual "nothing was sent to the model" [] =<< promptsTo (setupFixture setup) Planner
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key)))
    assertEqual "no invocation was made" 0 (L.length invocations)
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    (present, path) <- readyProjectWith setup "Present tools" [("test", "python3 -c pass")]
    second <- addUnit setup present "Feature"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "feature" "test -f feature.txt" "tests/feature.sh" ["feature.txt"])
      , (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    accepted <- started setup present second
    _ <- reaches setup accepted Accepted
    planner <- promptsTo (setupFixture setup) Planner
    let
      told = [l | p <- planner, l <- T.lines p, "reach package registries" `T.isInfixOf` l]
    assertBool
      ("the Planner is told the VMs reach registries through the proxy, have Docker, python3 directly and not flutter: " <> show told)
      (L.any (\l -> "Docker" `T.isInfixOf` l && "python3" `T.isInfixOf` fst (T.breakOn "They do not have directly" l) && "flutter" `T.isInfixOf` snd (T.breakOn "They do not have directly" l)) told)
    assertEqual "the work is accepted" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

{- | A project's first use of containers, as the Planner (who cannot fetch)
meets it: a toolchain unit, whose requirement is no behavior change, has the
Implementer record the pinned image and locked dependencies, verified by the
pins and the image building, with no test-first run; the next unit's Planner
reads the pin and runs its protected tests in containers only through a
protected runner (red on the basis, green on the candidate). A Contract that
builds the protected image but runs the tests in the candidate's own is
refused first. Docker here is a stand-in (@test/fixtures/docker-stand-in@):
the real-VM test runs real containers.
-}
containerFirstUse :: Assertion
containerFirstUse =
  withDockerStandIn $ withEngine $ \setup -> do
    (project, path) <- readyProject setup "Containers"
    toolchain <- addUnit setup project "Toolchain"
    feature <- addUnit setup project "Feature"
    o <- owner setup
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingUnreadable = 2}
    let
      digest = T.replicate 64 "c"
      image = "docker.io/library/python@sha256:" <> digest
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson (contract [("toolchain", "grep -Eq '^FROM [^ ]+@sha256:[0-9a-f]{64}' Dockerfile && grep -q -- '--hash=sha256:' requirements.lock && docker build -t app .")] [] ["Dockerfile", "requirements.lock"])))
      , (Implementer, candidate [("Dockerfile", "FROM " <> image <> "\nCOPY . /app\n"), ("requirements.lock", "pytest==8.3.3 --hash=sha256:" <> T.replicate 64 "d" <> "\n")])
      , (Reviewer, accept)
      ]
    first <- started setup project toolchain
    _ <- reaches setup first Accepted
    firstChecks <- checksOf setup first
    assertBool "the toolchain unit has no test-first run" (not (L.any ((== E.CheckFailedFirst) . E.checkOutcome) firstChecks))
    assertBool "its pins are verified on the candidate" (L.any (\c -> E.checkName c == "toolchain" && E.checkOutcome c == E.CheckPassed) firstChecks)
    let
      runner = "set -e\ndocker build -f tests/Dockerfile.test -t tests .\ndocker run --rm -v \"$PWD:/work\" -w /work tests bash tests/feature.sh\n"
      tests' =
        [ ("tests/Dockerfile.test", "FROM " <> image <> "\n")
        , ("tests/feature.sh", "test \"$(cat feature.txt 2>/dev/null)\" = on || { echo 'not done: feature'; exit 1; }\n")
        , ("tests/run.sh", runner)
        ]
      good = (contract [("feature", "bash tests/run.sh")] tests' ["feature.txt"]) {specFailsWith = Just "not done: feature"}
      candidateImage = good {specChecks = [("feature", "docker build -f tests/Dockerfile.test -t tests . && docker build -t app . && docker run --rm app bash tests/feature.sh")]}
    seen <- newIORef []
    script
      (setupFixture setup)
      [ (Planner, seeing seen ["Dockerfile"] (answering (contractJson candidateImage)))
      , (Planner, answering (contractJson good))
      , (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    second <- started setup project feature
    _ <- reaches setup second Accepted
    assertEqual "the feature's Planner read the recorded pin" [("Dockerfile", True)] =<< readIORef seen
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "a check running the tests in the candidate's own image is refused" (L.any ("A behavior check runs containers itself: feature" `T.isInfixOf`) planner)
    secondChecks <- checksOf setup second
    assertEqual
      "through the protected runner, the check failed for the missing behavior before the work, then passed"
      [(E.CheckFailedFirst, 0), (E.CheckPassed, 1)]
      (L.sortOn snd [(E.checkOutcome c, E.checkAttempt c) | c <- secondChecks, E.checkName c == "feature"])
    assertEqual "the work is accepted" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

{- | Runs the action with the docker stand-in installed as the checks' docker
(this machine has none), and removes it after.
-}
withDockerStandIn :: Assertion -> Assertion
withDockerStandIn action = do
  let
    installed = "/usr/local/bin/docker"
  present <- doesPathExist installed
  when present (assertFailure "a docker is installed already; the stand-in would replace it")
  standIn <- makeAbsolute "test/fixtures/docker-stand-in"
  copyFile standIn installed
  setFileMode installed 0o755
  action `finally` removeFile installed

-- | The invocation the invoker started, and its process group.
startedInvocation :: IO (FilePath, Int)
startedInvocation = do
  found <- newIORef Nothing
  until' "the invoker to start the CLI" $ do
    names <- listDirectory exchangeRoot
    pids <- for names $ \n -> do
      body <- tryAny (BS.readFile (exchangeRoot <> "/" <> n <> "/started.json"))
      pure [(n, pid) | Right b <- [body], Just record <- [Aeson.decodeStrict b], Just pid <- [parseMaybe (.: "pid") record]]
    atomicModifyIORef' found (const (listToMaybe (L.concat pids), ()))
    isJust <$> readIORef found
  readIORef found >>= maybe (assertFailure "no invocation started") pure

-- | Whether any process of the group is left.
groupAlive :: Int -> IO Bool
groupAlive group =
  isRight <$> tryAny (signalProcessGroup nullSignal (fromIntegral group))

-- | The main account's folder of the exchange, where the service puts its invocations.
exchangeRoot :: FilePath
exchangeRoot =
  runtimeRoot mainRuntime

-- | An empty exchange and no invoker: the test plays the provider by hand.
withExchange :: IO a -> IO a
withExchange =
  withExchangeOf exchangeRoot

-- | 'withExchange' for one account's folder of the exchange.
withExchangeOf :: FilePath -> IO a -> IO a
withExchangeOf root action = do
  removePathForcibly root
  createDirectoryIfMissing True root
  action `finally` removePathForcibly root

-- | The folder of the exchange of the account the tests name console.
consoleRoot :: FilePath
consoleRoot =
  runtimeRoot "console"

{- | The real invoker serving the exchange for the action, with a stand-in at
the CLI's path (this test's own container has no real CLI; the test refuses
to replace one).
-}
withInvoker :: BS.ByteString -> IO a -> IO a
withInvoker = withRuntime "claude-code" exchangeRoot "/usr/local/bin/claude"

codexTest :: FilePath
codexTest = "/tmp/lockstep-codex-test"

withCodex :: IO a -> IO a
withCodex action = do
  driver <- makeAbsolute "test/fixtures/codex.py"
  removePathForcibly codexTest
  createDirectoryIfMissing True codexTest
  withRuntime
    "codex"
    (runtimeRoot "codex")
    "/usr/local/bin/codex"
    (TE.encodeUtf8 ("#!/bin/sh\nexec python3 '" <> T.pack driver <> "' \"$@\"\n"))
    action
    `finally` removePathForcibly codexTest

withRuntime :: T.Text -> FilePath -> FilePath -> BS.ByteString -> IO a -> IO a
withRuntime provider root cli cliScript action = do
  present <- doesFileExist cli
  standIn <- if present then BS.isPrefixOf "#!/bin/sh\n" <$> BS.readFile cli else pure True
  unless standIn (assertFailure "this container has a real CLI at the invoker's path; the test will not replace it")
  BS.writeFile cli cliScript
  setFileMode cli 0o755
  removePathForcibly root
  createDirectoryIfMissing True root
  invoker <- makeAbsolute "runtime/provider/invoker"
  cancel <- newCancel
  let
    spec =
      RunSpec
        { runArgv = ["python3", T.pack invoker]
        , runDirectory = "/"
        , -- It serves the main account's folder, as the main account's runtime does.
          runEnvironment = runnerEnvironment "/root" <> [("LOCKSTEP_PROVIDER", provider), ("LOCKSTEP_EXCHANGE_ROOT", T.pack root)]
        , runLimits = Limits {limitWallMillis = 600000, limitStdoutBytes = 1048576, limitStderrBytes = 1048576}
        }
  withAsync (runDirect cancel spec) $ \_ ->
    action `finally` (cancelRun cancel >> removeFile cli >> removePathForcibly root)

-- R3 review regressions --------------------------------------------------------------------

-- | The Engineer's last refusal, as its page shows it.
refusalOf :: Setup -> ProjectId -> IO T.Text
refusalOf setup project =
  orville setup (engineerOf project) >>= maybe (assertFailure "the project has no Engineer") (pure . Engineer.engineerRefusal . DB.entity)

-- | The run's invocations, oldest first.
invocationsIn :: Setup -> RunId -> IO [E.Invocation]
invocationsIn setup key =
  fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun key) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))

-- | The main provider account, as it is now.
theAccount :: Setup -> IO (DB.Entity S.ProviderAccount)
theAccount setup =
  orville setup mainAccount >>= maybe (assertFailure "no provider account") pure

{- | B1: the scheduler proposes the Engineer's claim, which waits for the
launcher's answer about the folder; meanwhile its person pauses it (and in a
second round stops it). When the answer comes, the claim is refused: no run,
no Git write, no model call. The person's own Start of the unit still works.
-}
staleClaims :: Assertion
staleClaims =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Stale"
    unit <- addUnit setup project "Held"
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
    for_ [("Pause", pauseEngineer), ("Stop", stopEngineer)] $ \(what, withdraw) -> do
      holdFolderAnswers setup True
      asked <- awaiting setup project
      startsEngineer setup project
      until' "the claim to wait for the folder's answer" ((/= asked) <$> awaiting setup project)
      orville setup (withdraw human project)
      holdFolderAnswers setup False
      until' ("the claim to be refused after the " <> what) (("since this was proposed" `T.isInfixOf`) <$> refusalOf setup project)
      assertEqual "no run was made" [] . fmap DB.entityKey =<< runsOf setup unit
      assertEqual "no role was invoked" [] =<< promptsTo (setupFixture setup) Planner
      assertEqual "the Work Unit is still Ready" Ready =<< columnOf setup unit
      assertEqual "Lockstep wrote nothing in the repository" "" =<< git path ["for-each-ref", "refs/heads/lockstep/"]
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- startedWhenAdmitted setup project unit
    until' "the person's own Start to be planned" (readIORef planning)
    prior <- orville setup (engineerOf project)
    let
      old = Engineer.engineerIntentRevision . DB.entity <$> prior
    void (orville setup (controlEngineer human project old Schedule.Running))
    stale <- orville setup (controlEngineer human project old Schedule.Idle)
    assertBool "an old Stop cannot cancel a later run" (isLeft stale)
    orville setup (stopEngineer human project)
    void (reaches setup key Stopped)

cancelAndStop :: Assertion
cancelAndStop =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Withdrawal order"
    writer <- addUnit setup project "Writer"
    later <- addUnit setup project "Later"
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    startsEngineer setup project
    until' "the writer" (readIORef planning)
    fields <- controlFields setup project
    let
      submit = post (setupService setup) (Just (setupCookie setup))
      holdWriter =
        void . O.findFirstEntityBy DB.runTable $
          O.where_ (O.fieldEquals DB.runUnitField writer)
            <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
    holdingLock setup holdWriter $ \release ->
      withAsync (submit ("/work/" <> T.unpack (identityText writer) <> "/engineering/cancel") []) $ \cancel -> do
        until' "Cancel waiting for the run" ((> 0) <$> lockWaiters setup)
        -- The project must remain free to a settling writer.
        orville setup . O.withTransaction $ do
          O.executeVoid O.SelectQuery (RawSql.fromString "SET LOCAL lock_timeout = '3s'")
          lockProjectRow project
        withAsync (submit (projectPath project <> "/engineering/stop") fields) $ \stop -> do
          until' "Stop and Cancel both waiting" ((>= 2) <$> lockWaiters setup)
          release
          assertEqual "Cancel commits" 303 . replyStatus =<< wait cancel
          assertEqual "Stop commits" 303 . replyStatus =<< wait stop
    until' "withdrawn unit" ((== Backlog) <$> columnOf setup writer)
    assertEqual "dispatch withdrawn" (Just Schedule.Idle) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf project)
    assertEqual "no further claim" [] . fmap DB.entityKey =<< runsOf setup later

stoppedContinuations :: Assertion
stoppedContinuations =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Withdrawal"
    first <- addUnit setup project "First"
    second <- addUnit setup project "Second"
    question <- addUnit setup project "Question"
    writer <- addUnit setup project "Writer"
    planning <- newIORef False
    let
      service = setupService setup
      endpoint action = post service (Just (setupCookie setup)) (projectPath project <> "/engineering/" <> action)
      onlyRun unit = do
        rows <- runsOf setup unit
        case rows of
          [r] -> pure (DB.entityKey r)
          _ -> assertFailure "expected one run"
    script (setupFixture setup) (L.replicate 3 (Planner, providerFailure "Which words?") <> [(Planner, waitingForCancel planning)])
    initial <- controlFields setup project
    startsEngineer setup project
    untilWithin 90 "the independent writer to start" (readIORef planning)
    a <- onlyRun first
    b <- onlyRun second
    q <- onlyRun question
    active <- onlyRun writer
    episode <- episodeText . E.runStageSince <$> runOf setup a
    resume setup a "Continue first"
    assertEqual "a delayed question Stop cannot take a continuation" 409 . replyStatus =<< endpoint "stop-run" [("run", T.unpack (identityText a)), ("episode", T.unpack episode)]
    resume setup b "Continue second"
    old <- controlFields setup project
    held <- newEmptyMVar
    release <- newEmptyMVar
    let
      settlement = orville setup . O.withTransaction $ do
        void . O.findFirstEntityBy DB.runTable $
          O.where_ (O.fieldEquals DB.runUnitField writer)
            <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
        liftIO (putMVar held () >> takeMVar release)
        lockProjectRow project
    withAsync settlement $ \holder -> do
      takeMVar held
      withAsync (endpoint "stop" old) $ \stop -> do
        threadDelay 500000
        putMVar release ()
        wait holder
        assertEqual "Stop commits despite concurrent settlement" 303 . replyStatus =<< wait stop
    void (reaches setup active Stopped)
    assertEqual "delayed Start is refused" 409 . replyStatus =<< endpoint "start" initial
    for_ ["pause", "continue", "stop"] $ \action ->
      assertEqual "old controls refused" 409 . replyStatus =<< endpoint action old
    serviceRestart service
    void (applyFolders service)
    threadDelay 3000000
    assertEqual "only the writer ended" [Paused, Paused, Attention, Stopped] . fmap E.runStage =<< traverse (runOf setup) [a, b, q, active]
    fresh <- controlFields setup project
    assertEqual "fresh Start" 303 . replyStatus =<< endpoint "start" fresh
    assertEqual "old Stop cannot cancel new work" 409 . replyStatus =<< endpoint "stop" old
    untilWithin 60 "a continuation admitted by fresh authority" ((/= Paused) . E.runStage <$> runOf setup a)

{- | B1: A is running (with no work yet, so nothing is claimed). B's row is
held by another transaction while B is moved above A, so the move waits half
done, having read A as running; A is stopped meanwhile. Once the move
finishes, A stays stopped (the move wrote only priorities), and work added for
A afterwards is never claimed: no run, no Git ref, no model call. (A claim
proposed before a Stop is refused: 'staleClaims'.)
-}
priorityVersusStop :: Assertion
priorityVersusStop =
  withEngine $ \setup -> do
    (first, path) <- readyProject setup "Stopped first"
    (second, _) <- readyProject setup "Moved up"
    o <- owner setup
    locked <- newEmptyMVar
    release <- newEmptyMVar
    let
      human = DB.entityKey (ownerHuman o)
      holdRow =
        orville setup . O.withTransaction $ do
          void . O.findFirstEntityBy DB.engineerTable $
            O.where_ (O.fieldEquals DB.engineerProjectField second)
              <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
          liftIO (putMVar locked () >> takeMVar release)
    startsEngineer setup first
    -- The holder lets go after a while whatever else waits: a transaction
    -- holding the row never waits on the Stop.
    finished <- timeout 60000000 . withAsync holdRow $ \holder -> do
      takeMVar locked
      withAsync (orville setup (movePriority second True)) $ \move -> do
        threadDelay 500000
        withAsync (orville setup (stopEngineer human first)) $ \stop -> do
          threadDelay 2000000
          putMVar release ()
          wait holder
          wait stop
          wait move
    assertBool "the move and the Stop both finish within a minute" (isJust finished)
    order <- fmap (Engineer.engineerProjectId . DB.entity) <$> orville setup engineersInOrder
    assertEqual "B was moved above A" (L.take 2 (L.filter (`L.elem` [first, second]) order)) [second, first]
    assertEqual "A is still stopped after the move" (Just Schedule.Idle) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf first)
    -- The scheduler goes on deciding: a stopped Engineer's work is never claimed.
    unit <- addUnit setup first "Never claimed"
    threadDelay 4000000
    assertEqual "no run was made" [] . fmap DB.entityKey =<< runsOf setup unit
    assertEqual "no role was invoked" [] =<< promptsTo (setupFixture setup) Planner
    assertEqual "Lockstep wrote nothing in the repository" "" =<< git path ["for-each-ref", "refs/heads/lockstep/"]

{- | B1: the unit is cancelled while its last allowed check runs; the check
then fails, which would ask a person. The cancel stands: the run is Stopped,
the unit stays in Backlog, and the failed check is kept as evidence.
-}
cancelThenLateFailure :: Assertion
cancelThenLateFailure =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Late failure"
    unit <- addUnit setup project "Cancelled while checked"
    let
      check = "sleep 4; test \"$(cat answer.txt)\" = 42"
      wrong = (Implementer, candidate [("answer.txt", "41")])
    script (setupFixture setup) [(Planner, simpleContract "answer" check "tests/answer.sh" ["answer.txt"]), wrong, wrong, wrong]
    key <- started setup project unit
    untilWithin 60 "the last allowed attempt's check to run" $ do
      attempts <- L.length <$> promptsTo (setupFixture setup) Implementer
      stage <- E.runStage <$> runOf setup key
      pure (attempts == 3 && stage == Verifying)
    assertEqual "the cancel is taken" (Right ()) =<< orville setup (cancelUnit unit)
    stopped <- reaches setup key Stopped
    assertBool ("what its last step came to is kept: " <> T.unpack (E.runMessage stopped)) ("every attempt allowed" `T.isInfixOf` E.runMessage stopped)
    assertEqual "the Work Unit stays in Backlog" Backlog =<< columnOf setup unit
    checks <- checksOf setup key
    assertEqual "every failed check is kept" 3 (L.length [c | c <- checks, E.checkOutcome c == E.CheckFailed])
    threadDelay 2000000
    assertEqual "it is still Stopped" Stopped . E.runStage =<< runOf setup key
    assertEqual "and still in Backlog" Backlog =<< columnOf setup unit

{- | B1: one place, two Engineers. The lower one's claim is proposed first and
waits for its folder's answer; then the higher one starts and its claim waits
too. Both answers come at once: only the higher one's claim wins.
-}
priorityClaims :: Assertion
priorityClaims =
  withEngine $ \setup -> do
    (high, _) <- readyProject setup "Higher"
    (low, _) <- readyProject setup "Lower"
    highUnit <- addUnit setup high "First"
    lowUnit <- addUnit setup low "Second"
    engineersAtOnce setup 1
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    holdFolderAnswers setup True
    lowAsked <- awaiting setup low
    startsEngineer setup low
    until' "the lower Engineer's claim to wait for its answer" ((/= lowAsked) <$> awaiting setup low)
    highAsked <- awaiting setup high
    startsEngineer setup high
    until' "the higher Engineer's claim to wait for its answer" ((/= highAsked) <$> awaiting setup high)
    holdFolderAnswers setup False
    until' "the higher Engineer's Planner to be invoked" (readIORef planning)
    until' "the lower Engineer's claim to be refused" (not . T.null <$> refusalOf setup low)
    assertEqual "the lower Engineer made no run" [] . fmap DB.entityKey =<< runsOf setup lowUnit
    assertBool "it waits for the place" . ("Engineer slot" `T.isInfixOf`) =<< refusalOf setup low
    assertEqual "the higher Engineer works" 1 . L.length =<< runsOf setup highUnit
    o <- owner setup
    for_ [low, high] (orville setup . stopEngineer (DB.entityKey (ownerHuman o)))
    for_ [highUnit, lowUnit] $ \u -> do
      runs <- runsOf setup u
      for_ runs (\r -> reaches setup (DB.entityKey r) Stopped)

{- | B1: a cancel made while the Reviewer works wins (the run stops, nothing is
accepted); a cancel made while the result is being accepted is refused, and
the acceptance finishes.
-}
cancelVersusAcceptance :: Assertion
cancelVersusAcceptance =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      work name =
        [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
        , (Implementer, candidate [(T.unpack name <> ".txt", name)])
        ]
    (project, path) <- readyProject setup "Cancelled"
    first <- addUnit setup project "Cancelled first"
    second <- addUnit setup project "Accepted first"
    cancelled <- newIORef (Left "the Reviewer did not run")
    script fixture (work "one" <> [(Reviewer, meanwhile (orville setup (cancelUnit first) >>= \r -> atomicModifyIORef' cancelled (const (r, ()))) accept)])
    key <- started setup project first
    stopped <- reaches setup key Stopped
    assertEqual "the cancel was taken" (Right ()) =<< readIORef cancelled
    assertEqual "nothing was accepted" Nothing (E.runAccepted stopped)
    assertEqual "the development branch did not move" (commitIdText (E.runBasis stopped)) =<< developmentHead path
    assertEqual "the Work Unit is in Backlog" Backlog =<< columnOf setup first
    script fixture (work "two" <> [(Reviewer, accept)])
    holdAt fixture AfterBranchMove
    secondKey <- started setup project second
    untilWithin 60 "the acceptance to be under way" (readIORef (fixtureHeld fixture))
    assertEqual "it is accepting" Accepting . E.runStage =<< runOf setup secondKey
    human <- DB.entityKey . ownerHuman <$> owner setup
    ((refused, ()), ()) <-
      concurrently (concurrently (orville setup (cancelUnit second)) (orville setup (stopEngineer human project))) $ do
        threadDelay 500000
        serviceRestart service
        void (applyFolders service)
    done <- reaches setup secondKey Accepted
    assertBool ("the cancel is refused: " <> show refused) (either ("cancel" `T.isInfixOf`) (const False) refused)
    assertEqual "the result waits for the person" InReview =<< columnOf setup second
    assertEqual "the branch holds it" (fmap commitIdText (E.runAccepted done)) . Just =<< developmentHead path

{- | B2, the live machinery with the real launcher (@./lockstep vms@, as its
watcher runs it) from empty state, with no VM ever made (this container has
no QEMU, so a start fails, as a start may): a VM reserved just before the
service stopped, never made, is confirmed stopped after the restart; a slot's
first lease, and a second slot never used, get their stop proof and go on to
the start; every release is confirmed.
-}
launcherFirstUse :: Assertion
launcherFirstUse =
  withService $ \service -> do
    let
      state = serviceState service
      project = ProjectId (uuidFromWords 0xab12 1)
      tokens = [(1, T.pack "aaaaaaaaaaaaaaaa1111111111111111"), (2, T.pack "bbbbbbbbbbbbbbbb2222222222222222")]
      apply = do
        (code, out) <- runLauncher service ["vms"]
        unless (code == ExitSuccess) (assertFailure ("./lockstep vms failed: " <> T.unpack out))
    -- The service reserved the project's VM and stopped before the launcher made it.
    void (requestVms state [developmentSpec defaultAllocation project] [])
    machinery <- M.liveMachinery defaultAllocation state
    -- Fails at once, not by the machinery's timeout, if the launcher cannot answer here.
    apply
    withAsync (forever (apply >> threadDelay 200000)) $ \_ -> do
      released <- M.releaseDevelopment machinery project
      assertEqual "a VM reserved but never made is confirmed stopped" (Right ()) released
      for_ tokens $ \(slot, token) -> do
        acquired <- M.acquireVerifier machinery slot token
        assertBool
          ("verifier " <> show slot <> " gets its stop proof and goes on to its start: " <> show acquired)
          (either (\reason -> "could not be started" `T.isInfixOf` reason && not ("confirm" `T.isInfixOf` reason)) (const False) acquired)
      for_ tokens $ \(slot, token) ->
        assertEqual ("verifier " <> show slot <> "'s release is confirmed") (Right ()) =<< M.releaseVerifier machinery slot token
      desired <- TE.decodeUtf8 <$> BS.readFile (state <> "/vms.desired")
      for_ ["stop\tverify-1", "stop\tverify-2", "stop\t" <> vmNameText (developmentVm project)] $ \line ->
        assertBool ("the request names " <> T.unpack line <> " to confirm") (line `T.isInfixOf` desired)

{- | B2: run A's Reviewer ends unsettled; its verifier slot is stopped,
confirmed, and given to run B's lease, whose check runs there. A's end is
then confirmed: with the provider alone, since its VM is known to be gone. B's
lease, VM and check are untouched, and a stale release of A's lease does
nothing.
-}
slotReuse :: Assertion
slotReuse =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      confirming yes = atomicModifyIORef' (fixtureConfirms fixture) (const (yes, ()))
      leaseOf key = L.find ((== Just key) . S.leaseRun) . fmap DB.entity <$> orville setup leases
    (a, _) <- readyProject setup "Unsettled reviewer"
    (b, _) <- readyProject setup "Next in the slot"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 2}))
    working <- newIORef False
    release <- newIORef False
    -- B plans first and is held there; A goes all the way to an unsettled Reviewer.
    script fixture [(Planner, heldUntil working release (simpleContract "b" "sleep 24; test -f b.txt" "tests/b.sh" ["b.txt"]))]
    keyB <- started setup b unitB
    until' "B's Planner to work" (readIORef working)
    confirming False
    script
      fixture
      [ (Planner, simpleContract "a" "test -f a.txt" "tests/a.sh" ["a.txt"])
      , (Implementer, candidate [("a.txt", "a")])
      , (Reviewer, unsettledEnd)
      ]
    keyA <- started setup a unitA
    _ <- reaches setup keyA Attention
    reviewer <- maybe (assertFailure "A's Reviewer was not recorded") pure . L.find ((== Reviewer) . E.invocationRole) =<< invocationsIn setup keyA
    assertBool "A's Reviewer is unsettled" (E.invocationState reviewer == E.InvocationUnsettled)
    tokenA <- maybe (assertFailure "A's Reviewer has no lease") pure (E.invocationLease reviewer)
    until' "its lease's VM to be confirmed stopped, and that kept" (L.any (\i -> E.invocationRole i == Reviewer && isJust (E.invocationPlaceStopped i)) <$> invocationsIn setup keyA)
    -- B's test-first check takes the slot under a new lease.
    atomicModifyIORef' release (const (True, ()))
    until' "B to hold the verifier slot" (isJust <$> leaseOf keyB)
    leaseB <- maybe (assertFailure "B holds no lease") pure =<< leaseOf keyB
    tokenB <- maybe (assertFailure "B's lease has no token") pure (S.leaseToken leaseB)
    assertEqual "the same slot" 1 (S.leaseSlot leaseB)
    assertBool "a new lease" (tokenB /= tokenA)
    until' "B's workspace to be restored in the slot" (doesFileExist (workspace fixture (Verifier 1) <> "/tests/b.sh"))
    BS.writeFile (workspace fixture (Verifier 1) <> "/b-output.txt") "B's"
    -- A's end is confirmed now (the next 15-second round), while B's check runs.
    confirming True
    untilWithin 25 "A's Reviewer to be settled" (L.any (\i -> E.invocationRole i == Reviewer && E.invocationState i == E.InvocationSettled) <$> invocationsIn setup keyA)
    settles <- readIORef (fixtureSettles fixture)
    assertBool ("A's Reviewer was settled with the provider alone: " <> show (L.length settles)) (M.SettleProvider `L.elem` settles)
    assertBool "nothing was ended in the slot's VM" (L.all (\t -> t `L.notElem` [M.SettleVerifier 1 tokenA, M.SettleVerifier 1 tokenB]) settles)
    stillB <- leaseOf keyB
    assertEqual "B's lease is untouched" (Just (Just tokenB, S.LeaseHeld)) (fmap (\l -> (S.leaseToken l, S.leaseState l)) stillB)
    assertEqual "B's VM is the slot's" (Just tokenB) . L.lookup 1 =<< readIORef (fixtureSlots fixture)
    assertBool "B's outputs are there" =<< doesFileExist (workspace fixture (Verifier 1) <> "/b-output.txt")
    -- A stale release of A's lease changes nothing.
    assertEqual "the database refuses it" False =<< orville setup (releaseLease 1 tokenA (Right ()))
    assertEqual "the machinery stops nothing" (Right ()) =<< M.releaseVerifier (fixtureMachinery fixture) 1 tokenA
    assertEqual "B's VM is still the slot's" (Just tokenB) . L.lookup 1 =<< readIORef (fixtureSlots fixture)
    assertBool "B's outputs are still there" =<< doesFileExist (workspace fixture (Verifier 1) <> "/b-output.txt")
    -- B's check was not interrupted: it failed first, as a test-first check must.
    untilWithin 30 "B's test-first check to end" (not . L.null <$> checksOf setup keyB)
    assertEqual "it failed for the missing work" [E.CheckFailedFirst] . fmap E.checkOutcome =<< checksOf setup keyB
    for_ [keyA, keyB] $ \k -> do
      orville setup (requestStop k)
      void (reaches setup k Stopped)

{- | B3: what is held is what was started, until its stop is confirmed; a
claim counts it, and the verifier slots in use, and decides on the settings
as they are when it commits; it is refused while the host is not measured.
-}
heldCapacity :: Assertion
heldCapacity =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      vm = fromVmAllocation defaultAllocation
      big = Allocation 4 4096 16
      heldBy p = orville setup (developmentHeld p)
      view = orville setup (loadSchedule (serviceState service) vm) >>= maybe (assertFailure "no schedule") pure
      forCapacity = either ("Waiting for capacity" `T.isInfixOf`) (const False)
    (a, _) <- readyProject setup "Shrinking"
    (b, _) <- readyProject setup "Bigger"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (configureEngineer b Nothing (Just big))
    planning <- newIORef False
    script fixture [(Planner, waitingForCancel planning)]
    key <- started setup a unitA
    until' "A's Planner to be invoked" (readIORef planning)
    assertEqual "the run keeps the size it was claimed with" (Just vm) . E.runAllocation =<< runOf setup key
    assertEqual "its VM was reserved before it started" (Just vm) =<< heldBy a
    -- Its Engineer's size shrinks: only its next run's.
    orville setup (configureEngineer a Nothing (Just (Allocation 1 1024 8)))
    assertEqual "the verifier and A's VM as started are reserved" (Allocation 4 4096 32) . viewReserved =<< view
    refused <- start setup b unitB
    assertBool ("B does not fit beside it: " <> show refused) (forCapacity refused)
    -- A stops; its VM's stop fails: it stays reserved.
    atomicModifyIORef' (fixtureDevelopmentStop fixture) (const (Left "the launcher could not stop it", ()))
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    until' "its VM's stop to be asked for" ((> 0) <$> readIORef (fixtureDevelopmentStops fixture))
    assertEqual "a VM whose stop failed stays reserved" (Just vm) =<< heldBy a
    stillRefused <- start setup b unitB
    assertBool ("B still does not fit: " <> show stillRefused) (forCapacity stillRefused)
    -- Confirmed stopped, it holds nothing; B fits.
    atomicModifyIORef' (fixtureDevelopmentStop fixture) (const (Right (), ()))
    until' "its stop to be confirmed" (isNothing <$> heldBy a)
    -- A claim waiting for its folder's answer meets a budget edited meanwhile: it decides on the edit.
    holdFolderAnswers setup True
    asked <- awaiting setup b
    (edited, ()) <-
      concurrently (start setup b unitB) $ do
        until' "B's claim to wait for its answer" ((/= asked) <$> awaiting setup b)
        orville setup (saveInstallationLimit (\l -> l {S.limitCpus = 4}))
        holdFolderAnswers setup False
    assertBool ("the claim is refused under the edited budget: " <> show edited) (either (const True) (const False) edited)
    orville setup (saveInstallationLimit (\l -> l {S.limitCpus = 6}))
    -- Not measured: refused.
    atomicModifyIORef' (setupMeasuring setup) (const (False, ()))
    threadDelay 500000
    removeFile (serviceState service <> "/vms.usage")
    unmeasured <- start setup b unitB
    assertBool ("refused while the host is not measured: " <> show unmeasured) (either ("not measured" `T.isInfixOf`) (const False) unmeasured)
    atomicModifyIORef' (setupMeasuring setup) (const (True, ()))
    planningB <- newIORef False
    script fixture [(Planner, waitingForCancel planningB)]
    keyB <- startedWhenAdmitted setup b unitB
    until' "B's Planner to be invoked" (readIORef planningB)
    assertEqual "B's run has its Engineer's size" (Just big) . E.runAllocation =<< runOf setup keyB
    -- A second verifier slot while B writes at 4 CPUs under a 6-CPU budget with one 2-CPU slot: refused, nothing changes.
    raised <- orville setup (saveLimits vm Nothing (\l -> l {S.limitVerifierSlots = 2}))
    assertBool ("a second slot the budget cannot hold is refused: " <> show raised) (either ("does not hold" `T.isInfixOf`) (const False) raised)
    assertEqual "one slot is still configured" 1 . Schedule.limitVerifiers . viewLimits =<< view
    -- Fewer verifier slots while two are in use (set directly, as before the change): both still count until they are given back.
    orville setup (saveInstallationLimit (\l -> l {S.limitVerifierSlots = 2, S.limitCpus = 8}))
    one <- orville setup (claimLease key)
    two <- orville setup (claimLease keyB)
    assertEqual "both slots are given" [1, 2] (fmap fst (catMaybes [one, two]))
    orville setup (saveInstallationLimit (\l -> l {S.limitVerifierSlots = 1}))
    assertEqual "both slots in use are reserved" 2 . Schedule.limitVerifiers . viewLimits =<< view
    let
      release (slot, token) = void (orville setup (releaseLease slot token (Right ())))
    -- Slot 1 is given back first: slot 2, still in use, holds the one slot configured, so slot 1 is not given again.
    for_ one release
    assertEqual "no slot is given while slot 2 is in use beyond the setting" Nothing . fmap fst =<< orville setup (claimLease key)
    for_ two release
    assertEqual "then one again" 1 . Schedule.limitVerifiers . viewLimits =<< view
    again <- orville setup (claimLease key)
    assertEqual "once it is given back, slot 1 is" (Just 1) (fmap fst again)
    for_ again release
    orville setup (requestStop keyB)
    void (reaches setup keyB Stopped)

{- | B3: a run claimed at 4 CPUs is paused and its VM released; its Engineer
is then set to 1 CPU. Its continuation is admitted at the 4 CPUs it goes on
with: beside a 2-CPU writer and a 2-CPU verifier slot under a 6-CPU budget it
waits, and once the writer stops it goes on at 4.
-}
continuationCapacity :: Assertion
continuationCapacity =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      big = Allocation 4 4096 16
    (paused, _) <- readyProject setup "Paused big"
    (writer, _) <- readyProject setup "Writer"
    unitP <- addUnit setup paused "Continued"
    unitW <- addUnit setup writer "Writing"
    orville setup (configureEngineer paused Nothing (Just big))
    orville setup (saveInstallationLimit (\l -> l {S.limitCpus = 6, S.limitVerifierSlots = 1}))
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
    implementing <- newIORef False
    script
      fixture
      [ (Planner, meanwhile (orville setup (pauseEngineer human paused)) (simpleContract "big" "test -f big.txt" "tests/big.sh" ["big.txt"]))
      , (Implementer, waitingForCancel implementing)
      ]
    key <- started setup paused unitP
    _ <- reaches setup key Paused
    until' "its VM's stop to be confirmed" (isNothing <$> orville setup (developmentHeld paused))
    orville setup (configureEngineer paused Nothing (Just (Allocation 1 1024 8)))
    writerPlanning <- newIORef False
    script fixture [(Planner, waitingForCancel writerPlanning)]
    keyW <- started setup writer unitW
    until' "the writer's Planner to be invoked" (readIORef writerPlanning)
    startsEngineer setup paused
    threadDelay 4000000
    assertEqual "the continuation at 4 CPUs does not fit beside the writer and the verifier" Paused . E.runStage =<< runOf setup key
    assertEqual "nothing more was held for it" Nothing =<< orville setup (developmentHeld paused)
    orville setup (requestStop keyW)
    _ <- reaches setup keyW Stopped
    until' "the continuation's Implementer to be invoked" (readIORef implementing)
    continued <- runOf setup key
    assertEqual "it goes on at the size it was claimed with" (Just big) (E.runAllocation continued)
    assertEqual "and holds that" (Just big) =<< orville setup (developmentHeld paused)
    orville setup (requestStop key)
    void (reaches setup key Stopped)

{- | B4: Base, then Upper (which declares Base its prerequisite), then Later
(which declares nothing) are accepted. Base is corrected, and its correction
replaces Upper's protected test: Upper is planned afresh, told why, against
the Contract it was accepted under. Its widening waits for a person; while it
does, independent Side moves the head, so the person's answer goes on in a
linked fresh run, which still revises that Contract (B4.1). Later, accepted
on top of Base, is reopened once the correction is accepted and revalidated
without a model call; Upper, depending on the reopened base, waits for it
(B4.2). A changed project test command makes a revalidation plan afresh too.
-}
revalidationObligations :: Assertion
revalidationObligations =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      work name =
        script
          fixture
          [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
          , (Implementer, candidate [(T.unpack name <> ".txt", name)])
          , (Reviewer, accept)
          ]
      correction content protected =
        script
          fixture
          [ (Planner, answering (contractJson (contract [("more", "test \"$(cat base.txt)\" = " <> content)] protected ["base.txt"])))
          , (Implementer, candidate [("base.txt", content)])
          , (Reviewer, accept)
          ]
      plannedAfresh project unit why = do
        planning <- newIORef False
        script fixture [(Planner, waitingForCancel planning)]
        toTopOfReady setup unit
        key <- started setup project unit
        until' "the Planner to be invoked" (readIORef planning)
        run <- runOf setup key
        assertEqual "it is not a revalidation" Nothing (E.runRevalidates run)
        assertBool ("told why: " <> T.unpack (E.runMessage run)) (why `T.isInfixOf` E.runMessage run)
        assertBool "the Planner is told why" . L.any (why `T.isInfixOf`) =<< promptsTo fixture Planner
        orville setup (requestStop key)
        void (reaches setup key Stopped)
    (project, location) <- readyProject setup "Obligations"
    base <- addUnit setup project "Base"
    upper <- addUnit setup project "Upper"
    later <- addUnit setup project "Later"
    linked <- addDependency service (setupCookie setup) upper base
    assertEqual "the dependency is added" 303 (replyStatus linked)
    work "base"
    baseRun <- started setup project base
    baseResult <- acceptedOf =<< reaches setup baseRun Accepted
    work "upper"
    upperRun <- started setup project upper
    _ <- reaches setup upperRun Accepted
    work "later"
    laterRun <- started setup project later
    _ <- reaches setup laterRun Accepted
    corrected <- corrects setup base (Decided baseRun baseResult) "It must say more."
    assertEqual "the base is corrected" (Right ()) corrected
    assertEqual "what declares it a prerequisite is reopened at once" Ready =<< columnOf setup upper
    assertEqual "what was only accepted after it waits for the correction" InReview =<< columnOf setup later
    -- The correction replaces Upper's protected test.
    correction "more" [("tests/upper.sh", "# replaced by the correction of the base\n")]
    baseAgain <- started setup project base
    _ <- reaches setup baseAgain Accepted
    assertEqual "a result accepted after the corrected one, with no declared edge, is reopened" Ready =<< columnOf setup later
    plannedAfresh project upper "Protected tests of its accepted Contract changed"
    -- Planned afresh, Upper's new Contract is a revision of the one it was accepted under.
    let
      upperCheck = "test \"$(cat upper.txt)\" = upper2"
      revised = contract [("upper", upperCheck)] [("tests/upper.sh", "# protected test of upper\n")] ["upper.txt"]
    asked <- L.length <$> promptsTo fixture Planner
    script
      fixture
      [ -- It drops the protected test without a word: refused.
        (Planner, answering (contractJson revised {specTests = []}))
      , -- It widens the scope, justified: only a person may approve that.
        (Planner, answering (contractJson revised {specScope = ["upper.txt", "base.txt"], specSupersessions = [("upper", "it must say upper2 now"), ("scope", "it must change the base too")]}))
      ]
    toTopOfReady setup upper
    upperAgain <- started setup project upper
    waiting <- reaches setup upperAgain Attention
    assertEqual "it waits for a person's approval of revision 1" (Just 1) (E.runPendingRevision waiting)
    assertEqual "its baseline is the accepted run" (Just upperRun) (E.runBaseline waiting)
    planner <- L.drop asked <$> promptsTo fixture Planner
    assertBool "the Planner was shown the Contract it was accepted under" (L.any ("# protected test of upper" `T.isInfixOf`) planner)
    assertBool "dropping the protected test without a word was refused" (L.any ("without a recorded justification" `T.isInfixOf`) planner)
    -- B4.1: while Upper waits for the person, independent work moves the development head.
    side <- addUnit setup project "Side"
    work "side"
    toTopOfReady setup side
    sideRun <- started setup project side
    _ <- reaches setup sideRun Accepted
    -- The person does not approve the widening. Upper goes on in a fresh run linked to it, on the moved head, still
    -- revising the Contract it was accepted under (its own pending revision never bound): the same drop is refused,
    -- the same widening waits for a person.
    asked' <- L.length <$> promptsTo fixture Planner
    script
      fixture
      [ (Planner, answering (contractJson revised {specTests = []}))
      , (Planner, answering (contractJson revised {specScope = ["upper.txt", "base.txt"], specSupersessions = [("upper", "it must say upper2 now"), ("scope", "it must change the base too")]}))
      ]
    resume setup upperAgain "Keep its scope; replace its test instead."
    _ <- reaches setup upperAgain Stopped
    linkedRun <-
      runsOf setup upper >>= \runs -> case L.reverse runs of
        newest : _ -> pure (DB.entityKey newest)
        [] -> assertFailure "Upper has no runs"
    linkedWaiting <- reaches setup linkedRun Attention
    assertEqual "it continues the run the person answered" (Just upperAgain) (E.runContinues linkedWaiting)
    assertEqual "its baseline is still the accepted run" (Just upperRun) (E.runBaseline linkedWaiting)
    assertEqual "the widening waits for a person's approval, as revision 1" (Just 1) (E.runPendingRevision linkedWaiting)
    planner' <- L.drop asked' <$> promptsTo fixture Planner
    assertBool "the Planner was shown the Contract it was accepted under" (L.any ("# protected test of upper" `T.isInfixOf`) planner')
    assertBool "the person's answer reached it" (L.any ("Keep its scope; replace its test instead." `T.isInfixOf`) planner')
    assertBool "dropping the protected test without a word was refused" (L.any ("without a recorded justification" `T.isInfixOf`) planner')
    -- Not approved again; the Planner replaces the test the correction broke instead, justified: it binds without a person.
    script
      fixture
      [ (Planner, answering (contractJson revised {specTests = [("tests/upper.sh", "# protected test of upper, revised\n")], specSupersessions = [("upper", "it must say upper2 now"), ("tests/upper.sh", "the correction of the base replaced it; this one encodes the same cases")]}))
      , (Implementer, candidate [("upper.txt", "upper2")])
      , (Reviewer, answering (ruledJson [(1, True, "the same intent"), (2, True, "the same cases")]))
      ]
    resume setup linkedRun "Keep its scope; replace its test instead."
    _ <- reaches setup linkedRun Accepted
    assertEqual "the earlier run's widening never bound" [(1, True)] . fmap (\c -> (E.contractRevision c, E.contractPending c)) =<< contractsOf setup upperAgain
    contracts <- contractsOf setup linkedRun
    assertEqual "the widened revision only waited; the replacement bound" [(1, True), (2, False)] [(E.contractRevision c, E.contractPending c) | c <- contracts]
    case L.find ((== 2) . E.contractRevision) contracts of
      Just bound -> assertBool ("its refinements are kept for scrutiny: " <> T.unpack (E.contractScrutiny bound)) ("its content changes" `T.isInfixOf` E.contractScrutiny bound && "its command changes" `T.isInfixOf` E.contractScrutiny bound)
      Nothing -> assertFailure "no revision 2"
    -- The base was accepted again after Upper's earlier result, on a head with it: Upper's changed result reopens it too.
    assertEqual "the base, accepted after Upper's earlier result, is reopened" Ready =<< columnOf setup base
    assertEqual "so is Side" Ready =<< columnOf setup side
    -- B4.2: Upper declares the reopened base its prerequisite, so its result stands on one not valid until revalidated.
    assertEqual "Upper waits for the base again" Ready =<< columnOf setup upper
    -- Later's obligations are unchanged: revalidated, no model call.
    toTopOfReady setup later
    laterAgain <- started setup project later
    revalidated <- reaches setup laterAgain Accepted
    assertEqual "it revalidates Later's accepted run" (Just laterRun) (E.runRevalidates revalidated)
    assertEqual "no role was invoked" 0 . L.length =<< invocationsIn setup laterAgain
    -- The base's correction made tests/upper.sh one of its protected tests, and Upper's revision replaced it: the
    -- base's obligations changed too, so it is planned afresh from the Contract it was accepted under. Its revision
    -- adopts Upper's test and goes on to say more, both justified; it binds without a person.
    script
      fixture
      [
        ( Planner
        , answering
            ( contractJson
                (contract [("more", "test \"$(cat base.txt)\" = most")] [("tests/upper.sh", "# protected test of upper, revised\n"), ("tests/most.sh", "# protected test of most\n")] ["base.txt"])
                  { specSupersessions = [("more", "it must say even more"), ("tests/upper.sh", "Upper's revision replaced it; the base keeps that one")]
                  }
            )
        )
      , (Implementer, candidate [("base.txt", "most")])
      , (Reviewer, answering (ruledJson [(1, True, "the same intent, saying more"), (2, True, "Upper's test")]))
      ]
    toTopOfReady setup base
    third <- started setup project base
    replanned <- reaches setup third Accepted
    assertEqual "it is not a revalidation" Nothing (E.runRevalidates replanned)
    assertEqual "its baseline is the base's accepted run" (Just baseAgain) (E.runBaseline replanned)
    -- The project's test command changes meanwhile: Later's obligations are not the same any more.
    assertEqual "Later is reopened again" Ready =<< columnOf setup later
    changed <- post service (Just (setupCookie setup)) (projectPath project <> "/configuration") (setupForm [("name", "Obligations"), ("kind", "new"), ("repository", "create"), ("location", location), ("test", "python3 -c pass")])
    assertEqual "the test command is changed" 303 (replyStatus changed)
    plannedAfresh project later "build or test command changed"

{- | B4: A, D and B (each independent of the others) are accepted, in that
order; C declares A its prerequisite. B is corrected, and its correction
changes a file of A's scope. A, accepted before B, is reopened, and C cannot
start on it meanwhile; D, also accepted before B but none of whose files
changed, keeps its result. A is revalidated on the new
head without a model call.
-}
earlierResultReopened :: Assertion
earlierResultReopened =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      work name =
        script
          fixture
          [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
          , (Implementer, candidate [(T.unpack name <> ".txt", name)])
          , (Reviewer, accept)
          ]
    (project, path) <- readyProject setup "Earlier"
    unitA <- addUnit setup project "A"
    unitB <- addUnit setup project "B"
    unitD <- addUnit setup project "D"
    unitC <- addUnit setup project "C"
    linked <- addDependency service (setupCookie setup) unitC unitA
    assertEqual "the dependency is added" 303 (replyStatus linked)
    accepted <- for [("a", unitA), ("d", unitD), ("b", unitB)] $ \(name, unit) -> do
      work name
      toTopOfReady setup unit
      key <- started setup project unit
      result <- acceptedOf =<< reaches setup key Accepted
      pure (key, result)
    case accepted of
      [(keyA, _), _, (keyB, resultB)] -> do
        assertEqual "B is corrected" (Right ()) =<< corrects setup unitB (Decided keyB resultB) "It must change a.txt too."
        script
          fixture
          [ (Planner, answering (contractJson (contract [("b2", "test \"$(cat a.txt)\" = changed")] [("tests/b2.sh", "# protected test of b2\n")] ["b.txt", "a.txt"])))
          , (Implementer, candidate [("a.txt", "changed")])
          , (Reviewer, accept)
          ]
        toTopOfReady setup unitB
        bAgain <- started setup project unitB
        _ <- reaches setup bAgain Accepted
        assertEqual "B's correction changed a.txt" "changed" =<< git path ["show", "refs/heads/lockstep/development:a.txt"]
        assertEqual "A, accepted before B, is reopened" Ready =<< columnOf setup unitA
        assertEqual "D, none of whose files changed, keeps its result" InReview =<< columnOf setup unitD
        refusedC <- start setup project unitC
        assertBool ("C cannot start on A until A is valid again: " <> show refusedC) (either (const True) (const False) refusedC)
        aAgain <- started setup project unitA
        revalidated <- reaches setup aAgain Accepted
        assertEqual "A is revalidated" (Just keyA) (E.runRevalidates revalidated)
        assertEqual "no role was invoked" 0 . L.length =<< invocationsIn setup aAgain
      _ -> assertFailure "three results were expected"

{- | B4.2: A, then X (which declares A its prerequisite), then independent B
are accepted; Y declares X its prerequisite and waits in Ready. B is
corrected, and its correction changes a file of A's scope (B's own checks
pass). A is reopened; X, accepted before B and none of whose own files
changed, stands on it, so it goes back to Ready too, and Y cannot start on
it. Once A and then X are revalidated (no model call), Y starts.
-}
reopenedChainHeld :: Assertion
reopenedChainHeld =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      work name =
        script
          fixture
          [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
          , (Implementer, candidate [(T.unpack name <> ".txt", name)])
          , (Reviewer, accept)
          ]
      edge unit prerequisite = do
        linked <- addDependency service (setupCookie setup) unit prerequisite
        assertEqual "the dependency is added" 303 (replyStatus linked)
    (project, path) <- readyProject setup "Chain"
    unitA <- addUnit setup project "A"
    unitX <- addUnit setup project "X"
    unitB <- addUnit setup project "B"
    unitY <- addUnit setup project "Y"
    edge unitX unitA
    edge unitY unitX
    accepted <- for [("a", unitA), ("x", unitX), ("b", unitB)] $ \(name, unit) -> do
      work name
      toTopOfReady setup unit
      key <- started setup project unit
      result <- acceptedOf =<< reaches setup key Accepted
      pure (key, result)
    case accepted of
      [(keyA, _), (keyX, _), (keyB, resultB)] -> do
        assertEqual "B is corrected" (Right ()) =<< corrects setup unitB (Decided keyB resultB) "It must change a.txt too."
        assertEqual "nothing depends on B" [Ready, InReview, InReview, Ready] =<< traverse (columnOf setup) [unitB, unitA, unitX, unitY]
        script
          fixture
          [ (Planner, answering (contractJson (contract [("b2", "test \"$(cat a.txt)\" = changed")] [("tests/b2.sh", "# protected test of b2\n")] ["b.txt", "a.txt"])))
          , (Implementer, candidate [("a.txt", "changed")])
          , (Reviewer, accept)
          ]
        toTopOfReady setup unitB
        bAgain <- started setup project unitB
        _ <- reaches setup bAgain Accepted
        assertEqual "B's correction changed a.txt" "changed" =<< git path ["show", "refs/heads/lockstep/development:a.txt"]
        assertEqual "A is reopened" Ready =<< columnOf setup unitA
        assertEqual "X, accepted on A and before B, is reopened with it" Ready =<< columnOf setup unitX
        assertEqual "B keeps its new result" InReview =<< columnOf setup unitB
        -- Y waits for X, X for A.
        toTopOfReady setup unitY
        refusedY <- start setup project unitY
        assertBool ("Y cannot start on X's old result: " <> show refusedY) (either (const True) (const False) refusedY)
        toTopOfReady setup unitX
        refusedX <- start setup project unitX
        assertBool ("X cannot start before A is valid: " <> show refusedX) (either (const True) (const False) refusedX)
        toTopOfReady setup unitA
        aAgain <- started setup project unitA
        assertEqual "A is revalidated" (Just keyA) . E.runRevalidates =<< reaches setup aAgain Accepted
        refusedY' <- start setup project unitY
        assertBool ("Y still cannot start before X is valid: " <> show refusedY') (either (const True) (const False) refusedY')
        toTopOfReady setup unitX
        xAgain <- started setup project unitX
        assertEqual "X is revalidated" (Just keyX) . E.runRevalidates =<< reaches setup xAgain Accepted
        assertEqual "no role was invoked for either" 0 . L.length . L.concat =<< traverse (invocationsIn setup) [aAgain, xAgain]
        work "y"
        toTopOfReady setup unitY
        yRun <- started setup project unitY
        void (reaches setup yRun Accepted)
      _ -> assertFailure "three results were expected"

{- | B4.1: A is accepted under C1. B's correction breaks what C1 checks (its
protected tests and the project's commands intact), so A is revalidated, and
its check fails. The Implementer reports a Contract defect; the Planner adds
an obligation, and C2 binds: the run is no longer a revalidation. The
Implementer then asks a person. Meanwhile D moves the head and makes C1's
check pass again, but not C2's. Answered, A goes on in a linked run, which is
planned against C2, never revalidated (no-call accepted) against C1.
-}
revisedRevalidationContinued :: Assertion
revisedRevalidationContinued =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      sayA = "test \"$(cat a.txt)\" = a"
      c1 = contract [("a", sayA)] [("tests/a.sh", "# protected test of a\n")] ["a.txt"]
      c2 = c1 {specChecks = [("a", sayA), ("c2", "test -f c2.txt")]}
    (project, path) <- readyProject setup "Lineage"
    unitA <- addUnit setup project "A"
    unitB <- addUnit setup project "B"
    script fixture [(Planner, answering (contractJson c1)), (Implementer, candidate [("a.txt", "a")]), (Reviewer, accept)]
    keyA <- started setup project unitA
    _ <- reaches setup keyA Accepted
    script fixture [(Planner, simpleContract "b" "test -f b.txt" "tests/b.sh" ["b.txt"]), (Implementer, candidate [("b.txt", "b")]), (Reviewer, accept)]
    keyB <- started setup project unitB
    resultB <- acceptedOf =<< reaches setup keyB Accepted
    assertEqual "B is corrected" (Right ()) =<< corrects setup unitB (Decided keyB resultB) "It must break a.txt."
    script
      fixture
      [ (Planner, answering (contractJson (contract [("b2", "test \"$(cat a.txt)\" = broken")] [("tests/b2.sh", "# protected test of b2\n")] ["b.txt", "a.txt"])))
      , (Implementer, candidate [("a.txt", "broken")])
      , (Reviewer, accept)
      ]
    toTopOfReady setup unitB
    bAgain <- started setup project unitB
    _ <- reaches setup bAgain Accepted
    assertEqual "A is reopened" Ready =<< columnOf setup unitA
    -- A's revalidation: C1's check fails; a Contract defect; C2 adds an obligation and binds; then a question.
    asked <- L.length <$> promptsTo fixture Planner
    script
      fixture
      [ (Implementer, answering (implementerJson "contract-defect" "a.txt is meant to change: A must also leave c2.txt"))
      , (Planner, answering (contractJson c2))
      , (Implementer, answering (implementerJson "decision-needed" "Must a.txt say a again?"))
      ]
    toTopOfReady setup unitA
    revalidating <- started setup project unitA
    waiting <- reaches setup revalidating Attention
    assertEqual "it began as A's revalidation, and C2 bound" [(1, False), (2, False)] . fmap (\c -> (E.contractRevision c, E.contractPending c)) =<< contractsOf setup revalidating
    assertEqual "with its Contract revised, it is no longer a revalidation" Nothing (E.runRevalidates waiting)
    assertEqual "the Planner was asked once, for C2" (asked + 1) . L.length =<< promptsTo fixture Planner
    -- D moves the head and makes C1's check pass again, but not C2's.
    unitD <- addUnit setup project "D"
    script
      fixture
      [ (Planner, answering (contractJson (contract [("d", sayA)] [("tests/d.sh", "# protected test of d\n")] ["d.txt", "a.txt"])))
      , (Implementer, candidate [("a.txt", "a"), ("d.txt", "d")])
      , (Reviewer, accept)
      ]
    toTopOfReady setup unitD
    keyD <- started setup project unitD
    _ <- reaches setup keyD Accepted
    assertEqual "a.txt says a again" "a" =<< git path ["show", "refs/heads/lockstep/development:a.txt"]
    -- Answered, A goes on in a linked run on the moved head, planned against C2.
    planning <- newIORef False
    script fixture [(Planner, waitingForCancel planning)]
    resume setup revalidating "It must; and keep the new obligation."
    _ <- reaches setup revalidating Stopped
    linkedRun <-
      runsOf setup unitA >>= \runs -> case L.reverse runs of
        newest : _ -> pure (DB.entityKey newest)
        [] -> assertFailure "A has no runs"
    until' "the linked run's Planner to be invoked" (readIORef planning)
    linked <- runOf setup linkedRun
    assertEqual "it continues the answered run" (Just revalidating) (E.runContinues linked)
    assertEqual "it is not a revalidation of C1" Nothing (E.runRevalidates linked)
    assertEqual "its baseline is the run C2 bound in" (Just revalidating) (E.runBaseline linked)
    planner <- promptsTo fixture Planner
    case L.reverse planner of
      latest : _ -> assertBool "the Planner is shown C2 to revise" ("test -f c2.txt" `T.isInfixOf` latest)
      [] -> assertFailure "no Planner prompt"
    assertEqual "nothing of A was accepted since its first result" [keyA] . fmap DB.entityKey . L.filter ((== Accepted) . E.runStage . DB.entity) =<< runsOf setup unitA
    orville setup (requestStop linkedRun)
    void (reaches setup linkedRun Stopped)

{- | B5: an allowance of 1,500 tokens. A's Planner reserves all of it, so B
waits; A's answer uses 1,200; B is given the 300 that remain and is
cancelled once it reports more. A call that fails having reported part of its
usage is recorded as partial, and nothing more is sent while that is
unknown. Renewed while an invocation runs, the allowance counts it, and its
usage once it ends.
-}
allowanceReservation :: Assertion
allowanceReservation =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      planned name = contractJson (contract [(name, "test -f " <> name <> ".txt")] [] [name <> ".txt"])
      renew allowance = do
        now <- Time.getCurrentTime
        orville setup (saveAccount (\account -> account {S.accountConcurrency = 2, S.accountAllowance = Just allowance, S.accountAllowanceSince = now}))
      use = theAccount setup >>= orville setup . accountUse
      waitingFor text key = until' ("the run to wait: " <> T.unpack text) ((text `T.isInfixOf`) . E.runWaiting <$> runOf setup key)
    (a, _) <- readyProject setup "Spender"
    (b, _) <- readyProject setup "Waiter"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    renew 1500
    working <- newIORef False
    release <- newIORef False
    script fixture [(Planner, heldUntil working release (answeringCostly 1200 (planned "a"))), (Planner, answeringCostly 1000 (planned "b"))]
    keyA <- started setup a unitA
    until' "A's Planner to work" (readIORef working)
    assertEqual "A reserved what remained of the allowance" [1500] . fmap E.invocationReserved =<< invocationsIn setup keyA
    keyB <- started setup b unitB
    waitingFor "token allowance is used, or reserved" keyB
    assertEqual "only A was sent" 1 . L.length =<< promptsTo fixture Planner
    orville setup (requestStop keyA)
    atomicModifyIORef' release (const (True, ()))
    _ <- reaches setup keyA Stopped
    over <- reaches setup keyB Attention
    assertBool ("B was given what remained and stopped past it: " <> T.unpack (E.runMessage over)) ("than the 300 it reserved" `T.isInfixOf` E.runMessage over)
    assertEqual "B reserved 300" [300] . fmap E.invocationReserved =<< invocationsIn setup keyB
    assertEqual "the ledger has both" 2200 . useKnown =<< use
    orville setup (requestStop keyB)
    _ <- reaches setup keyB Stopped
    -- A failed call that reported part of its usage.
    renew 1000000
    script fixture [(Planner, \_ _ -> pure (M.RoleResult (M.RoleFailed "the call timed out") (ReportedPartial (Usage 300 0 0 0)) [] Nothing))]
    partial <- started setup a unitA
    _ <- reaches setup partial Attention
    assertEqual "its usage is recorded as partial, whatever its outcome" [Just E.UsagePartial] . fmap E.invocationReported =<< invocationsIn setup partial
    assertEqual "the ledger says so" 1 . useUnknown =<< use
    orville setup (requestStop partial)
    _ <- reaches setup partial Stopped
    planning <- newIORef False
    script fixture [(Planner, waitingForCancel planning)]
    open <- started setup b unitB
    waitingFor "some of the account's usage is unknown" open
    -- Renewed: the run goes on; renewed again while it runs, the new allowance counts it.
    renew 1000000
    until' "the Planner to be invoked" (readIORef planning)
    renew 1000000
    running <- use
    assertEqual "the running invocation counts" (1, 1) (useRunning running, useInvocations running)
    assertBool "with what it reserved" (useReserved running > 0)
    orville setup (requestStop open)
    _ <- reaches setup open Stopped
    ended <- use
    assertEqual "once it ended, its reported usage counts in the new allowance, and that it is partial" (1200, 1) (useKnown ended, useUnknown ended)

{- | B5: the account has had two limits; two runs' Planners are both sent, and
both meet a limit: the fourth in a row holds the account. Both runs wait,
saying so, without asking a person, until the person releases the hold in
Settings.
-}
holdAfterLimits :: Assertion
holdAfterLimits =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (a, _) <- readyProject setup "Limited"
    (b, _) <- readyProject setup "Limited too"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 2, S.accountStrikes = 2, S.accountCooldownUntil = Nothing}))
    sent <- newIORef (0 :: Int)
    let
      limited _ _ = do
        atomicModifyIORef' sent (\n -> (n + 1, ()))
        untilWithin 30 "both Planners to be sent" ((>= 2) <$> readIORef sent)
        pure (M.RoleResult (M.RoleFailed "You have hit your usage limit.") (ReportedFinal noUsage) [] Nothing)
    script fixture [(Planner, limited), (Planner, limited)]
    keys <- for [(a, unitA), (b, unitB)] (uncurry (started setup))
    until' "the account to be held" (isJust . S.accountHeldSince . DB.entity <$> theAccount setup)
    until' "both runs to say so" (L.all (("Lockstep holds it" `T.isInfixOf`) . E.runWaiting) <$> traverse (runOf setup) keys)
    threadDelay 2000000
    assertEqual "no person is asked about the work" [Planning, Planning] . fmap E.runStage =<< traverse (runOf setup) keys
    assertEqual "nothing more was sent" 2 . L.length =<< promptsTo fixture Planner
    page <- get (setupService setup) (Just (setupCookie setup)) "/settings/providers"
    assertBool "Settings says it is held, and offers to release it" ("Release the hold" `T.isInfixOf` replyBody page)
    script fixture [(Planner, providerFailure "after the release"), (Planner, providerFailure "after the release")]
    held <- theAccount setup
    let
      release = post (setupService setup) (Just (setupCookie setup)) ("/settings/accounts/" <> T.unpack (identityText (DB.entityKey held)) <> "/release-hold")
    assertEqual "a release with no displayed episode cannot clear the hold" 409 . replyStatus =<< release []
    stamp <- maybe (assertFailure "missing episode") (pure . episodeText) (S.accountHeldSince (DB.entity held))
    assertBool "the form carries this episode" (stamp `T.isInfixOf` replyBody page)
    released <- release [("episode", T.unpack stamp), ("sign_in", maybe "" T.unpack (S.accountAuthChange (DB.entity held)))]
    assertEqual "the person releases it" 303 (replyStatus released)
    for_ keys $ \k -> do
      after <- reaches setup k Attention
      assertBool "each run went on" ("after the release" `T.isInfixOf` E.runMessage after)
    account <- DB.entity <$> theAccount setup
    assertEqual "the hold is gone, its limits counted afresh" (Nothing, 0) (S.accountHeldSince account, S.accountStrikes account)
    for_ keys $ \k -> do
      orville setup (requestStop k)
      void (reaches setup k Stopped)

{- | B5: an admission holds the account's lock (as 'admitInvocation' does) when
A's Planner ends, first with partial usage, then with the account's fourth
limit in a row. Its settlement waits for the lock; an admission meanwhile
sees A running with its reservation. Once the lock is free, A's ending, its
usage and (for the limit) the account's hold are recorded together: A is never
seen ended while the account is not yet held.
-}
settlementUnderAccountLock :: Assertion
settlementUnderAccountLock =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      use = theAccount setup >>= orville setup . accountUse
      stateOf key = fmap E.invocationState <$> invocationsIn setup key
      waitsForLock key = assertBool "its settlement waits for the account's lock" . (== [E.InvocationRunning]) =<< stateOf key
      -- An admission in progress: the account's row locked until it is let go.
      admitting action = do
        account <- DB.entityKey <$> theAccount setup
        locked <- newEmptyMVar
        letGo <- newEmptyMVar
        withAsync (orville setup (O.withTransaction (lockAccount account >> liftIO (putMVar locked () >> takeMVar letGo)))) $ \holder -> do
          takeMVar locked
          void action
          putMVar letGo ()
          wait holder
    (project, _) <- readyProject setup "Settled"
    unit <- addUnit setup project "Settled"
    now <- Time.getCurrentTime
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 2, S.accountAllowance = Just 100000, S.accountAllowanceSince = now, S.accountStrikes = 3, S.accountCooldownUntil = Nothing}))
    -- A partial ending.
    working <- newIORef False
    release <- newIORef False
    script fixture [(Planner, heldUntil working release (\_ _ -> pure (M.RoleResult (M.RoleFailed "the call timed out") (ReportedPartial (Usage 300 0 0 0)) [] Nothing)))]
    partial <- started setup project unit
    until' "A's Planner to work" (readIORef working)
    admitting $ do
      atomicModifyIORef' release (const (True, ()))
      threadDelay 2000000
      waitsForLock partial
    until' "it to be settled" ((== [E.InvocationSettled]) <$> stateOf partial)
    ledger <- use
    assertEqual "its partial usage and that it is partial are counted together" (300, 1, 0) (useKnown ledger, useUnknown ledger, useRunning ledger)
    _ <- reaches setup partial Attention
    orville setup (requestStop partial)
    _ <- reaches setup partial Stopped
    -- The fourth limit in a row.
    renewed <- Time.getCurrentTime
    orville setup (saveAccount (\account -> account {S.accountAllowanceSince = renewed}))
    working' <- newIORef False
    release' <- newIORef False
    script fixture [(Planner, heldUntil working' release' (\_ _ -> pure (M.RoleResult (M.RoleFailed "You have hit your usage limit.") (ReportedFinal noUsage) [] Nothing)))]
    limited <- started setup project unit
    until' "A's Planner to work" (readIORef working')
    admitting $ do
      atomicModifyIORef' release' (const (True, ()))
      threadDelay 2000000
      waitsForLock limited
      assertEqual "the account is not held yet" Nothing . S.accountHeldSince . DB.entity =<< theAccount setup
    let
      consistent = do
        states <- stateOf limited
        held <- isJust . S.accountHeldSince . DB.entity <$> theAccount setup
        assertBool "A is never seen ended while the account is not held" (states /= [E.InvocationSettled] || held)
        pure (states == [E.InvocationSettled])
    until' "its settlement and the hold to be recorded" consistent
    orville setup (requestStop limited)
    void (reaches setup limited Stopped)
    orville setup releaseProviderHold

{- | B5: a call admitted while the account had no allowance reserved nothing.
An allowance set while it runs does not let another call reserve all of it:
that call waits until the first has ended, its usage counted.
-}
capSetWhileRunning :: Assertion
capSetWhileRunning =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      planned name = contractJson (contract [(name, "test -f " <> name <> ".txt")] [] [name <> ".txt"])
    (a, _) <- readyProject setup "Uncapped"
    (b, _) <- readyProject setup "Capped"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 2, S.accountAllowance = Nothing}))
    working <- newIORef False
    release <- newIORef False
    script fixture [(Planner, heldUntil working release (answeringCostly 4000 (planned "a"))), (Planner, answeringCostly 100 (planned "b"))]
    keyA <- started setup a unitA
    until' "A's Planner to work" (readIORef working)
    assertEqual "it reserved nothing: there was no allowance" [0] . fmap E.invocationReserved =<< invocationsIn setup keyA
    now <- Time.getCurrentTime
    orville setup (saveAccount (\account -> account {S.accountAllowance = Just 10000, S.accountAllowanceSince = now}))
    keyB <- started setup b unitB
    until' "B to wait for A's uncovered usage" (("admitted before the account's token allowance was set" `T.isInfixOf`) . E.runWaiting <$> runOf setup keyB)
    assertEqual "only A was sent" 1 . L.length =<< promptsTo fixture Planner
    atomicModifyIORef' release (const (True, ()))
    until' "B's Planner to be sent" ((== 2) . L.length <$> promptsTo fixture Planner)
    assertEqual "B's Planner reserved what remained after A's 4,000" [6000] . fmap E.invocationReserved . L.take 1 =<< invocationsIn setup keyB
    for_ [keyA, keyB] $ \k -> do
      orville setup (requestStop k)
      void (reaches setup k Stopped)

{- | B5: B's candidate is being verified when A's Planner ends unsettled. B's
checks finish (they ask no provider), but its Reviewer is not sent until A's
end is confirmed; then B goes on.
-}
uncertaintyGate :: Assertion
uncertaintyGate =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      confirming yes = atomicModifyIORef' (fixtureConfirms fixture) (const (yes, ()))
    (a, _) <- readyProject setup "Unsettled planner"
    (b, _) <- readyProject setup "Verifying meanwhile"
    unitA <- addUnit setup a "A"
    unitB <- addUnit setup b "B"
    orville setup (saveAccount (\account -> account {S.accountConcurrency = 2}))
    {- A starts first (the fixture's "VMs" share one machine: preparing A's
    workspace ends every role account's processes there, as it would in A's
    own VM), and its Planner is held until B verifies. -}
    working <- newIORef False
    release <- newIORef False
    confirming False
    script
      fixture
      [ (Planner, heldUntil working release unsettledEnd)
      , (Planner, simpleContract "b" "sleep 6; test -f b.txt" "tests/b.sh" ["b.txt"])
      , (Implementer, candidate [("b.txt", "b")])
      ]
    keyA <- started setup a unitA
    until' "A's Planner to work" (readIORef working)
    keyB <- started setup b unitB
    _ <- reaches setup keyB Verifying
    atomicModifyIORef' release (const (True, ()))
    _ <- reaches setup keyA Attention
    until' "B's Reviewer to wait for the provider's state" (("could not be confirmed ended" `T.isInfixOf`) . E.runWaiting <$> runOf setup keyB)
    checksB <- checksOf setup keyB
    runB <- runOf setup keyB
    assertBool
      ("B's checks ran: " <> show [(E.checkName c, E.checkExit c, E.checkAttempt c, E.checkMillis c, E.checkStdout c, E.checkStderr c) | c <- checksB] <> " at " <> T.unpack (stageText (E.runStage runB)) <> ": " <> T.unpack (E.runFeedback runB))
      (L.any (\c -> E.checkOutcome c == E.CheckPassed && E.checkAttempt c == 1) checksB)
    assertEqual "B's Reviewer was not sent" [] =<< promptsTo fixture Reviewer
    script fixture [(Reviewer, accept)]
    confirming True
    _ <- reaches setup keyB Accepted
    orville setup (requestStop keyA)
    void (reaches setup keyA Stopped)

-- R4: conversation, requirements, plans and the Inbox ---------------------------------------

talkTo :: Setup -> ProjectId -> String -> [(String, String)] -> IO Reply
talkTo setup project action fields = do
  fence <- if action `L.elem` ["add-and-start", "add-all-and-start"] then reviewFields setup project fields else pure []
  post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/talk/" <> action) (fields <> fence)

reviewFields :: Setup -> ProjectId -> [(String, String)] -> IO [(String, String)]
reviewFields setup project fields
  | L.any ((== "revision") . fst) fields = pure []
  | otherwise = do
      view <- loadView (setupService setup) project
      let
        Project.QueueRevision version = queueRevision (viewQueue view)
      pure [("revision", show (Engineer.engineerIntentRevision (DB.entity (viewEngineer view)))), ("queue_revision", show version)]

planningDo :: Setup -> ProjectId -> String -> [(String, String)] -> IO Reply
planningDo setup project action fields = do
  fence <- if action `L.elem` ["approve-plan", "approve-and-start", "start-staged"] then reviewFields setup project fields else pure []
  post (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/planning/" <> action) (fields <> fence)

documentsOf :: Setup -> ProjectId -> IO Documents
documentsOf setup project =
  orville setup (loadDocuments project)

-- | The thread once no reply of it is open any more (waiting up to 20 s), oldest first.
replied :: Setup -> ProjectId -> Thread -> IO [DB.Entity Message]
replied setup project thread =
  go (200 :: Int)
 where
  go remaining = do
    ThreadView messages <- orville setup (loadThread project thread)
    let
      open = L.any (maybe False replyOpen . messageState . DB.entity) messages
    case () of
      _
        | not open -> pure messages
        | remaining <= 0 -> assertFailure ("a reply is still open: " <> show (fmap (messageDetail . DB.entity) messages))
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | A reply's state as stored, to compare and show.
replyText :: ReplyState -> Maybe T.Text
replyText =
  Just . replyStateText

stateIn :: DB.Entity Message -> Maybe T.Text
stateIn =
  fmap replyStateText . messageState . DB.entity

-- | The thread's last message, which must be a reply.
lastReply :: [DB.Entity Message] -> IO (DB.Entity Message)
lastReply messages =
  case L.reverse messages of
    m : _ | isJust (messageState (DB.entity m)) -> pure m
    _ -> assertFailure "the thread ends without a reply"

engineerAnswer :: T.Text -> [Aeson.Value] -> Aeson.Value
engineerAnswer reply proposals =
  Aeson.object ["reply" Aeson..= reply, "proposals" Aeson..= proposals]

proposalJson :: T.Text -> T.Text -> T.Text -> Aeson.Value
proposalJson kind title text =
  Aeson.object ["kind" Aeson..= kind, "title" Aeson..= title, "text" Aeson..= text]

-- | A plan unit of phase 1, verified by @make test@, with its prerequisites (identifier and kind).
planUnitJson :: T.Text -> T.Text -> T.Text -> [(T.Text, T.Text)] -> Aeson.Value
planUnitJson key subphase title prerequisites =
  Aeson.object
    [ "id" Aeson..= key
    , "phase" Aeson..= ("1" :: T.Text)
    , "subphase" Aeson..= subphase
    , "title" Aeson..= title
    , "description" Aeson..= ("Builds " <> title)
    , "acceptance" Aeson..= ("make test" :: T.Text)
    , "dependencies" Aeson..= [Aeson.object ["id" Aeson..= d, "kind" Aeson..= k] | (d, k) <- prerequisites]
    ]

-- | Saves and approves requirements with this text, through the pages.
approvesRequirements :: Setup -> ProjectId -> String -> Assertion
approvesRequirements setup project text = do
  saved <- planningDo setup project "save-requirements" [("body", text)]
  assertEqual "the requirements are saved" 303 (replyStatus saved)
  draft <- maybe (assertFailure "no requirements draft") pure . documentsRequirementsDraft =<< documentsOf setup project
  approved <-
    planningDo
      setup
      project
      "approve-requirements"
      [("draft", T.unpack (identityText (DB.entityKey draft))), ("edits", show (requirementsEdits (DB.entity draft))), ("body", text)]
  assertEqual "the requirements are approved" 303 (replyStatus approved)

talksAndRecords :: Assertion
talksAndRecords =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, path) <- readyProject setup "Talk"
    before <- checkout path
    script
      fixture
      [
        ( Conversation
        , answering
            ( engineerAnswer
                "Keep the parser apart from the evaluator."
                [ proposalJson "decision" "A separate parser" "Parse before evaluating: the errors are clearer."
                , proposalJson "work" "Parser" "Parse the input into tokens."
                ]
            )
        )
      ]
    sent <- talkTo setup project "send" [("body", "How should the parser be structured?"), ("submission", "first")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    resent <- talkTo setup project "send" [("body", "How should the parser be structured?"), ("submission", "first")]
    assertEqual "the same form sent twice is one message" 303 (replyStatus resent)
    thread <- replied setup project ProjectThread
    assertEqual "one message and its reply" 2 (L.length thread)
    reply <- lastReply thread
    assertEqual "it is answered" (replyText ReplyAnswered) (stateIn reply)
    assertEqual "with the Engineer's reply" "Keep the parser apart from the evaluator." (messageBody (DB.entity reply))
    assertEqual "and its proposals" ["A separate parser", "Parser"] (fmap proposalTitle (messageProposals (DB.entity reply)))
    asked <- promptsTo fixture Conversation
    assertBool "the Engineer was told the message" (L.any ("How should the parser be structured?" `T.isInfixOf`) asked)
    tools <- readIORef (fixtureTools fixture)
    assertEqual "the conversation may only read" [["read", "list", "search"]] [t | (r, t) <- tools, r == Conversation]
    invocations <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey reply)))))
    assertEqual
      "its one model call is recorded, with no run, and settled with its usage"
      [(Nothing, Conversation, E.OutcomeAnswered, E.invocationStateText E.InvocationSettled, Just 1000)]
      [(E.invocationRunId i, E.invocationRole i, E.invocationOutcome i, E.invocationStateText (E.invocationState i), E.invocationInputTokens i) | i <- invocations]
    -- Nothing is recorded until the person records it.
    nothingYet <- documentsOf setup project
    assertEqual "no decision yet" 0 (L.length (documentsDecisions nothingYet))
    let
      replyKey = T.unpack (identityText (DB.entityKey reply))
    decided <- talkTo setup project "capture-decision" [("message", replyKey), ("proposal", "0")]
    assertEqual "the decision is recorded" 303 (replyStatus decided)
    notADecision <- talkTo setup project "capture-decision" [("message", replyKey), ("proposal", "1")]
    assertEqual "a proposal of another kind is not a decision" 409 (replyStatus notADecision)
    recorded <- fmap DB.entity . documentsDecisions <$> documentsOf setup project
    assertEqual "as proposed, from this reply" [("A separate parser", Just (DB.entityKey reply))] [(decisionTitle d, decisionMessage d) | d <- recorded]
    added <- talkTo setup project "add-work" [("message", replyKey), ("proposal", "1"), ("title", "Parser"), ("body", "Parse the input into tokens."), ("acceptance", "make test")]
    assertEqual "the Work Unit is added" 303 (replyStatus added)
    unit <- unitNamed (setupService setup) project "Parser"
    assertEqual "to the Backlog, not started" Backlog =<< columnOf setup unit
    -- A reply being answered is cancelled through the provider, then sent again.
    working <- newIORef False
    script fixture [(Conversation, waitingForCancel working)]
    second <- talkTo setup project "send" [("body", "And the evaluator?"), ("submission", "second")]
    assertEqual "the second message is sent" 303 (replyStatus second)
    until' "the Engineer to work on it" (readIORef working)
    meanwhile' <- talkTo setup project "send" [("body", "Hello?"), ("submission", "third")]
    assertEqual "nothing more is sent while a reply is open" 409 (replyStatus meanwhile')
    ThreadView open <- orville setup (loadThread project ProjectThread)
    answering' <- lastReply open
    workingPage <- get (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/talk")
    assertBool "the page shows the Engineer at work, with when it was asked for the clock" ("data-working-since" `T.isInfixOf` replyBody workingPage)
    cancelled <- talkTo setup project "cancel" [("message", T.unpack (identityText (DB.entityKey answering')))]
    assertEqual "the reply is cancelled" 303 (replyStatus cancelled)
    ended <- lastReply =<< replied setup project ProjectThread
    assertEqual "it ends cancelled" (replyText ReplyCancelled) (stateIn ended)
    script fixture [(Conversation, answering (engineerAnswer "Evaluate the parsed tokens." []))]
    again <- talkTo setup project "send-again" [("message", T.unpack (identityText (DB.entityKey ended)))]
    assertEqual "it is sent again" 303 (replyStatus again)
    final <- replied setup project ProjectThread
    answered <- lastReply final
    assertEqual "a new reply answers it" ("Evaluate the parsed tokens.", replyText ReplyAnswered) (messageBody (DB.entity answered), stateIn answered)
    assertEqual
      "the cancelled reply stays as it was, beside the new one"
      [Nothing, replyText ReplyAnswered, Nothing, replyText ReplyCancelled, replyText ReplyAnswered]
      (fmap stateIn final)
    -- A Work Unit's own conversation, beside its page.
    page <- get (setupService setup) (Just (setupCookie setup)) ("/work/" <> T.unpack (identityText unit) <> "/talk")
    assertEqual "the Work Unit's conversation is shown" 200 (replyStatus page)
    assertBool "beside the queue" ("conversation-input" `T.isInfixOf` replyBody page)
    after <- checkout path
    assertEqual "the owner's checkout is untouched" before after

-- Hold the invocation row so actual settlement stalls just after taking
-- the account. Release only when reply admission is queued behind it.
replyProviderHold :: Assertion
replyProviderHold = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Shared incident"
  unit <- addUnit setup project "Foundation"
  working <- newIORef False
  release <- newIORef False
  let
    fixture = setupFixture setup
    diagnostic = "Shared provider integration failure"
    usage = Usage 17 23 0 0
    failure _ _ = pure (M.RoleResult (M.RoleIntegration diagnostic Nothing) (ReportedFinal usage) [] Nothing)
    inspect sql =
      orville setup $
        O.executeAndDecode
          O.SelectQuery
          (RawSql.fromString sql)
          (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "value")))
    deadlocks = inspect "SELECT deadlocks::text AS value FROM pg_stat_database WHERE datname=current_database()"
    blockedAdmission = inspect "SELECT a.pid::text AS value FROM pg_stat_activity a JOIN pg_stat_activity s ON s.pid=ANY(pg_blocking_pids(a.pid)) WHERE a.datname=current_database() AND a.query ILIKE '%provider_account%' AND s.query ILIKE '%invocation%' AND s.wait_event_type='Lock'"
  before <- deadlocks
  script fixture [(Planner, heldUntil working release failure)]
  key <- started setup project unit
  until' "engineering call started" (readIORef working)
  let
    holdInvocation = void (O.findFirstEntityBy DB.invocationTable (O.where_ (DB.invocationOfRun key) <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)))
  holdingLock setup holdInvocation $ \letGo -> do
    atomicModifyIORef' release (const (True, ()))
    untilWithin 10 "settlement waiting on invocation" ((>= 1) <$> lockWaiters setup)
    sent <- talkTo setup project "send" [("body", "How is it going?"), ("submission", "shared-hold")]
    assertEqual "reply queued" 303 (replyStatus sent)
    untilWithin 10 "admission behind settlement" (not . L.null <$> blockedAdmission)
    letGo
  run <- reaches setup key Attention
  assertEqual "run usage charged once" 40 (E.runTokens run)
  calls <- invocationsIn setup key
  assertEqual "usage settled" [Just usage] (fmap E.invocationUsage calls)
  assertBool "no outstanding reservation" (fmap E.invocationState calls == [E.InvocationSettled])
  account <- theAccount setup
  assertEqual "same account" [Just (DB.entityKey account)] (fmap E.invocationAccount calls)
  incident <- maybe (assertFailure "incident lost") pure (S.accountIncident (DB.entity account))
  notices <- orville setup (O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticeRunField (Just key))))
  assertBool "provider notice committed" (L.any (\n -> noticeKind (DB.entity n) == NoticeProvider && T.isInfixOf diagnostic (noticeBody (DB.entity n))) notices)
  untilWithin 10 "reply observes incident" (T.isInfixOf incident . messageDetail . DB.entity <$> currentReply setup project)
  waiting <- currentReply setup project
  assertEqual "still waiting" (replyText ReplyWaiting) (stateIn waiting)
  assertEqual "no reply reservation" [] =<< replyCalls setup waiting
  assertEqual "no provider dispatch" [] =<< promptsTo fixture Conversation
  assertEqual "neither transaction was a deadlock victim" before =<< deadlocks

frozenPlan :: Assertion
frozenPlan = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Frozen"
  approvesRequirements setup project "Plan against this queue."
  let
    fixture = setupFixture setup
    service = setupService setup
    part n key = answering (Aeson.object ["part" Aeson..= (n :: Int), "parts" Aeson..= (2 :: Int), "units" Aeson..= [planUnitJson key (T.pack (show n)) key []]])
    ask token = do
      assertEqual "asked" 303 . replyStatus =<< talkTo setup project "ask-plan" [("submission", token)]
      until' "settled part" (readIORef (fixtureHeld fixture))
    cooldown value = orville setup (saveAccount (\a -> a {S.accountCooldownUntil = value}))
  void (planningDo setup project "start-plan" [])
  draft <- planDraftOf setup project
  base <- addUnit setup project "Prerequisite"
  first <- addUnit setup project "One"
  second <- addUnit setup project "Two"
  let
    edit unit = assertEqual "queue edited" 303 . replyStatus =<< addDependency service (setupCookie setup) unit base
    refused count = do
      response <- lastReply =<< replied setup project ProjectThread
      assertEqual (T.unpack (messageDetail (DB.entity response))) (replyText ReplyFailed) (stateIn response)
      assertBool "stale assembly" (T.isInfixOf "basis" (messageDetail (DB.entity response)))
      assertEqual "only expected parts" count . L.length =<< replyCalls setup response
      assertEqual "original draft survives" (draftFieldsOf draft) . draftFieldsOf =<< planDraftOf setup project
      assertBool "no plan publication" . isNothing . messagePlan . DB.entity $ response
      assertEqual "no new work" 3 . L.length . queueUnits . viewQueue =<< loadView service project
    lastPart token change = do
      atomicModifyIORef' (fixtureHeld fixture) (const (False, ()))
      script fixture [(Conversation, part 1 "one"), (Conversation, meanwhile (holdAt fixture ReplySettled) (part 2 "two"))]
      ask token
      _ <- change `finally` releaseHold fixture
      refused 2
  script fixture [(Conversation, part 1 "one")]
  holdAt fixture ReplySettled
  ask "between"
  now <- Time.getCurrentTime
  cooldown (Just (Time.addUTCTime 3600 now))
  releaseHold fixture
  until' "first part waiting for continuation" $ do
    ThreadView rows <- orville setup (loadThread project ProjectThread)
    response <- lastReply rows
    pure (stateIn response == replyText ReplyWaiting)
  edit first
  cooldown Nothing
  refused 1
  lastPart "last-edge" (edit second)
  let
    options = noOptions {optionGuidance = "Updated Planner instructions"}
  lastPart "last-route" (orville setup (configureEngineer project (Just [S.RoleOverride Planner Nothing Nothing Nothing (Just options) Nothing]) Nothing))

convertedPlan :: Assertion
convertedPlan = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Converted"
  let
    fixture = setupFixture setup
    propose n = Aeson.object ["kind" Aeson..= ("work" :: T.Text), "title" Aeson..= ("Outcome " <> T.pack (show (n :: Int))), "text" Aeson..= T.replicate 230 "x", "acceptance" Aeson..= ("verify " <> T.pack (show n))]
    item phase key title deps = Aeson.object ["phase" Aeson..= T.pack (show (phase :: Int)), "subphase" Aeson..= ("1" :: T.Text), "id" Aeson..= (key :: T.Text), "title" Aeson..= (title :: T.Text), "description" Aeson..= ("Requirement " <> key <> " · " <> title), "acceptance" Aeson..= ("Check " <> title), "dependencies" Aeson..= [Aeson.object ["id" Aeson..= (dep :: T.Text), "kind" Aeson..= ("technical" :: T.Text)] | dep <- deps]]
    part n units = answering (Aeson.object ["part" Aeson..= (n :: Int), "parts" Aeson..= (2 :: Int), "summary" Aeson..= ("Root pins tools independently. Omission: device evidence." :: T.Text), "units" Aeson..= units])
    tools = item 1 "tools" "Pin toolchain" []
    scaffold = item 2 "scaffold" "Create scaffold" ["tools"]
  script fixture [(Conversation, answering (engineerAnswer "Original breakdown" (fmap propose [1 .. 42])))]
  void (talkTo setup project "send" [("submission", "original"), ("body", "Suggest units")])
  source <- lastReply =<< replied setup project ProjectThread
  let
    replay action body = talkTo setup project action [("submission", "original"), ("body", body)]
  assertEqual "immutable retry" 303 . replyStatus =<< replay "send" " Suggest units "
  assertEqual "edited replay" 409 . replyStatus =<< replay "send" "Different"
  assertEqual "different action" 409 . replyStatus =<< replay "ask-plan" "Suggest units"
  script fixture [(Conversation, answering (engineerAnswer "Between answers" []))]
  void (talkTo setup project "send" [("submission", "between"), ("body", "Intervening discussion")])
  intervening <- replied setup project ProjectThread
  assertEqual "42 persisted suggestions" 42 (L.length (messageProposals (DB.entity source)))
  let
    convert = talkTo setup project "ask-plan" [("submission", "convert"), ("message", T.unpack (identityText (DB.entityKey source)))]
  assertEqual "retained request" 303 . replyStatus =<< convert
  pending <- lastReply =<< replied setup project ProjectThread
  assertEqual "requires approval" (replyText ReplyFailed) (stateIn pending)
  assertEqual "same submission" 303 . replyStatus =<< convert
  original <- replied setup project ProjectThread
  assertEqual "no duplicate messages" 6 (L.length original)
  orville setup (O.executeVoid O.UpdateQuery (RawSql.fromString "UPDATE message SET thread_ordinal=NULL"))
  legacy <- replied setup project ProjectThread
  assertEqual "legacy order" (fmap DB.entityKey original) (fmap DB.entityKey legacy)
  question <- maybe (assertFailure "missing conversion") pure (messageReplyTo (DB.entity pending))
  history <- orville setup (historyBefore project ProjectThread question)
  assertEqual "conversion history" (fmap (messageBody . DB.entity) intervening) (fmap snd history)
  approvesRequirements setup project "Pin tools, scaffold, build, test and package."
  script fixture [(Conversation, part 1 [scaffold]), (Conversation, part 2 [tools, item 3 "build" "First build" ["scaffold"], item 4 "test" "Verify build" ["build"], item 5 "release" "Package" ["test"], item 5 "notes" "Publish notes" []])]
  void (talkTo setup project "send-again" [("message", T.unpack (identityText (DB.entityKey pending)))])
  result <- lastReply =<< replied setup project ProjectThread
  assertEqual (T.unpack (messageDetail (DB.entity result))) (replyText ReplyAnswered) (stateIn result)
  prompts <- promptsTo fixture Conversation
  for_ ["Proposal 41", "Outcome 42", "verify 42", "Continue with part 2", identityText (DB.entityKey source)] $ \needle ->
    assertBool "source and continuation" (L.any (T.isInfixOf needle) prompts)
  draft <- planDraftOf setup project
  mixed <- replied setup project ProjectThread
  assertEqual "retry appended after legacy rows" (fmap DB.entityKey legacy <> [DB.entityKey result]) (fmap DB.entityKey mixed)
  assertEqual "assembled" 6 (L.length (documentUnits (planDocument (DB.entity draft))))
  rendered <- get (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/talk")
  for_ ["Pin toolchain", "Create scaffold", "First build", "Omission", "Outcome 42"] $ \needle -> assertBool "rendered" (T.isInfixOf needle (replyBody rendered))
  for_ [("missing", [part 2 [tools]]), ("conflict", [part 1 [tools], part 2 [tools]])] $ \(token, answers) -> do
    script fixture (fmap (\a -> (Conversation, a)) answers)
    void (talkTo setup project "ask-plan" [("submission", token)])
    rejected <- lastReply =<< replied setup project ProjectThread
    assertEqual "fail closed" (replyText ReplyFailed) (stateIn rejected)
    assertEqual "draft untouched" (DB.entityKey draft) . DB.entityKey =<< planDraftOf setup project
  assertBool "no partial queue" . L.null . queueUnits . viewQueue =<< loadView (setupService setup) project

captureAtLimit :: T.Text -> Assertion
captureAtLimit prefix = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Capture"
  unless (T.null prefix) $
    assertEqual "seed draft" 303 . replyStatus =<< planningDo setup project "save-requirements" [("body", T.unpack prefix <> "   ")]
  let
    text = T.replicate (199975 - T.length prefix) "x"
    expected = prefix <> "\n\n## From the Engineer\n\n" <> text <> "\n"
    submitted = if T.null prefix then T.replace "\n" "\r\n" expected else expected
    readDraft = documentsRequirementsDraft <$> documentsOf setup project
    requireDraft = maybe (assertFailure "no requirements draft") pure =<< readDraft
  script (setupFixture setup) [(Conversation, answering (engineerAnswer text []))]
  void (talkTo setup project "send" [("submission", "discussion"), ("body", "Suggest requirements")])
  original <- lastReply =<< replied setup project ProjectThread
  let
    capture = talkTo setup project "capture-requirement" [("message", T.unpack (identityText (DB.entityKey original))), ("title", "From the Engineer")]
  assertEqual "capture at limit" 303 . replyStatus =<< capture
  draft <- requireDraft
  let
    key = DB.entityKey draft
    edits = requirementsEdits (DB.entity draft)
  assertBool "exact body" (T.length expected == 200000 && requirementsBody (DB.entity draft) == expected)
  assertEqual "refuse overflowing append" 409 . replyStatus =<< capture
  unchanged <- requireDraft
  assertBool "same draft and edits" (DB.entityKey unchanged == key && requirementsEdits (DB.entity unchanged) == edits && requirementsBody (DB.entity unchanged) == expected)
  approval <- planningDo setup project "approve-requirements" [("draft", T.unpack (identityText key)), ("edits", show edits), ("body", T.unpack submitted)]
  assertEqual "approve unchanged" 303 (replyStatus approval)
  approved <- listToMaybe . documentsRequirements <$> documentsOf setup project
  assertBool "approved text is unchanged" ((requirementsBody . DB.entity <$> approved) == Just expected)
  assertEqual "count inherited revision" 409 . replyStatus =<< capture
  assertBool "no new draft" . isNothing =<< readDraft

captureOverflow :: Assertion
captureOverflow = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Overflow"
  let
    fixture = setupFixture setup
    text = T.replicate 199975 "x" <> "!"
  script fixture [(Conversation, answering (engineerAnswer text []))]
  void (talkTo setup project "send" [("submission", "discussion"), ("body", "Suggest requirements")])
  original <- lastReply =<< replied setup project ProjectThread
  let
    query action = talkTo setup project action [("message", T.unpack (identityText (DB.entityKey original))), ("title", "From the Engineer"), ("submission", "conversion")]
  refusal <- query "capture-requirement"
  assertEqual "refused" 409 (replyStatus refusal)
  assertBool "explain recovery" (T.isInfixOf "Approve shorter requirements" (replyBody refusal))
  assertBool "no draft" . isNothing . documentsRequirementsDraft =<< documentsOf setup project
  retained <- currentReply setup project
  assertBool "original reply intact" (DB.entityKey retained == DB.entityKey original && messageBody (DB.entity retained) == text)
  assertEqual "no dispatch" 1 . L.length =<< promptsTo fixture Conversation
  assertEqual "manual save enforces the same limit" 409 . replyStatus =<< planningDo setup project "save-requirements" [("body", T.unpack (T.replicate 200001 "x"))]
  approvesRequirements setup project "Build the plan."
  script fixture [(Conversation, answering (Aeson.object ["units" Aeson..= [planUnitJson "base" "1" "Base" []]]))]
  assertEqual "convert separately" 303 . replyStatus =<< query "ask-plan"
  plan <- lastReply =<< replied setup project ProjectThread
  assertEqual "plan answered" (replyText ReplyAnswered) (stateIn plan)
  assertBool "conversion received the entire reply" . L.any (T.isInfixOf text) =<< promptsTo fixture Conversation

oversizedDiscussion :: Assertion
oversizedDiscussion = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Long discussion"
  let
    fixture = setupFixture setup
    long = T.replicate 11483 "x" <> "final dependency"
    oversized = Aeson.object ["kind" Aeson..= ("work" :: T.Text), "title" Aeson..= ("Five phases" :: T.Text), "text" Aeson..= long, "acceptance" Aeson..= ("Check every phase" :: T.Text)]
    suggestions = [proposalJson "work" "First" "A valid item", oversized]
    query action key = talkTo setup project action [("submission", "conversion"), ("message", T.unpack (identityText key))]
  script fixture [(Conversation, answering (engineerAnswer "Overview" suggestions))]
  void (talkTo setup project "send" [("submission", "discussion"), ("body", "Suggest a plan")])
  original <- lastReply =<< replied setup project ProjectThread
  let
    key = DB.entityKey original
    body = messageBody (DB.entity original)
  assertEqual "readable answer" (replyText ReplyAnswered) (stateIn original)
  assertBool "no partial indexes" (L.null (messageProposals (DB.entity original)))
  for_ ["Overview", "A valid item", "Five phases", long, "Check every phase"] $ \needle ->
    assertBool "complete content" (T.isInfixOf needle body)
  let
    legacy = (DB.entity original) {messageState = Just ReplyFailed, messageBody = "", messageDetail = "Invalid suggestions. Return at most 60, with nonempty titles up to 200 characters and descriptions and acceptance up to 8000 characters. No suggestions were added."}
  orville setup (O.updateEntity DB.messageTable key legacy {messageCancelRequested = True})
  assertEqual "never expose a cancelled response" (replyText ReplyFailed) . stateIn =<< currentReply setup project
  orville setup (O.updateEntity DB.messageTable key legacy)
  assertEqual "same text after recovery" body . messageBody . DB.entity =<< currentReply setup project
  rendered <- get (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/talk")
  assertBool "visible through HTTP" (T.isInfixOf long (replyBody rendered))
  assertBool "show the prerequisite before conversion" (T.isInfixOf "Add reply to requirements draft" (replyBody rendered) && not (T.isInfixOf "Turn suggestion into a plan" (replyBody rendered)))
  grant <- orville setup . mintLaunchGrant =<< owner setup
  shot <- planningShot "recovered"
  let
    open label path = Browser.step "open" [Browser.str "label" label, Browser.str "url" ("http://127.0.0.1:" <> show (servicePort (setupService setup)) <> path)]
    waitFor label expression = Browser.step "wait_for" [Browser.str "label" label, Browser.str "expression" expression]
  void $
    Browser.drive
      [ Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1000 :: Int)]
      , open "session" ("/session/new#" <> T.unpack grant)
      , waitFor "session ready" "location.hash === ''"
      , open "discussion" (projectPath project <> "/talk")
      , waitFor "recovered action" "Array.from(document.querySelectorAll('button')).some(b => b.innerText.includes('Add reply to requirements draft') && (b.scrollIntoView({block:'center'}), true))"
      , shot
      ]
  assertEqual "no duplicate provider call" 409 . replyStatus =<< query "send-again" key
  assertEqual "one discussion" 1 . L.length =<< promptsTo fixture Conversation
  assertEqual "capture full text" 303 . replyStatus =<< query "capture-requirement" key
  draft <- maybe (assertFailure "no requirements draft") pure . documentsRequirementsDraft =<< documentsOf setup project
  assertBool "entire response in draft" (T.isInfixOf body (requirementsBody (DB.entity draft)))
  approval <- planningDo setup project "approve-requirements" [("draft", T.unpack (identityText (DB.entityKey draft))), ("edits", show (requirementsEdits (DB.entity draft))), ("body", "Build all phases.")]
  assertEqual "approve edited draft" 303 (replyStatus approval)
  approved <- get (setupService setup) (Just (setupCookie setup)) (projectPath project <> "/talk")
  assertBool "offer conversion after approval" (T.isInfixOf "Turn suggestion into a plan" (replyBody approved))
  script fixture [(Conversation, answering (Aeson.object ["units" Aeson..= [planUnitJson "base" "1" "Base" []]]))]
  assertEqual "convert" 303 . replyStatus =<< query "ask-plan" key
  plan <- lastReply =<< replied setup project ProjectThread
  assertEqual "plan answered" (replyText ReplyAnswered) (stateIn plan)
  assertBool "complete conversion" . L.any (T.isInfixOf long) =<< promptsTo fixture Conversation
  assertBool "no automatic staging" . L.null . queueUnits . viewQueue =<< loadView (setupService setup) project

planBounds :: Assertion
planBounds = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Bounds"
  approvesRequirements setup project "Build each outcome."
  let
    fixture = setupFixture setup
    key n = "unit-" <> T.pack (show (n :: Int))
    answer action token value = do
      script fixture [(Conversation, answering value)]
      void (talkTo setup project action [("submission", token), ("body", "Plan")])
      lastReply =<< replied setup project ProjectThread
  for_ [6, 42, 60, 61] $ \n -> do
    response <- answer "send" ("proposal-" <> show n) (engineerAnswer "Suggestions" [proposalJson "work" (key i) "Build" | i <- [1 .. n]])
    assertEqual "whole response" (if n > 60 then 0 else n) (L.length (messageProposals (DB.entity response)))
    assertEqual "proposal state" (replyText ReplyAnswered) (stateIn response)
    when (n > 60) (assertBool "unindexed suggestions remain readable" ("unit-61" `T.isInfixOf` messageBody (DB.entity response)))
  for_ [(60, 20), (61, 20), (60, 21)] $ \(n, degree) -> do
    let
      units = [planUnitJson (key i) (T.pack (show i)) (key i) [(key j, "technical") | i == n, j <- [1 .. degree]] | i <- [1 .. n]]
    response <- answer "ask-plan" ("plan-" <> show n <> "-" <> show degree) (Aeson.object ["units" Aeson..= units])
    assertEqual "graph bound" (replyText (if n > 60 || degree > 20 then ReplyFailed else ReplyAnswered)) (stateIn response)
    assertEqual "valid 60 preserved" 60 . L.length . documentUnits . planDocument . DB.entity =<< planDraftOf setup project

planningShot :: String -> IO Aeson.Value
planningShot name = do
  folder <- fromMaybe ".local/reset/screenshots" <$> lookupEnv "LOCKSTEP_SCREENSHOT_DIR"
  createDirectoryIfMissing True folder
  pure (Browser.step "screenshot" [Browser.str "path" (folder <> "/planning-" <> name <> ".png")])

retainedFoundation :: Assertion
retainedFoundation = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Retained"
  approvesRequirements setup project "Foundation then feature."
  let
    service = setupService setup
    fixture = setupFixture setup
    queueNow = viewQueue <$> loadView service project
    foundation = planUnitJson "base" "1" "Foundation" []
    feature = planUnitJson "feature" "2" "Feature" [("base", "technical")]
    stageDraft units = do
      let
        value = Aeson.object ["units" Aeson..= units]
      assertEqual "import" 303 . replyStatus =<< planningDo setup project "import-plan" [("body", T.unpack (TE.decodeUtf8 (LBS.toStrict (Aeson.encode value))))]
      planDraftOf setup project
  initial <- stageDraft [foundation]
  assertEqual "foundation in Backlog" 303 . replyStatus =<< planningDo setup project "approve-plan" (draftFieldsOf initial)
  base <- unitNamed service project "Foundation"
  revision <- stageDraft [foundation, feature]
  before <- queueNow
  intent <- intentOf setup project
  refused <- planningDo setup project "approve-and-start" (draftFieldsOf revision)
  assertEqual "missing closure" 409 (replyStatus refused)
  assertBool "staging alternative" (T.isInfixOf "Required work remains in Backlog" (replyBody refused))
  after <- queueNow
  assertEqual "no new work" [base] (fmap DB.entityKey (queueUnits after))
  assertBool "no edges or revision change" (L.null (queueDependencies after) && queueRevision before == queueRevision after)
  assertEqual "intent unchanged" intent =<< intentOf setup project
  assertEqual "draft unchanged" (DB.entityKey revision) . DB.entityKey =<< planDraftOf setup project
  o <- owner setup
  grant <- orville setup (mintLaunchGrant o)
  preview <- planningShot "preview"
  staged <- planningShot "staged"
  let
    str = Browser.str
    open label path = Browser.step "open" [str "label" label, str "url" ("http://127.0.0.1:" <> show (servicePort service) <> path)]
    waitFor label expression = Browser.step "wait_for" [str "label" label, str "expression" expression]
    stageButton = "form[action$='/approve-plan'] button:not([formaction])"
    center label selector = Browser.step "eval" [str "label" label, str "expression" ("document.querySelector(" <> show (selector :: String) <> ").scrollIntoView({block:'center'})")]
  observed <-
    Browser.drive
      [ Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1100 :: Int)]
      , open "session" ("/session/new#" <> T.unpack grant)
      , waitFor "signed_in" "location.hash === ''"
      , open "plan" (projectPath project <> "/documents/plan")
      , waitFor "blocked" "document.body.innerText.includes('Required work remains in Backlog: Foundation') && document.querySelector('button[formaction$=\"/approve-and-start\"]:disabled') && document.querySelector('form[action$=\"/approve-plan\"] button:not([formaction]):enabled')"
      , center "preview" stageButton
      , preview
      , Browser.step "press" [str "selector" stageButton]
      , waitFor "selected" "document.querySelectorAll('form[action$=\"/start-staged\"] input[name=unit]:checked').length === 2"
      , center "staged" "form[action$='/start-staged']"
      , staged
      ]
  for_ ["blocked", "selected"] $ \label -> assertEqual label (Just "true") (L.lookup label observed)
  dependent <- unitNamed service project "Feature"
  assertEqual "no calls" [] =<< promptsTo fixture Planner
  script fixture [(Planner, providerFailure "Review foundation")]
  let
    selection = ("draft", T.unpack (identityText (DB.entityKey revision))) : [("unit", T.unpack (identityText u)) | u <- [base, dependent]]
  assertEqual "start both" 303 . replyStatus =<< planningDo setup project "start-staged" selection
  untilWithin 30 "retained foundation claimed" (not . L.null <$> runsOf setup base)
  assertBool "feature still blocked" . L.null =<< runsOf setup dependent

graphReview :: Assertion
graphReview = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Graph"
  (other, _) <- readyProject setup "Elsewhere"
  approvesRequirements setup project "Build graph"
  external <- addUnit setup project "External"
  foreignUnit <- addUnit setup other "Elsewhere"
  let
    service = setupService setup
    ref u = "existing-" <> identityText u
    queueNow = viewQueue <$> loadView service project
    submit deps = do
      let
        value = Aeson.object ["units" Aeson..= [planUnitJson "first" "1" "First" deps, planUnitJson "second" "2" "Second" []]]
      void (planningDo setup project "import-plan" [("body", T.unpack (TE.decodeUtf8 (LBS.toStrict (Aeson.encode value))))])
      draftFieldsOf <$> planDraftOf setup project
    approve = planningDo setup project "approve-plan"
    reject deps = do
      fields <- submit deps
      before <- queueNow
      assertEqual "graph rejected" 409 . replyStatus =<< approve fields
      after <- queueNow
      assertBool "no mutation" (queueRevision before == queueRevision after && fmap DB.entityKey (queueDependencies before) == fmap DB.entityKey (queueDependencies after))
    desired = [(ref external, "technical")]
  reject [(ref foreignUnit, "technical")]
  assertEqual "valid external" 303 . replyStatus =<< (approve =<< submit desired)
  first <- unitNamed service project "First"
  second <- unitNamed service project "Second"
  fields <- submit desired
  fence <- reviewFields setup project fields
  void (addDependency service (setupCookie setup) second first)
  assertEqual "stale after manual edit" 409 . replyStatus =<< approve (fields <> fence)
  assertEqual "reconcile" 303 . replyStatus =<< approve fields
  assertEqual "manual edge retained" 2 . L.length . queueDependencies =<< queueNow
  reject [(ref external, "human")]
  let
    recorded = do
      rows <- queueDependencies <$> queueNow
      case [DB.entityKey row | row <- rows, Dependency.dependencyUnitId (DB.entity row) == first] of
        [edge] -> pure edge
        _ -> assertFailure "expected one external edge"
    reconcileKind actual planKind = do
      edge <- recorded
      let
        path = "/work/" <> T.unpack (identityText first) <> "/dependencies"
      revision <- revisionOf service first
      assertEqual "remove old kind" 303 . replyStatus =<< post service (Just (setupCookie setup)) (path <> "/" <> T.unpack (identityText edge) <> "/remove") [("revision", revision)]
      updated <- revisionOf service first
      assertEqual "owner sets kind" 303 . replyStatus =<< post service (Just (setupCookie setup)) path [("revision", updated), ("prerequisite", T.unpack (identityText external)), ("dependency_kind", actual)]
      replacement <- recorded
      assertEqual "approve matching change" 303 . replyStatus =<< (approve =<< submit [(ref external, planKind)])
      assertEqual "matching edge identity survives" replacement =<< recorded
  reconcileKind "human-approval" "human"
  reconcileKind "technical" "technical"
  bridge <- addUnit setup project "Bridge"
  void (addDependency service (setupCookie setup) bridge second)
  reject [(ref bridge, "technical")]
  void (planningDo setup project "discard-plan" . draftFieldsOf =<< planDraftOf setup project)
  let
    fixture = setupFixture setup
    binding = (WorkUnit.governingPlan . DB.entity =<<) <$> orville setup (O.findEntity DB.workUnitTable first)
  script fixture [(Planner, simpleContract "external" "test -f dep.txt" "tests/dep.sh" ["dep.txt"]), (Implementer, candidate [("dep.txt", "ready")]), (Reviewer, accept), (Planner, providerFailure "Review foundation")]
  foundation <- started setup project external
  void (reaches setup foundation Accepted)
  plans <- documentsPlans <$> documentsOf setup project
  plan <- maybe (assertFailure "missing revision") pure (listToMaybe plans)
  let
    group = [("draft", T.unpack (identityText (DB.entityKey plan))), ("unit", T.unpack (identityText first))]
  person <- DB.entityKey . ownerHuman <$> owner setup
  orville setup (pauseEngineer person project)
  assertEqual "resume required" 409 . replyStatus =<< planningDo setup project "start-staged" group
  assertEqual "retained selection" 303 . replyStatus =<< planningDo setup project "start-staged" (("confirm", "resume") : group)
  untilWithin 30 "external prerequisite satisfied" (not . L.null <$> runsOf setup first)
  previous <- binding
  assertEqual "same external on started unit" 303 . replyStatus =<< (approve =<< submit desired)
  assertEqual "original authority" previous =<< binding
  assertEqual "unselected retained Backlog" Backlog =<< columnOf setup second

crossThreadPlans :: Assertion
crossThreadPlans = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Notebook"
  approvesRequirements setup project "Review and publish a notebook."
  unit <- addUnit setup project "Review examples"
  let
    service = setupService setup
    route = projectPath project
    source = "/work/" <> T.unpack (identityText unit) <> "/talk"
    plan title = answering (Aeson.object ["summary" Aeson..= ("One step" :: T.Text), "units" Aeson..= [planUnitJson "one" "1" title []]])
    idea title = answering (engineerAnswer title [proposalJson "work" title "Check the sample text."])
    check label expression = Browser.step "wait_for" [Browser.str "label" label, Browser.str "expression" expression, "timeout" Aeson..= (20 :: Int)]
    click selector = Browser.step "press" [Browser.str "selector" selector]
    evaluate expression = Browser.step "eval" [Browser.str "label" "setup", Browser.str "expression" expression]
    open label path = Browser.step "open" [Browser.str "label" label, Browser.str "url" ("http://127.0.0.1:" <> show (servicePort service) <> path)]
    typeIn selector value = Browser.step "type" [Browser.str "selector" selector, Browser.str "text" value]
    send = click ".conversation-compose button:not([formaction])"
    projectDock = "location.pathname==='" <> route <> "/talk' && q('#conversation-dock').dataset.thread===location.pathname && q('.conversation-head a').pathname==='" <> route <> "' && q('.tabs a:first-child.active')"
    unitDock = "location.pathname==='" <> source <> "' && q('#conversation-dock').dataset.thread===location.pathname && q('.tabs .active').pathname.endsWith('/queue')"
    kept = "edit.isConnected && edit.value==='Unsaved notebook requirements' && edit.selectionStart===2 && edit.selectionEnd===9 && edit.form.elements.draft.value===basis && edit.form.elements.edits.value===version"
  script (setupFixture setup) [(Conversation, plan "Publish the notebook"), (Conversation, idea "Check spelling"), (Conversation, idea "Check the examples"), (Conversation, plan "Verify the examples")]
  grant <- orville setup . mintLaunchGrant =<< owner setup
  requestShot <- planningShot "project-request"
  retained <- planningShot "unsaved"
  converted <- planningShot "project-conversion"
  void $
    Browser.drive
      [ Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1100 :: Int)]
      , open "session" ("/session/new#" <> T.unpack grant)
      , check "signed" "location.pathname==='/' && !location.hash"
      , open "unit" source
      , evaluate "window.q=s=>document.querySelector(s);window.input=()=>q('#conversation-input');window.token=()=>input().form.elements.submission.value;window.old=token();document.addEventListener('htmx:beforeSend',function later(e){if(e.detail.elt===input().form){input().value='Check my examples';input().setSelectionRange(1,6);document.removeEventListener('htmx:beforeSend',later)}})"
      , typeIn "#conversation-input" "Plan a notebook release"
      , click ".conversation-compose button[formaction]"
      , check "requested" (projectDock <> " && q('.mine').dataset.accepted===old && q('.conversation-plan').innerText.includes('Publish the notebook') && !input().value")
      , requestShot
      , evaluate "window.destination=token();true"
      , click ".conversation-head a"
      , check "closed" ("location.pathname==='" <> route <> "' && !q('#conversation-dock')")
      , evaluate "history.back()"
      , check "returned" projectDock
      , evaluate "history.forward()"
      , check "closed_again" "!q('#conversation-dock')"
      , evaluate "history.back()"
      , check "restored_project" (projectDock <> " && token()===destination")
      , typeIn "#conversation-input" "Suggest an optional check"
      , send
      , check "project_sent" "q('.comm-context').innerText.includes('Check spelling') && !input().value && token()!==destination"
      , typeIn "#conversation-input" "Project note"
      , evaluate "history.back()"
      , check "restored_unit" (unitDock <> " && input().value==='Check my examples' && input().selectionStart===1 && input().selectionEnd===6 && token()!==old && token()!==destination")
      , send
      , check "unit_sent" "q('.comm-context').innerText.includes('Check the examples') && !input().value"
      , typeIn "#conversation-input" "Unrelated unit note"
      , evaluate "window.unitToken=token();true"
      , click "form[action$='/ask-plan'] button"
      , check "converted" (projectDock <> " && input().value==='Project note' && q('.conversation-plan').innerText.includes('Verify the examples')")
      , converted
      , evaluate "history.back()"
      , check "source_unchanged" (unitDock <> " && input().value==='Unrelated unit note' && token()===unitToken")
      , evaluate "history.forward()"
      , check "destination_unchanged" (projectDock <> " && input().value==='Project note'")
      , click ".tabs a:nth-child(3)"
      , check "requirements" "q('.doc-nav .active').pathname.endsWith('/requirements')"
      , click ".planning-area form[action$='/save-requirements'] button"
      , check "draft" "!!q('textarea.prd-text') && q('.conversation-plan') && !q('.htmx-settling')"
      , typeIn "textarea.prd-text" "Unsaved notebook requirements"
      , evaluate "window.edit=q('textarea.prd-text');edit.setSelectionRange(2,9);window.basis=edit.form.elements.draft.value;window.version=edit.form.elements.edits.value;window.previous=q('.conversation-plan').elements.queue_revision.value;true"
      , click ".comm-context form.inline-form[action$='/add-work'] button"
      , check "captured" (kept <> " && q('#talk-feedback').innerText.includes('Saved') && q('.planning-area .planning-status').innerText.includes('Unsaved') && q('.conversation-plan').elements.queue_revision.value!==previous")
      , evaluate "window.stale=q('.conversation-plan');stale.elements.queue_revision.value=previous;stale.scrollIntoView({block:'center'})"
      , click ".conversation-plan button[formaction]"
      , check "refused" (kept <> " && !stale.isConnected && q('#talk-feedback').innerText.includes('out of date') && q('.conversation-plan').elements.queue_revision.value!==previous && input().value==='Project note'")
      , retained
      , Browser.step "errors" [Browser.str "label" "page_error"]
      ]
  sourceRows <- replied setup project (UnitThread unit)
  projectRows <- replied setup project ProjectThread
  assertEqual "one unit submission" 2 (L.length sourceRows)
  assertEqual "plan, discussion and conversion" 6 (L.length projectRows)
  answer <- lastReply sourceRows
  assertEqual "conversion provenance" [Just (DB.entityKey answer)] [messageReplyTo m | m <- fmap DB.entity projectRows, isNothing (messageState m), isJust (messageReplyTo m)]
  assertEqual "capture only" 2 . L.length . queueUnits . viewQueue =<< loadView service project
  assertEqual "refusal starts nothing" [] =<< promptsTo (setupFixture setup) Planner

workspaceJourney :: Assertion
workspaceJourney = withEngine $ \setup -> do
  (project, _) <- readyProject setup "Field notes"
  codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
  orville setup (settleSignIn codex Nothing True)
  orville setup (saveAccount (\a -> a {S.accountSignInNeeded = Just (S.accountAllowanceSince a)}))
  let
    service = setupService setup
    fixture = setupFixture setup
    route = projectPath project
    key n = T.pack ("step-" <> show (n :: Int))
    unit n = planUnitJson (key n) (T.pack (show n)) ("Notebook step " <> T.pack (show n)) [(key (n - 1), "technical") | n > 1]
    go label path = Browser.step "open" [Browser.str "label" label, Browser.str "url" ("http://127.0.0.1:" <> show (servicePort service) <> path)]
    check label expression = Browser.step "wait_for" [Browser.str "label" label, Browser.str "expression" expression, "timeout" Aeson..= (25 :: Int)]
    click selector = Browser.step "press" [Browser.str "selector" selector]
    evalStep expr = Browser.step "eval" [Browser.str "label" "setup", Browser.str "expression" expr]
    visit steps = do
      grant <- orville setup . mintLaunchGrant =<< owner setup
      void (Browser.drive ([Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1100 :: Int)], go "session" ("/session/new#" <> T.unpack grant), check "signed" "location.pathname==='/' && !location.hash"] <> steps <> [Browser.step "errors" [Browser.str "label" "page_error"]]))
  saved <- post service (Just (setupCookie setup)) (route <> "/engineer") [("default_account", T.unpack (identityText codex))]
  assertEqual "project default" 303 (replyStatus saved)
  approvesRequirements setup project "Build a notebook in dependency order."
  script fixture [(Conversation, answering (engineerAnswer "Optional tasks." [proposalJson "work" title "Review wording." | title <- ["Review headings", "Review captions", "Review index"]])), (Conversation, answering (Aeson.object ["summary" Aeson..= ("Notebook chain" :: T.Text), "units" Aeson..= fmap unit [1 .. 42]]))]
  void (talkTo setup project "send" [("submission", "ideas"), ("body", "Suggest optional reviews.")])
  void (replied setup project ProjectThread)
  void (talkTo setup project "ask-plan" [("submission", "notebook")])
  void (replied setup project ProjectThread)
  captured <- planningShot "captures"
  checks <- planningShot "selection"
  running <- planningShot "running"
  visit
    [ go "talk" (route <> "/talk")
    , check "draft" "document.querySelectorAll('.conversation-plan li').length>=42"
    , click ".tabs a:nth-child(2)"
    , check "board" "document.querySelector('.tabs .active').pathname.endsWith('/queue')"
    , evalStep "window.filterNode=document.querySelector('#queue-search');window.input=document.querySelector('#conversation-input');input.value='Keep this note';window.rev=document.querySelector('#move-form [name=queue_revision]').value;true"
    , click ".comm-context form.inline-form[action$='/add-work'] button"
    , check "individual" "document.querySelectorAll('.work-card').length===1 && document.querySelector('.conversation-plan [name=queue_revision]').value!==rev && document.querySelectorAll('.comm-context form.inline-form[action$=\"/add-work\"]').length===2"
    , check "capture_settled" "!document.querySelector('#conversation-transcript.htmx-settling,#conversation-transcript.htmx-added,#conversation-dock .htmx-request')"
    , evalStep "window.batchPosts=0;document.addEventListener('htmx:beforeRequest',e=>{if(e.detail.requestConfig.path.endsWith('/add-all'))batchPosts++});document.querySelector('form[action$=\"/add-all\"] button').scrollIntoView({block:'center'})"
    , click "form[action$='/add-all'] button"
    , check "batch_sent_once" "batchPosts===1"
    , check "batch" "document.querySelectorAll('.work-card').length===3 && !document.querySelector('.comm-context form.inline-form[action$=\"/add-work\"]') && filterNode.isConnected && input.isConnected && input.value==='Keep this note'"
    , evalStep "document.querySelector('.comm-context').scrollIntoView({block:'center'})"
    , captured
    , click ".conversation-plan button:not([formaction])"
    , check "stage" "batchPosts===1 && document.querySelectorAll('.work-card').length===45 && !document.querySelector('.conversation-plan') && input.isConnected"
    ]
  queue <- viewQueue <$> loadView service project
  let
    ids = [DB.entityKey row | row <- queueUnits queue, isJust (WorkUnit.governingPlan (DB.entity row))]
    edges = [(Dependency.dependencyUnitId d, Dependency.dependencyPrerequisiteId d) | d <- fmap DB.entity (queueDependencies queue)]
  assertEqual "all units staged once" 42 (L.length ids)
  assertEqual "all edges" (L.sort (L.zip (L.drop 1 ids) ids)) (L.sort edges)
  assertEqual "no dispatch" [] =<< promptsTo fixture Planner
  working <- newIORef False
  script fixture [(Planner, waitingForCancel working)]
  visit
    [ go "review" (route <> "/documents/plan")
    , check "selection" "document.querySelectorAll('input[name=unit]:checked').length===42 && document.querySelectorAll('input[name=unit]:not(:checked)').length===3"
    , evalStep "document.querySelector('form[action$=\"/start-staged\"] label').scrollIntoView({block:'center'})"
    , checks
    , click "form[action$='/start-staged'] button"
    , check "started" "!!document.querySelector('.engineer-controls form[action$=\"/engineering/stop\"]')"
    , click ".tabs a:nth-child(2)"
    , check "one_claim" "document.querySelectorAll('#board .stop-engineer').length===1 && document.querySelectorAll('[data-column=ready] .work-card').length===41"
    , running
    , click "#board .stop-engineer"
    , check "stopped" "!!document.querySelector('.engineer-controls form[action$=\"/engineering/start\"]') && !document.querySelector('#board .stop-engineer')"
    ]
  assertBool "planner really ran" =<< readIORef working
  first <- maybe (assertFailure "missing first unit") pure (listToMaybe ids)
  claimed <- runsOf setup first
  case claimed of
    [row] -> do
      void (reaches setup (DB.entityKey row) Stopped)
      assertEqual "default planner" [Just codex] . fmap E.invocationAccount =<< invocationsIn setup (DB.entityKey row)
    _ -> assertFailure "expected exactly one foundation claim"
  assertEqual "no next claim" 1 . L.length =<< promptsTo fixture Planner
  assertEqual "stop survives" (Just Schedule.Idle) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf project)

completePlan :: Assertion
completePlan =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Complete"
    approvesRequirements setup project "Build and verify the five phases."
    orville setup (saveInstallationLimit (\l -> l {S.limitPausedAll = True}))
    let
      key n = T.pack ("entry-" <> show (n :: Int))
      unit n = planUnitJson (key n) (T.pack (show n)) "Repeatable outcome" [(key (n - 1), "technical") | n > 1]
      fixture = setupFixture setup
    script fixture [(Conversation, answering (Aeson.object ["summary" Aeson..= ("A chain" :: T.Text), "units" Aeson..= fmap unit [1 .. 42]]))]
    asked <- talkTo setup project "ask-plan" [("submission", "chain"), ("body", "Separate toolchain and first build")]
    assertEqual "request accepted" 303 (replyStatus asked)
    void (replied setup project ProjectThread)
    assertBool "owner guidance" . L.any (T.isInfixOf "Separate toolchain and first build") =<< promptsTo fixture Conversation
    draft <- maybe (assertFailure "missing chain") pure . documentsPlanDraft =<< documentsOf setup project
    let
      fields = [("draft", T.unpack (identityText (DB.entityKey draft))), ("edits", show (planEdits (DB.entity draft)))]
    shown <- reviewFields setup project fields
    let
      stage = planningDo setup project "approve-plan" (fields <> shown)
    let
      ddl = orville setup . O.executeVoid O.SelectQuery . RawSql.fromString
    ddl "CREATE FUNCTION fail_last() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN IF (SELECT count(*) FROM work_unit_dependency) = 40 THEN RAISE EXCEPTION 'late edge'; END IF; RETURN NEW; END $$"
    ddl "CREATE TRIGGER late_edge BEFORE INSERT ON work_unit_dependency FOR EACH ROW EXECUTE FUNCTION fail_last()"
    failure <- tryAny stage
    assertBool "late failure reached HTTP boundary" (either (const True) ((>= 500) . replyStatus) failure)
    rolled <- viewQueue <$> loadView (setupService setup) project
    assertBool "late insert rolls back every unit and edge" (L.null (queueUnits rolled) && L.null (queueDependencies rolled))
    assertEqual "draft remains" (DB.entityKey draft) . DB.entityKey =<< planDraftOf setup project
    ddl "DROP TRIGGER late_edge ON work_unit_dependency"
    (left, right) <- concurrently stage stage
    assertEqual "one concurrent writer" [303, 409] (L.sort (fmap replyStatus [left, right]))
    queue <- viewQueue <$> loadView (setupService setup) project
    let
      ids = fmap DB.entityKey (queueUnits queue)
      pairs = [(Dependency.dependencyUnitId d, Dependency.dependencyPrerequisiteId d) | d <- fmap DB.entity (queueDependencies queue)]
    assertEqual "42 IDs" 42 (L.length (L.nub ids))
    assertEqual "all edges by ID" (L.sort (L.zip (L.drop 1 ids) ids)) (L.sort pairs)
    assertEqual "staged only" (L.replicate 42 Backlog) =<< traverse (columnOf setup) ids
    assertEqual "approval cannot replay" 409 . replyStatus =<< planningDo setup project "approve-plan" fields
    let
      selected = ("draft", T.unpack (identityText (DB.entityKey draft))) : [("unit", T.unpack (identityText u)) | u <- ids]
    assertEqual "no dispatch before start" [] =<< promptsTo fixture Planner
    assertEqual "closure required" 409 . replyStatus =<< planningDo setup project "start-staged" (L.take 1 selected <> L.drop 2 selected)
    beforeStop <- reviewFields setup project selected
    person <- DB.entityKey . ownerHuman <$> owner setup
    orville setup (stopEngineer person project)
    assertEqual "later Stop wins" 409 . replyStatus =<< planningDo setup project "start-staged" (selected <> beforeStop)
    reviewed <- reviewFields setup project selected
    orville setup (saveInstallationLimit (\l -> l {S.limitPausedAll = True}))
    script fixture [(Planner, simpleContract "first" "test -f first" "tests/first.sh" ["first"]), (Implementer, answering (implementerJson "decision-needed" "Confirm toolchain?"))]
    let
      startGroup = planningDo setup project "start-staged" (selected <> reviewed)
    assertEqual "start staged" 303 . replyStatus =<< startGroup
    assertEqual "no second start" 409 . replyStatus =<< startGroup
    serviceRestart (setupService setup)
    void (applyFolders (setupService setup))
    assertEqual "held across service restart" [] =<< promptsTo fixture Planner
    held <- viewQueue <$> loadView (setupService setup) project
    assertEqual "same ordered group under hold" ids (fmap DB.entityKey (queueUnits held))
    orville setup (saveInstallationLimit (\l -> l {S.limitPausedAll = False}))
    untilWithin 30 "one foundation claim" (not . L.null <$> promptsTo fixture Planner)
    reloaded <- viewQueue <$> loadView (setupService setup) project
    assertEqual "identity and Ready order" (L.drop 1 ids) [DB.entityKey row | row <- queueUnits reloaded, WorkUnit.workUnitColumn (DB.entity row) == Ready]
    assertEqual "one planner" 1 . L.length =<< promptsTo fixture Planner

plansIntoTheQueue :: Assertion
plansIntoTheQueue =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
    (project, _) <- readyProject setup "Planned"
    early <- talkTo setup project "ask-plan" [("submission", "plan-0")]
    assertEqual "no plan without approved requirements" 409 (replyStatus early)
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers given on the command line."
    script
      fixture
      [
        ( Conversation
        , answering
            ( Aeson.object
                [ "summary" Aeson..= ("Parse, then add." :: T.Text)
                , "units" Aeson..= [planUnitJson "parse" "1" "Parse input" [], planUnitJson "add" "2" "Add numbers" [("parse", "technical")]]
                ]
            )
        )
      ]
    asked <- talkTo setup project "ask-plan" [("submission", "plan-1")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual ("it is answered: " <> T.unpack (messageDetail (DB.entity reply))) (replyText ReplyAnswered) (stateIn reply)
    prompted <- promptsTo fixture Conversation
    assertBool "the Engineer was given the approved requirements" (L.any ("It adds two numbers" `T.isInfixOf`) prompted)
    draft <- maybe (assertFailure "no plan draft") pure . documentsPlanDraft =<< documentsOf setup project
    assertEqual "the reply links its draft" (Just (DB.entityKey draft)) (messagePlan (DB.entity reply))
    talkPage' <- get service (Just (setupCookie setup)) (projectPath project <> "/talk")
    assertBool "the reply offers to approve its draft and start" ("Approve plan" `T.isInfixOf` replyBody talkPage' && identityText (DB.entityKey draft) `T.isInfixOf` replyBody talkPage')
    o <- owner setup
    let
      inboxNow = orville setup (loadInbox (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)))
      planEntries' = fmap (\e -> (entryOpen e, noticeResolution (DB.entity (entryNotice e)))) . L.filter ((== NoticePlan) . noticeKind . DB.entity . entryNotice)
    assertEqual "the Inbox asks for the plan's review" [(True, "")] . planEntries' =<< inboxNow
    assertBool "nothing is queued before approval" . L.null . queueUnits . viewQueue =<< loadView service project
    approved <- planningDo setup project "approve-plan" [("draft", T.unpack (identityText (DB.entityKey draft))), ("edits", show (planEdits (DB.entity draft)))]
    assertEqual "the plan is approved" 303 (replyStatus approved)
    parse <- unitNamed service project "Parse input"
    add <- unitNamed service project "Add numbers"
    assertEqual "its units wait in the Backlog" [Backlog, Backlog] =<< traverse (columnOf setup) [parse, add]
    dependencies <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.dependencyTable mempty)
    assertEqual
      "with the plan's prerequisite"
      [(add, parse)]
      [(Dependency.dependencyUnitId d, Dependency.dependencyPrerequisiteId d) | d <- dependencies]
    assertEqual "the plan's entry is answered" [(False, "Approved into the queue")] . planEntries' =<< inboxNow
    -- A revision: one unit retitled, one added; the queued units are amended, never duplicated.
    started' <- planningDo setup project "start-plan" []
    assertEqual "a revision is drafted" 303 (replyStatus started')
    revision <- maybe (assertFailure "no revision draft") pure . documentsPlanDraft =<< documentsOf setup project
    let
      draftFields d = [("draft", T.unpack (identityText (DB.entityKey d))), ("edits", show (planEdits (DB.entity d)))]
      unitFields key subphase title = [("unit_key", key), ("phase", "1"), ("subphase", subphase), ("title", title), ("description", "Builds " <> title), ("acceptance", "make test")]
    retitled <- planningDo setup project "save-plan-unit" (draftFields revision <> [("index", "1")] <> unitFields "add" "2" "Add two numbers" <> [("requires", "parse")])
    assertEqual "a unit is changed" 303 (replyStatus retitled)
    stale' <- planningDo setup project "save-plan-unit" (draftFields revision <> unitFields "print" "3" "Print the sum" <> [("requires", "add")])
    assertEqual "a page out of date changes nothing" 409 (replyStatus stale')
    current <- maybe (assertFailure "no revision draft") pure . documentsPlanDraft =<< documentsOf setup project
    addedUnit <- planningDo setup project "save-plan-unit" (draftFields current <> unitFields "print" "3" "Print the sum" <> [("requires_approval", "add")])
    assertEqual "a unit is added" 303 (replyStatus addedUnit)
    latest <- maybe (assertFailure "no revision draft") pure . documentsPlanDraft =<< documentsOf setup project
    revised <- planningDo setup project "approve-plan" (draftFields latest)
    assertEqual "the revision is approved" 303 (replyStatus revised)
    renamed <- unitNamed service project "Add two numbers"
    assertEqual "the linked unit is amended in place" add renamed
    printing <- unitNamed service project "Print the sum"
    units <- queueUnits . viewQueue <$> loadView service project
    assertEqual "three units, none duplicated" 3 (L.length units)
    edges <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.dependencyTable mempty)
    assertBool
      "the new unit needs a person's acceptance of the one before"
      (L.any (\d -> Dependency.dependencyUnitId d == printing && Dependency.dependencyPrerequisiteId d == add && Dependency.dependencyKind d == HumanApproval) edges)
    plans <- documentsPlans <$> documentsOf setup project
    assertEqual "two approved revisions" [Just 2, Just 1] (fmap (planNumber . DB.entity) plans)

approveAndStart :: Assertion
approveAndStart =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
    (project, _) <- readyProject setup "Started"
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn codex Nothing True)
    orville setup (saveAccount (\a -> a {S.accountSignInNeeded = Just (S.accountAllowanceSince a)}))
    saved <- post service (Just (setupCookie setup)) (projectPath project <> "/engineer") [("default_account", T.unpack (identityText codex))]
    assertEqual "one default" 303 (replyStatus saved)
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers given on the command line."
    working <- newIORef False
    release <- newIORef False
    script
      fixture
      [ (Conversation, answering (engineerAnswer "One independent proposal." [proposalJson "work" "Review the parser" "Look over the parser."]))
      , (Conversation, answering (Aeson.object ["summary" Aeson..= ("Parse, then add." :: T.Text), "units" Aeson..= [planUnitJson "parse" "1" "Parse input" [], planUnitJson "add" "2" "Add numbers" [("parse", "technical")]]]))
      , (Conversation, heldUntil working release (answering (engineerAnswer "The follow-up is complete." [])))
      , (Planner, simpleContract "parse" "test -f parse.txt" "tests/parse.sh" ["parse.txt"])
      , (Implementer, answering (implementerJson "implementation-problem" "The first approach failed. Retrying with the standard parser."))
      , (Implementer, candidate [("parse.txt", "parsed")])
      , (Reviewer, accept)
      , (Planner, simpleContract "add" "test -f add.txt" "tests/add.sh" ["add.txt"])
      , (Implementer, answering (implementerJson "decision-needed" "Should accepting negative values change the approved requirements?"))
      ]
    sent <- talkTo setup project "send" [("body", "Any independent proposals?"), ("submission", "proposal")]
    assertEqual "the proposal is requested" 303 (replyStatus sent)
    _ <- replied setup project ProjectThread
    asked <- talkTo setup project "ask-plan" [("submission", "plan-1")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    _ <- replied setup project ProjectThread
    draft <- maybe (assertFailure "no plan draft") pure . documentsPlanDraft =<< documentsOf setup project
    let
      draftFields = [("draft", T.unpack (identityText (DB.entityKey draft))), ("edits", show (planEdits (DB.entity draft)))]
      editFields = [("index", "1"), ("unit_key", "add"), ("phase", "1"), ("subphase", "2"), ("title", "Add two numbers"), ("description", "Add the values after parsing."), ("acceptance", "Verify the two-number sum."), ("requires", "parse")]
    edited <- planningDo setup project "save-plan-unit" (draftFields <> editFields)
    assertEqual "the displayed draft is edited" 303 (replyStatus edited)
    stale <- planningDo setup project "approve-and-start" draftFields
    assertEqual "the stale approval is refused" 409 (replyStatus stale)
    assertBool "the stale form starts nothing" . L.null . queueUnits . viewQueue =<< loadView service project
    o <- owner setup
    grant <- orville setup (mintLaunchGrant o)
    conversationShot <- planningShot "conversation"
    answerShot <- planningShot "delivered"
    narrowShot <- planningShot "workspace-narrow"
    refusalShot <- planningShot "refused"
    refreshedShot <- planningShot "refreshed"
    let
      browser = Browser.step
      str = Browser.str
      waitFor label expression = browser "wait_for" [str "label" label, str "expression" expression]
      open label path = browser "open" [str "label" label, str "url" ("http://127.0.0.1:" <> show (servicePort service) <> path)]
      press selector = browser "press" [str "selector" selector]
      typeIn selector value = browser "type" [str "selector" selector, str "text" value]
      editor = "details[data-work-editor]:has(summary) textarea[name=body]"
      proposalEditor = ".comm-context " <> editor
      query :: String -> String
      query selector = "document.querySelector(" <> show selector <> ")"
      steps =
        [ open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "signed_in" "location.hash === ''"
        , open "talk" (projectPath project <> "/talk")
        , waitFor "current_plan" (query ".conversation-plan" <> ".innerText.includes('Add two numbers') && " <> query ".conversation-plan" <> ".textContent.includes('Verify the two-number sum.') && " <> query ".conversation-plan" <> ".textContent.includes('parse')")
        , browser "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1100 :: Int)]
        , browser "eval" [str "label" "controls", str "expression" "document.querySelector('.conversation-plan').scrollIntoView({block:'center'})"]
        , conversationShot
        , typeIn "#conversation-input" "Can you confirm?"
        , browser "eval" [str "label" "watch", str "expression" "window.composer=document.querySelector('#conversation-input');window.posts=0;window.answers=0;window.skipped=false;document.addEventListener('htmx:beforeSend',e=>{if(e.detail.elt===composer.form){posts++;composer.value='Draft for the next question';composer.setSelectionRange(2,6)}});document.addEventListener('htmx:beforeRequest',e=>{if(!skipped&&e.detail.elt.id==='conversation-transcript'){skipped=true;e.preventDefault()}});document.addEventListener('htmx:afterSwap',e=>{if(e.target.id==='conversation-transcript'&&e.target.innerText.includes('The follow-up is complete.'))answers++})"]
        , browser "key" [str "key" "Enter"]
        , waitFor "followup_visible" "document.querySelector('.conversation-working') !== null"
        , press ".tabs a:nth-child(2)"
        , waitFor "overlap" "document.querySelector('.tabs .active').pathname.endsWith('/queue') && composer.isConnected && composer.value==='Draft for the next question' && composer.selectionStart===2 && composer.selectionEnd===6 && !!document.querySelector('.conversation-working')"
        , press ".comm-context details[data-work-editor] summary"
        , typeIn proposalEditor "Keep this unsaved text."
        , browser "eval" [str "label" "reading_position", str "expression" "document.querySelector('#conversation-transcript').scrollTop = 10; window.readingPosition = document.querySelector('#conversation-transcript').scrollTop"]
        , waitFor "poll_settled" "document.querySelector('#conversation-transcript').textContent.includes('The follow-up is complete.')"
        , waitFor "editor_kept" ("document.activeElement === " <> query proposalEditor <> " && " <> query proposalEditor <> ".value.includes('Keep this unsaved text.') && document.querySelector('#conversation-transcript').scrollTop === window.readingPosition")
        , waitFor "receipt" "skipped && posts===1 && answers===1 && composer.isConnected && composer.value==='Draft for the next question' && document.querySelectorAll('.mine').length===3 && !document.querySelector('#conversation-transcript[hx-trigger]')"
        , browser "eval" [str "label" "bottom", str "expression" "document.querySelector('#conversation-transcript').scrollTop=100000"]
        , answerShot
        , browser "viewport" ["width" Aeson..= (390 :: Int), "height" Aeson..= (844 :: Int)]
        , waitFor "fits" "document.documentElement.scrollWidth<=innerWidth+1"
        , narrowShot
        , browser "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1100 :: Int)]
        , browser "eval" [str "label" "stale", str "expression" "window.oldForm=document.querySelector('.conversation-plan');oldForm.elements.queue_revision.value='999999';oldForm.scrollIntoView({block:'center'})"]
        , press ".conversation-plan button[formaction]"
        , waitFor "refused" "document.querySelector('#talk-feedback').innerText.includes('out of date') && !oldForm.isConnected && !document.querySelector('.work-card') && composer.isConnected"
        , refusalShot
        , press ".conversation-plan button[formaction]"
        , waitFor "approved" "document.querySelector('.conversation-plan') === null && document.querySelectorAll('.work-card').length===2"
        , waitFor "still_here" "composer.isConnected && composer.value==='Draft for the next question' && location.pathname.endsWith('/queue')"
        , waitFor "running_header" "!!document.querySelector('.engineer-controls form[action$=\"/engineering/stop\"]') && !document.querySelector('#project-status').innerText.includes('Not started')"
        , refreshedShot
        , browser "errors" [str "label" "page_error"]
        ]
      releaseReply = do
        untilWithin 30 "the browser follow-up to be in progress" (readIORef working)
        threadDelay 6500000
        atomicModifyIORef' release (const (True, ()))
    _ <- withAsync releaseReply (const (Browser.drive steps))
    messages <- replied setup project ProjectThread
    assertEqual "three submissions, three answers" 6 (L.length messages)
    assertEqual "single terminal answer" 1 (L.length [() | row <- messages, messageBody (DB.entity row) == "The follow-up is complete."])
    for_ [row | row <- messages, messageState (DB.entity row) == Just ReplyAnswered] $ \row ->
      assertEqual "Codex conversation and plan" [Just codex] . fmap (E.invocationAccount . DB.entity) =<< orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey row)))))
    parse <- unitNamed service project "Parse input"
    add <- unitNamed service project "Add two numbers"
    -- The one scheduler takes the plan's work in its order: the prerequisite first, the dependent unit waits.
    untilWithin 30 "the first unit's run to start" (not . L.null <$> runsOf setup parse)
    key <-
      runsOf setup parse >>= \found -> case found of
        [r] -> pure (DB.entityKey r)
        _ -> assertFailure "one run was expected"
    untilWithin 60 "the run to finish its work" ((== Accepted) . E.runStage <$> runOf setup key)
    untilWithin 30 "the technical dependent to start without human acceptance" (not . L.null <$> runsOf setup add)
    assertEqual "the prerequisite still awaits human acceptance" InReview =<< columnOf setup parse
    next <-
      runsOf setup add >>= \found -> case found of
        [r] -> pure (DB.entityKey r)
        _ -> assertFailure "one dependent run was expected"
    held <- reaches setup next Attention
    assertBool "the consequential question waits for a person" ("accepting negative values" `T.isInfixOf` E.runMessage held)
    for_ [key, next] $ \runKey -> do
      calls <- invocationsIn setup runKey
      assertBool "only the default account" (not (L.null calls) && L.all ((== Just codex) . E.invocationAccount) calls)
    assertEqual "the first unit retried and the second asked a question" 3 . L.length =<< promptsTo fixture Implementer
    result <- acceptedOf =<< runOf setup key
    assertEqual "a human accepts the first result separately" (Right ()) =<< accepts setup parse (Decided key result)
    assertEqual "human acceptance completes the prerequisite" Done =<< columnOf setup parse
    assertEqual "the second unit still needs an answer" Attention . E.runStage =<< runOf setup next
    entries <- orville setup (loadInbox (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)))
    assertEqual
      "the plan's entry says the Engineer was started"
      ["Approved, and the Engineer started"]
      [noticeResolution (DB.entity (entryNotice e)) | e <- entries, noticeKind (DB.entity (entryNotice e)) == NoticePlan]

legacyCapture :: Assertion
legacyCapture =
  withEngine $ \setup -> do
    let
      service = setupService setup
      proposals = [proposalJson "work" "Parse input" "Parse a file.", proposalJson "work" "Print output" "Print a file."]
    (project, _) <- readyProject setup "Legacy"
    script (setupFixture setup) [(Conversation, answering (engineerAnswer "Two proposals." proposals))]
    _ <- talkTo setup project "send" [("body", "What next?"), ("submission", "legacy")]
    reply <- lastReply =<< replied setup project ProjectThread
    let
      message = DB.entityKey reply
      fields = [("message", T.unpack (identityText message))]
      selected = fields <> [("proposal", "0"), ("title", "Edited before upgrade"), ("body", "Different text.")]
    captured <- talkTo setup project "add-work" selected
    assertEqual "captured to Backlog" 303 (replyStatus captured)
    unit <- unitNamed service project "Edited before upgrade"
    o <- owner setup
    original <- maybe (assertFailure "missing capture") (pure . DB.entity) =<< orville setup (O.findEntity DB.workUnitTable unit)
    let
      legacy = WorkUnit.ConversationSource (DB.entityKey (ownerHuman o)) message Nothing
    orville setup (O.updateEntity DB.workUnitTable unit original {WorkUnit.workUnitSource = legacy})
    before <- orville setup (engineerOf project)
    for_ [("add-and-start", selected), ("add-all-and-start", fields)] $ \(action, form) -> do
      refused <- talkTo setup project action form
      assertEqual "an ambiguous capture prevents automatic additions" 409 (replyStatus refused)
      assertBool "the owner can reconcile the queue manually" ("before proposal tracking" `T.isInfixOf` replyBody refused)
    assertEqual "the original capture is preserved" [unit] . fmap DB.entityKey . queueUnits . viewQueue =<< loadView service project
    assertEqual "the capture stays in Backlog" Backlog =<< columnOf setup unit
    let
      intent = fmap (Engineer.engineerIntentRevision . DB.entity)
    assertEqual "no start was issued" (intent before) . intent =<< orville setup (engineerOf project)

{- | The Work Units a reply proposed are added and started in one step: all of
them, in the reply's order, into Ready with the Engineer started.
-}
addsAndStartsFromTheConversation :: Assertion
addsAndStartsFromTheConversation =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
    (project, _) <- readyProject setup "Proposed"
    script
      fixture
      [
        ( Conversation
        , answering
            ( engineerAnswer
                "Two independent tasks."
                [ proposalJson "work" "Parse input" "Parse the input into tokens."
                , proposalJson "decision" "A separate parser" "Parse before evaluating."
                , proposalJson "work" "Add numbers" "Add numbers through the existing API."
                ]
            )
        )
      , (Planner, simpleContract "parse" "test -f parse.txt" "tests/parse.sh" ["parse.txt"])
      , (Implementer, candidate [("parse.txt", "parsed")])
      , (Reviewer, accept)
      ]
    sent <- talkTo setup project "send" [("body", "What first?"), ("submission", "first")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    reply <- lastReply =<< replied setup project ProjectThread
    page <- get service (Just (setupCookie setup)) (projectPath project <> "/talk")
    assertBool "each proposed Work Unit can be added and started" ("/talk/add-and-start" `T.isInfixOf` replyBody page)
    assertBool "and all of them at once" ("/talk/add-all-and-start" `T.isInfixOf` replyBody page && "Add all 2 Work Units" `T.isInfixOf` replyBody page)
    assertBool "nothing is queued before the person acts" . L.null . queueUnits . viewQueue =<< loadView service project
    let
      messageFields = [("message", T.unpack (identityText (DB.entityKey reply)))]
      firstFields = messageFields <> [("proposal", "0"), ("title", "Parse input"), ("body", "Parse a file.")]
    delayed <- reviewFields setup project firstFields
    person <- DB.entityKey . ownerHuman <$> owner setup
    orville setup (stopEngineer person project)
    assertEqual "old capture cannot override Stop" 409 . replyStatus =<< talkTo setup project "add-and-start" (firstFields <> delayed)
    assertEqual "old batch cannot override Stop" 409 . replyStatus =<< talkTo setup project "add-all-and-start" (messageFields <> delayed)
    invalid <- talkTo setup project "add-and-start" (messageFields <> [("proposal", "0"), ("title", " ")])
    assertEqual "a Work Unit without a title is refused" 409 (replyStatus invalid)
    first <- talkTo setup project "add-and-start" firstFields
    assertEqual "one proposal is added" 303 (replyStatus first)
    added <- talkTo setup project "add-all-and-start" messageFields
    assertEqual "the batch discloses the skipped proposal" 200 (replyStatus added)
    assertBool "the batch names the already added Work Unit" ("Already added: Parse input" `T.isInfixOf` replyBody added)
    parse <- unitNamed service project "Parse input"
    add <- unitNamed service project "Add numbers"
    columns <- traverse (columnOf setup) [parse, add]
    assertBool ("none waits in the Backlog: " <> show columns) (Backlog `L.notElem` columns)
    assertEqual "only the proposed Work Units, not the decision" 2 . L.length . queueUnits . viewQueue =<< loadView service project
    assertEqual "the Engineer is started" (Just Schedule.Running) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf project)
    untilWithin 30 "the first proposed unit's run to start" (not . L.null <$> runsOf setup parse)
    paused <- post service (Just (setupCookie setup)) (projectPath project <> "/engineering/pause") =<< controlFields setup project
    assertEqual "the Engineer is paused" 303 (replyStatus paused)
    again <- talkTo setup project "add-work" firstFields
    assertEqual "the edited Backlog form cannot repeat the same proposal" 409 (replyStatus again)
    replay <- talkTo setup project "add-all-and-start" messageFields
    assertEqual "a batch replay adds nothing" 409 (replyStatus replay)
    assertEqual "replay keeps the Engineer paused" (Just Schedule.Paused) . fmap (Engineer.engineerIntent . DB.entity) =<< orville setup (engineerOf project)
    assertEqual "replays created no duplicates" 2 . L.length . queueUnits . viewQueue =<< loadView service project

{- | A reply being answered when the service stops is interrupted, never sent
again by itself; the thread before it is kept, and the person can send it again.
-}
conversationRestart :: Assertion
conversationRestart =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Remembers"
    script fixture [(Conversation, answering (engineerAnswer "Start with the parser." []))]
    first <- talkTo setup project "send" [("body", "Where do we start?"), ("submission", "one")]
    assertEqual "the first message is sent" 303 (replyStatus first)
    _ <- replied setup project ProjectThread
    working <- newIORef False
    release <- newIORef False
    script fixture [(Conversation, heldUntil working release (answering (engineerAnswer "This answer is never recorded." [])))]
    second <- talkTo setup project "send" [("body", "And then?"), ("submission", "two")]
    assertEqual "the second message is sent" 303 (replyStatus second)
    untilWithin 30 "the reply to be in progress" (readIORef working)
    serviceRestart (setupService setup)
    atomicModifyIORef' release (const (True, ()))
    thread <- replied setup project ProjectThread
    assertEqual "both messages and both replies are kept" 4 (L.length thread)
    assertEqual
      "the first reply is answered, the one in progress interrupted"
      [Nothing, replyText ReplyAnswered, Nothing, replyText ReplyInterrupted]
      (fmap stateIn thread)
    interrupted <- lastReply thread
    script fixture [(Conversation, answering (engineerAnswer "Then the evaluator." []))]
    again <- talkTo setup project "send-again" [("message", T.unpack (identityText (DB.entityKey interrupted)))]
    assertEqual "it is sent again" 303 (replyStatus again)
    final <- replied setup project ProjectThread
    answered <- lastReply final
    assertEqual "the new reply is answered" (replyText ReplyAnswered) (stateIn answered)
    assertEqual "with the Engineer's answer" "Then the evaluator." (messageBody (DB.entity answered))
    assertEqual "the Engineer was asked three times in all" 3 . L.length =<< promptsTo fixture Conversation

inboxAnswers :: Assertion
inboxAnswers =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
    (project, _) <- readyProject setup "Asks"
    unit <- addUnit setup project "Thing"
    script (setupFixture setup) [(Planner, providerFailure "You are not signed in.")]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    o <- owner setup
    let
      inboxNow = orville setup (loadInbox (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)))
    entries <- inboxNow
    question <-
      case L.filter ((== Just key) . noticeRun . DB.entity . entryNotice) entries of
        [e] -> pure e
        other -> assertFailure ("the run's Inbox entries: " <> show (L.length other))
    assertEqual "a question that needs a response, unread" (noticeKindText NoticeQuestion, True, False) (noticeKindText (noticeKind (DB.entity (entryNotice question))), entryOpen question, entryRead question)
    assertEqual "the navigation counts it" 1 =<< orville setup (outstandingCount (DB.entityKey (ownerWorkspace o)))
    let
      notice = T.unpack (identityText (DB.entityKey (entryNotice question)))
    page <- get service cookie ("/inbox/needs-response/all/" <> notice)
    assertEqual "the entry is shown" 200 (replyStatus page)
    assertBool "with a form answering this moment" (T.pack (T.unpack (episodeText (E.runStageSince waiting))) `T.isInfixOf` replyBody page)
    assertEqual "opening it reads it" [True] . fmap entryRead . L.filter ((== DB.entityKey (entryNotice question)) . DB.entityKey . entryNotice) =<< inboxNow
    unread <- post service cookie "/inbox/do/unread" [("notice", notice), ("filter", "all"), ("scope", "all")]
    assertEqual "it can be marked unread" (303, Just "/inbox/all/all") (replyStatus unread, header "Location" unread)
    assertEqual "it is unread again, and still needs a response" [(False, True)] . fmap (\e -> (entryRead e, entryOpen e)) . L.filter ((== DB.entityKey (entryNotice question)) . DB.entityKey . entryNotice) =<< inboxNow
    let
      answer episode = [("run", T.unpack (identityText key)), ("episode", T.unpack (episodeText episode)), ("answer", "Sign in again, then go on."), ("return", "inbox")]
    displayed <- controlFields setup project
    stale' <- post service cookie (projectPath project <> "/engineering/resume") (displayed <> answer (Time.addUTCTime 1 (E.runStageSince waiting)))
    assertEqual "an answer to another moment is refused" 409 (replyStatus stale')
    script (setupFixture setup) [(Planner, providerFailure "Still not signed in.")]
    let
      respond fields = post service cookie (projectPath project <> "/engineering/resume") (fields <> answer (E.runStageSince waiting))
    assertEqual "a missing grant fails closed" 409 . replyStatus =<< respond []
    held <- holdingLock setup (stopEngineer (DB.entityKey (ownerHuman o)) project) $ \release ->
      withAsync (respond displayed) $ \delayed -> do
        until' "the old answer waiting for Stop to commit" ((> 0) <$> lockWaiters setup)
        release
        wait delayed
    assertEqual "a delayed answer cannot acquire post-Stop authority" 409 (replyStatus held)
    assertEqual "the same question stays open" Attention . E.runStage =<< runOf setup key
    assertEqual "no invocation after Stop" 1 . L.length =<< promptsTo (setupFixture setup) Planner
    current <- controlFields setup project
    answered <- respond current
    assertEqual "the answer is taken, back to the Inbox" (303, Just "/inbox") (replyStatus answered, header "Location" answered)
    resolved <- L.filter ((== DB.entityKey (entryNotice question)) . DB.entityKey . entryNotice) <$> inboxNow
    assertEqual
      "the entry records the answer and needs nothing more"
      [(False, "Answered: Sign in again, then go on.")]
      [(entryOpen e, noticeResolution (DB.entity (entryNotice e))) | e <- resolved]
    again <- reaches setup key Attention
    asking <- L.filter (\e -> noticeRun (DB.entity (entryNotice e)) == Just key && entryOpen e) <$> inboxNow
    assertEqual
      "asked again, it is a new question for the new moment"
      [Just (E.runStageSince again)]
      (fmap (noticeEpisode . DB.entity . entryNotice) asking)
    orville setup (requestStop key)
    void (reaches setup key Stopped)

nonGitAdoption :: Assertion
nonGitAdoption =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = setupCookie setup
      path = serviceHome service <> "/Notes"
      write rel = BS.writeFile (path <> "/" <> rel)
    -- The owner's files, with no Git: some to keep, a likely secret, downloaded content and another repository.
    createDirectory path
    for_ ["src", "keys", "node_modules", "node_modules/pkg", "nested"] (\d -> createDirectory (path <> "/" <> d))
    write "README.md" "the owner's notes\n"
    write "src/main.py" "print('hello')\n"
    write ".env" "TOKEN=not-for-git\n"
    write "keys/id_rsa" "not a real key\n"
    write "node_modules/pkg/index.js" "module.exports = 1\n"
    write ".gitignore" "build.log\n"
    write "build.log" "a log the owner ignores\n"
    _ <- git (path <> "/nested") ["init", "-q", "-b", "main"]
    project <- createProject service cookie [("name", "Notes"), ("kind", "existing"), ("repository", "local"), ("location", path)]
    let
      repositoryNow = DB.entity . viewRepository <$> loadView service project
      allow reviewed = post service (Just cookie) (projectPath project <> "/repository/version-control") [("reviewed", reviewed)]
      reviewOf r = case Repository.repositoryAwaits r of Repository.MountGeneration n -> show n
    first <- waitForSetup service project
    case first of
      Repository.NeedsVersionControl inventory -> do
        let
          kept = fmap entryPath (included inventory)
          left = fmap (entryPath . fst) (excluded inventory)
        for_ ["README.md", "src/main.py", ".gitignore", "build.log"] $ \p -> assertBool ("kept: " <> p) (T.pack p `L.elem` kept)
        for_ [".env", "keys/id_rsa", "node_modules", "nested"] $ \p -> assertBool ("left out: " <> p) (T.pack p `L.elem` left)
      other -> assertFailure ("the folder without Git is " <> describeSetup other)
    gitBefore <- doesPathExist (path <> "/.git")
    assertBool "nothing is written before the owner allows it: no repository" (not gitBefore)
    page <- get service (Just cookie) (projectPath project)
    assertBool "the review shows what stays out" (T.pack ".env" `T.isInfixOf` replyBody page && T.pack "Start version control here" `T.isInfixOf` replyBody page)
    -- A page shown for an earlier review does not allow this one.
    stale <- allow "0"
    assertEqual "a stale review is refused" 409 (replyStatus stale)
    -- The folder changes after the review: nothing is committed, and the owner reviews it again.
    reviewed <- reviewOf <$> repositoryNow
    write "new.txt" "added after the review\n"
    allowed <- allow reviewed
    assertEqual "the current review is allowed" 303 (replyStatus allowed)
    changed <- waitForSetup service project
    case changed of
      Repository.SetupFailed reason -> assertBool (T.unpack reason) ("changed after you reviewed" `T.isInfixOf` reason)
      other -> assertFailure ("a folder changed since its review is " <> describeSetup other)
    left <- listDirectory path
    assertBool "a refused start leaves no repository or unfinished build" (L.all (\n -> n /= ".git" && not (".lockstep-start-" `L.isPrefixOf` n)) left)
    _ <- post service (Just cookie) (projectPath project <> "/repository/retry") []
    again <- waitForSetup service project
    case again of
      Repository.NeedsVersionControl inventory -> assertBool "the new review has the new file" (T.pack "new.txt" `L.elem` fmap entryPath (included inventory))
      other -> assertFailure ("the second review is " <> describeSetup other)
    _ <- allow . reviewOf =<< repositoryNow
    finished <- waitForSetup service project
    assertReady "the started repository" finished
    committed <- git path ["ls-tree", "-r", "--name-only", "HEAD"]
    assertEqual "the first commit holds the reviewed files the owner's .gitignore does not ignore" (fmap T.pack [".gitignore", "README.md", "new.txt", "src/main.py"]) (T.lines committed)
    status <- git path ["status", "--porcelain", "--untracked-files=all"]
    assertEqual "the folder is clean: left-out and ignored entries are excluded, nothing was changed" T.empty status
    secret <- BS.readFile (path <> "/.env")
    assertEqual "the left-out secret is untouched" "TOKEN=not-for-git\n" secret
    excludes <- BS.readFile (path <> "/.git/info/exclude")
    assertBool "left-out entries stay out of later commits" (BS.isInfixOf "/.env\n" excludes && BS.isInfixOf "/node_modules/\n" excludes)
    grant <- Repository.repositoryWriteGrant <$> repositoryNow
    assertBool "allowing it also allowed Lockstep's own branch here" (isJust grant)

cloneIntake :: Assertion
cloneIntake =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
      remote name address = setupForm [("name", name), ("kind", "new"), ("repository", "remote"), ("clone_from", address), ("location", serviceHome service <> "/" <> name)]
    -- Unsafe or unsupported addresses are refused before any folder is asked for.
    for_
      ["http://github.com/o/p.git", "ssh://git@github.com/o/p.git", "file:///srv/repo", "https://user:secret@github.com/o/p.git", "https://localhost/o/p.git", "https://10.0.0.5/o/p.git", ""]
      $ \address -> do
        refused <- post service cookie "/projects/setup" (remote "Refused" address)
        assertBool ("refused, with the setup shown again: " <> address) (replyStatus refused /= 303)
    assertEqual "no project was made" [] . fmap (Project.projectNameToText . Project.projectName . DB.entity) =<< orville setup (O.findEntitiesBy DB.projectTable mempty)
    -- A public address this offline test cannot reach: the clone fails honestly and leaves nothing.
    project <- createProject service (setupCookie setup) (remote "Unreachable" "https://github.com/lockstep-test/absent.git")
    state <- waitForSetup service project
    case state of
      Repository.SetupFailed reason -> assertBool ("the failure says the clone failed: " <> T.unpack reason) ("could not clone the repository" `T.isInfixOf` reason)
      _ -> assertFailure "the clone of an unreachable repository did not fail"
    left <- listDirectory (serviceHome service <> "/Unreachable")
    assertEqual "nothing is left in the folder: no repository, no unfinished clone" [] left
    view <- loadView service project
    assertEqual
      "the project records where it would be cloned from"
      (Just "https://github.com/lockstep-test/absent.git")
      (cloneSourceToText <$> configCloneSource (Project.projectConfiguration (DB.entity (viewProject view))))

-- R4 review: plan basis, reply publication, read access, the Inbox, evidence ----------------

planDraftOf :: Setup -> ProjectId -> IO (DB.Entity Plan)
planDraftOf setup project =
  maybe (assertFailure "no plan draft") pure . documentsPlanDraft =<< documentsOf setup project

-- | The draft as a page shows it.
draftFieldsOf :: DB.Entity Plan -> [(String, String)]
draftFieldsOf d =
  [("draft", T.unpack (identityText (DB.entityKey d))), ("edits", show (planEdits (DB.entity d)))]

planUnitFields :: String -> String -> String -> [(String, String)]
planUnitFields key subphase title =
  [("unit_key", key), ("phase", "1"), ("subphase", subphase), ("title", title), ("description", "Builds " <> title), ("acceptance", "make test")]

twoUnitPlan :: Aeson.Value
twoUnitPlan =
  Aeson.object
    [ "summary" Aeson..= ("Parse, then add." :: T.Text)
    , "units" Aeson..= [planUnitJson "parse" "1" "Parse input" [], planUnitJson "add" "2" "Add numbers" [("parse", "technical")]]
    ]

inboxOf :: Setup -> IO [InboxEntry]
inboxOf setup = do
  o <- owner setup
  orville setup (loadInbox (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)))

planEntriesIn :: [InboxEntry] -> Int
planEntriesIn =
  L.length . L.filter ((== NoticePlan) . noticeKind . DB.entity . entryNotice)

-- | The approved requirements revision now.
requirementsRevision :: Setup -> ProjectId -> IO Int32
requirementsRevision setup project = do
  docs <- documentsOf setup project
  maybe (assertFailure "no approved requirements") pure (requirementsNumber . DB.entity =<< listToMaybe (documentsRequirements docs))

-- | The person confirms the draft against the requirements revision their page shows.
confirmsAgainst :: Setup -> ProjectId -> DB.Entity Plan -> Int32 -> IO Reply
confirmsAgainst setup project d shown =
  planningDo setup project "use-current-requirements" (draftFieldsOf d <> [("shown_requirements", show shown)])

-- | Cancels the project thread's open reply, as its page does.
cancelsOpenReply :: Setup -> ProjectId -> Assertion
cancelsOpenReply setup project = do
  ThreadView messages <- orville setup (loadThread project ProjectThread)
  open <- lastReply messages
  cancelled <- talkTo setup project "cancel" [("message", T.unpack (identityText (DB.entityKey open)))]
  assertEqual "the reply is cancelled" 303 (replyStatus cancelled)

-- | The reply's model calls: (outcome, state, input tokens).
replyCalls :: Setup -> DB.Entity Message -> IO [(E.InvocationOutcome, T.Text, Maybe Int32)]
replyCalls setup reply = do
  found <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey reply)))))
  pure [(E.invocationOutcome i, E.invocationStateText (E.invocationState i), E.invocationInputTokens i) | i <- fmap DB.entity found]

-- | The project thread's last reply as it is now.
currentReply :: Setup -> ProjectId -> IO (DB.Entity Message)
currentReply setup project = do
  ThreadView messages <- orville setup (loadThread project ProjectThread)
  lastReply messages

-- | The project's row, locked for the rest of the transaction (as every change of its conversation takes it).
lockProjectRow :: ProjectId -> O.Orville ()
lockProjectRow project =
  void . O.findFirstEntityBy DB.projectTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

-- | Holds a row lock in a transaction of its own until the action lets it go (the action is given that).
holdingLock :: Setup -> O.Orville () -> (IO () -> IO a) -> IO a
holdingLock setup lock action = do
  locked <- newEmptyMVar
  letGo <- newEmptyMVar
  withAsync (orville setup (O.withTransaction (lock >> liftIO (putMVar locked () >> takeMVar letGo)))) $ \holder -> do
    takeMVar locked
    result <- action (putMVar letGo ())
    wait holder
    pure result

-- | How many database sessions wait for a lock now.
lockWaiters :: Setup -> IO Int
lockWaiters setup =
  fmap L.length . orville setup $
    O.executeAndDecode
      O.SelectQuery
      (RawSql.fromString "SELECT pid::text AS pid FROM pg_stat_activity WHERE wait_event_type = 'Lock'")
      (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "pid")))

-- | The last commit view a conversation was given.
lastView :: Fixture -> IO CommitView
lastView fixture =
  maybe (assertFailure "no commit view was given") pure . listToMaybe . L.reverse =<< readIORef (fixtureViews fixture)

-- | A copy of the directory, file by file (a new directory with the same contents).
copyTree :: FilePath -> FilePath -> IO ()
copyTree from to = do
  createDirectory to
  names <- listDirectory from
  for_ names $ \name -> do
    directory <- doesDirectoryExist (from <> "/" <> name)
    if directory
      then copyTree (from <> "/" <> name) (to <> "/" <> name)
      else copyFile (from <> "/" <> name) (to <> "/" <> name)

-- | One unit's work, end to end: a Contract with one check, the file, an accepting review.
scriptsUnit :: Setup -> T.Text -> Assertion
scriptsUnit setup name =
  script
    (setupFixture setup)
    [ (Planner, simpleContract name ("test -f " <> name <> ".txt") ("tests/" <> name <> ".sh") [name <> ".txt"])
    , (Implementer, candidate [(T.unpack name <> ".txt", name)])
    , (Reviewer, accept)
    ]

{- | B1: a plan answered late never replaces a draft the person changed after
asking for it. One planned from requirements revised while it was being
written is kept with the basis its brief held, and is approved only once the
person confirms it against exactly the revision their page shows.
-}
delayedProposal :: Assertion
delayedProposal =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Delayed"
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers."
    begun <- planningDo setup project "start-plan" []
    assertEqual "the person starts a draft of their own" 303 (replyStatus begun)
    mine <- planDraftOf setup project
    working <- newIORef False
    release <- newIORef False
    script fixture [(Conversation, heldUntil working release (answering twoUnitPlan))]
    asked <- talkTo setup project "ask-plan" [("submission", "late-1")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    until' "the Engineer to work on it" (readIORef working)
    edited <- planningDo setup project "save-plan-unit" (draftFieldsOf mine <> planUnitFields "mine" "1" "My unit")
    assertEqual "meanwhile the person edits their draft" 303 (replyStatus edited)
    atomicModifyIORef' release (const (True, ()))
    late <- lastReply =<< replied setup project ProjectThread
    assertEqual "the late reply is answered" (replyText ReplyAnswered) (stateIn late)
    assertBool ("it says its plan was not kept: " <> T.unpack (messageBody (DB.entity late))) ("was not kept as the plan draft" `T.isInfixOf` messageBody (DB.entity late))
    assertEqual "it links no draft" Nothing (messagePlan (DB.entity late))
    kept <- planDraftOf setup project
    assertEqual "the person's draft is still the draft, with their edit" (DB.entityKey mine, planEdits (DB.entity mine) + 1) (DB.entityKey kept, planEdits (DB.entity kept))
    assertEqual "no plan waits in the Inbox" 0 . planEntriesIn =<< inboxOf setup
    -- Asked for from the draft as it is: kept. The requirements are revised while it is written.
    working' <- newIORef False
    release' <- newIORef False
    script fixture [(Conversation, heldUntil working' release' (answering twoUnitPlan))]
    again <- talkTo setup project "ask-plan" [("submission", "late-2")]
    assertEqual "a plan is asked for again" 303 (replyStatus again)
    until' "the Engineer to work on it" (readIORef working')
    approvesRequirements setup project "# Calculator\n\nIt adds and subtracts two numbers."
    atomicModifyIORef' release' (const (True, ()))
    proposed <- lastReply =<< replied setup project ProjectThread
    draft <- planDraftOf setup project
    assertEqual "this time the proposal is the draft" (Just (DB.entityKey draft)) (messagePlan (DB.entity proposed))
    assertEqual "planned from the requirements its brief held, not the revision approved since" (Just 1) (planRequirements (DB.entity draft))
    assertBool ("the reply says it must be confirmed: " <> T.unpack (messageBody (DB.entity proposed))) ("confirm it against them" `T.isInfixOf` messageBody (DB.entity proposed))
    assertEqual "a plan proposed meanwhile waits in the Inbox" 1 . planEntriesIn =<< inboxOf setup
    refused <- planningDo setup project "approve-plan" (draftFieldsOf draft)
    assertEqual "a stale plan is not approved" 409 (replyStatus refused)
    -- The confirmation acknowledges exactly the revision the page showed, never one approved after.
    shown <- requirementsRevision setup project
    approvesRequirements setup project "# Calculator\n\nIt adds, subtracts and multiplies two numbers."
    stale <- confirmsAgainst setup project draft shown
    assertEqual "a revision approved after the page was shown is not acknowledged" 409 (replyStatus stale)
    unchanged <- planDraftOf setup project
    assertEqual
      "nothing changed"
      (planRequirements (DB.entity draft), planEdits (DB.entity draft))
      (planRequirements (DB.entity unchanged), planEdits (DB.entity unchanged))
    current <- requirementsRevision setup project
    confirmed <- confirmsAgainst setup project unchanged current
    assertEqual "the revision shown now is acknowledged" 303 (replyStatus confirmed)
    rebased <- planDraftOf setup project
    assertEqual "planned from it from now on" (Just current) (planRequirements (DB.entity rebased))
    approved <- planningDo setup project "approve-plan" (draftFieldsOf rebased)
    assertEqual "then it is approved" 303 (replyStatus approved)

{- | B1: work approved under a plan revision is bound to that revision's
requirements, never to newer ones. A revision approved while one unit runs
(amending a unit that waits and adding another) leaves the running one as it
was, and the amended unit's later claim binds the revision that took it over.
A draft planned before the requirements changed is not approved until it is
confirmed against them.
-}
plansGovernTheirWork :: Assertion
plansGovernTheirWork =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      boundTo key = fmap (\b -> (E.bindingRequirements b, E.bindingPlan b)) . E.runBinding <$> runOf setup key
    (project, _) <- readyProject setup "Governed"
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers."
    script fixture [(Conversation, answering twoUnitPlan)]
    asked <- talkTo setup project "ask-plan" [("submission", "gov-1")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    _ <- replied setup project ProjectThread
    first <- planDraftOf setup project
    approvedFirst <- planningDo setup project "approve-plan" (draftFieldsOf first)
    assertEqual "the first revision is approved" 303 (replyStatus approvedFirst)
    parse <- unitNamed service project "Parse input"
    add <- unitNamed service project "Add numbers"
    toTopOfReady setup parse
    working <- newIORef False
    release <- newIORef False
    script
      fixture
      [ (Planner, heldUntil working release (simpleContract "parse" "test -f parse.txt" "tests/parse.sh" ["parse.txt"]))
      , (Implementer, candidate [("parse.txt", "parsed")])
      , (Reviewer, accept)
      ]
    parseRun <- started setup project parse
    until' "the first unit's Planner to work" (readIORef working)
    -- Meanwhile: a draft started, then the requirements revised.
    begun <- planningDo setup project "start-plan" []
    assertEqual "a revision is drafted" 303 (replyStatus begun)
    approvesRequirements setup project "# Calculator\n\nIt adds and subtracts two numbers."
    early <- planDraftOf setup project
    refused <- planningDo setup project "approve-plan" (draftFieldsOf early)
    assertEqual "a draft planned before the requirements changed is not approved" 409 (replyStatus refused)
    revision <- requirementsRevision setup project
    confirmed <- confirmsAgainst setup project early revision
    assertEqual "the person confirms it against the revision shown" 303 (replyStatus confirmed)
    rebased <- planDraftOf setup project
    retitled <- planningDo setup project "save-plan-unit" (draftFieldsOf rebased <> [("index", "1")] <> planUnitFields "add" "2" "Add or subtract" <> [("requires", "parse")])
    assertEqual "the waiting unit is amended" 303 (replyStatus retitled)
    amending <- planDraftOf setup project
    extended <- planningDo setup project "save-plan-unit" (draftFieldsOf amending <> planUnitFields "print" "3" "Print the result" <> [("requires", "add")])
    assertEqual "a unit is added" 303 (replyStatus extended)
    final <- planDraftOf setup project
    approvedSecond <- planningDo setup project "approve-plan" (draftFieldsOf final)
    assertEqual "the extension is approved while the first unit runs" 303 (replyStatus approvedSecond)
    plans <- documentsPlans <$> documentsOf setup project
    (secondPlan, firstPlan) <-
      case plans of
        [s, f] -> pure (DB.entityKey s, DB.entityKey f)
        _ -> assertFailure "two approved revisions were expected"
    atomicModifyIORef' release (const (True, ()))
    _ <- reaches setup parseRun Accepted
    assertEqual "the running unit kept the revision it was approved under, and that revision's requirements" (Just (Just 1, Just firstPlan)) =<< boundTo parseRun
    parseNow <- orville setup (O.findEntity DB.workUnitTable parse)
    assertEqual "it was not taken over by the new revision" (Just Nothing) (WorkUnit.workUnitAmendedBy . DB.entity <$> parseNow)
    -- The amended unit, claimed now, binds the revision that took it over.
    amended <- unitNamed service project "Add or subtract"
    assertEqual "it was amended in place" add amended
    toTopOfReady setup add
    scriptsUnit setup "add"
    addRun <- started setup project add
    _ <- reaches setup addRun Accepted
    assertEqual "it binds the newer revision and its requirements" (Just (Just revision, Just secondPlan)) =<< boundTo addRun
    printing <- unitNamed service project "Print the result"
    printNow <- orville setup (O.findEntity DB.workUnitTable printing)
    assertEqual "the added unit is the newer revision's" (Just secondPlan) (WorkUnit.governingPlan . DB.entity =<< printNow)

{- | B2: publication is decided once, under the reply's lock, after its call
is settled: a cancellation requested while an answer or a plan was being
settled wins (nothing of it is used, its usage is kept), and one requested
while the provider refuses the call (its limit, its sign-in) ends the reply
instead of leaving it waiting to be sent again.
-}
replyPublication :: Assertion
replyPublication =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Publishes"
    script fixture [(Conversation, answering (engineerAnswer "Too late to be used." []))]
    holdAt fixture ReplySettled
    sent <- talkTo setup project "send" [("body", "Hello?"), ("submission", "pub-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    until' "its answer to be settled" (readIORef (fixtureHeld fixture))
    cancelsOpenReply setup project
    releaseHold fixture
    answered <- lastReply =<< replied setup project ProjectThread
    assertEqual "the reply ends cancelled" (replyText ReplyCancelled) (stateIn answered)
    assertEqual "its answer is not used" "" (messageBody (DB.entity answered))
    assertBool ("and it says so: " <> T.unpack (messageDetail (DB.entity answered))) ("was not used" `T.isInfixOf` messageDetail (DB.entity answered))
    assertEqual "its call is settled with its usage" [(E.OutcomeAnswered, E.invocationStateText E.InvocationSettled, Just 1000)] =<< replyCalls setup answered
    -- A plan settled, then cancelled: no draft and no Inbox entry.
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers."
    script fixture [(Conversation, answering twoUnitPlan)]
    holdAt fixture ReplySettled
    asked <- talkTo setup project "ask-plan" [("submission", "pub-2")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    until' "the plan to be settled" (readIORef (fixtureHeld fixture))
    cancelsOpenReply setup project
    releaseHold fixture
    planReply <- lastReply =<< replied setup project ProjectThread
    assertEqual "the plan's reply ends cancelled" (replyText ReplyCancelled) (stateIn planReply)
    assertEqual "no plan draft was made" Nothing . fmap DB.entityKey . documentsPlanDraft =<< documentsOf setup project
    assertEqual "nothing waits in the Inbox" 0 . planEntriesIn =<< inboxOf setup
    assertEqual "its usage is kept" [(E.OutcomeAnswered, E.invocationStateText E.InvocationSettled, Just 1000)] =<< replyCalls setup planReply
    -- Refused by the provider, and cancelled meanwhile: it ends, and is not sent again.
    for_ [("pub-3", "You have hit your usage limit."), ("pub-4", "Not logged in · Please run /login")] $ \(submission, said) -> do
      working <- newIORef False
      release <- newIORef False
      script fixture [(Conversation, heldUntil working release (providerFailure said))]
      refusedSend <- talkTo setup project "send" [("body", "Still there?"), ("submission", submission)]
      assertEqual "the message is sent" 303 (replyStatus refusedSend)
      until' "the Engineer to work on it" (readIORef working)
      cancelsOpenReply setup project
      atomicModifyIORef' release (const (True, ()))
      ended <- lastReply =<< replied setup project ProjectThread
      assertEqual ("refused (" <> T.unpack said <> ") and cancelled, it ends cancelled") (replyText ReplyCancelled) (stateIn ended)
      assertBool ("it says the provider refused it: " <> T.unpack (messageDetail (DB.entity ended))) ("refused" `T.isInfixOf` messageDetail (DB.entity ended))
      -- The account is let go again for what follows.
      orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Nothing, S.accountStrikes = 0, S.accountSignInNeeded = Nothing}))
    assertEqual "nothing was sent again by itself" 4 . L.length =<< promptsTo fixture Conversation

{- | B2: the service stops after a plan's call is settled and before it is
published: the reply is interrupted, no draft or Inbox entry is made, and the
call stays settled with its usage.
-}
publicationInterrupted :: Assertion
publicationInterrupted =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Interrupted"
    approvesRequirements setup project "# Calculator\n\nIt adds two numbers."
    script fixture [(Conversation, answering twoUnitPlan)]
    holdAt fixture ReplySettled
    asked <- talkTo setup project "ask-plan" [("submission", "stop-1")]
    assertEqual "a plan is asked for" 303 (replyStatus asked)
    until' "the plan to be settled" (readIORef (fixtureHeld fixture))
    serviceRestart (setupService setup)
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual "the reply is interrupted" (replyText ReplyInterrupted) (stateIn reply)
    assertEqual "no plan draft was made" Nothing . fmap DB.entityKey . documentsPlanDraft =<< documentsOf setup project
    assertEqual "nothing waits in the Inbox" 0 . planEntriesIn =<< inboxOf setup
    assertEqual "its call stays settled with its usage" [(E.OutcomeAnswered, E.invocationStateText E.InvocationSettled, Just 1000)] =<< replyCalls setup reply

-- A real Planner reaches the account lock before Pause all. Neither the
-- waiting Planner nor a queued briefing may claim anything until Resume all.
pauseAdmission :: Assertion
pauseAdmission =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Admission"
    unit <- addUnit setup project "Plan this work"
    person <- DB.entityKey . ownerHuman <$> owner setup
    let
      fixture = setupFixture setup
      use = theAccount setup >>= orville setup . accountUse
      accountBlocked =
        fmap (not . L.null) . orville setup $
          O.executeAndDecode
            O.SelectQuery
            (RawSql.fromString "SELECT pid::text AS pid FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND query ILIKE '%provider_account%' AND query ILIKE '%FOR UPDATE%'")
            (O.annotateSqlMarshallerEmptyAnnotation (O.marshallField id (O.unboundedTextField "pid")))
    orville setup (saveAccount (\a -> a {S.accountAllowance = Just 1000000}))
    account <- DB.entityKey <$> theAccount setup
    script fixture [(Planner, providerFailure "Planner dispatched"), (Bard, answering (briefed "Resumed."))]
    key <- holdingLock setup (lockAccount account) $ \letGo -> do
      run <- started setup project unit
      untilWithin 20 "Planner admission blocked on the account" accountBlocked
      orville setup (pauseAll person)
      letGo
      pure run
    _ <- reaches setup key Paused
    briefing <- orville setup (askBriefing person (OneProject project) T.empty) >>= either (assertFailure . T.unpack) pure
    untilWithin 20 "Bard sees Pause all" $
      maybe False (\b -> briefingState b == BriefingQueued && T.isInfixOf "Pause all" (briefingDetail b)) <$> briefingNow setup briefing
    assertEqual "no prompt during pause" [0, 0] =<< for [Planner, Bard] (fmap L.length . promptsTo fixture)
    assertEqual "no Planner invocation" 0 . L.length =<< invocationsIn setup key
    paused <- use
    assertEqual "no call or reservation" (0, 0) (useInvocations paused, useReserved paused)
    orville setup (resumeAll person)
    _ <- reaches setup key Attention
    untilWithin 30 "Bard resumes" ((== Just BriefingComplete) . fmap briefingState <$> briefingNow setup briefing)
    assertEqual "dispatched exactly once" [1, 1] =<< for [Planner, Bard] (fmap L.length . promptsTo fixture)
    assertEqual "one Planner invocation" [Planner] . fmap E.invocationRole =<< invocationsIn setup key
    assertEqual "reservations released" 0 . useReserved =<< use

{- | B2: a new message and a retry of the thread's failed reply, sent while
the project's row is held, are decided one after the other: one is taken, the
other refused, never two replies open. Pausing engineering during admission
still lets the user's reply through.
-}
conversationRaces :: Assertion
conversationRaces =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Races"
    script fixture [(Conversation, providerFailure "The model could not answer.")]
    first <- talkTo setup project "send" [("body", "Hello?"), ("submission", "race-1")]
    assertEqual "the first message is sent" 303 (replyStatus first)
    failed <- lastReply =<< replied setup project ProjectThread
    assertEqual "its reply failed" (replyText ReplyFailed) (stateIn failed)
    script fixture [(Conversation, answering (engineerAnswer "One answer." []))]
    statuses <-
      holdingLock setup (lockProjectRow project) $ \letGo ->
        withAsync (talkTo setup project "send" [("body", "Another?"), ("submission", "race-2")]) $ \sending ->
          withAsync (talkTo setup project "send-again" [("message", T.unpack (identityText (DB.entityKey failed)))]) $ \retrying -> do
            untilWithin 10 "both to wait for the project's lock" ((>= 2) <$> lockWaiters setup)
            letGo
            sentReply <- wait sending
            retried <- wait retrying
            pure [replyStatus sentReply, replyStatus retried]
    assertEqual "one is taken, the other refused" [303, 409] (L.sort statuses)
    thread <- replied setup project ProjectThread
    assertEqual
      "one reply more, answered"
      [replyText ReplyAnswered]
      [stateIn m | m <- L.drop 2 thread, isJust (messageState (DB.entity m))]
    -- Show the scope of Pause all before the person presses it.
    grant <- orville setup . mintLaunchGrant =<< owner setup
    shot <- planningShot "pause-all"
    let
      open label path = Browser.step "open" [Browser.str "label" label, Browser.str "url" ("http://127.0.0.1:" <> show (servicePort (setupService setup)) <> path)]
      waitFor label expression = Browser.step "wait_for" [Browser.str "label" label, Browser.str "expression" expression]
    void $
      Browser.drive
        [ Browser.step "viewport" ["width" Aeson..= (1440 :: Int), "height" Aeson..= (1000 :: Int)]
        , open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "session ready" "location.hash === ''"
        , open "engineers" "/engineers"
        , waitFor "pause scope" "document.body.innerText.includes('Chat and plan requests can still use provider allowance')"
        , shot
        ]
    person <- DB.entityKey . ownerHuman <$> owner setup
    -- Pause all while a reply waits for its account at admission.
    account <- DB.entityKey <$> theAccount setup
    script fixture [(Conversation, answering (engineerAnswer "While paused." []))]
    holdingLock setup (lockAccount account) $ \letGo -> do
      sentNow <- talkTo setup project "send" [("body", "And now?"), ("submission", "race-3")]
      assertEqual "the message is sent" 303 (replyStatus sentNow)
      untilWithin 10 "its admission to wait for the account" ((>= 1) <$> lockWaiters setup)
      orville setup (pauseAll person)
      letGo
    after <- lastReply =<< replied setup project ProjectThread
    assertEqual "answered during Pause all" ("While paused.", replyText ReplyAnswered) (messageBody (DB.entity after), stateIn after)
    assertEqual "one settled call" [(E.OutcomeAnswered, E.invocationStateText E.InvocationSettled, Just 1000)] =<< replyCalls setup after
    orville setup (pauseEngineer person project)
    script fixture [(Conversation, answering (engineerAnswer "Still here." []))]
    _ <- talkTo setup project "send" [("body", "Still there?"), ("submission", "race-4")]
    paused <- lastReply =<< replied setup project ProjectThread
    assertEqual "answered with both pauses active" "Still here." (messageBody (DB.entity paused))
    assertEqual "no engineering dispatched" [] =<< promptsTo fixture Planner

{- | B3: the conversation reads only the repository its folder was authorized
and recognized with. A Git directory put in its place, even a copy holding
the same objects, is refused before any model call, and a reply already
reading it reads nothing more; restored, it is read again. Another project's
active run goes on undisturbed.
-}
conversationReadGuard :: Assertion
conversationReadGuard =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, path) <- readyProject setup "Guarded"
    (other, _) <- readyProject setup "Busy"
    otherUnit <- addUnit setup other "Busy work"
    working <- newIORef False
    release <- newIORef False
    script
      fixture
      [ (Planner, heldUntil working release (simpleContract "busy" "test -f busy.txt" "tests/busy.sh" ["busy.txt"]))
      , (Implementer, candidate [("busy.txt", "busy")])
      , (Reviewer, accept)
      ]
    busyRun <- started setup other otherUnit
    until' "the other project's Planner to work" (readIORef working)
    script fixture [(Conversation, answering (engineerAnswer "I read it." []))]
    sent <- talkTo setup project "send" [("body", "What is there?"), ("submission", "guard-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    answered <- lastReply =<< replied setup project ProjectThread
    assertEqual "it is answered" (replyText ReplyAnswered) (stateIn answered)
    view <- lastView fixture
    assertEqual "it may read the authorized repository" (Right ()) =<< viewAuthorized view
    listed <- viewTool view "list" "{\"seq\": 1, \"op\": \"list\", \"args\": {\"path\": \"\"}}"
    assertBool "its tools read it" ("\"ok\"" `BS.isInfixOf` listed)
    {- Replaced by a copy holding the same objects. The launcher's answers are
    held back while the copy is there (R5 review: an answer landing then would
    find the copy, fail the setup for good and leave nothing to restore; that
    case is 'confirmationAfterTheAnswer'): this test is the read guard's alone. -}
    holdFolderAnswers setup True
    renameDirectory (path <> "/.git") (path <> "/.git-original")
    copyTree (path <> "/.git-original") (path <> "/.git")
    same <- git path ["rev-parse", "HEAD"]
    assertBool "the copy holds the same commits" (not (T.null same))
    refusedNow <- viewAuthorized view
    assertBool ("a reply reading it reads nothing more: " <> show refusedNow) (either ("has not confirmed" `T.isInfixOf`) (const False) refusedNow)
    toolRefused <- viewTool view "list" "{\"seq\": 2, \"op\": \"list\", \"args\": {\"path\": \"\"}}"
    assertBool "its tools read nothing more" ("\"failed\"" `BS.isInfixOf` toolRefused && not ("\"ok\"" `BS.isInfixOf` toolRefused))
    asked <- L.length <$> promptsTo fixture Conversation
    second <- talkTo setup project "send" [("body", "And now?"), ("submission", "guard-2")]
    assertEqual "the message is sent" 303 (replyStatus second)
    refused <- lastReply =<< replied setup project ProjectThread
    assertEqual "a new reply is refused" (replyText ReplyFailed) (stateIn refused)
    assertBool ("and says why: " <> T.unpack (messageDetail (DB.entity refused))) ("has not confirmed" `T.isInfixOf` messageDetail (DB.entity refused))
    assertEqual "no model call was made" asked . L.length =<< promptsTo fixture Conversation
    -- The other project's run goes on meanwhile.
    atomicModifyIORef' release (const (True, ()))
    -- Restored, the repository is read again.
    removePathForcibly (path <> "/.git")
    renameDirectory (path <> "/.git-original") (path <> "/.git")
    holdFolderAnswers setup False
    assertEqual "the restored repository may be read again" (Right ()) =<< viewAuthorized view
    -- The other project's run was not disturbed (its result is written once folders are answered again).
    _ <- reaches setup busyRun Accepted
    assertEqual "and the restored repository is still readable" (Right ()) =<< viewAuthorized view

{- | B3: a reply waiting while its repository's setup fails (the folder no
longer holds it) is refused when it is admitted, though Lockstep accepted work
there before: nothing is read and no model call is made.
-}
failedSetupRefusesReads :: Assertion
failedSetupRefusesReads =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      failedNow state = case state of Repository.SetupFailed _ -> True; _ -> False
    (project, path) <- readyProject setup "Failed later"
    unit <- addUnit setup project "Work"
    scriptsUnit setup "work"
    run <- started setup project unit
    _ <- reaches setup run Accepted
    hasHead <- isJust . Repository.repositoryDevelopmentHead . DB.entity . viewRepository <$> loadView service project
    assertBool "Lockstep has a development head here" hasHead
    orville setup (saveInstallationLimit (\l -> l {S.limitPausedAll = True}))
    now <- Time.getCurrentTime
    orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Just (Time.addUTCTime 3600 now)}))
    script fixture [(Conversation, answering (engineerAnswer "Never sent." []))]
    sent <- talkTo setup project "send" [("body", "Still there?"), ("submission", "failed-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    untilWithin 10 "the paused reply to respect provider cooldown" (("account reached a limit" `T.isInfixOf`) . messageDetail . DB.entity <$> currentReply setup project)
    renameDirectory (path <> "/.git") (path <> "/.git-away")
    orville setup (recheckProjectFolder (serviceState service) project)
    untilWithin 30 "the setup to fail" (failedNow <$> setupState service project)
    orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Nothing}))
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual "the reply fails" (replyText ReplyFailed) (stateIn reply)
    -- A cooldown blocks admission but permits the folder check. It can
    -- reject the missing Git directory before the setup failure is recorded.
    let
      detail = messageDetail (DB.entity reply)
    assertBool ("repository access refused: " <> T.unpack detail) (L.any (`T.isInfixOf` detail) ["not ready", "has not confirmed", "cannot see the project's Git directory"])
    assertEqual "no model call was made" 0 . L.length =<< promptsTo fixture Conversation
    assertEqual "no commit view was given" 0 . L.length =<< readIORef (fixtureViews fixture)

{- | B3: a result's review reads exactly the reviewed commit, and is told that
the project as last accepted may be later; the project's thread reads that.
-}
reviewReadsItsCommit :: Assertion
reviewReadsItsCommit =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Reviewed"
    one <- addUnit setup project "One"
    two <- addUnit setup project "Two"
    scriptsUnit setup "one"
    runOne <- started setup project one
    firstResult <- acceptedOf =<< reaches setup runOne Accepted
    scriptsUnit setup "two"
    runTwo <- started setup project two
    secondResult <- acceptedOf =<< reaches setup runTwo Accepted
    assertBool "two results" (commitIdText firstResult /= commitIdText secondResult)
    script fixture [(Conversation, answering (engineerAnswer "Reviewed." []))]
    sent <-
      talkTo
        setup
        project
        "send"
        [("body", "Is this right?"), ("submission", "rev-1"), ("unit", T.unpack (identityText one)), ("run", T.unpack (identityText runOne))]
    assertEqual "the review's message is sent" 303 (replyStatus sent)
    _ <- replied setup project (ReviewThread one runOne)
    reviewView <- lastView fixture
    assertEqual "its tools read exactly the reviewed commit" (commitIdText firstResult) (commitIdText (viewCommit reviewView))
    prompt <- maybe (assertFailure "no prompt") pure . listToMaybe . L.reverse =<< promptsTo fixture Conversation
    assertBool "it is told so, and that the project as last accepted may be later" ("Your tools read exactly that commit" `T.isInfixOf` prompt && "may be later" `T.isInfixOf` prompt)
    script fixture [(Conversation, answering (engineerAnswer "The project." []))]
    projectSent <- talkTo setup project "send" [("body", "And the project?"), ("submission", "rev-2")]
    assertEqual "the project's message is sent" 303 (replyStatus projectSent)
    _ <- replied setup project ProjectThread
    projectView <- lastView fixture
    assertEqual "the project's thread reads the project as last accepted" (commitIdText secondResult) (commitIdText (viewCommit projectView))

{- | B5: a review entry needs a response only while its result is the unit's
latest. Reopened by a correction of its prerequisite, the old entries close;
revalidated, a new one opens for the new result, and accepting that result
answers exactly that entry. Counts and read state follow.
-}
reviewNoticesFollowTheResult :: Assertion
reviewNoticesFollowTheResult =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = Just (setupCookie setup)
    (project, _) <- readyProject setup "Reviews"
    base <- addUnit setup project "Base"
    upper <- addUnit setup project "Upper"
    linked <- addDependency service (setupCookie setup) upper base
    assertEqual "the dependency is added" 303 (replyStatus linked)
    scriptsUnit setup "base"
    baseRun <- started setup project base
    baseResult <- acceptedOf =<< reaches setup baseRun Accepted
    scriptsUnit setup "upper"
    upperRun <- started setup project upper
    upperResult <- acceptedOf =<< reaches setup upperRun Accepted
    o <- owner setup
    let
      reviewsOf run = L.filter (\e -> noticeKind (DB.entity (entryNotice e)) == NoticeReview && noticeRun (DB.entity (entryNotice e)) == Just run) <$> inboxOf setup
      openOf run = fmap entryOpen <$> reviewsOf run
      resolutionsOf run = fmap (noticeResolution . DB.entity . entryNotice) <$> reviewsOf run
      counted = orville setup (outstandingCount (DB.entityKey (ownerWorkspace o)))
    assertEqual "each result waits for review" ([True], [True]) =<< ((,) <$> openOf baseRun <*> openOf upperRun)
    assertEqual "both are counted" 2 =<< counted
    corrected <- corrects setup base (Decided baseRun baseResult) "The base must say more."
    assertEqual "the prerequisite is corrected" (Right ()) corrected
    assertEqual "the corrected result's entry is answered" [False] =<< openOf baseRun
    assertBool "with the correction" . not . L.any T.null =<< resolutionsOf baseRun
    assertEqual "the reopened result's entry needs nothing now" [False] =<< openOf upperRun
    assertEqual "nothing is counted" 0 =<< counted
    -- Revalidated on the corrected prerequisite: a new entry for the new result.
    script
      (setupFixture setup)
      [ (Planner, simpleContract "base" "test \"$(cat base.txt)\" = more" "tests/more.sh" ["base.txt"])
      , (Implementer, candidate [("base.txt", "more")])
      , (Reviewer, accept)
      ]
    baseAgain <- started setup project base
    _ <- reaches setup baseAgain Accepted
    upperAgain <- started setup project upper
    revalidated <- acceptedOf =<< reaches setup upperAgain Accepted
    assertEqual "the old entry stays closed" [False] =<< openOf upperRun
    assertEqual "the revalidated result has its own entry" [True] =<< openOf upperAgain
    assertEqual "the new results are counted" 2 =<< counted
    -- Read and unread.
    newEntry <- maybe (assertFailure "no entry for the revalidated result") pure . listToMaybe =<< reviewsOf upperAgain
    let
      notice = T.unpack (identityText (DB.entityKey (entryNotice newEntry)))
    page <- get service cookie ("/inbox/needs-response/all/" <> notice)
    assertEqual "the entry is shown" 200 (replyStatus page)
    assertEqual "opening it reads it" [True] . fmap entryRead =<< reviewsOf upperAgain
    unread <- post service cookie "/inbox/do/unread" [("notice", notice), ("filter", "all"), ("scope", "all")]
    assertEqual "it can be marked unread" 303 (replyStatus unread)
    assertEqual "it is unread again, and still open" [(False, True)] . fmap (\e -> (entryRead e, entryOpen e)) =<< reviewsOf upperAgain
    -- Accepting the current result answers exactly its entry.
    stale <- accepts setup upper (Decided upperRun upperResult)
    assertBool "a decision about the old result is refused" (either (const True) (const False) stale)
    done <- accepts setup upper (Decided upperAgain revalidated)
    assertEqual "the current result is accepted" (Right ()) done
    assertEqual "its entry is answered" [False] =<< openOf upperAgain
    assertBool "with the acceptance" . not . L.any T.null =<< resolutionsOf upperAgain
    assertEqual "the old entry is never described as answered by it" [""] =<< resolutionsOf upperRun
    assertEqual "the base's new result is still counted" 1 =<< counted

{- | B5: a question's entry is answered only by an answer to its own moment.
Recorded twice for one moment, it is one entry; an answer to another moment
is refused; an entry of an earlier moment stays unanswered and closed; and an
answer that authorizes a new allowance although some usage is unknown
records that consent.
-}
questionReceipts :: Assertion
questionReceipts =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Receipts"
    unit <- addUnit setup project "Thing"
    script fixture [(Planner, providerFailure "Asked once.")]
    key <- started setup project unit
    waiting <- reaches setup key Attention
    let
      since = E.runStageSince waiting
      earlier = Time.addUTCTime (-60) since
      questions = L.filter (\e -> noticeRun (DB.entity (entryNotice e)) == Just key && noticeKind (DB.entity (entryNotice e)) == NoticeQuestion) <$> inboxOf setup
      byMoment = fmap (\e -> (noticeEpisode (DB.entity (entryNotice e)), (entryOpen e, noticeResolution (DB.entity (entryNotice e)))))
      newMoment before = untilWithin 30 "the run to ask again" ((\r -> E.runStage r == Attention && E.runStageSince r /= before) <$> runOf setup key)
    orville setup (recordAttention key waiting)
    orville setup $
      O.insertEntity
        DB.noticeTable
        Notice
          { noticeProjectId = project
          , noticeKind = NoticeQuestion
          , noticeUnit = Just unit
          , noticeRun = Just key
          , noticeEpisode = Just earlier
          , noticeRevision = Nothing
          , noticePlan = Nothing
          , noticeTitle = "An earlier question"
          , noticeBody = "Superseded."
          , noticeResolution = ""
          , noticeResolvedBy = Nothing
          , noticeResolvedAt = Nothing
          }
    before <- byMoment <$> questions
    assertEqual "one entry for this moment, open; the earlier one closed" [(Just earlier, (False, "")), (Just since, (True, ""))] (L.sortOn fst before)
    o <- owner setup
    revision <- intentOf setup project
    wrong <- orville setup (resumeRun (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)) key revision (Time.addUTCTime 1 since) "Wrong moment." KeepUsageGate)
    assertBool "an answer to another moment is refused" (either (const True) (const False) wrong)
    script fixture [(Planner, answeringUnmetered (contractJson (contract [("ok", "test -f ok.txt")] [] ["ok.txt"])))]
    resume setup key "Go on."
    newMoment since
    unknown <- runOf setup key
    assertBool "its usage is unknown now" (E.runUsageUnknown unknown)
    answered <- byMoment <$> questions
    assertEqual
      "the answer is recorded with its own moment's entry only"
      [(Just earlier, (False, "")), (Just since, (False, "Answered: Go on.")), (Just (E.runStageSince unknown), (True, ""))]
      (L.sortOn fst answered)
    script fixture [(Planner, providerFailure "After the authorization.")]
    resumeAuthorized setup key ""
    newMoment (E.runStageSince unknown)
    authorized <- byMoment <$> questions
    assertEqual
      "the consent is recorded with the entry it answered"
      (Just (False, "Resumed without an answer. A new allowance was authorized although some of the run's usage was unknown."))
      (L.lookup (Just (E.runStageSince unknown)) authorized)
    orville setup (requestStop key)
    void (reaches setup key Stopped)

{- | Evidence (R4): an existing repository adopted as it is, direct work on it
(a unit added to its queue and started, no plan) accepted on Lockstep's own
branch with real Git, and a conversation whose tool reads that accepted
result from the repository's objects.
-}
existingProjectWork :: Assertion
existingProjectWork =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = setupCookie setup
      fixture = setupFixture setup
      path = serviceHome service <> "/Existing"
    createDirectory path
    _ <- git path ["init", "-q", "-b", "main"]
    BS.writeFile (path <> "/README.md") "# Existing\n"
    _ <- git path ["add", "README.md"]
    _ <- git path ["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "commit", "-q", "-m", "The owner's start"]
    before <- checkout path
    project <- createProject service cookie [("name", "Existing"), ("kind", "existing"), ("repository", "local"), ("location", path)]
    assertReady "the adopted repository" =<< waitForSetup service project
    allowed <- post service (Just cookie) (projectPath project <> "/repository/write") [("allow_write", "on")]
    assertEqual "the owner allows Lockstep's own branch" 303 (replyStatus allowed)
    unit <- addUnit setup project "Greeting"
    script
      fixture
      [ (Planner, simpleContract "greeting" "grep -q hello greeting.txt" "tests/greeting.sh" ["greeting.txt"])
      , (Implementer, candidate [("greeting.txt", "hello from Lockstep\n")])
      , (Reviewer, accept)
      ]
    run <- startedWhenAdmitted setup project unit
    result <- acceptedOf =<< reaches setup run Accepted
    assertEqual "the result is on Lockstep's branch" (commitIdText result) =<< developmentHead path
    assertEqual "with the work" "hello from Lockstep" =<< git path ["show", "refs/heads/lockstep/development:greeting.txt"]
    assertEqual "on the owner's commit" "# Existing" =<< git path ["show", "refs/heads/lockstep/development:README.md"]
    after <- checkout path
    assertEqual "the owner's checkout is untouched" before after
    -- The conversation's tool reads the accepted result from the repository's objects.
    let
      readsTheResult _ _ = do
        view <- lastView fixture
        raw <- viewTool view "read" "{\"seq\": 1, \"op\": \"read\", \"args\": {\"path\": \"greeting.txt\"}}"
        pure (M.RoleResult (M.RoleAnswered (engineerAnswer (TE.decodeUtf8 raw) [])) (ReportedFinal (Usage 100 20 0 0)) ["read greeting.txt"] Nothing)
    script fixture [(Conversation, readsTheResult)]
    sent <- talkTo setup project "send" [("body", "What does the greeting say?"), ("submission", "existing-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual "it is answered" (replyText ReplyAnswered) (stateIn reply)
    view <- lastView fixture
    assertEqual "its tools read the accepted result" (commitIdText result) (commitIdText (viewCommit view))
    assertBool ("what its tool read is the file as accepted: " <> T.unpack (messageBody (DB.entity reply))) ("hello from Lockstep" `T.isInfixOf` messageBody (DB.entity reply))
    assertEqual "still nothing of the owner's changed" before =<< checkout path

-- R4 second review: residual B2, B3 and B4 cases ---------------------------------------------

-- | The project's repository row as it is now.
repositoryRow :: Setup -> ProjectId -> IO (DB.Entity Repository.Repository)
repositoryRow setup project =
  viewRepository <$> loadView (setupService setup) project

-- | Waits until Lockstep has confirmed the Git directory it sees in the project's folder.
confirmedSeen :: Setup -> ProjectId -> Assertion
confirmedSeen setup project =
  untilWithin 30 "the folder's Git directory to be confirmed" (isJust . Repository.repositorySeenGitDirectory . DB.entity <$> repositoryRow setup project)

-- | Lets the account go again after a limit (its cool-down, strikes and hold).
releaseAccount :: Setup -> Assertion
releaseAccount setup =
  orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Nothing, S.accountStrikes = 0, S.accountSignInNeeded = Nothing, S.accountHeldSince = Nothing}))

-- | The provider's limit, with what it reported of the attempt's usage.
limitedAfter :: Reported -> Step
limitedAfter reported _ _ =
  pure (M.RoleResult (M.RoleFailed "You have hit your usage limit.") reported [] Nothing)

{- | B2: a reply sent again by itself after the account's limit goes on with
what is left of its one allowance, as its recorded attempts say, on an
account with no cap of its own: known usage counts against it, a used-up
allowance is not renewed, and an attempt whose usage is unknown is not sent
again by itself. A person's Send again starts a new allowance.
-}
replyAllowanceAcrossAttempts :: Assertion
replyAllowanceAcrossAttempts =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
    (project, _) <- readyProject setup "Allowance"
    assertEqual "the account has no cap of its own" Nothing . S.accountAllowance . DB.entity =<< theAccount setup
    probe <- newIORef Nothing
    let
      probing _ cancel = do
        over <- cancel (Just (Usage 100001 0 0 0))
        within <- cancel (Just (Usage 100000 0 0 0))
        atomicModifyIORef' probe (const (Just (over, within), ()))
        limitedAfter (ReportedFinal (Usage 100000 0 0 0)) "" cancel
      waitsAgain n = do
        untilWithin 30 "the attempt to be recorded" ((== n) . L.length <$> (replyCalls setup =<< currentReply setup project))
        untilWithin 30 "the reply to wait for the account" ((== replyText ReplyWaiting) . stateIn <$> currentReply setup project)
    script fixture [(Conversation, limitedAfter (ReportedFinal (Usage 300000 0 0 0))), (Conversation, probing)]
    sent <- talkTo setup project "send" [("body", "A long question?"), ("submission", "ledger-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    waitsAgain 1
    releaseAccount setup
    waitsAgain 2
    assertEqual "the second attempt may use only what the first left: 100000 tokens" (Just (True, False)) =<< readIORef probe
    releaseAccount setup
    used <- lastReply =<< replied setup project ProjectThread
    assertEqual "with its allowance used up, the reply ends" (replyText ReplyFailed) (stateIn used)
    assertBool ("and says so, and what sending it again means: " <> T.unpack (messageDetail (DB.entity used))) ("whole allowance of 400000 tokens" `T.isInfixOf` messageDetail (DB.entity used) && "new allowance" `T.isInfixOf` messageDetail (DB.entity used))
    assertEqual "it was not sent a third time" 2 . L.length =<< promptsTo fixture Conversation
    assertEqual
      "both attempts are recorded with their usage"
      [(E.OutcomeFailed, E.invocationStateText E.InvocationSettled, Just 300000), (E.OutcomeFailed, E.invocationStateText E.InvocationSettled, Just 100000)]
      =<< replyCalls setup used
    -- A refusal whose usage is unknown: never sent again by itself.
    script fixture [(Conversation, limitedAfter (ReportedPartial (Usage 1000 0 0 0)))]
    again <- talkTo setup project "send" [("body", "Another?"), ("submission", "ledger-2")]
    assertEqual "the message is sent" 303 (replyStatus again)
    unknown <- lastReply =<< replied setup project ProjectThread
    assertEqual "it ends at once" (replyText ReplyFailed) (stateIn unknown)
    assertBool ("saying why: " <> T.unpack (messageDetail (DB.entity unknown))) ("without reporting its whole usage" `T.isInfixOf` messageDetail (DB.entity unknown))
    releaseAccount setup
    assertEqual "it stays ended once the account is free" (replyText ReplyFailed) . stateIn =<< currentReply setup project
    assertEqual "and was sent once" 3 . L.length =<< promptsTo fixture Conversation
    -- The person sends it again: a new reply, with a new allowance.
    script fixture [(Conversation, answering (engineerAnswer "Here it is." []))]
    retried <- talkTo setup project "send-again" [("message", T.unpack (identityText (DB.entityKey unknown)))]
    assertEqual "it is sent again" 303 (replyStatus retried)
    answered <- lastReply =<< replied setup project ProjectThread
    assertEqual "and answered" ("Here it is.", replyText ReplyAnswered) (messageBody (DB.entity answered), stateIn answered)

{- | B2: a reply's admission takes folder authorization's lock first, as a
run's claim does: a folder change committed while it waited is seen by its
gate (it waits for the change to be applied, nothing sent or reserved), never
admitted beside it.
-}
admissionAfterFolderChange :: Assertion
admissionAfterFolderChange =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
    (project, _) <- readyProject setup "Talks"
    (busy, _) <- readyProject setup "Busy"
    (moving, _) <- readyProject setup "Moving"
    confirmedSeen setup project
    unit <- addUnit setup busy "Busy work"
    working <- newIORef False
    release <- newIORef False
    script
      fixture
      [ (Planner, heldUntil working release (simpleContract "busy" "test -f busy.txt" "tests/busy.sh" ["busy.txt"]))
      , (Implementer, candidate [("busy.txt", "busy")])
      , (Reviewer, accept)
      , (Conversation, answering (engineerAnswer "After the change." []))
      ]
    run <- started setup busy unit
    until' "the other project's Planner to work" (readIORef working)
    r <- repositoryRow setup moving
    let
      elsewhere = serviceHome service <> "/Moved"
    createDirectory elsewhere
    moved <- either assertFailure pure (hostPathFromText Nothing (T.pack elsewhere))
    holdingLock setup (lockFolders >> O.updateEntity DB.repositoryTable (DB.entityKey r) (DB.entity r) {Repository.repositoryPath = moved}) $ \letGo -> do
      sent <- talkTo setup project "send" [("body", "Now?"), ("submission", "folders-1")]
      assertEqual "the message is sent" 303 (replyStatus sent)
      untilWithin 10 "the reply's admission to wait for the folders" ((>= 1) <$> lockWaiters setup)
      letGo
    untilWithin 30 "the reply to wait for the folder change" (("folder change" `T.isInfixOf`) . messageDetail . DB.entity <$> currentReply setup project)
    waiting <- currentReply setup project
    assertEqual "it still waits" (replyText ReplyWaiting) (stateIn waiting)
    assertEqual "nothing was sent or reserved" [] =<< replyCalls setup waiting
    atomicModifyIORef' release (const (True, ()))
    _ <- reaches setup run Accepted
    after <- lastReply =<< replied setup project ProjectThread
    assertEqual "once the change is applied, it is answered" ("After the change.", replyText ReplyAnswered) (messageBody (DB.entity after), stateIn after)

{- | B3: the launcher's answer confirms only the Git directory it measured. A
directory put in its place after the launcher answered and before the service
took that answer (as at a restart) is never confirmed by it: it is asked about
again, found different and refused; nothing reads it.
-}
confirmationAfterTheAnswer :: Assertion
confirmationAfterTheAnswer =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      service = setupService setup
      published = BS.takeWhile (/= 10) <$> BS.readFile (serviceState service <> "/mounts.desired")
      failedNow state = case state of Repository.SetupFailed _ -> True; _ -> False
    (project, path) <- readyProject setup "Confirmed"
    confirmedSeen setup project
    script fixture [(Conversation, answering (engineerAnswer "Read." []))]
    sent <- talkTo setup project "send" [("body", "What is there?"), ("submission", "bracket-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    _ <- replied setup project ProjectThread
    view <- lastView fixture
    holdFolderAnswers setup True
    before <- published
    serviceRestart service
    untilWithin 30 "the request made at the restart" ((/= before) <$> published)
    -- The launcher answers about the directory there; it is replaced before the service takes the answer.
    holdingLock setup lockFolders $ \letGo -> do
      _ <- applyFolders service
      renameDirectory (path <> "/.git") (path <> "/.git-original")
      copyTree (path <> "/.git-original") (path <> "/.git")
      letGo
    holdFolderAnswers setup False
    untilWithin 30 "the replacement to be refused" (failedNow <$> setupState service project)
    reason <- setupState service project
    assertBool ("as a different repository: " <> describeSetup reason) ("different repository" `L.isInfixOf` describeSetup reason)
    assertBool "the replacement was never confirmed" . isNothing . Repository.repositorySeenGitDirectory . DB.entity =<< repositoryRow setup project
    refused <- viewAuthorized view
    assertBool "a view of it reads nothing" (either (const True) (const False) refused)
    asked <- L.length <$> promptsTo fixture Conversation
    again <- talkTo setup project "send" [("body", "And now?"), ("submission", "bracket-2")]
    assertEqual "the message is sent" 303 (replyStatus again)
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual "its reply is refused" (replyText ReplyFailed) (stateIn reply)
    assertEqual "no model call was made" asked . L.length =<< promptsTo fixture Conversation

{- | B3: a tool's answer is the authorized repository's: one put in its place
between the call's authorization and its read is noticed before the answer,
which is then refused.
-}
readCheckedBeforeAnswer :: Assertion
readCheckedBeforeAnswer =
  withEngine $ \setup -> do
    let
      fixture = setupFixture setup
      call v = TE.decodeUtf8 <$> viewTool v "list" "{\"seq\": 1, \"op\": \"list\", \"args\": {\"path\": \"\"}}"
    (project, path) <- readyProject setup "Raced"
    confirmedSeen setup project
    script fixture [(Conversation, answering (engineerAnswer "Read." []))]
    sent <- talkTo setup project "send" [("body", "What is there?"), ("submission", "race-read-1")]
    assertEqual "the message is sent" 303 (replyStatus sent)
    _ <- replied setup project ProjectThread
    view <- lastView fixture
    swapped <- newIORef False
    let
      racing =
        view
          { viewAuthorized = do
              allowed <- viewAuthorized view
              already <- readIORef swapped
              unless already $ do
                atomicModifyIORef' swapped (const (True, ()))
                renameDirectory (path <> "/.git") (path <> "/.git-original")
                copyTree (path <> "/.git-original") (path <> "/.git")
              pure allowed
          }
    raced <- call racing
    assertBool ("a repository swapped in after the check is not answered from: " <> T.unpack raced) ("has not confirmed" `T.isInfixOf` raced && not ("\"ok\"" `T.isInfixOf` raced))
    removePathForcibly (path <> "/.git")
    renameDirectory (path <> "/.git-original") (path <> "/.git")
    restored <- call view
    assertBool ("the authorized repository is read again: " <> T.unpack restored) ("\"ok\"" `T.isInfixOf` restored)

{- | B4: a cloned repository's checkout, through the service's setup and its
Try again: an index that does not match the cloned commit is refused, with
nothing written and the index left; restored, the files are written exactly
as committed, with the clone's configured filter never run.
-}
cloneCheckoutThroughSetup :: Assertion
cloneCheckoutThroughSetup =
  withEngine $ \setup -> do
    let
      service = setupService setup
      cookie = setupCookie setup
      location = serviceHome service <> "/Cloned"
      source = serviceHome service <> "/source"
      marker = serviceHome service <> "/MARKER"
      failedNow state = case state of Repository.SetupFailed _ -> True; _ -> False
    project <- createProject service cookie (setupForm [("name", "Cloned"), ("kind", "new"), ("repository", "remote"), ("clone_from", "https://github.com/lockstep-test/absent.git"), ("location", location)])
    untilWithin 60 "the offline clone to fail" (failedNow <$> setupState service project)
    let
      retry = do
        retried <- post service (Just cookie) (projectPath project <> "/repository/retry") []
        assertEqual "Try again is taken" 303 (replyStatus retried)
        waitForSetup service project
    -- As a clone that was published and then interrupted: its Git directory is bound, its files are not there.
    createDirectory source
    _ <- git source ["init", "-q", "-b", "main"]
    BS.writeFile (source <> "/.gitattributes") "*.txt filter=demo\n"
    BS.writeFile (source <> "/a.txt") "alpha\n"
    BS.writeFile (source <> "/run.sh") "#!/bin/sh\necho run\n"
    setFileMode (source <> "/run.sh") 0o755
    createDirectory (source <> "/docs")
    BS.writeFile (source <> "/docs/b.txt") "beta\n"
    _ <- git source ["add", "-A"]
    _ <- git source ["-c", "user.name=Owner", "-c", "user.email=owner@example.invalid", "commit", "-q", "-m", "The source"]
    _ <- git source ["clone", "--bare", "-q", source, location <> "/.git"]
    _ <- git (location <> "/.git") ["config", "core.bare", "false"]
    for_ ["smudge", "clean"] $ \key -> git (location <> "/.git") ["config", "filter.demo." <> key, "sh -c 'echo ran >> " <> marker <> "; cat'"]
    _ <- git location ["read-tree", "--empty"]
    identity <- directoryIdentity (location <> "/.git")
    r <- repositoryRow setup project
    orville setup (O.updateEntity DB.repositoryTable (DB.entityKey r) (DB.entity r) {Repository.repositoryGitIdentity = Repository.GitIdentity <$> identity})
    diverged <- retry
    assertBool ("an index that does not match the commit is refused: " <> describeSetup diverged) ("index no longer matches" `L.isInfixOf` describeSetup diverged)
    assertEqual "nothing was written in the folder" [".git"] =<< listDirectory location
    assertEqual "the index is left as it was" "" =<< git location ["ls-files"]
    _ <- git location ["read-tree", "HEAD"]
    -- A folder of the tree is a link to one outside, holding the committed bytes.
    let
      outside = serviceHome service <> "/outside"
    createDirectory outside
    BS.writeFile (outside <> "/b.txt") "beta\n"
    createSymbolicLink outside (location <> "/docs")
    linked <- retry
    assertBool ("a linked folder is refused, though it holds the committed bytes: " <> describeSetup linked) ("is a link" `L.isInfixOf` describeSetup linked)
    assertEqual "nothing was written in the folder" [".git", "docs"] . L.sort =<< listDirectory location
    assertEqual "the link is left" outside =<< readSymbolicLink (location <> "/docs")
    assertEqual "and what it points to" ["b.txt"] =<< listDirectory outside
    removeFile (location <> "/docs")
    assertReady "the restored clone" =<< retry
    assertEqual "the linked folder's file is written in the clone" "beta\n" =<< BS.readFile (location <> "/docs/b.txt")
    assertEqual "the files are as committed" "alpha\n" =<< BS.readFile (location <> "/a.txt")
    mode <- fileMode <$> getFileStatus (location <> "/run.sh")
    assertBool "with the executable bit" (intersectFileModes mode ownerExecuteMode /= nullFileMode)
    assertEqual "the clone's filter never ran" False =<< doesFileExist marker

{- | R5: two results waiting for a person are accepted together or not at
all; the Bard briefs the person on exactly what was recorded up to the
boundary it captured, from those records alone, and a check-in moves their
checkpoint to that boundary and no further.
-}
togetherAndBriefed :: Assertion
togetherAndBriefed =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Together"
    first <- addUnit setup project "Greeting"
    second <- addUnit setup project "Farewell"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello" "tests/greeting.sh" ["hello.txt"])
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      , (Planner, simpleContract "farewell" "test \"$(cat bye.txt)\" = bye" "tests/farewell.sh" ["bye.txt"])
      , (Implementer, candidate [("bye.txt", "bye")])
      , (Reviewer, accept)
      ]
    one <- started setup project first
    resultOne <- acceptedOf =<< reaches setup one Accepted
    two <- started setup project second
    resultTwo <- acceptedOf =<< reaches setup two Accepted
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
    -- The Bard: what was recorded is captured up to the boundary as it is now.
    boundary <- orville setup currentBoundary
    script (setupFixture setup) [(Bard, answering (Aeson.object ["summary" Aeson..= ("Two results wait for you." :: T.Text), "sections" Aeson..= [Aeson.object ["title" Aeson..= ("What to review" :: T.Text), "body" Aeson..= ("Greeting and Farewell." :: T.Text)]]]))]
    asked <- orville setup (askBriefing human (OneProject project) T.empty)
    key <- either (assertFailure . ("the briefing was refused: " <>) . T.unpack) pure asked
    again <- orville setup (askBriefing human (OneProject project) T.empty)
    assertBool "one briefing at a time for a person and project" (either ("still being prepared" `T.isInfixOf`) (const False) again)
    untilWithin 60 "the briefing to be written" ((== Just BriefingComplete) . fmap (briefingState . DB.entity) <$> orville setup (O.findEntity DB.briefingTable key))
    briefing <- orville setup (O.findEntity DB.briefingTable key) >>= maybe (assertFailure "the briefing is gone") (pure . DB.entity)
    assertEqual "it covers everything recorded when it was asked for, from the beginning" (0, boundary) (briefingFrom briefing, briefingTo briefing)
    assertBool "both results ready for review are in what the Bard was given" (L.all (`T.isInfixOf` briefingSources briefing) ["Result ready for review", "Greeting", "Farewell"])
    assertBool "the briefing is the Bard's text" (maybe False ("Two results wait for you." `T.isInfixOf`) (briefingOutput briefing))
    prompts <- promptsTo (setupFixture setup) Bard
    assertEqual "the Bard was given exactly what was captured" [True] (fmap (briefingSources briefing `T.isInfixOf`) prompts)
    tools <- readIORef (fixtureTools (setupFixture setup))
    assertEqual "the Bard is given no tools" [[]] [t | (Bard, t) <- tools]
    bardCalls <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals E.roleField Bard)))
    assertBool
      "one Bard invocation, settled and answered"
      (fmap ((\i -> E.invocationState i == E.InvocationSettled && E.invocationOutcome i == E.OutcomeAnswered) . DB.entity) bardCalls == [True])
    -- Accepting together: one result no longer the one shown refuses the whole group.
    stale <- orville setup (acceptGroup human project [Decided one resultOne, Decided two resultOne])
    assertBool "a group with a result not shown is refused" (either ("Nothing was accepted" `T.isInfixOf`) (const False) stale)
    assertEqual "nothing was accepted" [InReview, InReview] =<< traverse (columnOf setup) [first, second]
    together <- orville setup (acceptGroup human project [Decided one resultOne, Decided two resultTwo])
    assertEqual "both are accepted together" (Right 2) together
    assertEqual "both are Done" [Done, Done] =<< traverse (columnOf setup) [first, second]
    -- The catch-up is acknowledged up to its boundary only: what came after it stays outstanding.
    assertEqual "acknowledged" (Right ()) =<< orville setup (acknowledgeBriefing human (OneProject project) key)
    after <- orville setup (loadBard human project)
    assertEqual "caught up to the briefing's boundary" boundary (bardCheckpoint after)
    assertEqual "the two decisions, made after it, are still outstanding" [PersonDecided, PersonDecided] (fmap eventKind (bardSince after))
    assertEqual "acknowledging again changes nothing" (Right ()) =<< orville setup (acknowledgeBriefing human (OneProject project) key)
    -- A focused briefing answers one question: it does not count as caught up.
    script (setupFixture setup) [(Bard, answering (Aeson.object ["summary" Aeson..= ("Farewell was accepted." :: T.Text), "sections" Aeson..= ([] :: [Aeson.Value])]))]
    focused <- orville setup (askBriefing human (OneProject project) "What happened to Farewell?") >>= either (assertFailure . T.unpack) pure
    untilWithin 60 "the focused briefing to be written" ((== Just BriefingComplete) . fmap (briefingState . DB.entity) <$> orville setup (O.findEntity DB.briefingTable focused))
    refused <- orville setup (acknowledgeBriefing human (OneProject project) focused)
    assertBool "a focused briefing is not a catch-up" (either ("focused" `T.isInfixOf`) (const False) refused)
    assertEqual "the checkpoint stays at the catch-up's boundary" boundary . bardCheckpoint =<< orville setup (loadBard human project)

{- | Each project's work goes to the account its activities are configured
with, through that account's own runtime: a Codex account's invocations are
recorded as Codex's, on its runtime, with Codex's model. While the main
account rests after a limit, a run configured with it waits, saying why, and
another project on another account goes on meanwhile; a project that named a
subscription fallback is sent there, and says so. Changing the waiting run's
Engineer to another account changes only its future runs: the run keeps its
account and goes on there once it is released. A disconnected account's work
waits; nothing is moved to another account.
-}
accountsApart :: Assertion
accountsApart =
  withEngine $ \setup -> do
    (resting, _) <- readyProject setup "Resting"
    (onCodex, _) <- readyProject setup "On Codex"
    (falling, _) <- readyProject setup "Falling back"
    restingUnit <- addUnit setup resting "Waits"
    codexUnit <- addUnit setup onCodex "Goes on"
    fallingUnit <- addUnit setup falling "Goes elsewhere"
    second <- orville setup (addAccount "second" "Second Claude" ClaudeCode Subscription) >>= either (assertFailure . T.unpack) pure
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    -- New accounts send nothing until a check has confirmed their sign-in (B1): both were.
    for_ [second, codex] $ \a -> orville setup (settleSignIn a Nothing True)
    mainId <- orville setup mainAccount >>= maybe (assertFailure "no main account") (pure . DB.entityKey)
    let
      everyRole account fallback = fmap (\role -> S.RoleOverride role Nothing Nothing (Just account) Nothing fallback) [Planner, Implementer, Reviewer]
      work = [(Planner, simpleContract "done" "test -f done.txt" "tests/done.sh" ["done.txt"]), (Implementer, candidate [("done.txt", "done")]), (Reviewer, accept)]
      invocationsOf r = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun r)))
    orville setup (configureEngineer onCodex (Just (everyRole codex Nothing)) Nothing)
    orville setup (configureEngineer falling (Just (everyRole mainId (Just (S.FallbackTo second)))) Nothing)
    now <- Time.getCurrentTime
    orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Just (Time.addUTCTime 3600 now), S.accountStrikes = 1}))
    script (setupFixture setup) (work <> work)
    restingRun <- started setup resting restingUnit
    codexRun <- started setup onCodex codexUnit
    until' "the run on the resting account to say why it waits" (("reached a limit; it is asked again" `T.isInfixOf`) . E.runWaiting <$> runOf setup restingRun)
    void (reaches setup codexRun Accepted)
    onCodexCalls <- invocationsOf codexRun
    assertEqual "the Codex project's three activities were invoked" 3 (L.length onCodexCalls)
    for_ onCodexCalls $ \i -> do
      assertEqual "recorded on the Codex account" (Just codex) (E.invocationAccount i)
      assertEqual "through its own runtime" (Just "codex") (E.invocationRuntime i)
      assertEqual "as Codex" Codex (E.invocationProvider i)
      assertEqual "with Codex's own model" "gpt-6.3-astra" (modelText (E.invocationModel i))
    fallingRun <- started setup falling fallingUnit
    void (reaches setup fallingRun Accepted)
    fallingCalls <- invocationsOf fallingRun
    assertEqual "the fallback project's three activities were invoked" 3 (L.length fallingCalls)
    for_ fallingCalls $ \i -> do
      assertEqual "sent on the fallback account" (Just second) (E.invocationAccount i)
      assertEqual "through the fallback's runtime" (Just "second") (E.invocationRuntime i)
      assertBool "and says why" ("Sent on the fallback account Second Claude because" `T.isInfixOf` E.invocationDetail i)
    assertEqual "nothing was sent for the resting account's run" 0 . L.length =<< invocationsOf restingRun
    -- The waiting run's Engineer moved to another account: the run keeps the account it was started with.
    orville setup (configureEngineer resting (Just (everyRole second Nothing)) Nothing)
    threadDelay 3000000
    assertEqual "a settings edit does not move a waiting run" 0 . L.length =<< invocationsOf restingRun
    orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Nothing, S.accountStrikes = 0}))
    script (setupFixture setup) work
    void (reaches setup restingRun Accepted)
    restingCalls <- invocationsOf restingRun
    assertEqual "released, its three activities were invoked" 3 (L.length restingCalls)
    assertBool "each on the account it was started with" (L.all ((== Just mainId) . E.invocationAccount) restingCalls)
    -- A run already started on an account that is then disconnected waits; nothing is sent, and none is moved elsewhere.
    resting' <- Time.getCurrentTime
    orville setup (saveAccountOf codex (\a -> a {S.accountCooldownUntil = Just (Time.addUTCTime 3600 resting'), S.accountStrikes = 1}))
    later <- addUnit setup onCodex "Before the disconnection"
    laterRun <- started setup onCodex later
    until' "the run to wait for the Codex account's rest" (("reached a limit; it is asked again" `T.isInfixOf`) . E.runWaiting <$> runOf setup laterRun)
    orville setup (disconnectAccount codex)
    until' "the run to say its account is not connected" (("Work Codex is not connected" `T.isInfixOf`) . E.runWaiting <$> runOf setup laterRun)
    o <- owner setup
    let
      inbox = orville setup (loadInbox (DB.entityKey (ownerWorkspace o)) (DB.entityKey (ownerHuman o)))
      kindOf = noticeKind . DB.entity . entryNotice
      warningsFor r entries = [e | e <- entries, kindOf e == NoticeProvider, noticeRun (DB.entity (entryNotice e)) == Just r]
    until' "the disconnection to be a provider warning" (not . L.null . warningsFor laterRun <$> inbox)
    threadDelay 3000000
    assertEqual "nothing was sent for it" 0 . L.length =<< invocationsOf laterRun
    entries <- inbox
    assertEqual "a warning, recorded once, never a question to answer" [False] (fmap entryOpen (warningsFor laterRun entries))
    assertEqual "a rest after a limit passes by itself: no warning" 0 (L.length (warningsFor restingRun entries))
    assertBool "routine progress waits for the briefing by default" (NoticeProgress `L.notElem` fmap kindOf entries)
    orville setup (saveNotifications o ProgressInInbox "" "" "")
    shown <- inbox
    assertBool
      "asked for, routine progress is in the Inbox: each run's start"
      (L.all (\r -> L.any (\e -> kindOf e == NoticeProgress && noticeRun (DB.entity (entryNotice e)) == Just r) shown) [restingRun, codexRun, fallingRun, laterRun])
    orville setup (requestStop laterRun)
    void (reaches setup laterRun Stopped)
    -- New work for that account is not started: the reason is given at once.
    afterwards <- addUnit setup onCodex "After the disconnection"
    toTopOfReady setup afterwards
    start setup onCodex afterwards >>= \refused -> case refused of
      Left reason -> assertBool ("a start on a disconnected account is refused, naming it: " <> T.unpack reason) ("Work Codex is not connected" `T.isInfixOf` reason)
      Right _ -> assertFailure "a run started on a disconnected account"

{- | Metered spending needs the person's authority: a metered Codex account
cannot be added (its cost could not be bounded); a metered Claude account
sends nothing until its daily spending limit is set; every invocation sent on
it carries its spending bound; what the CLI said it cost counts against the
day's limit with what is reserved, and a call that would pass it waits; once
an invocation's cost is unknown nothing more is sent until the person
authorizes spending again. Nothing is moved to a subscription account.
-}
meteredAuthority :: Assertion
meteredAuthority =
  withEngine $ \setup -> do
    refused <- orville setup (addAccount "codexapi" "Codex API" Codex Metered)
    assertBool "metered Codex is refused" (either ("Metered Codex is not supported" `T.isInfixOf`) (const False) refused)
    console <- orville setup (addAccount "console" "Console" ClaudeCode Metered) >>= either (assertFailure . T.unpack) pure
    -- Its Console sign-in was confirmed by a check (B1).
    orville setup (settleSignIn console Nothing True)
    (project, _) <- readyProject setup "Metered"
    unit <- addUnit setup project "Paid"
    orville setup (configureEngineer project (Just (fmap (\role -> S.RoleOverride role Nothing Nothing (Just console) Nothing Nothing) [Planner, Implementer, Reviewer])) Nothing)
    let
      costing micros step directory cancel = (\r -> r {M.roleCostMicros = micros}) <$> step directory cancel
      invocations = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationAccountField (Just console)) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))
      waitsSaying text r = until' ("the run to wait: " <> T.unpack text) ((text `T.isInfixOf`) . E.runWaiting <$> runOf setup r)
    script
      (setupFixture setup)
      [ (Planner, costing (Just 650000) (simpleContract "paid" "test -f paid.txt" "tests/paid.sh" ["paid.txt"]))
      , (Implementer, costing Nothing (candidate [("paid.txt", "paid")]))
      , (Reviewer, costing (Just 50000) accept)
      ]
    r <- started setup project unit
    waitsSaying "has no daily spending limit, so nothing is sent on it" r
    assertEqual "nothing is sent without a limit" 0 . L.length =<< invocations
    {- A daily limit of 1.00 dollar, at most 0.70 dollar an invocation: the
    Planner's 0.65 is within its bound (a cost above it is an overrun,
    'costOverrunHeld'), and the next invocation's 0.70 would pass the limit. -}
    orville setup (saveAccountOf console (\a -> a {S.accountSpendLimitMicros = Just 1000000, S.accountInvocationCapMicros = Just 700000}))
    waitsSaying "daily spending limit is spent or reserved by its invocations running now ($0.65 of $1.00" r
    planned <- invocations
    assertEqual "the Planner was sent, bounded, and its cost recorded" [(Planner, Just 700000, Just 650000)] (fmap (\i -> (E.invocationRole i, E.invocationBudgetMicros i, E.invocationCostMicros i)) planned)
    orville setup (saveAccountOf console (\a -> a {S.accountSpendLimitMicros = Just 2000000}))
    waitsSaying "cost is unknown, so what remains of its spending limit cannot be established" r
    implemented <- invocations
    assertEqual "the Implementer was sent; what it cost is unknown, never zero" [(Implementer, Just 700000, Nothing)] [(E.invocationRole i, E.invocationBudgetMicros i, E.invocationCostMicros i) | i <- implemented, E.invocationRole i == Implementer]
    threadDelay 3000000
    assertEqual "nothing more is sent while a cost is unknown" 2 . L.length =<< invocations
    -- The person authorizes spending again (Settings' Start counting again from now).
    now <- Time.getCurrentTime
    orville setup (saveAccountOf console (\a -> a {S.accountAllowanceSince = now}))
    void (reaches setup r Accepted)
    everything <- invocations
    assertEqual "every activity was sent on the metered account it was configured with" [Planner, Implementer, Reviewer] (fmap E.invocationRole everything)
    assertBool "each with its bound" (L.all ((== Just 700000) . E.invocationBudgetMicros) everything)
    others <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (DB.invocationOfRun r)))
    assertEqual "none of the run's invocations went to another account" 3 (L.length others)

{- | An account's sign-in is authority, confirmed before anything is sent: a
new account sends nothing until a check confirms the method it is authorized
for (a check that does not confirm it keeps it held); a CLI found signed in
with another method (the invoker refuses the run before it starts) holds the
account for a person again; and a person's sign-in, code or sign-out is
refused while an invocation on the account may still run, and once nothing
runs it holds the account until a check confirms the sign-in again.
-}
signInAuthority :: Assertion
signInAuthority =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Signing in"
    unit <- addUnit setup project "Authorized"
    second <- orville setup (addAccount "second" "Second Claude" ClaudeCode Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (configureEngineer project (Just (fmap (\role -> S.RoleOverride role Nothing Nothing (Just second) Nothing Nothing) [Planner, Implementer, Reviewer])) Nothing)
    let
      gate = (>>= S.accountSignInNeeded . DB.entity) <$> orville setup (accountOf second)
      sent = L.length <$> promptsTo (setupFixture setup) Planner
    script (setupFixture setup) [(Planner, providerFailure "The provider refused the request: sign-in: the CLI is signed in with console, not the account's subscription sign-in, so it is treated as not logged in")]
    r <- started setup project unit
    until' "the run on the new account to wait for its sign-in" (("sign-in has expired or is not confirmed" `T.isInfixOf`) . E.runWaiting <$> runOf setup r)
    threadDelay 3000000
    assertEqual "nothing is sent on an account whose sign-in was never confirmed" 0 =<< sent
    orville setup (settleSignIn second Nothing False)
    threadDelay 3000000
    assertEqual "a check that does not confirm it keeps it held" 0 =<< sent
    assertBool "its gate stays" . isJust =<< gate
    orville setup (settleSignIn second Nothing True)
    until' "the Planner to be asked once the sign-in is confirmed" ((== 1) <$> sent)
    until' "another method found by the invoker to hold the account again" (isJust <$> gate)
    until' "the run to wait for a person again" (("sign-in has expired or is not confirmed" `T.isInfixOf`) . E.runWaiting <$> runOf setup r)
    threadDelay 3000000
    assertEqual "nothing more is sent" 1 =<< sent
    -- An invocation running on the account: its credentials are not changed under it.
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    orville setup (settleSignIn second Nothing True)
    until' "the Planner to be asked again" (readIORef planning)
    launched <- newIORef (0 :: Int)
    let
      begin = do
        begun <- orville setup (beginAuthChange second "signin-direct")
        case begun of
          Left problem -> pure (Left problem)
          Right () -> orville setup (publishAuthChange second "signin-direct" (const (Right () <$ atomicModifyIORef' launched (\n -> (n + 1, ())))))
    changing <- begin
    assertBool ("a sign-in change is refused while it runs: " <> show changing) (either ("Work is running on the account Second Claude" `T.isInfixOf`) (const False) changing)
    assertBool "and the account is not held by the refused change" . isNothing =<< gate
    assertEqual "nothing was handed to the provider" 0 =<< readIORef launched
    orville setup (requestStop r)
    void (reaches setup r Stopped)
    assertEqual "once nothing runs, the change may begin" (Right ()) =<< begin
    assertBool "and the account is held until a check confirms its sign-in" . isJust =<< gate
    assertEqual "it was handed over once" 1 =<< readIORef launched

-- | A Bard answer of the briefing's shape.
briefed :: T.Text -> Aeson.Value
briefed summary =
  Aeson.object ["summary" Aeson..= summary, "sections" Aeson..= ([] :: [Aeson.Value])]

-- | The state of a briefing now.
briefingNow :: Setup -> BriefingId -> IO (Maybe Briefing)
briefingNow setup key =
  fmap DB.entity <$> orville setup (O.findEntity DB.briefingTable key)

{- | What the Bard is given is chosen to fit, never cut after: with more long
events than fit, whole events are given up to a point, the briefing covers
the project only up to there and says what it left out, and a check-in leaves
the rest outstanding. An event whose transaction commits after the boundary
was read is not covered, and stays outstanding too. Two first check-ins at
once leave one checkpoint, at the further boundary. A failed or cancelled
briefing is never a check-in. A briefing of all projects covers each project
to its own boundary, and its check-in moves each one's checkpoint to it and
no other. What the Bard is given names its sources by their Lockstep pages:
the run behind a result, the checks Lockstep ran for it, the approved
documents and decisions.
-}
bardBoundaries :: Assertion
bardBoundaries =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Long story"
    (other, _) <- readyProject setup "Short story"
    unit <- addUnit setup other "Greeting"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello" "tests/greeting.sh" ["hello.txt"])
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    run <- started setup other unit
    void (reaches setup run Accepted)
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
      fixture = setupFixture setup
      ask scope = orville setup (askBriefing human scope T.empty) >>= either (assertFailure . ("refused: " <>) . T.unpack) pure
      complete key = untilWithin 60 "the briefing to be complete" ((== Just BriefingComplete) . fmap briefingState <$> briefingNow setup key)
      now key = briefingNow setup key >>= maybe (assertFailure "the briefing is gone") pure
      checkpointsOf p = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.checkpointTable (O.where_ (O.andExpr (O.fieldEquals DB.checkpointHumanField human) (O.fieldEquals DB.checkpointProjectField p))))
      longText n = T.pack ("Event " <> show (n :: Int) <> ": ") <> T.replicate 1990 "x"
    -- 50 events of 2,000 characters: more than one briefing's 60,000, and more than what remains fits in half of one.
    for_ [1 .. 50] $ \n -> orville setup (recordEvent project PersonDecided Nothing Nothing (longText n))
    boundary <- orville setup currentBoundary
    script fixture [(Bard, answering (briefed "A long story, in part."))]
    long <- ask (OneProject project)
    complete long
    b <- now long
    assertBool ("what the Bard was given fits: " <> show (T.length (briefingSources b))) (T.length (briefingSources b) <= sourceLimit)
    assertBool "only part of it was covered" (briefingTo b < boundary && briefingTo b > 0)
    given <- orville setup (eventsBetween project 0 boundary)
    let
      (inside, outside) = L.partition ((<= briefingTo b) . eventSequence) given
    assertBool "every event covered was given whole" (L.all ((`T.isInfixOf` briefingSources b) . eventText) inside)
    assertBool "no event past the cover was given" (not (L.any ((`T.isInfixOf` briefingSources b) . eventText) outside))
    assertBool ("what was left out is said: " <> show (briefingOmitted b)) (maybe False ("stay outstanding" `T.isInfixOf`) (briefingOmitted b))
    assertBool "and the Bard is told" ("Not included in this capture" `T.isInfixOf` briefingSources b)
    -- Failed and cancelled briefings are no check-in.
    let
      ended state = O.insertAndReturnEntity DB.briefingTable b {briefingState = state, briefingTo = boundary, briefingOutput = Nothing}
    failed <- DB.entityKey <$> orville setup (ended BriefingFailed)
    cancelled <- DB.entityKey <$> orville setup (ended BriefingCancelled)
    for_ [failed, cancelled] $ \key ->
      assertBool "an incomplete briefing is refused" . either ("Only a complete" `T.isInfixOf`) (const False) =<< orville setup (acknowledgeBriefing human (OneProject project) key)
    assertEqual "nothing was checked in" [] . fmap checkpointSequence =<< checkpointsOf project
    -- Two first check-ins at once (a second briefing, after the first): one checkpoint, at the further boundary.
    script fixture [(Bard, answering (briefed "The rest."))]
    rest <- orville setup (askBriefing human (OneProject project) T.empty)
    assertBool "while the first is complete another may be asked for" (isRight rest)
    restKey <- either (assertFailure . T.unpack) pure rest
    complete restKey
    restTo <- briefingTo <$> now restKey
    assertEqual "the second, from the same checkpoint, covers no more than fits either" (briefingTo b) restTo
    holdingLock setup (void (O.findFirstEntityBy DB.humanTable (O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) human) <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)))) $ \letGo ->
      withAsync (orville setup (acknowledgeBriefing human (OneProject project) long)) $ \one ->
        withAsync (orville setup (acknowledgeBriefing human (OneProject project) restKey)) $ \two -> do
          {- Both queue behind the held lock (a moment, not a poll: the
          service's pool, two connections a stripe, is the holder's and
          theirs, and a poll would wait for one of them). -}
          threadDelay 3000000
          letGo
          assertEqual "both check-ins succeed" (Right (), Right ()) =<< ((,) <$> wait one <*> wait two)
    assertEqual "one checkpoint, at the cover" [briefingTo b] . fmap checkpointSequence =<< checkpointsOf project
    outstandingNow <- bardSince <$> orville setup (loadBard human project)
    assertEqual "what was left out is still outstanding" (fmap eventSequence outside) (fmap eventSequence outstandingNow)
    -- A late commit: an event numbered before the boundary is read, committed after, is not covered.
    late <-
      holdingLock setup (recordEvent other PersonDecided Nothing Nothing "Committed late.") $ \letGo -> do
        script fixture [(Bard, answering (briefed "Everything, in part."))]
        key <- ask (AllProjects (DB.entityKey (ownerWorkspace o)))
        letGo
        pure key
    complete late
    all' <- now late
    assertEqual "a briefing of all projects is about no one project" Nothing (briefingProject all')
    assertBool "the late event was not given" (not ("Committed late." `T.isInfixOf` briefingSources all'))
    covers <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.briefingCoverTable (O.where_ (O.fieldEquals DB.coverBriefingField late)))
    let
      coverOf p = L.find ((== p) . coverProject) covers
    lateSequence <- maybe (assertFailure "the late event is not recorded") (pure . eventSequence) . L.find (("Committed late." ==) . eventText) =<< orville setup (eventsBetween other 0 maxBound)
    assertBool "each project is covered" (isJust (coverOf project) && isJust (coverOf other))
    assertBool "the other project, to before the late event" (maybe False ((< lateSequence) . coverTo) (coverOf other))
    assertBool "the long project, from its own checkpoint and still only in part" (maybe False (\c -> coverFrom c == briefingTo b && coverTo c < boundary) (coverOf project))
    -- Sources: the run behind the result, its checks, the documents, each with its page.
    let
      sources = briefingSources all'
    assertBool "the run's page" (("/projects/" <> identityText other <> "/runs/" <> identityText run) `T.isInfixOf` sources)
    assertBool "the checks Lockstep ran" ("  - check " `T.isInfixOf` sources)
    assertBool "the approved documents and decisions, with where they are" (L.all (`T.isInfixOf` sources) ["## Approved requirements", "## Approved implementation plan", "## Agreed decisions", "/documents"])
    -- Its check-in moves each project to its own cover, and no further.
    assertEqual "checked in" (Right ()) =<< orville setup (acknowledgeBriefing human (AllProjects (DB.entityKey (ownerWorkspace o))) late)
    assertEqual "the long project, to its cover" (fmap coverTo (maybeToList (coverOf project))) . fmap checkpointSequence =<< checkpointsOf project
    assertEqual "the other, to its own" (fmap coverTo (maybeToList (coverOf other))) . fmap checkpointSequence =<< checkpointsOf other
    assertBool "the late event is still outstanding" . L.elem lateSequence . fmap eventSequence . bardSince =<< orville setup (loadBard human other)
    assertBool "a project's briefing is not checked in as all projects'" . isLeft =<< orville setup (acknowledgeBriefing human (AllProjects (DB.entityKey (ownerWorkspace o))) long)
    {- R5 review 2: a complete catch-up saved before covers were kept (its
    source cut after its boundary was chosen) has no cover rows. Its
    boundary, past what fitted, proves nothing: it stays readable, says so,
    and is never checked in; no checkpoint moves. -}
    before <- fmap checkpointSequence <$> checkpointsOf project
    legacy <- DB.entityKey <$> orville setup (O.insertAndReturnEntity DB.briefingTable b {briefingTo = boundary, briefingOmitted = Nothing})
    assertEqual "a legacy briefing is not checked in" (Left legacyRefusal) =<< orville setup (acknowledgeBriefing human (OneProject project) legacy)
    assertEqual "no checkpoint moved" before . fmap checkpointSequence =<< checkpointsOf project
    entity <- orville setup (briefingOf human (OneProject project) legacy) >>= maybe (assertFailure "the legacy briefing is not readable") pure
    shown <- orville setup (briefingCovers human entity)
    assertEqual "it is shown with its recorded boundary, unconfirmed" [(project, boundary, False)] (fmap (\c -> (coveredProject c, coveredTo c, coveredProven c)) shown)
    assertEqual "and still holds its text" (Just (briefingOutput b)) . fmap briefingOutput =<< briefingNow setup legacy

{- | The Bard shares every other activity's admission and settlement: while a
folder change is being published (its lock held), a briefing is not admitted;
once its invocation is admitted the worker's idle loop never settles it from
under the worker, however long it waits there; and on an account with 10,000
tokens left of its allowance, a briefing that reports 100,000 is cancelled at
what it reserved, its answer unused and its whole reported usage recorded.
-}
bardShared :: Assertion
bardShared =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Briefed"
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
      fixture = setupFixture setup
      bardCalls = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals E.roleField Bard) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))
      ask = orville setup (askBriefing human (OneProject project) T.empty) >>= either (assertFailure . T.unpack) pure
      reachesState wanted key = untilWithin 60 "the briefing to reach its state" ((== wanted) . fmap briefingState <$> briefingNow setup key)
    script fixture [(Bard, answering (briefed "First."))]
    first <- holdingLock setup lockFolders $ \letGo -> do
      key <- ask
      threadDelay 5000000
      assertEqual "nothing is admitted while a folder change is being published" 0 . L.length =<< bardCalls
      letGo
      pure key
    reachesState (Just BriefingComplete) first
    -- Held just after its admission: the idle loop's look never settles what its worker owns.
    holdAt fixture M.BardAdmitted
    script fixture [(Bard, answering (briefed "Second."))]
    second <- ask
    until' "the Bard's worker to be held after admission" (readIORef (fixtureHeld fixture))
    threadDelay 6000000
    calls <- bardCalls
    assertBool "its invocation is still running, untouched" (fmap E.invocationState calls == [E.InvocationSettled, E.InvocationRunning])
    ended <- readIORef (fixtureEnded fixture)
    assertBool "nothing asked for it to be ended" (L.all ((`L.notElem` ended) . E.invocationExchange) (L.drop 1 calls))
    releaseHold fixture
    reachesState (Just BriefingComplete) second
    -- 10,000 tokens left of the account's allowance: a briefing reporting 100,000 is stopped at what it reserved.
    used <- orville setup (mainAccount >>= maybe (pure 0) (fmap useKnown . accountUse))
    orville setup (saveAccount (\a -> a {S.accountAllowance = Just (fromIntegral used + 10000)}))
    script fixture [(Bard, answeringCostly 100000 (briefed "Too long."))]
    third <- ask
    reachesState (Just BriefingFailed) third
    costly <- L.reverse <$> bardCalls
    case costly of
      i : _ -> do
        assertEqual "it reserved what was left" 10000 (E.invocationReserved i)
        assertEqual "past its reservation" E.OutcomeOverLimit (E.invocationOutcome i)
        assertEqual "what it reported is recorded, overshoot and all" (Just 100000) (usageTotal <$> E.invocationUsage i)
        assertBool ("and says so: " <> T.unpack (E.invocationDetail i)) ("than the 10000 it reserved" `T.isInfixOf` E.invocationDetail i)
      [] -> assertFailure "no Bard invocation"
    assertBool "its answer is not used" . maybe False (isNothing . briefingOutput) =<< briefingNow setup third

{- | With the main account resting after a limit and the installation naming
a subscription fallback for the conversation, planning and the Bard, a reply,
a proposed plan and a briefing are each sent on the fallback, saying so. The
project's own explicit Off, then a metered fallback, then an explicit model
its account's provider does not offer, each keep the next reply waiting,
saying why (checked again at the claim, whatever was saved); with its account
released, it is sent there.
-}
fallbackEverywhere :: Assertion
fallbackEverywhere =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Falls back"
    o <- owner setup
    second <- orville setup (addAccount "second" "Second Claude" ClaudeCode Subscription) >>= either (assertFailure . T.unpack) pure
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    console <- orville setup (addAccount "console" "Console" ClaudeCode Metered) >>= either (assertFailure . T.unpack) pure
    for_ [second, codex, console] $ \a -> orville setup (settleSignIn a Nothing True)
    mainId <- orville setup mainAccount >>= maybe (assertFailure "no main account") (pure . DB.entityKey)
    let
      fixture = setupFixture setup
      human = DB.entityKey (ownerHuman o)
      falling role = S.RoleOverride role Nothing Nothing Nothing Nothing (Just (S.FallbackTo second))
      callsFor reply = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey reply)))))
      onFallback what calls = do
        assertEqual (what <> ": one call") 1 (L.length calls)
        for_ calls $ \i -> do
          assertEqual (what <> ": sent on the fallback") (Just second) (E.invocationAccount i)
          assertBool (what <> ": and says why") ("Sent on the fallback account Second Claude because" `T.isInfixOf` E.invocationDetail i)
      lastMessage = do
        ThreadView messages <- orville setup (loadThread project ProjectThread)
        maybe (assertFailure "no message") pure (listToMaybe (L.reverse messages))
      waitsSaying text = untilWithin 30 ("the reply to wait: " <> T.unpack text) ((text `T.isInfixOf`) . messageDetail . DB.entity <$> lastMessage)
      engineerSays overrides = orville setup (configureEngineer project (Just overrides) Nothing)
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingRoles = Just (fmap falling [Conversation, Planner, Bard])}
    now <- Time.getCurrentTime
    orville setup (saveAccount (\a -> a {S.accountCooldownUntil = Just (Time.addUTCTime 3600 now), S.accountStrikes = 1}))
    -- A reply.
    script fixture [(Conversation, answering (engineerAnswer "On the fallback." []))]
    _ <- talkTo setup project "send" [("body", "Where does this go?"), ("submission", "fb-1")]
    reply <- lastReply =<< replied setup project ProjectThread
    assertEqual "the reply is answered" (replyText ReplyAnswered) (stateIn reply)
    onFallback "the reply" =<< callsFor reply
    -- A proposed plan: planning work, routed as Planning is.
    approvesRequirements setup project "# Fallback\n\nIt prints its account."
    script fixture [(Conversation, answering (Aeson.object ["summary" Aeson..= ("One unit." :: T.Text), "units" Aeson..= [planUnitJson "one" "1" "Print it" []]]))]
    _ <- talkTo setup project "ask-plan" [("submission", "fb-plan")]
    plan <- lastReply =<< replied setup project ProjectThread
    assertEqual ("the plan is answered: " <> T.unpack (messageDetail (DB.entity plan))) (replyText ReplyAnswered) (stateIn plan)
    onFallback "the plan" =<< callsFor plan
    -- A briefing.
    script fixture [(Bard, answering (briefed "On the fallback too."))]
    asked <- orville setup (askBriefing human (OneProject project) T.empty) >>= either (assertFailure . T.unpack) pure
    untilWithin 60 "the briefing to be written" (maybe False ((== BriefingComplete) . briefingState) <$> briefingNow setup asked)
    briefingCalls <- fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals E.roleField Bard)))
    onFallback "the briefing" briefingCalls
    -- The project's explicit Off overrides the installation's fallback: the reply waits for its own account.
    engineerSays [S.RoleOverride Conversation Nothing Nothing Nothing Nothing (Just S.FallbackOff)]
    script fixture [(Conversation, answering (engineerAnswer "On the main account." []))]
    _ <- talkTo setup project "send" [("body", "And now?"), ("submission", "fb-2")]
    waitsSaying "reached a limit"
    -- A metered fallback is refused at the claim, whatever was saved.
    engineerSays [S.RoleOverride Conversation Nothing Nothing Nothing Nothing (Just (S.FallbackTo console))]
    waitsSaying "is metered"
    -- An explicit model its account's provider does not offer is never replaced by another.
    engineerSays [S.RoleOverride Conversation (parseModel "opus") Nothing (Just codex) Nothing (Just S.FallbackOff)]
    waitsSaying "does not offer the model opus"
    engineerSays [S.RoleOverride Conversation Nothing Nothing Nothing Nothing (Just S.FallbackOff)]
    releaseAccount setup
    final <- lastReply =<< replied setup project ProjectThread
    assertEqual "released, the reply is answered" (replyText ReplyAnswered) (stateIn final)
    calls <- callsFor final
    assertEqual "on its own account only" [Just mainId] (fmap E.invocationAccount calls)

{- | A mark or feedback sent from a page that showed another result (a run's
earlier candidate) or another change at that place is refused, and nothing is
recorded; sent from the page as it is, it is. Accepted (Done), a prepared
delivery is offered, offered again on a retry (the same bytes, counted), and
the person's word records its receipt; once a correction takes the result's
authority away, a download is refused and says why, and receipt cannot be
claimed for a delivery never offered.
-}
reviewBoundAndDelivered :: Assertion
reviewBoundAndDelivered =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Delivered"
    unit <- addUnit setup project "Greeting"
    script
      (setupFixture setup)
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello" "tests/greeting.sh" ["hello.txt"])
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    run <- started setup project unit
    accepted <- acceptedOf =<< reaches setup run Accepted
    o <- owner setup
    let
      human = DB.entityKey (ownerHuman o)
      service = setupService setup
      cookie = Just (setupCookie setup)
      loaded = orville setup (loadResult human project run) >>= maybe (assertFailure "no result") pure
    -- Its files are read once the launcher has confirmed the project's folder (two answers; acceptance does not wait for them).
    until' "the project's folder to be confirmed, so its files can be read" (either (const False) (const True) . resultChanges <$> loaded)
    result <- loaded
    changes <- either (assertFailure . T.unpack) (pure . fst) (resultChanges result)
    (index, change) <- maybe (assertFailure "hello.txt did not change") pure (L.find ((== "hello.txt") . changePath . snd) (L.zip [0 ..] changes))
    basis <- E.runBasis <$> runOf setup run
    let
      shown = Shown (commitIdText (resultOf result)) (Just (fileIdentity change))
      -- A page that showed another result of the run (its basis stands for an earlier candidate).
      earlier = shown {shownResult = commitIdText basis}
      otherChange = shown {shownFile = Just (fileIdentity change {changeNewMode = "100755"})}
      refusedSaying text = either (text `T.isInfixOf`) (const False)
      marksNow = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.reviewMarkTable mempty)
      commentsNow = fmap DB.entity <$> orville setup (O.findEntitiesBy DB.reviewCommentTable mempty)
    assertBool "a mark from an earlier result's page is refused" . refusedSaying "result changed since the page was shown" =<< orville setup (toggleMark human project result index earlier)
    assertBool "a mark of another change at that place is refused" . refusedSaying "not the one the page showed" =<< orville setup (toggleMark human project result index otherChange)
    assertBool "feedback on a line of an earlier result's page is refused" . refusedSaying "result changed" =<< orville setup (addComment human project result (CommentInput (Just index) (Just NewSide) (Just 1) "On the line." earlier))
    assertBool "general feedback from an earlier result's page is refused" . refusedSaying "result changed" =<< orville setup (addComment human project result (CommentInput Nothing Nothing Nothing "In general." earlier))
    assertEqual "nothing was recorded" (0, 0) =<< ((,) . L.length <$> marksNow <*> (L.length <$> commentsNow))
    assertEqual "a mark from the page as it is" (Right ()) =<< orville setup (toggleMark human project result index shown)
    assertEqual "feedback from the page as it is" (Right ()) =<< orville setup (addComment human project result (CommentInput (Just index) (Just NewSide) (Just 1) "On the line." shown))
    recorded <- marksNow
    assertEqual "the mark keeps the change's identity" [Just (fileIdentity change)] (fmap markIdentity recorded)
    assertEqual "the feedback is on this exact result" [resultOf result] . fmap commentResult =<< commentsNow
    after <- loaded
    assertEqual "reviewed here" MarkedHere (markState (resultOf after) change (resultMarks after))
    -- Delivery.
    assertEqual "accepted by the person" (Right ()) =<< accepts setup unit (Decided run accepted)
    prepared <- post service cookie (projectPath project <> "/runs/" <> T.unpack (identityText run) <> "/deliveries") [("delivery_kind", "source"), ("result", T.unpack (commitIdText accepted))]
    assertEqual "the delivery is prepared" 303 (replyStatus prepared)
    deliveryOf <- orville setup (O.findEntitiesBy DB.deliveryTable mempty) >>= maybe (assertFailure "no delivery") pure . listToMaybe
    let
      key = DB.entityKey deliveryOf
      path = projectPath project <> "/deliveries/" <> T.unpack (identityText key)
      now' = orville setup (O.findEntity DB.deliveryTable key) >>= maybe (assertFailure "the delivery is gone") (pure . DB.entity)
    early <- post service cookie path []
    assertEqual "receipt cannot be claimed before an offer" 409 (replyStatus early)
    first' <- get service cookie path
    assertEqual "offered" 200 (replyStatus first')
    retried <- get service cookie path
    assertEqual "offered again on a retry" 200 (replyStatus retried)
    d <- now'
    assertEqual "two offers of the same bytes, nothing received yet" (Just 2, Nothing, True) (deliveryOffers d, deliveryReceivedAt d, isJust (deliverySha256 d))
    received <- post service cookie path []
    assertEqual "the person's word" 303 (replyStatus received)
    assertBool "receipt recorded" . isJust . deliveryReceivedAt =<< now'
    {- A correction commits while a download is between making its bytes and
    recording the offer (it passed the first check, the correction not yet
    committed, and waits for the project's lock): the offer is refused. -}
    refused <-
      holdingLock setup (void (correctWork human unit (Decided run accepted) "Say hello louder.")) $ \letGo ->
        withAsync (get service cookie path) $ \download -> do
          until' "the download to wait for the project's lock" ((> 0) <$> lockWaiters setup)
          letGo
          wait download
    assertEqual "no longer offered" 409 (replyStatus refused)
    afterCorrection <- now'
    -- Refused at the offer itself, under the lock (the first check had passed).
    assertBool ("and says why: " <> show (deliveryFailure afterCorrection)) (maybe False ("was not offered" `T.isInfixOf`) (deliveryFailure afterCorrection))
    assertBool "the Work Unit is no longer Done" . (/= Done) =<< columnOf setup unit
    again <- get service cookie path
    assertEqual "nor on a retry" 409 (replyStatus again)
    assertEqual "its earlier offers stay recorded" (Just 2) (deliveryOffers afterCorrection)

-- | Codex's events, read by the provider's own parser as if Codex printed them and exited.
codexSaid :: [Aeson.Value] -> Step
codexSaid events _ _ =
  let
    said = streamFrom Codex [o | Aeson.Object o <- events]
  in
    pure (M.RoleResult (M.endingOf (EndedExited 0) said) (streamUsage said) (streamActivity said) (streamCostMicros said))

{- | A Codex answer whose usage report is missing or malformed is never
taken as complete: a completed turn with no usage leaves the usage unknown,
the answer unused and the account waiting (its allowance cannot be
established) until a person renews it, while work on another account goes
on; a valid turn beside a malformed one counts as a lower bound only.
-}
codexUsageHonest :: Assertion
codexUsageHonest =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Codex briefed"
    (elsewhere, _) <- readyProject setup "Elsewhere"
    unit <- addUnit setup elsewhere "Goes on"
    o <- owner setup
    codex <- orville setup (addAccount "codex" "Work Codex" Codex Subscription) >>= either (assertFailure . T.unpack) pure
    orville setup (settleSignIn codex Nothing True)
    orville setup (saveAccountOf codex (\a -> a {S.accountAllowance = Just 1000000}))
    orville setup (configureEngineer project (Just [S.RoleOverride Bard Nothing Nothing (Just codex) Nothing Nothing]) Nothing)
    let
      human = DB.entityKey (ownerHuman o)
      fixture = setupFixture setup
      answer = Aeson.object ["type" Aeson..= ("item.completed" :: T.Text), "item" Aeson..= Aeson.object ["type" Aeson..= ("agent_message" :: T.Text), "text" Aeson..= ("{\"summary\":\"Done.\",\"sections\":[]}" :: T.Text)]]
      turn :: Maybe Aeson.Value -> Aeson.Value
      turn usage' = Aeson.object (("type" Aeson..= ("turn.completed" :: T.Text)) : ["usage" Aeson..= u | Just u <- [usage']])
      counts input output cached = Just (Aeson.object ["input_tokens" Aeson..= (input :: Int), "output_tokens" Aeson..= (output :: Int), "cached_input_tokens" Aeson..= (cached :: Int)])
      ask = orville setup (askBriefing human (OneProject project) T.empty) >>= either (assertFailure . T.unpack) pure
      lastBard = listToMaybe . L.reverse . fmap DB.entity <$> orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals E.roleField Bard) <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)))
      failedSaying text key = untilWithin 60 ("the briefing to fail: " <> T.unpack text) (maybe False (\b -> briefingState b == BriefingFailed && text `T.isInfixOf` briefingDetail b) <$> briefingNow setup key)
    script fixture [(Bard, codexSaid [answer, turn Nothing])]
    first <- ask
    failedSaying "did not report the briefing's whole usage" first
    assertBool "no briefing was published from it" . maybe False (isNothing . briefingOutput) =<< briefingNow setup first
    lastBard >>= \i -> assertEqual "its usage is recorded as unknown, never as zero" (Just (Just E.UsageNone, Nothing)) (fmap (\x -> (E.invocationReported x, usageTotal <$> E.invocationUsage x)) i)
    -- The account waits for a person; another account's work goes on meanwhile.
    script fixture [(Bard, answering (briefed "After the renewal."))]
    second <- ask
    untilWithin 30 "the next briefing to wait for the unknown usage" (maybe False (("some of the account's usage is unknown" `T.isInfixOf`) . briefingDetail) <$> briefingNow setup second)
    script (setupFixture setup) [(Planner, simpleContract "on" "test -f on.txt" "tests/on.sh" ["on.txt"]), (Implementer, candidate [("on.txt", "on")]), (Reviewer, accept)]
    run <- started setup elsewhere unit
    void (reaches setup run Accepted)
    assertEqual "the briefing still waits" (Just BriefingQueued) . fmap briefingState =<< briefingNow setup second
    now <- Time.getCurrentTime
    orville setup (saveAccountOf codex (\a -> a {S.accountAllowanceSince = now}))
    untilWithin 60 "the briefing to be written once the person renewed the allowance" (maybe False ((== BriefingComplete) . briefingState) <$> briefingNow setup second)
    -- One valid turn beside a malformed one: what the valid one reported is at least what was used.
    script fixture [(Bard, codexSaid [answer, turn (counts 100 10 20), turn (counts 50 (-1) 0)])]
    third <- ask
    failedSaying "did not report the briefing's whole usage" third
    lastBard >>= \i -> assertEqual "the valid report is kept as a lower bound" (Just (Just E.UsagePartial, Just 110)) (fmap (\x -> (E.invocationReported x, usageTotal <$> E.invocationUsage x)) i)
