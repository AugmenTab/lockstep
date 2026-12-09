{-# LANGUAGE OverloadedStrings #-}

{- | The Supervisor end to end, against the real service, database and Git,
and the real guest executor on local directories ("Lockstep.Support.Engine");
only the roles' answers are scripted.
-}
module Lockstep.EngineTest
  ( tests
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.IORef (newIORef, readIORef)
import Data.List qualified as L
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (createDirectory, doesFileExist)
import System.IO (FilePath)
import System.IO.Temp (withSystemTempDirectory)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertEqual, assertFailure, testCase)
import Text.Show (show)

import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Engine (acceptWork, effectiveSetting, requestStop, resumeRun, saveSetting, startRun)
import Lockstep.Kernel.Engineering (Role (..), Stage (..), stageText)
import Lockstep.Kernel.GitBasis (commitIdText)
import Lockstep.Kernel.Identity (ProjectId, RunId, WorkUnitId, identityText)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Projects (ProjectView (..))
import Lockstep.Session (Owner (..), findOwner)
import Lockstep.Support.Engine
  ( Fixture (..)
  , Step
  , answering
  , answeringCostly
  , contractJson
  , fixtureMachinery
  , implementerJson
  , newFixture
  , promptsTo
  , providerFailure
  , reviewJson
  , script
  , unreadableAnswer
  , waitingForCancel
  , writing
  )
import Lockstep.Support.Project (createProject, loadView, projectPath, unitNamed, waitForSetup)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, get, git, openSession, post, withServiceUsing)

tests :: TestTree
tests =
  testGroup
    "Supervisor (engine)"
    [ testCase "two Work Units are engineered in turn, each on the last accepted result, and the owner's checkout is never touched" twoUnits
    , testCase "failed checks, a changed protected test, a review asking for changes and unreadable answers are retried with their feedback; exhausted attempts ask a person, who resumes" retries
    , testCase "a Contract defect is answered by a revision that must keep every obligation" contractDefect
    , testCase "generated files are listed, never committed, and the artifact is kept" generatedFiles
    , testCase "Stop cancels the running invocation; nothing is accepted and the Work Unit is Ready again" stopRun
    , testCase "only the project's first eligible Ready Work Unit starts, one run at a time" startRules
    , testCase "a provider failure and the token allowance ask a person" attention
    , testCase "after a restart an interrupted run waits for a person and resumes; an interrupted acceptance is finished from the branch" recovery
    , testCase "through the pages: Start, the live run, Pause and the answer that resumes it, the evidence, the artifact, correcting and accepting" throughThePages
    , testCase "an adopted repository is only read until its owner allows writes; then only Lockstep's branch changes, and revoking stops the Engineer again" adoptedWrites
    ]

-- Harness ----------------------------------------------------------------------------------

data Setup
  = Setup
  { setupService :: Service
  , setupFixture :: Fixture
  , setupCookie :: BS.ByteString
  }

withEngine :: (Setup -> Assertion) -> Assertion
withEngine action =
  withSystemTempDirectory "lockstep-vms" $ \root -> do
    fixture <- newFixture root
    withServiceUsing (const (pure (fixtureMachinery fixture))) $ \service -> do
      cookie <- openSession service
      action (Setup service fixture cookie)

-- | A new project with a ready repository, and its folder.
readyProject :: Setup -> String -> IO (ProjectId, FilePath)
readyProject setup name = do
  let
    service = setupService setup
    location = serviceHome service <> "/" <> name
  project <- createProject service (setupCookie setup) [("name", name), ("kind", "new"), ("repository", "create"), ("location", location)]
  state <- waitForSetup service project
  case state of
    Repository.SetupReady -> pure (project, location)
    Repository.SetupFailed reason -> assertFailure ("the repository is not ready: " <> T.unpack reason)
    Repository.AwaitingAccess -> assertFailure "the repository is still waiting"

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
    startRun (serviceState (setupService setup)) (DB.entityKey (ownerHuman o)) (DB.entityKey (ownerWorkspace o)) project unit

started :: Setup -> ProjectId -> WorkUnitId -> IO RunId
started setup project unit =
  start setup project unit >>= either (assertFailure . ("the run did not start: " <>) . T.unpack) pure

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

