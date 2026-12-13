{-# LANGUAGE OverloadedStrings #-}

{- | A project's conversation with its Engineer (R4).

A person's message is recorded with the Engineer's reply at once, the reply
waiting to be sent ('sendMessage'); nothing is sent from the request itself. A
worker ('runConversations') answers waiting replies, each on its own thread:
it waits while every Engineer is paused (Pause all), while any invocation's
end is unconfirmed or a folder change drains, and while the provider account
does not admit it ('admitInvocation', as the engineering roles do, under the
same account lock, concurrency, cooldown, hold and allowance). The model call
is an ordinary invocation bound to the reply instead of a run: it is settled,
and recovered after a stop, as theirs are ('settleOpen'), and it is never a
writer. Its tools read one commit's files on the host ('CommitView'), so the
conversation cannot change the project.

What the Engineer is told is assembled from Lockstep's records each time
(the approved requirements, agreed decisions, approved plan, queue, the
thread's focus and its recent messages). What it answers is kept with the
basis it was answered against and the proposals it made, which change
nothing until a person records them.

A reply left waiting or answering when Lockstep stopped is marked
interrupted and is never sent again by itself: the person sends it again.
-}
module Lockstep.Conversation
  ( ThreadView (..)
  , loadThread
  , threadOf
  , sendMessage
  , cancelReply
  , sendAgain
  , runConversations
  , recoverConversations
  , discussionAllowance
  , planAllowance
  , openReplies
  , newSubmissionKey
  ) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (modifyMVar_, newMVar, readMVar)
import Control.Exception (finally)
import Control.Monad (unless)
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Fleece.Aeson qualified as FA
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr
import System.IO (FilePath)
import Text.Show (show)
import UnliftIO.Async qualified as Async

import Lockstep.Capacity
  ( admitInvocation
  , clearProviderLimit
  , effectiveRoles
  , engineerOf
  , gateNow
  , installationLimit
  , lockAccount
  , mainAccount
  , recordProviderLimit
  , recordSignInNeeded
  )
import Lockstep.Data.BranchName (branchNameToText)
import Lockstep.Data.Conversation
  ( Asked (..)
  , Author (..)
  , Basis (..)
  , EngineerAnswer (..)
  , Message (..)
  , ReplyState (..)
  , Thread (..)
  , boundedProposals
  , engineerAnswerSchema
  , maxMessageLength
  , replyOpen
  , threadKind
  )
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.JsonSchema (jsonSchema)
import Lockstep.Data.Planning (Decision (..), DependencyDoc (..), DocState (..), Plan (..), PlanDocument (..), PlanUnitDoc (..), Requirements (..), planDocumentSchema)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Roles (Contract (..))
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.CommitView (CommitView (..))
import Lockstep.Effects.GitSupervisor (branchCommit)
import Lockstep.Effects.Provider (RoleRequest (..))
import Lockstep.Engine (Engine (..), effectiveSetting, settleOpen, trySync, withUsage)
import Lockstep.Engine.Machinery (Machinery (..), RoleEnding (..), RoleResult (..))
import Lockstep.Engine.Prompts (ConversationBrief (..), conversationPrompt, conversationSystem, planPrompt, planSystem)
import Lockstep.Kernel.Engineering (Effort, Model, Role (..), Usage, reportedComplete, reportedUsage, roleTools, usageTotal)
import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText, commitIdText)
import Lockstep.Kernel.Identity (HumanId, MessageId (..), ProjectId (..), RunId, WorkUnitId)
import Lockstep.Kernel.Queue (columnLabel)
import Lockstep.Kernel.Schedule (Gate (..), Waiting (..), rateLimited, signInRequired, waitingText)
import Lockstep.Notices (recordPlanNotice)
import Lockstep.Planning (agreedDecisions, approvedPlan, approvedRequirements, recordProposedPlan)
import Lockstep.Runs (RunEvidence (..), RunSummary (..), runEvidence)
import Lockstep.WorkQueue (Queue (..), loadQueue)

-- | A form's one-time key: the same form sent twice is one message.
newSubmissionKey :: IO T.Text
newSubmissionKey =
  TE.decodeLatin1 . convertToBase Base16 <$> (getRandomBytes 16 :: IO BS.ByteString)

-- | The most tokens one discussion reply may use (its reads of the code included).
discussionAllowance :: Int
discussionAllowance =
  400000

-- | The most tokens one proposed plan may use.
planAllowance :: Int
planAllowance =
  800000

-- | A thread's messages, oldest first.
newtype ThreadView
  = ThreadView
  { threadMessages :: [DB.Entity Message]
  }

-- | The thread the page names: the project's, a Work Unit's or a result review's (only of this project).
threadOf :: O.MonadOrville m => ProjectId -> Maybe WorkUnitId -> Maybe RunId -> m (Either T.Text Thread)
threadOf project unit run =
  case (unit, run) of
    (Nothing, Nothing) -> pure (Right ProjectThread)
    (Just u, Nothing) -> do
      found <- O.findEntity DB.workUnitTable u
      pure $ case found of
        Just w | WorkUnit.workUnitProjectId (DB.entity w) == project -> Right (UnitThread u)
        _ -> Left "That Work Unit is not this project's."
    (Just u, Just r) -> do
      found <- O.findEntity DB.runTable r
      pure $ case found of
        Just x | E.runProjectId (DB.entity x) == project && E.runUnitId (DB.entity x) == u -> Right (ReviewThread u r)
        _ -> Left "That result is not this Work Unit's."
    (Nothing, Just _) -> pure (Left "A result is reviewed with its Work Unit.")

threadCondition :: ProjectId -> Thread -> O.SelectOptions
threadCondition project thread =
  O.where_ $
    O.andExpr (O.fieldEquals DB.messageProjectField project) $
      O.andExpr (O.fieldEquals DB.messageThreadKindField (threadKind thread)) $
        case thread of
          ProjectThread -> O.fieldIsNull DB.messageUnitField
          UnitThread u -> O.fieldEquals DB.messageUnitField (Just u)
          ReviewThread u r -> O.andExpr (O.fieldEquals DB.messageUnitField (Just u)) (O.fieldEquals DB.messageThreadRunField (Just r))

loadThread :: O.MonadOrville m => ProjectId -> Thread -> m ThreadView
loadThread project thread =
  ThreadView
    <$> O.findEntitiesBy DB.messageTable (threadCondition project thread <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder))

