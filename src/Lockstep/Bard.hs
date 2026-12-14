{-# LANGUAGE OverloadedStrings #-}

{- | The Bard (R5): it teaches a person returning to a project what changed
since they last caught up, why it matters, what to try or review and what
still needs them, from a capture of Lockstep's own records.

A person asks ('askBriefing'): what happened after their checkpoint up to the
event counter as it is then ("Lockstep.Events": a boundary that never skips an
event committed late), with the project's state at that moment, is captured
and kept with the briefing, exactly as the Bard is given it. Nothing is sent
from the request. One worker ('runBard') writes one briefing at a time for the
whole installation: its admission takes the Bard's own lock and admits only
when no Bard invocation is open (running, or not yet confirmed ended), so
there is never more than one, through cancellation and recovery too. The
call goes through the account's shared admission ('admitGated': Pause all,
an unconfirmed end anywhere, the account's concurrency, cooldown, hold,
allowance and spending), as the activity Bard is routed; it reads no files
and is given no tools: it writes only from what was captured. What it writes
is kept as plain text; it changes nothing.

A person's check-in ('acknowledgeBriefing') moves their checkpoint of the project to the
boundary of a complete catch-up briefing they asked for: never backwards,
never past what the briefing covered, and only theirs. Anything after that
boundary stays outstanding.
-}
module Lockstep.Bard
  ( askBriefing
  , cancelBriefing
  , acknowledgeBriefing
  , BardView (..)
  , loadBard
  , eventLimit
  , briefingOf
  , runBard
  , recoverBard
  , bardAllowance
  , bardSystem
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, readMVar)
import Control.Exception (finally)
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (fromMaybe, isNothing, listToMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Fleece.Aeson qualified as FA
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import Orville.PostgreSQL.Raw.RawSql qualified as RawSql
import Text.Show (show)
import UnliftIO.Async qualified as Async

import Lockstep.Capacity (admitGated, clearProviderLimit, effectiveRoles, engineerOf, gateNow, installationLimit, lockAccount, mainAccount, providerAccounts, recordProviderLimit, recordSignInNeeded)
import Lockstep.Conversation (newSubmissionKey)
import Lockstep.Data.Bard
  ( BardAnswer
  , Briefing (..)
  , BriefingState (..)
  , Checkpoint (..)
  , ProjectEvent (..)
  , bardAnswerSchema
  , bardText
  , briefingOpen
  , eventKindLabel
  )
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.JsonSchema (jsonSchema)
import Lockstep.Data.Notice (Notice (..))
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Instructions (..))
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.CommitView (CommitView (..))
import Lockstep.Effects.Provider (RoleRequest (..), instructionsAdded)
import Lockstep.Engine (Engine (..), effectiveSetting, settleOpen, trySync, withUsage)
import Lockstep.Engine.Machinery (Machinery (..), RoleEnding (..), RoleResult (..))
import Lockstep.Events (currentBoundary, eventsBetween)
import Lockstep.Kernel.Engineering (Effort, Model, Role (..), Stage (..), reportedComplete, reportedUsage, usageTotal)
import Lockstep.Kernel.GitBasis (commitIdFromText, commitIdText)
import Lockstep.Kernel.Identity (BriefingId (..), HumanId, ProjectId)
import Lockstep.Kernel.Provider (Provider (..), noOptions)
import Lockstep.Kernel.Queue (columnLabel)
import Lockstep.Kernel.Schedule (Gate (..), Waiting (..), rateLimited, signInRequired, waitingText)
import Lockstep.Skills (instructionsOf)

-- | The most tokens one briefing may use.
bardAllowance :: Int
bardAllowance =
  200000

-- | The most events one briefing covers; a briefing that would cover more covers the first ones and says so.
eventLimit :: Int
eventLimit =
  200

db :: Engine -> O.Orville a -> IO a
db engine =
  O.runOrville (enginePool engine)

-- | The person's checkpoint of the project (0: never caught up).
checkpointOf :: O.MonadOrville m => HumanId -> ProjectId -> m (Maybe (DB.Entity Checkpoint))
checkpointOf human project =
  O.findFirstEntityBy DB.checkpointTable $
    O.where_ (O.andExpr (O.fieldEquals DB.checkpointHumanField human) (O.fieldEquals DB.checkpointProjectField project))