resume :: Setup -> RunId -> T.Text -> Assertion
resume setup key answer = do
  o <- owner setup
  result <- orville setup (resumeRun (serviceState (setupService setup)) (DB.entityKey (ownerWorkspace o)) key answer)
  either (assertFailure . ("the run did not resume: " <>) . T.unpack) pure result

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
        | ended -> assertFailure ("the run reached " <> T.unpack (stageText now) <> " instead of " <> T.unpack (stageText stage) <> ": " <> T.unpack (E.runMessage run))
        | remaining <= 0 -> assertFailure ("the run is still " <> T.unpack (stageText now))
        | otherwise -> threadDelay 100000 >> go (remaining - 1)

-- | Waits (up to 10 s) for the condition.
until' :: String -> IO Bool -> Assertion
until' description check =
  go (100 :: Int)
 where
  go remaining = do
    ok <- check
    case () of
      _
        | ok -> pure ()
        | remaining <= 0 -> assertFailure ("timed out waiting for: " <> description)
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

-- | A Contract with one check (bash) and one protected test file.
simpleContract :: T.Text -> T.Text -> T.Text -> Step
simpleContract name command testFile =
  answering (contractJson [(name, command)] [(testFile, "# protected test of " <> name <> "\n")] Nothing)

candidate :: [(FilePath, T.Text)] -> Step
candidate files =
  writing files (implementerJson "candidate" "")

accept :: Step
accept =
  answering (reviewJson "accept" [])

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
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello && test -f tests/greeting.sh" "tests/greeting.sh")
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    one <- started setup project first
    accepted <- reaches setup one Accepted
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationRunField one)))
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
    -- The second unit builds on the first: its check needs the first's file.
    script
      (setupFixture setup)
      [ (Planner, simpleContract "farewell" "test -f hello.txt && test \"$(cat bye.txt)\" = bye" "tests/farewell.sh")
      , (Implementer, candidate [("bye.txt", "bye")])
      , (Reviewer, accept)
      ]
    two <- started setup project second
    secondRun <- reaches setup two Accepted
    assertEqual "the second run started from the first's result" (Just (E.runBasis secondRun)) (E.runAccepted accepted)
    parent <- git path ["rev-parse", "refs/heads/lockstep/development^"]
    assertEqual "the second result's parent is the first" tip parent
    after <- checkout path
    assertEqual "the owner's HEAD, branch, status and refs are untouched" before after
    verifiers <- readIORef (fixtureVerifiers (setupFixture setup))
    assertEqual "each candidate was verified in a fresh verifier" 2 verifiers
    done <- orville setup (acceptWork first)
    assertEqual "the person accepts the first" (Right ()) done
    assertEqual "accepted work is Done" Done =<< columnOf setup first