-- | Replies of the project still waiting or being answered.
openReplies :: O.MonadOrville m => ProjectId -> m [DB.Entity Message]
openReplies project =
  O.findEntitiesBy DB.messageTable . O.where_ $
    O.andExpr (O.fieldEquals DB.messageProjectField project) (O.fieldIn DB.messageStateField (Just ReplyWaiting :| [Just ReplyAnswering]))

{- | Records the person's message and the Engineer's reply, waiting to be
sent. A form sent again (the same one-time key) is the same message. Refused
while the thread's last reply is still open, and for a plan, until the
project has approved requirements.
-}
sendMessage :: O.MonadOrville m => HumanId -> ProjectId -> Thread -> Asked -> T.Text -> T.Text -> m (Either T.Text MessageId)
sendMessage human project thread asked body submission
  | T.null (T.strip body) && asked == AskedDiscussion = pure (Left "Write a message first.")
  | T.length body > maxMessageLength = pure (Left (T.pack ("A message must be no longer than " <> show maxMessageLength <> " characters.")))
  | T.null submission || T.length submission > 64 = pure (Left "The form is out of date. Reload the page and send it again.")
  | otherwise =
      O.withTransaction $ do
        -- The project's row is the lock for its conversation too: one change at a time.
        _ <- O.findFirstEntityBy DB.projectTable (O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project) <> O.forRowLock rowLock)
        already <- O.findFirstEntityBy DB.messageTable (O.where_ (O.fieldEquals DB.messageSubmissionField (Just submission)))
        existing <- threadMessages <$> loadThread project thread
        requirements <- approvedRequirements project
        case already of
          Just m
            | messageProjectId (DB.entity m) == project -> pure (Right (DB.entityKey m))
            | otherwise -> pure (Left "The form is out of date. Reload the page and send it again.")
          Nothing
            | L.any (maybe False replyOpen . messageState . DB.entity) existing ->
                pure (Left "The Engineer has not finished answering the last message. Wait for it, or cancel it.")
            | asked == AskedPlan && isNothing requirements ->
                pure (Left "Approve the requirements first: the plan is made from them.")
            | otherwise -> do
                sent <-
                  O.insertAndReturnEntity DB.messageTable $
                    Message
                      { messageProjectId = project
                      , messageThread = thread
                      , messageAuthor = HumanAuthor human
                      , messageAsked = asked
                      , messageBody = if T.null (T.strip body) then "Propose an implementation plan from the approved requirements." else T.strip body
                      , messageReplyTo = Nothing
                      , messageState = Nothing
                      , messageDetail = ""
                      , messageBasis = Nothing
                      , messageProposals = []
                      , messageSubmission = Just submission
                      , messageCancelRequested = False
                      , messageFinishedAt = Nothing
                      , messagePlan = Nothing
                      }
                waitingReply project thread asked (DB.entityKey sent)
                pure (Right (DB.entityKey sent))
 where
  rowLock =
    Expr.rowLockingClause Expr.updateStrength Nothing Nothing