{- | The person asks for a briefing of the project: a catch-up (no topic), or
a focused one. What it covers is captured now, in one transaction.
-}
askBriefing :: O.MonadOrville m => HumanId -> ProjectId -> T.Text -> m (Either T.Text BriefingId)
askBriefing human project topic
  | T.length topic > 1000 = pure (Left "A topic can be at most 1,000 characters.")
  | otherwise =
      O.withTransaction $ do
        open <-
          O.findFirstEntityBy DB.briefingTable $
            O.where_
              ( O.andExpr
                  (O.andExpr (O.fieldEquals DB.briefingHumanField human) (O.fieldEquals DB.briefingProjectField project))
                  (O.fieldIn DB.briefingStateField (BriefingQueued :| [BriefingWriting]))
              )
        found <- O.findEntity DB.projectTable project
        case (open, found) of
          (Just _, _) -> pure (Left "A briefing you asked for is still being prepared; wait for it, or cancel it.")
          (_, Nothing) -> pure (Left "The project no longer exists.")
          (Nothing, Just p) -> do
            from <- maybe 0 (checkpointSequence . DB.entity) <$> checkpointOf human project
            boundary <- currentBoundary
            events <- eventsBetween project from boundary
            state <- projectState project
            let
              covered = L.take eventLimit events
              cut = L.length events > eventLimit
              to = if cut then maybe from eventSequence (lastOf covered) else boundary
              sources =
                T.unlines $
                  [ "# Project: " <> Project.projectNameToText (Project.projectName (DB.entity p))
                  , Project.projectDescription (DB.entity p)
                  , ""
                  , "## What happened since the person last caught up (events " <> number (from + 1) <> " to " <> number to <> ")"
                  ]
                    <> (if L.null covered then ["Nothing was recorded since then."] else fmap eventLine covered)
                    <> ["(More happened after these: this briefing covers only the events listed.)" | cut]
                    <> ["", "## The project now"]
                    <> state
            Right . DB.entityKey
              <$> O.insertAndReturnEntity
                DB.briefingTable
                Briefing
                  { briefingHuman = human
                  , briefingProject = project
                  , briefingFrom = from
                  , briefingTo = to
                  , briefingTopic = T.strip topic
                  , briefingSources = T.take 60000 sources
                  , briefingState = BriefingQueued
                  , briefingDetail = "Waiting for the Bard."
                  , briefingOutput = Nothing
                  , briefingInvocation = Nothing
                  , briefingFinishedAt = Nothing
                  }
 where
  lastOf = listToMaybe . L.reverse
  eventLine e = "- [" <> number (eventSequence e) <> "] " <> eventKindLabel (eventKind e) <> ": " <> eventText e

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))

-- | The project's state as captured: its Work Units by column, and what waits for a person.
projectState :: O.MonadOrville m => ProjectId -> m [T.Text]
projectState project = do
  units <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  notices <- O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticeProjectField project))
  accepted <-
    O.findEntitiesBy DB.runTable $
      O.where_ (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldEquals DB.runStageField Accepted))
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)
        <> O.limit 5
  let
    title u = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u))
    inColumn c = [title u | u <- units, WorkUnit.workUnitColumn (DB.entity u) == c]
    unitTitle r = maybe "a Work Unit" title (L.find ((== E.runUnitId (DB.entity r)) . DB.entityKey) units)
  pure $
    [ "- " <> columnLabel c <> " (" <> number (L.length (inColumn c)) <> "): " <> T.intercalate "; " (L.take 12 (inColumn c))
    | c <- [minBound .. maxBound]
    , not (L.null (inColumn c))
    ]
      <> ["", "## Waiting for a person (unresolved Inbox entries; whether each still needs a response is on its page)"]
      <> [ "- " <> noticeTitle n
         | n <- fmap DB.entity notices
         , isNothing (noticeResolvedAt n)
         ]
      <> ["", "## Latest technically accepted results"]
      <> ["- " <> unitTitle r <> ": result " <> maybe "" commitIdText (E.runAccepted (DB.entity r)) | r <- accepted]