retries :: Assertion
retries =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Retries"
    unit <- addUnit setup project "Answer"
    let
      check = "test \"$(cat answer.txt)\" = 42"
    script
      (setupFixture setup)
      [ (Planner, unreadableAnswer)
      , (Planner, simpleContract "answer" check "tests/answer.sh")
      , -- 1: the check fails in the verifier
        (Implementer, candidate [("answer.txt", "41")])
      , -- 2: changes the protected test
        (Implementer, candidate [("answer.txt", "42"), ("tests/answer.sh", "exit 0\n")])
      , -- 3: right, but the review asks for changes; no attempt is left
        (Implementer, candidate [("tests/answer.sh", "# protected test of answer\n"), ("answer.txt", "42")])
      , (Reviewer, answering (reviewJson "accept" ["the answer needs a comment"]))
      , -- after the person resumes
        (Implementer, candidate [("answer.txt", "42"), ("NOTES", "42 is the answer")])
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
    checks <- orville setup (O.findEntitiesBy DB.checkResultTable (O.where_ (O.fieldEquals DB.checkRunField key)))
    assertBool "the failed check is recorded with its real exit status" (L.any (\c -> E.checkExit (DB.entity c) == Just 1) checks)
    resume setup key "Add a short note, then it is fine."
    accepted <- reaches setup key Accepted
    resumed <- promptsTo (setupFixture setup) Implementer
    assertBool "the resumed attempt is given the person's answer" (L.any ("Add a short note" `T.isInfixOf`) resumed)
    notes <- git path ["show", "refs/heads/lockstep/development:NOTES"]
    assertEqual "the accepted result is the resumed attempt's" "42 is the answer" notes
    assertEqual "the protected test is the Contract's" "# protected test of answer" =<< git path ["show", "refs/heads/lockstep/development:tests/answer.sh"]
    assertBool "the run used tokens" (E.runTokens accepted > 0)

contractDefect :: Assertion
contractDefect =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Defect"
    unit <- addUnit setup project "Feature"
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson [("a", "false")] [("tests/a.sh", "a\n")] Nothing))
      , (Implementer, answering (implementerJson "contract-defect" "check a can never pass: it runs false"))
      , -- a revision that drops check a is refused
        (Planner, answering (contractJson [("b", "true")] [("tests/a.sh", "a\n")] Nothing))
      , (Planner, answering (contractJson [("a", "test -f feature.txt"), ("b", "true")] [("tests/a.sh", "a\n")] Nothing))
      , (Implementer, candidate [("feature.txt", "on")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    run <- reaches setup key Accepted
    assertEqual "one supersession" 1 (E.runSupersessions run)
    contracts <- orville setup (O.findEntitiesBy DB.contractTable (O.where_ (O.fieldEquals DB.contractRunField key)))
    assertEqual "two Contract revisions are kept" [1, 2] (L.sort (fmap (E.contractRevision . DB.entity) contracts))
    case L.find ((== 2) . E.contractRevision . DB.entity) contracts of
      Just revised -> assertBool "the revision records why" ("can never pass" `T.isInfixOf` E.contractReason (DB.entity revised))
      Nothing -> assertFailure "no revision 2"
    planner <- promptsTo (setupFixture setup) Planner
    assertBool "the dropped obligation was refused" (L.any ("drops obligations" `T.isInfixOf`) planner)
    assertEqual "the revised work is accepted" "on" =<< git path ["show", "refs/heads/lockstep/development:feature.txt"]

generatedFiles :: Assertion
generatedFiles =
  withEngine $ \setup -> do
    (project, path) <- readyProject setup "Generated"
    unit <- addUnit setup project "Package"
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson [("build", "mkdir -p build && cp hello.txt build/hello.out")] [] (Just "build/hello.out")))
      , (Implementer, candidate [("hello.txt", "packaged"), (".gitignore", "build/\n")])
      , (Reviewer, accept)
      ]
    key <- started setup project unit
    run <- reaches setup key Accepted
    assertBool ("the generated directory is listed: " <> T.unpack (E.runOutputs run)) ("build/" `T.isInfixOf` E.runOutputs run)
    tree <- git path ["ls-tree", "-r", "--name-only", "refs/heads/lockstep/development"]
    assertBool "no generated file is committed" (not ("build/" `T.isInfixOf` tree))
    assertEqual "the artifact's name" (Just "hello.out") (E.runArtifact run)
    let
      artifact = serviceState (setupService setup) <> "/artifacts/" <> T.unpack (identityText key) <> "/hello.out"
    kept <- doesFileExist artifact
    assertBool "the artifact is kept" kept
    assertEqual "the artifact is what the check built" "packaged" . TE.decodeUtf8 =<< BS.readFile artifact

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
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationRunField key)))
    assertEqual "the invocation was cancelled" ["cancelled"] (fmap (E.invocationOutcome . DB.entity) invocations)