waitingReply :: O.MonadOrville m => ProjectId -> Thread -> Asked -> MessageId -> m ()
waitingReply project thread asked to =
  O.insertEntity DB.messageTable $
    Message
      { messageProjectId = project
      , messageThread = thread
      , messageAuthor = EngineerAuthor
      , messageAsked = asked
      , messageBody = ""
      , messageReplyTo = Just to
      , messageState = Just ReplyWaiting
      , messageDetail = ""
      , messageBasis = Nothing
      , messageProposals = []
      , messageSubmission = Nothing
      , messageCancelRequested = False
      , messageFinishedAt = Nothing
      , messagePlan = Nothing
      }

{- | Cancels a reply: one not yet sent ends at once; one being answered is
cancelled at the provider by the worker, which records how it ended.
-}
cancelReply :: O.MonadOrville m => ProjectId -> MessageId -> m (Either T.Text ())
cancelReply project key =
  O.withTransaction $ do
    found <- lockedMessage key
    now <- liftIO Time.getCurrentTime
    case found of
      Just m | messageProjectId (DB.entity m) == project ->
        case messageState (DB.entity m) of
          Just ReplyWaiting -> do
            O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyCancelled, messageDetail = "Cancelled by you before it was sent.", messageFinishedAt = Just now, messageCancelRequested = True}
            pure (Right ())
          Just ReplyAnswering -> do
            O.updateEntity DB.messageTable key (DB.entity m) {messageCancelRequested = True}
            pure (Right ())
          _ -> pure (Left "That reply has ended already.")
      _ -> pure (Left "That reply is not this project's.")

{- | Asks again, for the thread's last reply that ended without an answer
(failed, cancelled or interrupted): a new reply to the same message.
-}
sendAgain :: O.MonadOrville m => ProjectId -> MessageId -> m (Either T.Text ())
sendAgain project key =
  O.withTransaction $ do
    found <- lockedMessage key
    case found of
      Just m
        | messageProjectId (DB.entity m) == project
        , Just state <- messageState (DB.entity m)
        , state `L.elem` [ReplyFailed, ReplyCancelled, ReplyInterrupted]
        , Just to <- messageReplyTo (DB.entity m) -> do
            existing <- threadMessages <$> loadThread project (messageThread (DB.entity m))
            case L.reverse existing of
              lastOne : _
                | DB.entityKey lastOne == key -> do
                    waitingReply project (messageThread (DB.entity m)) (messageAsked (DB.entity m)) to
                    pure (Right ())
              _ -> pure (Left "Only the last message of a conversation can be sent again.")
      _ -> pure (Left "That reply cannot be sent again.")

lockedMessage :: O.MonadOrville m => MessageId -> m (Maybe (DB.Entity Message))
lockedMessage key =
  O.findFirstEntityBy DB.messageTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) key)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

-- The worker ----------------------------------------------------------------------------