-- | The person cancels a briefing they asked for that is not finished.
cancelBriefing :: O.MonadOrville m => HumanId -> BriefingId -> m (Either T.Text ())
cancelBriefing human key =
  O.withTransaction $ do
    found <- lockedBriefing key
    case found of
      Just b
        | briefingHuman (DB.entity b) == human && briefingOpen (briefingState (DB.entity b)) -> do
            now <- liftIO Time.getCurrentTime
            Right ()
              <$ O.updateEntity
                DB.briefingTable
                key
                (DB.entity b) {briefingState = BriefingCancelled, briefingDetail = "Cancelled by you.", briefingFinishedAt = Just now}
      _ -> pure (Left "That briefing cannot be cancelled.")

lockedBriefing :: O.MonadOrville m => BriefingId -> m (Maybe (DB.Entity Briefing))
lockedBriefing key =
  O.findFirstEntityBy DB.briefingTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) key)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | The person acknowledges a complete catch-up briefing of theirs: their
checkpoint moves to its boundary, unless it is already there or beyond.
-}
acknowledgeBriefing :: O.MonadOrville m => HumanId -> ProjectId -> BriefingId -> m (Either T.Text ())
acknowledgeBriefing human project key =
  O.withTransaction $ do
    found <- O.findEntity DB.briefingTable key
    case fmap DB.entity found of
      Just b
        | briefingHuman b /= human || briefingProject b /= project -> pure (Left "That briefing is not yours for this project.")
        | briefingState b /= BriefingComplete -> pure (Left "Only a complete briefing can be acknowledged.")
        | not (T.null (briefingTopic b)) -> pure (Left "A focused briefing covers one topic, not everything that changed, so it cannot be acknowledged as caught up.")
        | otherwise -> do
            existing <-
              O.findFirstEntityBy DB.checkpointTable $
                O.where_ (O.andExpr (O.fieldEquals DB.checkpointHumanField human) (O.fieldEquals DB.checkpointProjectField project))
                  <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)
            case existing of
              Nothing -> Right () <$ O.insertEntity DB.checkpointTable (Checkpoint human project (briefingTo b) (Just key))
              Just c
                | checkpointSequence (DB.entity c) >= briefingTo b -> pure (Right ())
                | otherwise -> Right () <$ O.updateEntity DB.checkpointTable (DB.entityKey c) (DB.entity c) {checkpointSequence = briefingTo b, checkpointBriefing = Just key}
      Nothing -> pure (Left "That briefing no longer exists.")

-- | What a project's Bard panel shows one person.
data BardView
  = BardView
  { bardCheckpoint :: Int64
  , bardSince :: [ProjectEvent]
  -- ^ what was recorded after their checkpoint (at most 'eventLimit')
  , bardBriefings :: [DB.Entity Briefing]
  -- ^ theirs, newest first
  }

loadBard :: O.MonadOrville m => HumanId -> ProjectId -> m BardView
loadBard human project = do
  from <- maybe 0 (checkpointSequence . DB.entity) <$> checkpointOf human project
  boundary <- currentBoundary
  since <- eventsBetween project from boundary
  briefings <-
    O.findEntitiesBy DB.briefingTable $
      O.where_ (O.andExpr (O.fieldEquals DB.briefingHumanField human) (O.fieldEquals DB.briefingProjectField project))
        <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
        <> O.limit 20
  pure (BardView from (L.take eventLimit since) briefings)

-- | The person's briefing of the project, if it is theirs.
briefingOf :: O.MonadOrville m => HumanId -> ProjectId -> BriefingId -> m (Maybe (DB.Entity Briefing))
briefingOf human project key = do
  found <- O.findEntity DB.briefingTable key
  pure $ case found of
    Just b | briefingHuman (DB.entity b) == human && briefingProject (DB.entity b) == project -> Just b
    _ -> Nothing

-- The worker ----------------------------------------------------------------------------

{- | After a stop: a briefing being written when Lockstep stopped is not
completed (its invocation was settled by 'Lockstep.Engine.recoverRuns'), and
is never written again by itself. Queued ones, never sent, stay queued.
-}
recoverBard :: Engine -> IO ()
recoverBard engine = do
  now <- Time.getCurrentTime
  db engine $ do
    writing <- O.findEntitiesBy DB.briefingTable (O.where_ (O.fieldEquals DB.briefingStateField BriefingWriting))
    for_ writing $ \b ->
      O.updateEntity
        DB.briefingTable
        (DB.entityKey b)
        (DB.entity b)
          { briefingState = BriefingFailed
          , briefingDetail = "Lockstep stopped while this was being written. Nothing is written again by itself: ask again."
          , briefingFinishedAt = Just now
          }