startRules :: Assertion
startRules =
  withEngine $ \setup -> do
    (project, _) <- readyProject setup "Rules"
    first <- addUnit setup project "First"
    second <- addUnit setup project "Second"
    notFirst <- start setup project second
    assertBool "a unit behind another Ready unit is refused" (either ("first Ready" `T.isInfixOf`) (const False) notFirst)
    planning <- newIORef False
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    key <- started setup project first
    until' "the Planner to be invoked" (readIORef planning)
    again <- start setup project second
    assertBool "a second run of the project is refused" (either ("already working" `T.isInfixOf`) (const False) again)
    orville setup (requestStop key)
    _ <- reaches setup key Stopped
    pure ()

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
    -- The smallest allowance, and an answer that costs more than it.
    o <- owner setup
    orville setup $ do
      setting <- effectiveSetting (DB.entityKey (ownerWorkspace o))
      saveSetting setting {E.settingTokens = 10000}
    script (setupFixture setup) [(Planner, answeringCostly 20000 (contractJson [("ok", "true")] [] Nothing))]
    again <- started setup project unit
    limited <- reaches setup again Attention
    assertBool ("the allowance stops the run: " <> T.unpack (E.runMessage limited)) ("token allowance" `T.isInfixOf` E.runMessage limited)
    assertEqual "its usage is counted" 20000 (E.runTokens limited)
    contracts <- orville setup (O.findEntitiesBy DB.contractTable (O.where_ (O.fieldEquals DB.contractRunField again)))
    assertBool "an answer past the allowance is not used" (L.null contracts)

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
    script (setupFixture setup) [(Planner, waitingForCancel planning)]
    idle <- get service cookie page
    shows' idle "Start the Engineer"
    begun <- post service cookie (page <> "/engineering/start") [("unit", T.unpack (identityText unit))]
    assertEqual "Start is answered with the Overview" 303 (replyStatus begun)
    runs <- orville setup (O.findEntitiesBy DB.runTable (O.where_ (O.fieldEquals DB.runProjectField project)))
    key <- case runs of
      [r] -> pure (DB.entityKey r)
      _ -> assertFailure ("one run was expected, not " <> show (L.length runs))
    until' "the Planner to be invoked" (readIORef planning)
    working <- get service cookie page
    for_ ["Planning for", "Running for", "Pause", "Stop", "every 2s"] (shows' working)
    again <- post service cookie (page <> "/engineering/start") [("unit", T.unpack (identityText unit))]
    assertEqual "a second Start is refused" 409 (replyStatus again)
    shows' again "already working"
    paused <- post service cookie (page <> "/engineering/pause") []
    assertEqual "Pause is answered with the Overview" 303 (replyStatus paused)
    _ <- reaches setup key Attention
    waiting <- get service cookie page
    for_ ["Paused", "Answer and resume", "Needs your attention"] (shows' waiting)
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson [("build", "mkdir -p build && cp hello.txt build/hello.out")] [("tests/hello.sh", "# protected\n")] (Just "build/hello.out")))
      , (Implementer, candidate [("hello.txt", "packaged"), (".gitignore", "build/\n")])
      , (Reviewer, accept)
      ]
    resumed <- post service cookie (page <> "/engineering/resume") [("answer", "Package hello.txt as hello.out")]
    assertEqual "Resume is answered with the Overview" 303 (replyStatus resumed)
    _ <- reaches setup key Accepted
    told <- promptsTo (setupFixture setup) Planner
    assertBool "the Planner is told the person's answer" (L.any ("Package hello.txt as hello.out" `T.isInfixOf`) told)
    review <- get service cookie (page <> "/review")
    for_ ["Revision 1", "tests/hello.sh", "passed", "build/", "Download hello.out", "+packaged", "Accept: move to Done", "Planner", "Reviewer"] (shows' review)
    artifact <- get service cookie (page <> "/runs/" <> T.unpack (identityText key) <> "/artifact")
    assertEqual "the artifact is downloaded" 200 (replyStatus artifact)
    assertEqual "the artifact is what the check built" "packaged" (replyBody artifact)
    other <- get service cookie (page <> "/runs/" <> T.unpack (identityText unit) <> "/artifact")
    assertEqual "no other run's artifact" 404 (replyStatus other)
    corrected <- post service cookie (unitPage <> "/decision/correct") [("correction", "Say hello louder")]
    assertEqual "the correction is answered with the queue" 303 (replyStatus corrected)
    assertEqual "corrected work is Ready again" Ready =<< columnOf setup unit
    refused <- post service cookie (unitPage <> "/decision/accept") []
    assertEqual "work that is not In review cannot be accepted" 409 (replyStatus refused)
    script
      (setupFixture setup)
      [ (Planner, answering (contractJson [("loud", "grep -q HELLO hello.txt")] [] Nothing))
      , (Implementer, candidate [("hello.txt", "HELLO")])
      , (Reviewer, accept)
      ]
    _ <- post service cookie (page <> "/engineering/start") [("unit", T.unpack (identityText unit))]
    second <- orville setup (O.findEntitiesBy DB.runTable (O.where_ (O.fieldEquals DB.runProjectField project)))
    case L.filter ((/= key) . DB.entityKey) second of
      [r] -> void (reaches setup (DB.entityKey r) Accepted)
      _ -> assertFailure "the corrected unit did not start again"
    corrections <- promptsTo (setupFixture setup) Planner
    assertBool "the Planner is told the correction" (L.any ("Say hello louder" `T.isInfixOf`) corrections)
    done <- post service cookie (unitPage <> "/decision/accept") []
    assertEqual "accepting is answered with the queue" 303 (replyStatus done)
    assertEqual "accepted work is Done" Done =<< columnOf setup unit

recovery :: Assertion
recovery =
  withEngine $ \setup -> do
    let
      service = setupService setup
    (project, path) <- readyProject setup "Recovery"
    unit <- addUnit setup project "Survive"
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
    invocations <- orville setup (O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationRunField key)))
    assertEqual "the interrupted invocation is recorded" ["interrupted"] (fmap (E.invocationOutcome . DB.entity) invocations)
    abandoned <- readIORef (fixtureAbandoned (setupFixture setup))
    assertEqual "it was cancelled in the provider" (fmap (E.invocationExchange . DB.entity) invocations) abandoned
    script
      (setupFixture setup)
      [ (Planner, simpleContract "ok" "test -f ok.txt" "tests/ok.sh")
      , (Implementer, candidate [("ok.txt", "ok")])
      , (Reviewer, accept)
      ]
    resume setup key ""
    accepted <- reaches setup key Accepted
    candidateCommit <- maybe (assertFailure "no accepted commit") (pure . commitIdText) (E.runAccepted accepted)
    -- The branch moved but the service stopped before recording it: back to Accepting, the record undone.
    orville setup $ do
      O.updateEntity DB.runTable key accepted {E.runStage = Accepting, E.runAccepted = Nothing, E.runFinishedAt = Nothing}
      view <- loadViewIn project
      for_ view $ \r -> O.updateEntity DB.repositoryTable (DB.entityKey r) (DB.entity r) {Repository.repositoryDevelopmentHead = Just (E.runBasis accepted)}
    serviceRestart service
    -- The launcher answers the service's new request about the same folders, as its watcher does.
    _ <- applyFolders service
    finished <- reaches setup key Accepted
    assertEqual "the acceptance is recorded from the branch" (Just candidateCommit) (fmap commitIdText (E.runAccepted finished))
    view <- loadView service project
    assertEqual "the repository's development head is the candidate" (Just candidateCommit) (fmap commitIdText (Repository.repositoryDevelopmentHead (DB.entity (viewRepository view))))
    -- The service stopped before moving the branch: it is moved now, from the basis.
    _ <- git path ["update-ref", "refs/heads/lockstep/development", T.unpack (commitIdText (E.runBasis accepted))]
    orville setup $ do
      O.updateEntity DB.runTable key finished {E.runStage = Accepting, E.runAccepted = Nothing, E.runFinishedAt = Nothing}
      repository <- loadViewIn project
      for_ repository $ \r -> O.updateEntity DB.repositoryTable (DB.entityKey r) (DB.entity r) {Repository.repositoryDevelopmentHead = Just (E.runBasis accepted)}
    serviceRestart service
    -- The launcher answers the service's new request about the same folders, as its watcher does.
    _ <- applyFolders service
    _ <- reaches setup key Accepted
    assertEqual "the branch was moved to the candidate" candidateCommit =<< developmentHead path
 where
  loadViewIn project = do
    engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
    maybe (pure Nothing) (O.findFirstEntityBy DB.repositoryTable . O.where_ . O.fieldEquals DB.repositoryEngineerField . DB.entityKey) engineer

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
      Repository.AwaitingAccess -> assertFailure "the adopted repository is still waiting"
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
    script
      (setupFixture setup)
      [ (Planner, simpleContract "greeting" "test \"$(cat hello.txt)\" = hello" "tests/greeting.sh")
      , (Implementer, candidate [("hello.txt", "hello")])
      , (Reviewer, accept)
      ]
    key <- startedWhenAdmitted setup project first
    _ <- reaches setup key Accepted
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