{- | After a stop: every reply left waiting or being answered is interrupted
(its invocation, if it had one, was settled by 'Lockstep.Engine.recoverRuns'
already). Nothing is sent again by itself.
-}
recoverConversations :: Engine -> IO ()
recoverConversations engine = do
  now <- Time.getCurrentTime
  db engine $ do
    open <- O.findEntitiesBy DB.messageTable (O.where_ (O.fieldIn DB.messageStateField (Just ReplyWaiting :| [Just ReplyAnswering])))
    for_ open $ \m ->
      O.updateEntity
        DB.messageTable
        (DB.entityKey m)
        (DB.entity m)
          { messageState = Just ReplyInterrupted
          , messageDetail = "Lockstep stopped before this was answered. Nothing is sent again by itself: send it again if you still want an answer."
          , messageFinishedAt = Just now
          }

{- | Answers waiting replies, each on a thread of its own, checking every
second; every 15 seconds it also tries again to confirm the end of any
conversation invocation left unsettled. When it stops, so does every thread
it started (their replies are interrupted at the next start).
-}
runConversations :: Engine -> IO ()
runConversations engine = do
  answering <- newMVar Map.empty
  let
    loop tick = do
      found <- trySync (db engine waitingReplies)
      case found of
        Left e -> engineLog engine ("conversation: " <> T.pack (show e))
        Right replies -> for_ replies (start . DB.entityKey)
      when (tick `mod` 15 == (14 :: Int)) $ do
        busy <- readMVar answering
        settled <- trySync (settleLeftOpen engine (Map.keys busy))
        case settled of
          Left e -> engineLog engine ("conversation: " <> T.pack (show e))
          Right () -> pure ()
      threadDelay 1000000
      loop (tick + 1)
    start key =
      modifyMVar_ answering $ \running ->
        if Map.member key running
          then pure running
          else do
            thread <- Async.async (answerOnce engine key `finally` modifyMVar_ answering (pure . Map.delete key))
            pure (Map.insert key thread running)
    -- Each thread is ended and waited for: none outlives the service's database pool.
    stopAll = do
      running <- readMVar answering
      for_ (Map.elems running) Async.cancel
  loop 0 `finally` stopAll
 where
  waitingReplies =
    O.findEntitiesBy DB.messageTable $
      O.where_ (O.fieldEquals DB.messageStateField (Just ReplyWaiting))
        <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)

-- | Conversation invocations not known to have ended whose reply no thread is answering now.
settleLeftOpen :: Engine -> [MessageId] -> IO ()
settleLeftOpen engine busy = do
  open <-
    db engine . O.findEntitiesBy DB.invocationTable . O.where_ $
      O.andExpr (O.fieldIsNull DB.invocationRunField) (O.fieldIn E.invocationStateField (E.InvocationRunning :| [E.InvocationUnsettled]))
  for_ open $ \i ->
    unless (maybe False (`L.elem` busy) (E.invocationMessage (DB.entity i))) $
      void (settleOpen engine i)

db :: Engine -> O.Orville a -> IO a
db engine =
  O.runOrville (enginePool engine)

-- | Sets the reply's detail while it waits (why it is not sent yet).
waitingBecause :: Engine -> MessageId -> T.Text -> IO ()
waitingBecause engine key reason =
  db engine . O.withTransaction $ do
    found <- lockedMessage key
    for_ found $ \m ->
      when (messageState (DB.entity m) == Just ReplyWaiting && messageDetail (DB.entity m) /= reason) $
        O.updateEntity DB.messageTable key (DB.entity m) {messageDetail = reason}

-- | Ends the reply (if it is still open) as the change makes it.
finishReply :: Engine -> MessageId -> (Message -> Message) -> IO ()
finishReply engine key change = do
  now <- Time.getCurrentTime
  db engine . O.withTransaction $ do
    found <- lockedMessage key
    for_ found $ \m ->
      when (maybe False replyOpen (messageState (DB.entity m))) $
        O.updateEntity DB.messageTable key ((change (DB.entity m)) {messageFinishedAt = Just now})

{- | One attempt at a waiting reply: it waits (saying why) while the gate is
closed or the account does not admit it; once admitted, it is answered.
-}
answerOnce :: Engine -> MessageId -> IO ()
answerOnce engine key = do
  found <- db engine (O.findEntity DB.messageTable key)
  limit <- db engine installationLimit
  case (found, limit) of
    (Just m, Just l) | messageState (DB.entity m) == Just ReplyWaiting -> do
      gate <- db engine (gateNow (engineState engine) (DB.entity l))
      case gate of
        Open -> prepare engine key (DB.entity m)
        closed -> waitingBecause engine key (waitingText (GateClosed closed))
    _ -> pure ()