{- | Writes queued briefings, one at a time for the installation, checking
every two seconds; it also settles a Bard invocation left open that it is not
writing.
-}
runBard :: Engine -> IO ()
runBard engine = do
  writing <- newMVar Nothing
  let
    loop = do
      busy <- readMVar writing
      found <- trySync (db engine nextQueued)
      case (busy, found) of
        (_, Left e) -> engineLog engine ("bard: " <> T.pack (show e))
        (Nothing, Right (Just b)) -> start (DB.entityKey b)
        _ -> pure ()
      when (isNothing busy) $ do
        settled <- trySync settleLeft
        case settled of
          Left e -> engineLog engine ("bard: " <> T.pack (show e))
          Right () -> pure ()
      threadDelay 2000000
      loop
    start key =
      modifyMVar_ writing $ \current ->
        case current of
          Just _ -> pure current
          Nothing -> Just <$> Async.async (writeOnce engine key `finally` modifyMVar_ writing (const (pure Nothing)))
    -- The thread is ended and waited for: it does not outlive the service's database pool.
    stopAll = do
      running <- readMVar writing
      for_ running Async.cancel
  loop `finally` stopAll
 where
  nextQueued =
    O.findFirstEntityBy DB.briefingTable $
      O.where_ (O.fieldEquals DB.briefingStateField BriefingQueued)
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
  settleLeft = do
    open <-
      db engine . O.findEntitiesBy DB.invocationTable . O.where_ $
        O.andExpr (O.fieldEquals E.roleField Bard) (O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled]))
    for_ open (void . settleOpen engine)

-- | Sets a queued briefing's detail (why it waits).
waitingBecause :: Engine -> BriefingId -> T.Text -> IO ()
waitingBecause engine key reason =
  db engine . O.withTransaction $ do
    found <- lockedBriefing key
    for_ found $ \b ->
      when (briefingState (DB.entity b) == BriefingQueued && briefingDetail (DB.entity b) /= reason) $
        O.updateEntity DB.briefingTable key (DB.entity b) {briefingDetail = reason}

finishBriefing :: Engine -> BriefingId -> (Briefing -> Briefing) -> IO ()
finishBriefing engine key change = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockedBriefing key
    for_ found $ \b ->
      when (briefingOpen (briefingState (DB.entity b))) $
        O.updateEntity DB.briefingTable key ((change (DB.entity b)) {briefingFinishedAt = Just now})

-- | The Bard's own lock: one admission at a time, so one Bard invocation at most.
lockBard :: O.MonadOrville m => m ()
lockBard =
  O.executeVoid O.SelectQuery (RawSql.fromString "SELECT pg_advisory_xact_lock(4380002)")

-- | One attempt at a queued briefing: it waits (saying why) until admitted, then is written.
writeOnce :: Engine -> BriefingId -> IO ()
writeOnce engine key = do
  found <- db engine (O.findEntity DB.briefingTable key)
  limit <- db engine installationLimit
  case (found, limit) of
    (Just b, Just l) | briefingState (DB.entity b) == BriefingQueued -> do
      gate <- db engine (gateNow (engineState engine) (DB.entity l))
      case gate of
        Open -> admitAndWrite engine key (DB.entity b)
        closed -> waitingBecause engine key (waitingText (GateClosed closed))
    _ -> pure ()

admitAndWrite :: Engine -> BriefingId -> Briefing -> IO ()
admitAndWrite engine key briefing = do
  let
    project = briefingProject briefing
  found <- db engine (O.findEntity DB.projectTable project)
  engineer <- db engine (engineerOf project)
  main <- db engine mainAccount
  case (found, main, noFiles) of
    (Just p, Just account, Just view) -> do
      setting <- db engine (effectiveSetting (Project.projectWorkspaceId (DB.entity p)))
      accounts <- db engine providerAccounts
      skills <- instructionsText <$> db engine (instructionsOf project Bard)
      exchange <- newSubmissionKey
      let
        roles = effectiveRoles setting accounts (fmap DB.entity engineer) (DB.entityKey account)
        config = L.find ((== Bard) . S.configRole) roles
        model = maybe (E.settingModel setting) S.configModel config
        effort = maybe (E.settingEffort setting) S.configEffort config
        accountKey = maybe (DB.entityKey account) S.configAccount config
        options = config >>= S.configOptions
        added = instructionsAdded skills (fromMaybe noOptions options)
        record =
          E.Invocation
            { E.invocationRunId = Nothing
            , E.invocationRole = Bard
            , E.invocationAttempt = 0
            , E.invocationContract = Nothing
            , E.invocationExchange = exchange
            , E.invocationModel = model
            , E.invocationState = E.InvocationRunning
            , E.invocationOutcome = E.OutcomeRunning
            , E.invocationDetail = ""
            , E.invocationInputTokens = Nothing
            , E.invocationOutputTokens = Nothing
            , E.invocationCacheWriteTokens = Nothing
            , E.invocationCacheReadTokens = Nothing
            , E.invocationAnswer = Nothing
            , E.invocationFinishedAt = Nothing
            , E.invocationAccount = Just accountKey
            , E.invocationEffort = effort
            , E.invocationSlot = Nothing
            , E.invocationLease = Nothing
            , E.invocationReported = Just E.UsageNone
            , E.invocationReserved = 0
            , E.invocationPlaceStopped = Nothing
            , E.invocationMessage = Nothing
            , E.invocationRuntime = Nothing
            , E.invocationProvider = ClaudeCode
            , E.invocationOptions = options
            , E.invocationBudgetMicros = Nothing
            , E.invocationCostMicros = Nothing
            , E.invocationInstructions = if T.null added then Nothing else Just added
            }
      ready <- case L.find ((== accountKey) . DB.entityKey) accounts of
        Just a -> runtimeReady (engineMachinery engine) (S.accountRuntime (DB.entity a))
        Nothing -> pure (Right ())
      admitted <- case ready of
        Left reason -> pure (Left reason)
        Right () ->
          db engine . O.withTransaction $ do
            lockBard
            current <- lockedBriefing key
            open <-
              O.findFirstEntityBy DB.invocationTable . O.where_ $
                O.andExpr (O.fieldEquals E.roleField Bard) (O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled]))
            case (fmap (briefingState . DB.entity) current, open) of
              (Just BriefingQueued, Nothing) -> do
                got <- admitGated (engineState engine) accountKey bardAllowance record
                case got of
                  Left reason -> pure (Left reason)
                  Right invocation -> do
                    for_ current $ \b ->
                      O.updateEntity DB.briefingTable key (DB.entity b) {briefingState = BriefingWriting, briefingDetail = "", briefingInvocation = Just (DB.entityKey invocation)}
                    pure (Right (Just invocation))
              (Just BriefingQueued, Just _) -> pure (Left "Waiting: the Bard is writing another briefing.")
              _ -> pure (Right Nothing)
      case admitted of
        Left reason -> waitingBecause engine key reason
        Right Nothing -> pure ()
        Right (Just invocation) -> write engine key briefing view (model, effort, skills) invocation
    _ -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "The project or its provider account no longer exists."})