data Prepared
  = Prepared
  { preparedView :: CommitView
  , preparedBasis :: Basis
  , preparedBrief :: ConversationBrief
  , preparedAsker :: HumanId
  }

prepare :: Engine -> MessageId -> Message -> IO ()
prepare engine key reply = do
  prepared <- briefFor engine reply
  case prepared of
    Left reason -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = reason})
    Right p -> do
      found <- db engine (O.findEntity DB.projectTable (messageProjectId reply))
      engineer <- db engine (engineerOf (messageProjectId reply))
      main <- db engine mainAccount
      case (found, main) of
        (Just project, Just account) -> do
          setting <- db engine (effectiveSetting (Project.projectWorkspaceId (DB.entity project)))
          let
            roles = maybe [] (\e -> effectiveRoles setting (DB.entity e) (DB.entityKey account)) engineer
            config = L.find ((== Conversation) . S.configRole) roles
            model = maybe (E.settingModel setting) S.configModel config
            effort = maybe (E.settingEffort setting) S.configEffort config
            accountKey = maybe (DB.entityKey account) S.configAccount config
          exchange <- newSubmissionKey
          let
            allowance = if messageAsked reply == AskedPlan then planAllowance else discussionAllowance
            record =
              E.Invocation
                { E.invocationRunId = Nothing
                , E.invocationRole = Conversation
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
                , E.invocationMessage = Just key
                }
          admitted <- db engine (admitInvocation accountKey allowance record)
          case admitted of
            Left reason -> waitingBecause engine key reason
            Right invocation -> do
              -- Only a reply still waiting is sent: one cancelled meanwhile is not.
              proceed <-
                db engine . O.withTransaction $ do
                  current <- lockedMessage key
                  case current of
                    Just m
                      | messageState (DB.entity m) == Just ReplyWaiting && not (messageCancelRequested (DB.entity m)) -> do
                          O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyAnswering, messageDetail = "", messageBasis = Just (preparedBasis p)}
                          pure True
                    _ -> pure False
              if proceed
                then invokeReply engine key reply p allowance (model, effort) invocation
                else do
                  now <- Time.getCurrentTime
                  db engine . O.withTransaction $ do
                    lockAccount accountKey
                    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
                      (DB.entity invocation)
                        { E.invocationState = E.InvocationSettled
                        , E.invocationOutcome = E.OutcomeCancelled
                        , E.invocationDetail = "Cancelled before it was sent: nothing reached the provider."
                        , E.invocationReported = Just E.UsageFinal
                        , E.invocationInputTokens = Just 0
                        , E.invocationOutputTokens = Just 0
                        , E.invocationFinishedAt = Just now
                        }
        _ -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = "The project or its provider account no longer exists."})

-- | The model call and how it ended, recorded on the invocation and the reply.
invokeReply :: Engine -> MessageId -> Message -> Prepared -> Int -> (Model, Maybe Effort) -> DB.Entity E.Invocation -> IO ()
invokeReply engine key reply p allowance (model, effort) invocation = do
  let
    plan = messageAsked reply == AskedPlan
    timeout = if plan then 1800 else 900
    request =
      RoleRequest
        { requestExchange = E.invocationExchange (DB.entity invocation)
        , requestModel = model
        , requestEffort = effort
        , requestTools = roleTools Conversation
        , requestSchema = if plan then jsonSchema planDocumentSchema else jsonSchema engineerAnswerSchema
        , requestSystem = if plan then planSystem else conversationSystem
        , requestPrompt = if plan then planPrompt (preparedBrief p) else conversationPrompt (preparedBrief p)
        , requestTimeoutSeconds = timeout
        }
    reserved = fromIntegral (E.invocationReserved (DB.entity invocation))
    over usage = maybe 0 usageTotal usage > allowance || (reserved > 0 && maybe 0 usageTotal usage > reserved)
    shouldCancel :: Maybe Usage -> IO Bool
    shouldCancel usage = do
      now <- db engine (O.findEntity DB.messageTable key)
      pure (maybe True (messageCancelRequested . DB.entity) now || over usage)
  result <- converse (engineMachinery engine) (preparedView p) request shouldCancel
  now <- Time.getCurrentTime
  cancelled <- maybe True (messageCancelRequested . DB.entity) <$> db engine (O.findEntity DB.messageTable key)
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
        _ | over usage -> (E.OutcomeOverLimit, "It used more than the " <> T.pack (show allowance) <> " tokens a reply may use, so it was cancelled.")
        RoleAnswered _ | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the reply's whole usage, so its answer was not used.")
        RoleAnswered _ -> (E.OutcomeAnswered, "")
        RoleMalformed d -> (E.OutcomeMalformed, d)
        RoleCancelled -> (E.OutcomeCancelled, if cancelled then "Cancelled by you." else "Cancelled.")
        RoleTimedOut -> (E.OutcomeTimedOut, "The Engineer did not answer within " <> T.pack (show (timeout `div` 60)) <> " minutes.")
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
        }
    when signedOut (for_ account recordSignInNeeded)
    case account of
      Just _ | signedOut -> pure ()
      Just a | limited -> void (recordProviderLimit a detail)
      Just a | outcome `L.elem` [E.OutcomeAnswered, E.OutcomeMalformed] -> clearProviderLimit a
      _ -> pure ()
  case (outcome, raw) of
    -- The account's limit, or its sign-in: the reply waits and is sent again once the account admits it.
    _
      | limited || signedOut ->
          db engine . O.withTransaction $ do
            current <- lockedMessage key
            for_ current $ \m ->
              when (messageState (DB.entity m) == Just ReplyAnswering && not (messageCancelRequested (DB.entity m))) $
                O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyWaiting, messageDetail = "Waiting: " <> T.take 300 detail}
    (E.OutcomeAnswered, Just value)
      | plan -> answeredPlan engine key reply p value
      | otherwise ->
          case FA.decode engineerAnswerSchema (Aeson.encode value) of
            Left problem -> failed ("The answer does not have the required shape: " <> T.pack problem)
            Right answer ->
              finishReply engine key $ \m ->
                m
                  { messageState = Just ReplyAnswered
                  , messageBody = T.strip (answerReply answer)
                  , messageProposals = boundedProposals (answerProposals answer)
                  , messageDetail = ""
                  }
    (E.OutcomeCancelled, _) | cancelled -> finishReply engine key (\m -> m {messageState = Just ReplyCancelled, messageDetail = detail})
    (E.OutcomeUnsettled, _) -> failed ("Lockstep could not confirm that the model call ended: " <> detail <> " Nothing new is sent to the provider until it can.")
    _ -> failed detail
 where
  failed reason =
    finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = if T.null reason then "The Engineer could not answer." else reason})

-- | A proposed plan: kept as the project's plan draft, and the reply says so.
answeredPlan :: Engine -> MessageId -> Message -> Prepared -> Aeson.Value -> IO ()
answeredPlan engine key reply p value =
  case FA.decode planDocumentSchema (Aeson.encode value) of
    Left problem -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = "The plan does not have the required shape: " <> T.pack problem})
    Right document -> do
      let
        units = documentUnits document
        phases = L.length (L.nub (fmap (T.strip . unitDocPhase) units))
        summary =
          T.strip (fromMaybe "" (documentSummary document))
            <> "\n\nI proposed an implementation plan of "
            <> T.pack (show (L.length units))
            <> " Work Units in "
            <> T.pack (show phases)
            <> (if phases == 1 then " phase" else " phases")
            <> ". It is a draft: review and edit it under Requirements & plan, then approve it to put its work in the queue."
      recorded <-
        db engine . O.withTransaction $ do
          made <- recordProposedPlan (preparedAsker p) (messageProjectId reply) key document
          for_ made $ \plan -> recordPlanNotice (messageProjectId reply) plan (T.strip (fromMaybe "" (documentSummary document)))
          pure made
      case recorded of
        Left reason -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = reason})
        Right plan -> finishReply engine key (\m -> m {messageState = Just ReplyAnswered, messageBody = T.strip summary, messagePlan = Just plan, messageDetail = ""})

-- The brief -------------------------------------------------------------------------------