-- | The model call, its settlement (usage recorded whatever follows), then the briefing published.
write :: Engine -> BriefingId -> Briefing -> CommitView -> (Model, Maybe Effort, T.Text) -> DB.Entity E.Invocation -> IO ()
write engine key briefing view (model, effort, skills) invocation = do
  let
    timeout = 900
    request =
      RoleRequest
        { requestExchange = E.invocationExchangeOf (DB.entity invocation)
        , requestModel = model
        , requestEffort = effort
        , requestOptions = fromMaybe noOptions (E.invocationOptions (DB.entity invocation))
        , requestBudgetMicros = E.invocationBudgetMicros (DB.entity invocation)
        , requestTools = []
        , requestSchema = jsonSchema bardAnswerSchema
        , requestSystem = bardSystem
        , requestInstructions = skills
        , requestPrompt = bardPrompt briefing
        , requestTimeoutSeconds = timeout
        }
    over usage = maybe 0 usageTotal usage > bardAllowance
    shouldCancel usage = do
      now <- db engine (O.findEntity DB.briefingTable key)
      pure (maybe True ((== BriefingCancelled) . briefingState . DB.entity) now || over usage)
  result <- converse (engineMachinery engine) view request shouldCancel
  now <- Time.getCurrentTime
  let
    usage = reportedUsage (roleUsage result)
    complete = reportedComplete (roleUsage result)
    account = E.invocationAccount (DB.entity invocation)
    raw =
      case roleEnding result of
        RoleAnswered value -> Just value
        _ -> Nothing
    (outcome, detail) =
      case roleEnding result of
        RoleUnsettled d -> (E.OutcomeUnsettled, d)
        _ | over usage -> (E.OutcomeOverLimit, "It used more than the briefing's " <> number bardAllowance <> " tokens, so it was cancelled.")
        RoleAnswered _ | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the briefing's whole usage, so it was not used.")
        RoleAnswered _ -> (E.OutcomeAnswered, "")
        RoleMalformed d -> (E.OutcomeMalformed, d)
        RoleCancelled -> (E.OutcomeCancelled, "Cancelled.")
        RoleTimedOut -> (E.OutcomeTimedOut, "The Bard did not finish within " <> number (timeout `div` 60 :: Int) <> " minutes.")
        RoleUncertain d -> (E.OutcomeUncertain, d)
        RoleFailed d -> (E.OutcomeFailed, d)
    limited = outcome == E.OutcomeFailed && rateLimited detail
    signedOut = outcome == E.OutcomeFailed && signInRequired detail
  db engine . O.withTransaction $ do
    for_ account lockAccount
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (withUsage usage (DB.entity invocation))
        { E.invocationState = if outcome == E.OutcomeUnsettled then E.InvocationUnsettled else E.InvocationSettled
        , E.invocationOutcome = outcome
        , E.invocationDetail = T.unlines (detail : "" : "Activity:" : roleActivity result)
        , E.invocationAnswer = TE.decodeUtf8With lenientDecode . LBS.toStrict . Aeson.encode <$> raw
        , E.invocationFinishedAt = if outcome == E.OutcomeUnsettled then Nothing else Just now
        , E.invocationReported = Just (E.usageReportOf (roleUsage result))
        , E.invocationCostMicros = roleCostMicros result
        }
    when signedOut (for_ account recordSignInNeeded)
    case account of
      Just _ | signedOut -> pure ()
      Just a | limited -> void (recordProviderLimit a detail)
      Just a | outcome `L.elem` [E.OutcomeAnswered, E.OutcomeMalformed] -> clearProviderLimit a
      _ -> pure ()
  case (outcome, raw) of
    (E.OutcomeAnswered, Just value) ->
      case FA.decode bardAnswerSchema (Aeson.encode value) of
        Left problem -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "The briefing does not have the required shape: " <> T.pack problem})
        Right answer -> finishBriefing engine key (\b -> b {briefingState = BriefingComplete, briefingDetail = "", briefingOutput = Just (bardText (answer :: BardAnswer))})
    (E.OutcomeUnsettled, _) -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = "Lockstep could not confirm that the model call ended: " <> detail <> " Nothing new is sent to the provider until it can."})
    _ -> finishBriefing engine key (\b -> b {briefingState = BriefingFailed, briefingDetail = if T.null detail then "The Bard could not write the briefing." else T.take 600 detail})

{- | The Bard reads no files: it is given no tools, and a read it asked for
anyway is refused before anything is read. The view names no repository.
-}
noFiles :: Maybe CommitView
noFiles =
  fmap
    ( \commit ->
        CommitView
          { viewRepository = ""
          , viewCommit = commit
          , viewAuthorized = pure (Left "The Bard reads no files: it writes only from what it was given.")
          }
    )
    (commitIdFromText (T.replicate 40 "0"))

bardSystem :: T.Text
bardSystem =
  T.unlines
    [ "You are the Bard of Lockstep: you teach a person who is returning to a software project what changed while they were away, why it matters, what they can try or review, and what still needs their decision."
    , "You are given a capture of Lockstep's records: the events recorded since the person last caught up, numbered, and the project's state when the capture was made. Write only from it. Never invent events, results, decisions or confidence; if something is unclear or missing in the capture, say so plainly."
    , "Name Work Units and result revisions exactly as given. Explain in plain language for someone who may not read code. The capture describes the moment it was made, not now: do not claim it is the live state."
    , "You change nothing: you cannot answer questions for the person, accept work, start work or acknowledge anything. Answer only with the structured output."
    ]

bardPrompt :: Briefing -> T.Text
bardPrompt briefing =
  T.unlines $
    [briefingSources briefing]
      <> ( if T.null (briefingTopic briefing)
             then ["## What to write", "A catch-up briefing covering the events above."]
             else ["## What to write", "A focused briefing on this topic, from the capture above:", briefingTopic briefing]
         )