-- | Everything the Engineer is told, the commit its tools read, and the reply's basis.
briefFor :: Engine -> Message -> IO (Either T.Text Prepared)
briefFor engine reply = do
  let
    project = messageProjectId reply
  found <- db engine (O.findEntity DB.projectTable project)
  repository <- db engine (repositoryOf project)
  asked <- maybe (pure Nothing) (db engine . O.findEntity DB.messageTable) (messageReplyTo reply)
  case (found, repository, asked) of
    (Just p, Just r, Just question)
      | HumanAuthor human <- messageAuthor (DB.entity question) -> do
          let
            config = Project.projectConfiguration (DB.entity p)
            path = hostPathToFilePath (Repository.repositoryPath (DB.entity r))
          commit <- conversationCommit path config (DB.entity r)
          case commit of
            Left reason -> pure (Left reason)
            Right c -> do
              records <- db engine (projectRecords project)
              focus <- db engine (focusOf project (messageThread reply))
              history <- db engine (historyBefore project (messageThread reply) (DB.entityKey question))
              let
                (requirements, draft, decisions, plan, queue) = records
                unitRevision =
                  case focus of
                    (_, revision) -> revision
                brief =
                  ConversationBrief
                    { talkProject = Project.projectNameToText (Project.projectName (DB.entity p))
                    , talkDescription = Project.projectDescription (DB.entity p)
                    , talkConstraints = configConstraints config
                    , talkBuild = configBuildCommand config
                    , talkTest = configTestCommand config
                    , talkCommit = commitIdText c
                    , talkRequirements = (\x -> (fromMaybe 0 (requirementsNumber x), requirementsBody x)) <$> requirements
                    , talkDraftRequirements = draft
                    , talkDecisions = decisions
                    , talkPlan = plan
                    , talkQueue = queue
                    , talkFocus = fst focus
                    , talkHistory = history
                    , talkMessage = messageBody (DB.entity question)
                    }
                basis =
                  Basis
                    { basisCommit = Just c
                    , basisRequirements = requirementsNumber =<< requirements
                    , basisPlan = fst <$> plan
                    , basisUnitRevision = unitRevision
                    }
              pure (Right (Prepared (CommitView path c) basis brief human))
    (_, Nothing, _) -> pure (Left "The project has no repository to read.")
    _ -> pure (Left "The message this reply answers is gone.")

repositoryOf :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Repository.Repository))
repositoryOf project = do
  engineer <- engineerOf project
  case engineer of
    Nothing -> pure Nothing
    Just e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey (e :: DB.Entity Engineer.Engineer))))

{- | The commit the conversation reads: what Lockstep accepted last (its
development head), or before any work, the base branch's commit.
-}
conversationCommit :: FilePath -> ProjectConfiguration -> Repository.Repository -> IO (Either T.Text CommitId)
conversationCommit path config repository =
  case Repository.repositoryDevelopmentHead repository of
    Just head' -> pure (Right head')
    Nothing
      | Repository.repositorySetup repository /= Repository.SetupReady -> pure (Left "The project's repository is not ready yet, so the Engineer cannot read it. Open the project to see why.")
      | otherwise -> do
          let
            base =
              case configBaseBranch config of
                Just b -> Just (branchNameToText b)
                Nothing -> Repository.inspectionBranch =<< Repository.repositoryInspection repository
          found <- maybe (pure (Right Nothing)) (branchCommit path) base
          pure $ case found of
            Right (Just raw) | Just c <- commitIdFromText raw -> Right c
            _ -> Left "The repository has no commit on its base branch for the Engineer to read."

-- | The approved requirements, a draft being written, the agreed decisions, the approved plan and the queue.
projectRecords ::
  O.MonadOrville m =>
  ProjectId ->
  m (Maybe Requirements, Maybe T.Text, [(T.Text, T.Text)], Maybe (Int32, [T.Text]), [T.Text])
projectRecords project = do
  requirements <- fmap DB.entity <$> approvedRequirements project
  draft <-
    O.findFirstEntityBy DB.requirementsTable . O.where_ $
      O.andExpr (O.fieldEquals DB.requirementsProjectField project) (O.fieldEquals DB.requirementsStateField DocDraft)
  decisions <- agreedDecisions project
  plan <- fmap DB.entity <$> approvedPlan project
  queue <- loadQueue project
  let
    titleOf u = WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u))
    planLines document =
      [ unitDocPhase u <> "." <> unitDocSubphase u <> " [" <> unitDocId u <> "] " <> unitDocTitle u <> dependsText (fmap dependencyKey (unitDocDependencies u))
      | u <- documentUnits document
      ]
    queueLines =
      [ "- [" <> columnLabel (WorkUnit.workUnitColumn (DB.entity u)) <> "] " <> titleOf u
      | u <- L.take 80 (queueUnits queue)
      ]
  pure
    ( requirements
    , T.take 20000 . requirementsBody . DB.entity <$> draft
    , [(decisionTitle d, decisionBody d) | d <- fmap DB.entity decisions]
    , (\x -> (fromMaybe 0 (planNumber x), planLines (planDocument x))) <$> plan
    , queueLines
    )
 where
  dependsText keys =
    if L.null keys then "" else " (after " <> T.intercalate ", " keys <> ")"
  dependencyKey =
    dependencyDocId

-- | What the thread is about, for the Engineer, and in a Work Unit's thread the unit's revision.
focusOf :: O.MonadOrville m => ProjectId -> Thread -> m (T.Text, Maybe Int32)
focusOf project thread =
  case thread of
    ProjectThread -> pure ("The project as a whole: what to build, how, and in what order.", Nothing)
    UnitThread unit -> do
      found <- O.findEntity DB.workUnitTable unit
      pure $ case found of
        Just u | WorkUnit.workUnitProjectId (DB.entity u) == project -> (unitText (DB.entity u), Just (revisionNumber (DB.entity u)))
        _ -> ("A Work Unit that no longer exists.", Nothing)
    ReviewThread unit run -> do
      found <- O.findEntity DB.workUnitTable unit
      evidence <- runEvidence project run
      let
        result =
          case evidence of
            Nothing -> "Its result is no longer recorded."
            Just e ->
              T.unlines $
                [ "## The result under review"
                , "The run ended: " <> E.runMessage (DB.entity (summaryRun (evidenceSummary e)))
                , maybe "Not accepted." (\c -> "Accepted as commit " <> commitIdText c <> " (your tools read the project as accepted last, which may be later).") (E.runAccepted (DB.entity (summaryRun (evidenceSummary e))))
                ]
                  <> case L.reverse (evidenceContracts e) of
                    c : _ -> ["Its Contract (revision " <> T.pack (show (E.contractRevision c)) <> "): " <> T.take 4000 (contractSummary (E.contractBody c))]
                    [] -> []
                  <> ["Checks: " <> T.intercalate "; " [E.checkName c <> " exited " <> maybe "without status" (T.pack . show) (E.checkExit c) | c <- L.take 40 (evidenceChecks e)] | not (L.null (evidenceChecks e))]
      pure $ case found of
        Just u -> (unitText (DB.entity u) <> "\n" <> result, Just (revisionNumber (DB.entity u)))
        Nothing -> (result, Nothing)
 where
  unitText u =
    T.unlines
      [ "## Work Unit: " <> WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle u) <> " (" <> columnLabel (WorkUnit.workUnitColumn u) <> ")"
      , WorkUnit.workUnitDescription u
      , "### Acceptance"
      , WorkUnit.workUnitAcceptance u
      ]
  revisionNumber u =
    case WorkUnit.workUnitRevision u of
      WorkUnit.Revision n -> n

-- | The thread's last messages before the one answered, oldest first.
historyBefore :: O.MonadOrville m => ProjectId -> Thread -> MessageId -> m [(T.Text, T.Text)]
historyBefore project thread question = do
  messages <- threadMessages <$> loadThread project thread
  let
    before = L.takeWhile ((/= question) . DB.entityKey) messages
    spoken = [m | m <- fmap DB.entity before, isNothing (messageState m) || messageState m == Just ReplyAnswered]
  pure [(speaker m, T.take 4000 (messageBody m)) | m <- L.drop (L.length spoken - 20) spoken]
 where
  speaker m =
    case messageAuthor m of
      HumanAuthor _ -> "Person"
      EngineerAuthor -> "Engineer"
