{-# LANGUAGE OverloadedStrings #-}

{- | A project's conversation with its Engineer (R4).

A person's message is recorded with the Engineer's reply at once, the reply
waiting to be sent ('sendMessage'); nothing is sent from the request itself. A
worker ('runConversations') answers waiting replies, each on its own thread:
it waits while any invocation remains unconfirmed, a folder change drains,
or the provider account
does not admit it ('admitGated': the gate is decided at the claim itself,
under the same account lock, concurrency, cooldown, hold and allowance the
engineering roles have). The model call is an ordinary invocation bound to the
reply instead of a run: it is settled, and recovered after a stop, as theirs
are ('settleOpen'), and it is never a writer. Its tools read one commit's
files on the host ('CommitView'), and only while the repository is still the
one authorized and recognized ('readAuthorized'), so the conversation cannot
change the project nor read another.

Once its call is settled (its usage recorded whatever follows), a reply is
published in one transaction with the project's row and its own locked: a
cancellation requested before then wins (the reply is cancelled, even if the
provider answered or refused it), and a proposed plan, its notice and the
reply are recorded together.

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
  , readableReply
  , historyBefore
  , threadOf
  , sendMessage
  , convertMessage
  , cancelReply
  , sendAgain
  , runConversations
  , recoverConversations
  , discussionAllowance
  , planAllowance
  , openReplies
  , newSubmissionKey
  ) where

import Control.Applicative ((<|>))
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
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe, mapMaybe)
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
  ( admitGated
  , clearProviderLimit
  , configurationProblems
  , conversationGate
  , costOverrun
  , effectiveRoles
  , engineerOf
  , installationLimit
  , lockAccount
  , mainAccount
  , providerAccounts
  , recordIntegrationIncident
  , recordProviderLimit
  , recordSignInNeeded
  , storedOutcome
  )
import Lockstep.Data.BranchName (branchNameToText)
import Lockstep.Data.Conversation
  ( Asked (..)
  , Author (..)
  , Basis (..)
  , DraftSeen (..)
  , EngineerAnswer (..)
  , Message (..)
  , Proposal (..)
  , ReplyState (..)
  , Thread (..)
  , emptyBasis
  , engineerAnswerSchema
  , maxMessageLength
  , proposalKindLabel
  , replyOpen
  , threadKind
  , validProposals
  )
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.JsonSchema (jsonSchema)
import Lockstep.Data.Planning (Decision (..), DependencyDoc (..), DocState (..), Plan (..), PlanDocument (..), PlanPart (..), PlanUnitDoc (..), Requirements (..), planEntries, planPartSchema)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.ProjectConfiguration (ProjectConfiguration (..))
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Roles (Contract (..))
import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Instructions (..))
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.CommitView (CommitView (..))
import Lockstep.Effects.GitSupervisor (branchCommit, holdsCommit)
import Lockstep.Effects.Provider (RoleRequest (..), instructionsAdded)
import Lockstep.Engine (Engine (..), chooseAccount, effectiveSetting, lockEngineer, settleOpen, trySync, withUsage)
import Lockstep.Engine.Machinery (Checkpoint (..), Machinery (..), RoleEnding (..), RoleResult (..))
import Lockstep.Engine.Prompts (ConversationBrief (..), conversationPrompt, conversationSystem, planPrompt, planSystem)
import Lockstep.Kernel.Engineering (Effort, Model, Role (..), Usage, reportedComplete, reportedUsage, roleTools, usageTotal)
import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText, commitIdText)
import Lockstep.Kernel.Identity (HumanId, MessageId (..), ProjectId (..), ProviderAccountId, RunId, WorkUnitId (..), identityText)
import Lockstep.Kernel.Plan (entryKeyText, maxEntries, planProblems)
import Lockstep.Kernel.Provider (Provider (..), noOptions)
import Lockstep.Kernel.Queue (Edge (..), columnLabel, dependencyKindText)
import Lockstep.Kernel.Schedule (Gate (..), Waiting (..), rateLimited, signInRequired, waitingText)
import Lockstep.Notices (recordPlanNotice)
import Lockstep.Planning (PlanBasis (..), agreedDecisions, approvedPlan, approvedRequirements, basisChanges, currentBasis, draftSeen, recordProposedPlan)
import Lockstep.Projects (lockFolders, seenGitDirectory)
import Lockstep.Runs (RunEvidence (..), RunSummary (..), runEvidence)
import Lockstep.Skills (instructionsOf)
import Lockstep.WorkQueue (Queue (..), loadQueue, queueEdges)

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

-- Keep proposal indexes atomic. When a set cannot be captured safely, the
-- entire answer remains readable and available for conversion into a plan.
discussionReply :: EngineerAnswer -> Message -> Message
discussionReply answer reply =
  let
    proposals = answerProposals answer
    valid = validProposals proposals
    inline p = T.intercalate "\n" ([proposalKindLabel (proposalKind p) <> " · " <> proposalTitle p, proposalText p] <> ["Acceptance: " <> a | Just a <- [proposalAcceptance p]])
  in
    reply
      { messageState = Just ReplyAnswered
      , messageBody = T.intercalate "\n\n" (T.strip (answerReply answer) : if valid then [] else fmap inline proposals)
      , messageProposals = if valid then proposals else []
      , messageDetail = if valid then "" else "Suggestions are shown as text because they exceed the limits or lack a title or description. No Work Units were added."
      }

-- Older versions rejected the entire discussion for invalid suggestions.
-- Recover only this failure from its own settled answer, without changing
-- the historical message, invoking a provider or exposing capture actions.
readableReply :: O.MonadOrville m => DB.Entity Message -> m (DB.Entity Message)
readableReply row
  | EngineerAuthor <- messageAuthor m
  , messageAsked m == AskedDiscussion
  , messageState m == Just ReplyFailed
  , not (messageCancelRequested m)
  , messageDetail m == "Invalid suggestions. Return at most 60, with nonempty titles up to 200 characters and descriptions and acceptance up to 8000 characters. No suggestions were added." = do
      attempts <- O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just (DB.entityKey row))))
      pure $ case answeredParts (fmap DB.entity attempts) of
        [attempt]
          | E.invocationState attempt == E.InvocationSettled
          , E.invocationRole attempt == Conversation
          , isNothing (E.invocationRunId attempt)
          , Just raw <- E.invocationAnswer attempt
          , Right answer <- FA.decode engineerAnswerSchema (LBS.fromStrict (TE.encodeUtf8 raw))
          , not (validProposals (answerProposals answer)) ->
              row {DB.entity = discussionReply answer m}
        _ -> row
  | otherwise = pure row
 where
  m = DB.entity row

loadThread :: O.MonadOrville m => ProjectId -> Thread -> m ThreadView
loadThread project thread = do
  messages <- O.findEntitiesBy DB.messageTable (threadCondition project thread) >>= traverse readableReply
  let
    -- Legacy prompts and replies can share a transaction timestamp. Anchor
    -- each reply to its prompt before ordering retries within that group.
    byId = Map.fromList [(DB.entityKey m, m) | m <- messages]
    order m =
      let
        -- A human conversion cites its source as provenance, not a parent.
        parent
          | EngineerAuthor <- messageAuthor (DB.entity m)
          , Just key <- messageReplyTo (DB.entity m)
          , Just prompt <- Map.lookup key byId
          , HumanAuthor _ <- messageAuthor (DB.entity prompt) =
              prompt
          | otherwise = m
      in
        (messageOrdinal (DB.entity m), DB.entityInsertedAt parent, DB.entityKey parent, DB.entityKey m /= DB.entityKey parent, DB.entityInsertedAt m, DB.entityKey m)
  pure (ThreadView (L.sortOn order messages))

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
sendMessage human project thread asked = submitMessage human project thread asked Nothing

-- The route has scoped the selected message to its project and thread.
-- Copy only server-held content, preserving the original mixed proposal indexes.
convertMessage :: O.MonadOrville m => HumanId -> ProjectId -> MessageId -> Message -> T.Text -> m (Either T.Text MessageId)
convertMessage human project key source token
  | messageProjectId source /= project || messageState source /= Just ReplyAnswered || T.null token = pure (Left "Select an answered message in this project.")
  | otherwise = submitMessage human project ProjectThread AskedPlan (Just key) guidance (T.take 20 token <> "-plan-" <> identityText key)
 where
  guidance = T.unlines (["Selected reply " <> identityText key, messageBody source] <> [T.unlines ["Proposal " <> T.pack (show i) <> " · " <> proposalKindLabel (proposalKind p), proposalTitle p, proposalText p, "Acceptance: " <> fromMaybe "" (proposalAcceptance p)] | (i, p) <- L.zip [0 :: Int ..] (messageProposals source)])

submitMessage :: O.MonadOrville m => HumanId -> ProjectId -> Thread -> Asked -> Maybe MessageId -> T.Text -> T.Text -> m (Either T.Text MessageId)
submitMessage human project thread asked source body submission
  | T.null (T.strip body) && asked == AskedDiscussion = pure (Left "Write a message first.")
  | isNothing source && T.length body > maxMessageLength = pure (Left (T.pack ("A message must be no longer than " <> show maxMessageLength <> " characters.")))
  | T.null submission || T.length submission > 64 = pure (Left "The form is out of date. Reload the page and send it again.")
  | otherwise =
      O.withTransaction $ do
        lockProjectRow project
        already <- O.findFirstEntityBy DB.messageTable (O.where_ (O.fieldEquals DB.messageSubmissionField (Just submission)))
        existing <- threadMessages <$> loadThread project thread
        requirements <- approvedRequirements project
        let
          acceptedBody = if T.null (T.strip body) then "Propose an implementation plan from the approved requirements." else T.strip body
        case already of
          Just m
            | messageAuthor (DB.entity m) == HumanAuthor human
                && messageAsked (DB.entity m) == asked
                && messageBody (DB.entity m) == acceptedBody
                && messageProjectId (DB.entity m) == project
                && messageThread (DB.entity m) == thread
                && messageReplyTo (DB.entity m) == source ->
                pure (Right (DB.entityKey m))
            | otherwise -> pure (Left "That submission already recorded a different message. Check the conversation, then copy your draft and reload the page to send it separately.")
          Nothing
            | L.any (maybe False replyOpen . messageState . DB.entity) existing ->
                pure (Left "The Engineer has not finished answering the last message. Wait for it, or cancel it.")
            | asked == AskedPlan && isNothing requirements && isNothing source ->
                pure (Left "Approve the requirements first: the plan is made from them.")
            | otherwise -> do
                sent <-
                  O.insertAndReturnEntity DB.messageTable $
                    Message
                      { messageProjectId = project
                      , messageThread = thread
                      , messageAuthor = HumanAuthor human
                      , messageAsked = asked
                      , messageBody = acceptedBody
                      , messageReplyTo = source
                      , messageState = Nothing
                      , messageDetail = ""
                      , messageBasis = Nothing
                      , messageProposals = []
                      , messageSubmission = Just submission
                      , messageCancelRequested = False
                      , messageFinishedAt = Nothing
                      , messageOrdinal = Just (fromIntegral (L.length existing) + 1)
                      , messagePlan = Nothing
                      }
                waitingReply project thread asked (DB.entityKey sent) (L.length existing + 2)
                pure (Right (DB.entityKey sent))

-- | The project's row, locked: the lock for its conversation too, one change at a time.
lockProjectRow :: O.MonadOrville m => ProjectId -> m ()
lockProjectRow project =
  void . O.findFirstEntityBy DB.projectTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

{- | A new reply, waiting to be sent (the project locked). A plan reply
records the plan draft as the request finds it, before anything is sent: the
plan it proposes never replaces a draft the person changed since
('recordProposedPlan').
-}
waitingReply :: O.MonadOrville m => ProjectId -> Thread -> Asked -> MessageId -> Int -> m ()
waitingReply project thread asked to ordinal = do
  seen <- draftSeen project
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
      , messageBasis =
          if asked == AskedPlan
            then Just emptyBasis {basisDraft = Just (maybe (DraftSeen Nothing 0) (\(plan, edits) -> DraftSeen (Just plan) edits) seen)}
            else Nothing
      , messageProposals = []
      , messageSubmission = Nothing
      , messageCancelRequested = False
      , messageFinishedAt = Nothing
      , messageOrdinal = Just (fromIntegral ordinal)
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
Serialized with every other change of the project's conversation, as
'sendMessage' is (the project's row, then the reply's): a new message and a
retry never both find the thread free and both leave a reply open.
-}
sendAgain :: O.MonadOrville m => ProjectId -> MessageId -> m (Either T.Text ())
sendAgain project key =
  O.withTransaction $ do
    lockProjectRow project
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
                | L.any (maybe False replyOpen . messageState . DB.entity) existing ->
                    pure (Left "The Engineer has not finished answering the last message. Wait for it, or cancel it.")
                | DB.entityKey lastOne == key && messageState (DB.entity lastOne) /= Just ReplyAnswered -> do
                    waitingReply project (messageThread (DB.entity m)) (messageAsked (DB.entity m)) to (L.length existing + 1)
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
  -- A Bard's briefing is settled by its own worker ('Lockstep.Bard').
  for_ (L.filter ((/= Bard) . E.invocationRole . DB.entity) open) $ \i ->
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
    (Just m, Just _) | messageState (DB.entity m) == Just ReplyWaiting -> do
      gate <- db engine (conversationGate (engineState engine))
      case gate of
        Open -> prepare engine key (DB.entity m)
        closed -> waitingBecause engine key (waitingText (GateClosed closed))
    _ -> pure ()

-- Only settled answers to this exact reply participate. Rate-limit attempts
-- count against the shared ledger but do not consume a part number.
answeredParts :: [E.Invocation] -> [E.Invocation]
answeredParts = L.sortOn E.invocationAttempt . L.filter ((== E.OutcomeAnswered) . E.invocationOutcome)

decodePart :: E.Invocation -> Either T.Text PlanPart
decodePart attempt =
  case E.invocationAnswer attempt of
    Nothing -> Left "Missing plan part."
    Just raw -> case FA.decode planPartSchema (LBS.fromStrict (TE.encodeUtf8 raw)) of
      Left problem -> Left ("The plan does not have the required shape: " <> T.pack problem)
      Right part -> Right part

continuation :: [E.Invocation] -> T.Text
continuation attempts =
  let
    parts = rights (fmap decodePart attempts)
  in
    T.unlines (["", "Continue with part " <> T.pack (show (1 + L.length parts)) <> " of " <> T.pack (show (fromMaybe 1 (partCount =<< listToMaybe parts))) <> ". Already received (do not repeat):"] <> [unitDocId u <> " · " <> unitDocTitle u <> " requires " <> T.intercalate ", " (fmap dependencyDocId (unitDocDependencies u)) | part <- parts, u <- partUnits part])

assemble :: [E.Invocation] -> Either T.Text (Maybe PlanDocument)
assemble attempts = do
  parts <- traverse decodePart attempts
  let
    count = fromIntegral (L.length parts)
    units = L.concatMap partUnits parts
    keys = fmap (T.strip . unitDocId) units
    total = case parts of
      first : _ -> fromMaybe 1 (partCount first)
      [] -> 0
    numbered i part = (partNumber part == Just i && partCount part == Just total) || (total == 1 && isNothing (partNumber part) && isNothing (partCount part))
    summary = T.intercalate "\n" (mapMaybe partSummary parts)
  if total < 1 || total > 10 || count > total || not (L.and (L.zipWith numbered [1 ..] parts)) || L.any (L.null . partUnits) parts
    then Left "Missing, empty or conflicting plan part. No partial plan was saved."
    else
      if L.length keys /= L.length (L.nub keys) || L.length units > maxEntries || L.any ((> 20) . L.length . unitDocDependencies) units
        then Left "Duplicate keys or plan exceeds 60 units or 20 prerequisites per unit."
        else if count < total then Right Nothing else Right (Just (PlanDocument (if T.null summary then Nothing else Just summary) units))

data Prepared
  = Prepared
  { preparedView :: CommitView
  , preparedBasis :: Basis
  , preparedBrief :: ConversationBrief
  , preparedAsker :: HumanId
  , preparedRepository :: DB.Entity Repository.Repository
  }

staleAssembly :: T.Text
staleAssembly = "Plan basis, draft or routing changed. No partial plan was published."

-- Called with folders, project and reply locked. Recheck the actual input
-- even after the last call, when there will be no next admission.
assemblyCurrent :: O.MonadOrville m => ProjectId -> Prepared -> E.Invocation -> [E.Invocation] -> m Bool
assemblyCurrent project prepared actual prior = do
  engineer <- lockEngineer project
  found <- O.findEntity DB.projectTable project
  repository <- repositoryOf project
  main <- mainAccount
  case (found, repository, main) of
    (Just row, Just repo, Just primary) -> do
      let
        projectRow = DB.entity row
        Project.QueueRevision version = Project.projectQueueRevision projectRow
        basis = preparedBasis prepared
        matches a =
          E.invocationAccount a == E.invocationAccount actual
            && E.invocationModel a == E.invocationModel actual
            && E.invocationEffort a == E.invocationEffort actual
            && E.invocationOptions a == E.invocationOptions actual
            && E.invocationInstructions a == E.invocationInstructions actual
      now <- currentBasis project
      seen <- draftSeen project
      let
        draft = maybe (DraftSeen Nothing 0) (\(plan, edits) -> DraftSeen (Just plan) edits) seen
      setting <- effectiveSetting (Project.projectWorkspaceId projectRow)
      accounts <- providerAccounts
      skills <- instructionsText <$> instructionsOf project Planner
      let
        config = L.find ((== Planner) . S.configRole) (effectiveRoles setting accounts (fmap DB.entity engineer) (DB.entityKey primary))
        options = config >>= S.configOptions
        added = instructionsAdded skills (fromMaybe noOptions options)
        configured = maybe (DB.entityKey primary) S.configAccount config
        allowed = Just configured == E.invocationAccount actual || (isJust (E.invocationAccount actual) && E.invocationAccount actual == (config >>= S.configFallback))
      authorized <- liftIO (checkRepository (preparedRepository prepared) repository)
      commit <- case authorized of
        Left reason -> pure (Left reason)
        Right () -> liftIO (conversationCommit (hostPathToFilePath (Repository.repositoryPath (DB.entity repo))) (Project.projectConfiguration projectRow) (DB.entity repo) Nothing)
      pure
        ( L.all matches prior
            && allowed
            && E.invocationModel actual == maybe (E.settingModel setting) S.configModel config
            && E.invocationEffort actual == maybe (E.settingEffort setting) S.configEffort config
            && E.invocationOptions actual == options
            && E.invocationInstructions actual == (if T.null added then Nothing else Just added)
            && basisQueueRevision basis == Just version
            && basisCommit basis == either (const Nothing) Just commit
            && basisDraft basis == Just draft
            && basisRequirements basis == basisRequirementsRevision now
            && basisPlan basis == basisPlanRevision now
            && basisDecisions basis == basisDecisionIds now
        )
    _ -> pure False

-- | How a reply's admission ended.
data Admission
  = -- | admitted: the reply is being answered, against this basis, within what is left of its allowance
    Admitted (DB.Entity E.Invocation) Basis Int T.Text
  | -- | not admitted (nothing recorded or reserved): why it waits
    Waits T.Text
  | -- | not sent again by itself: why (the reply ends; a person may send it again)
    NotResent T.Text
  | -- | cancelled or ended meanwhile: nothing is sent
    NoLongerWaiting

{- | What a reply's earlier attempts used, from their durable record: the
tokens known, or Nothing once any attempt's whole usage is unknown (what it
may still use then cannot be known).
-}
replyLedger :: [E.Invocation] -> Maybe Int
replyLedger attempts
  | L.all E.usageComplete attempts = Just (L.sum (maybe 0 usageTotal . E.invocationUsage <$> attempts))
  | otherwise = Nothing

-- | The tokens one reply may use in all, across every automatic attempt.
replyAllowance :: Asked -> Int
replyAllowance asked =
  if asked == AskedPlan then planAllowance else discussionAllowance

-- | Why a reply is not sent again by itself, and what sending it again means.
notResent :: Asked -> T.Text -> T.Text
notResent asked why =
  why
    <> " so Lockstep does not send it again by itself. Send it again to start it anew, with a new allowance of "
    <> T.pack (show (replyAllowance asked))
    <> " tokens."

{- | Admits a waiting reply, in one transaction, taking what a run's claim
takes in the same order: folder authorization first ('lockFolders': a change
of folders is published either before this decision, so the gate sees it
waiting, or after the invocation is recorded, so publication sees it running
and defers), then the project snapshot and the reply's row (a cancellation is decided before admission
or after it, never in between), then the account and the installation's gate
at the claim itself ('admitGated'). Chat and plan drafts remain available
during an engineering pause. An admitted reply is answered with the
basis of its brief (and, for a plan, the plan draft its request found).

An automatic attempt (after the account's limit or its sign-in) goes on with
what is left of the reply's one allowance ('replyAllowance'), as the reply's
earlier attempts recorded it ('replyLedger'), whatever the account's own cap:
a reply whose allowance is used up, or whose earlier attempt's whole usage is
unknown, is not sent again by itself ('NotResent').
-}
admitReply :: O.MonadOrville m => FilePath -> ProjectId -> MessageId -> Prepared -> ProviderAccountId -> E.Invocation -> m Admission
admitReply stateDirectory project key prepared account record =
  O.withTransaction $ do
    lockFolders
    -- FOR SHARE excludes queue and basis writers (FOR UPDATE), but permits
    -- the FK key-share check when settlement holds the account we need and
    -- inserts a provider notice for this project. Admission never edits it.
    void . O.findFirstEntityBy DB.projectTable $
      O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) project)
        <> O.forRowLock (Expr.rowLockingClause Expr.shareStrength Nothing Nothing)
    current <- lockedMessage key
    case current of
      Just m
        | messageState (DB.entity m) == Just ReplyWaiting && not (messageCancelRequested (DB.entity m)) -> do
            attempts <- fmap DB.entity <$> O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just key)))
            let
              basis = preparedBasis prepared
              asked = messageAsked (DB.entity m)
              allowance = replyAllowance asked
              prior = answeredParts attempts
              saved = messageBasis (DB.entity m)
              continuing = asked == AskedPlan && not (L.null prior)
              frozen = basis {basisDraft = basisDraft =<< saved}
              reminder = if continuing then continuation prior else ""
            currentPart <-
              if continuing
                then assemblyCurrent project prepared {preparedBasis = frozen} record {E.invocationAccount = Just account} prior
                else pure True
            case replyLedger attempts of
              _ | continuing && (saved /= Just frozen || not currentPart) -> pure (NotResent staleAssembly)
              Nothing -> pure (NotResent (notResent asked "An earlier attempt at this reply ended without its whole usage reported, so what it may still use cannot be known;"))
              Just used
                | used >= allowance -> pure (NotResent (notResent asked ("Its attempts used its whole allowance of " <> T.pack (show allowance) <> " tokens,")))
                | otherwise -> do
                    admitted <- admitGated stateDirectory account (allowance - used) record {E.invocationAttempt = fromIntegral (L.length attempts)}
                    case admitted of
                      Left reason -> pure (Waits reason)
                      Right invocation -> do
                        let
                          stored = basis {basisDraft = basisDraft =<< messageBasis (DB.entity m)}
                        O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyAnswering, messageDetail = "", messageBasis = Just stored}
                        pure (Admitted invocation stored (allowance - used) reminder)
      _ -> pure NoLongerWaiting

prepare :: Engine -> MessageId -> Message -> IO ()
prepare engine key reply = do
  repository <- db engine (repositoryOf (messageProjectId reply))
  case repository of
    Just r | awaitsFolderCheck (DB.entity r) -> do
      visible <- seenGitDirectory (Repository.repositoryPath (DB.entity r))
      if isJust visible
        then waitingBecause engine key "Waiting for Lockstep to check the project's folder again (as it does after a restart) before the Engineer reads it."
        else finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = unobservable})
    _ -> prepareChecked engine key reply
 where
  unobservable =
    "Lockstep cannot see the project's Git directory from where it runs, so it cannot confirm that the repository the Engineer would read is the one you authorized. The Engineer reads nothing of it. Open the project to check its folder."

{- | A repository set up and recognized, whose Git directory Lockstep has not
confirmed since its folders were last asked about (after a restart, or since
it was set up): a reply waits for that confirmation rather than failing
('Lockstep.Projects.confirmSeen'). One whose directory was confirmed and has
changed since is refused by 'readAuthorized'.
-}
awaitsFolderCheck :: Repository.Repository -> Bool
awaitsFolderCheck repository =
  Repository.repositorySetup repository == Repository.SetupReady
    && isJust (Repository.repositoryGitIdentity repository)
    && isNothing (Repository.repositorySeenGitDirectory repository)

prepareChecked :: Engine -> MessageId -> Message -> IO ()
prepareChecked engine key reply = do
  prepared <- briefFor engine reply
  case prepared of
    Left reason -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = reason})
    Right p | messageAsked reply == AskedPlan && isNothing (basisRequirements (preparedBasis p)) -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = "Request saved. Approve requirements, then send again."})
    Right p -> do
      found <- db engine (O.findEntity DB.projectTable (messageProjectId reply))
      engineer <- db engine (engineerOf (messageProjectId reply))
      main <- db engine mainAccount
      case (found, main) of
        (Just project, Just account) -> do
          setting <- db engine (effectiveSetting (Project.projectWorkspaceId (DB.entity project)))
          accounts <- db engine providerAccounts
          let
            roles = effectiveRoles setting accounts (fmap DB.entity engineer) (DB.entityKey account)
            -- A proposed plan is planning work: it is routed as Planning is, a reply as Conversation.
            activity = if messageAsked reply == AskedPlan then Planner else Conversation
            config = L.find ((== activity) . S.configRole) roles
            model = maybe (E.settingModel setting) S.configModel config
            effort = maybe (E.settingEffort setting) S.configEffort config
            accountKey = maybe (DB.entityKey account) S.configAccount config
          -- The activity's Skills for the project as they are now.
          skills <- instructionsText <$> db engine (instructionsOf (messageProjectId reply) activity)
          exchange <- newSubmissionKey
          let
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
                , E.invocationRuntime = Nothing
                , E.invocationProvider = ClaudeCode
                , E.invocationOptions = config >>= S.configOptions
                , E.invocationBudgetMicros = Nothing
                , E.invocationCostMicros = Nothing
                , E.invocationInstructions =
                    let
                      added = instructionsAdded skills (fromMaybe noOptions (config >>= S.configOptions))
                    in
                      if T.null added then Nothing else Just added
                }
          {- Its configuration as it is now is checked again at the claim (an
          explicit model, effort or option the provider does not offer, or a
          fallback it may not use, is never sent), and the account is chosen by
          the same policy as a run's ('chooseAccount'): only an explicitly
          chosen, compatible subscription fallback, only while the account
          itself cannot take the work; nothing is sent on an account whose
          runtime is not running. The reply waits, saying why. -}
          admitted <- case maybe [] (configurationProblems accounts) config of
            problems@(_ : _) -> pure (Waits (T.unwords problems <> " Change it in Settings, Model configuration."))
            [] -> do
              chosen <- chooseAccount engine accountKey (config >>= S.configFallback) model
              case chosen of
                Left reason -> pure (Waits reason)
                Right (sendOn, note) -> db engine (admitReply (engineState engine) (messageProjectId reply) key p sendOn record {E.invocationDetail = if activity == Planner then T.strip (note <> "\nPlan proposal using Planner routing and read-only conversation tools.") else note})
          case admitted of
            Waits reason -> waitingBecause engine key reason
            NotResent reason -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = reason})
            NoLongerWaiting -> pure ()
            Admitted invocation stored left reminder -> invokeReply engine key reply p {preparedBasis = stored, preparedBrief = (preparedBrief p) {talkMessage = talkMessage (preparedBrief p) <> reminder}} left (model, effort, skills) invocation
        _ -> finishReply engine key (\m -> m {messageState = Just ReplyFailed, messageDetail = "The project or its provider account no longer exists."})

-- | The model call and how it ended, recorded on the invocation and the reply.
invokeReply :: Engine -> MessageId -> Message -> Prepared -> Int -> (Model, Maybe Effort, T.Text) -> DB.Entity E.Invocation -> IO ()
invokeReply engine key reply p allowance (model, effort, skills) invocation = do
  let
    plan = messageAsked reply == AskedPlan
    timeout = if plan then 1800 else 900
    request =
      RoleRequest
        { requestExchange = E.invocationExchangeOf (DB.entity invocation)
        , requestModel = model
        , requestEffort = effort
        , requestOptions = fromMaybe noOptions (E.invocationOptions (DB.entity invocation))
        , requestBudgetMicros = E.invocationBudgetMicros (DB.entity invocation)
        , requestTools = roleTools Conversation
        , requestSchema = if plan then jsonSchema planPartSchema else jsonSchema engineerAnswerSchema
        , requestSystem = if plan then planSystem else conversationSystem
        , requestInstructions = skills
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
        RoleIntegration diagnostic (Just d) -> (E.OutcomeUnsettled, diagnostic <> "\n" <> d)
        RoleUnsettled d -> (E.OutcomeUnsettled, d)
        _ | Just d <- costOverrun (DB.entity invocation) (roleCostMicros result) -> (E.OutcomeOverLimit, d)
        _ | over usage -> (E.OutcomeOverLimit, "It used more than the " <> T.pack (show allowance) <> " tokens left of the reply's allowance, so it was cancelled.")
        RoleAnswered _ | not complete -> (E.OutcomeUsageUnknown, "The provider did not report the reply's whole usage, so its answer was not used.")
        RoleAnswered _ -> (E.OutcomeAnswered, "")
        RoleMalformed d -> (E.OutcomeMalformed, d)
        RoleCancelled -> (E.OutcomeCancelled, "Cancelled.")
        RoleTimedOut -> (E.OutcomeTimedOut, "The Engineer did not answer within " <> T.pack (show (timeout `div` 60)) <> " minutes.")
        RoleUncertain d -> (E.OutcomeUncertain, d)
        RoleIntegration d Nothing -> (E.OutcomeFailed, d)
        RoleFailed d -> (E.OutcomeFailed, d)
    limited = outcome == E.OutcomeFailed && rateLimited detail
    signedOut = outcome == E.OutcomeFailed && signInRequired detail
    cancelledDetail = cancelledOf outcome detail (limited || signedOut)
  db engine . O.withTransaction $ do
    for_ account lockAccount
    O.updateEntity DB.invocationTable (DB.entityKey invocation) $
      (withUsage usage (DB.entity invocation))
        { E.invocationState = if outcome == E.OutcomeUnsettled then E.InvocationUnsettled else E.InvocationSettled
        , E.invocationOutcome = storedOutcome (roleEnding result) outcome
        , -- What admission noted (a fallback, and why) is kept first.
          E.invocationDetail = T.unlines (L.filter (not . T.null) [E.invocationDetail (DB.entity invocation)] <> (detail : "" : "Activity:" : roleActivity result))
        , E.invocationAnswer = TE.decodeUtf8With lenientDecode . LBS.toStrict . Aeson.encode <$> raw
        , E.invocationFinishedAt = if outcome == E.OutcomeUnsettled then Nothing else Just now
        , E.invocationReported = Just (E.usageReportOf (roleUsage result))
        , E.invocationCostMicros = roleCostMicros result
        }
    recordIntegrationIncident account (roleEnding result)
    when signedOut (for_ account recordSignInNeeded)
    case account of
      Just _ | signedOut -> pure ()
      Just a | limited -> void (recordProviderLimit a detail)
      Just a | outcome `L.elem` [E.OutcomeAnswered, E.OutcomeMalformed] -> clearProviderLimit a
      _ -> pure ()
  -- Settled, with its usage, whatever is published next.
  reached (engineMachinery engine) ReplySettled
  published <- Time.getCurrentTime
  {- Published in one transaction, the project's row then the reply's, as every
  change of the conversation takes them: a cancellation is decided before
  publication or after it, never in between, and a proposed plan, its notice
  and the reply that says so are recorded together or not at all. -}
  db engine . O.withTransaction $ do
    when plan lockFolders
    lockProjectRow (messageProjectId reply)
    current <- lockedMessage key
    for_ current $ \m ->
      when (messageState (DB.entity m) == Just ReplyAnswering) $
        let
          finish change =
            O.updateEntity DB.messageTable key ((change (DB.entity m)) {messageFinishedAt = Just published})
          failed reason =
            finish (\x -> x {messageState = Just ReplyFailed, messageDetail = if T.null reason then "The Engineer could not answer." else reason})
        in
          case (outcome, raw) of
            -- Cancelled by the person: it ends, whatever the provider answered or refused.
            _
              | messageCancelRequested (DB.entity m) ->
                  finish (\x -> x {messageState = Just ReplyCancelled, messageDetail = cancelledDetail})
            {- The account's limit, or its sign-in: the reply waits and is sent again
            once the account admits it, with what is left of its allowance
            ('admitReply'); but not when the refusal left its usage unknown. -}
            _
              | (limited || signedOut) && not complete ->
                  failed (notResent (messageAsked reply) ("The provider refused it (" <> T.take 300 detail <> ") without reporting its whole usage, so what it may still use cannot be known;"))
            _
              | limited || signedOut ->
                  O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyWaiting, messageDetail = "Waiting: " <> T.take 300 detail}
            (E.OutcomeAnswered, Just value)
              | plan -> do
                  attempts <- fmap DB.entity <$> O.findEntitiesBy DB.invocationTable (O.where_ (O.fieldEquals DB.invocationMessageField (Just key)))
                  let
                    parts = answeredParts attempts
                    project = messageProjectId reply
                    basis = preparedBasis p
                  case assemble parts of
                    Left problem -> failed problem
                    Right assembled -> do
                      valid <-
                        if L.length parts > 1 || isNothing assembled
                          then assemblyCurrent project p (DB.entity invocation) parts
                          else pure True
                      case assembled of
                        _ | not valid -> failed staleAssembly
                        Nothing -> O.updateEntity DB.messageTable key (DB.entity m) {messageState = Just ReplyWaiting, messageDetail = "Plan parts received: " <> T.pack (show (L.length parts)) <> ". Waiting for the complete graph."}
                        Just document -> publishPlan (preparedAsker p) project key basis document finish failed
              | otherwise ->
                  case FA.decode engineerAnswerSchema (Aeson.encode value) of
                    Left problem -> failed ("The answer does not have the required shape: " <> T.pack problem)
                    Right answer -> finish (discussionReply answer)
            (E.OutcomeUnsettled, _) -> failed ("Lockstep could not confirm that the model call ended: " <> detail <> " Nothing new is sent to the provider until it can.")
            _ -> failed detail
 where
  cancelledOf outcome detail limitedOrSignedOut =
    case outcome of
      E.OutcomeAnswered -> "Cancelled by you. The answer arrived as it was cancelled and was not used; what it used is recorded."
      E.OutcomeUnsettled -> "Cancelled by you. Lockstep could not confirm that the model call ended: " <> detail
      _ | limitedOrSignedOut -> "Cancelled by you. The provider refused it (" <> T.take 300 detail <> "); it is not sent again."
      _ -> "Cancelled by you."

{- | A proposed plan, in the publication's transaction: kept as the project's
plan draft with the basis it was generated against and a notice, unless the
plan draft changed after it was asked for; the reply says which, and whether
the requirements or decisions changed while it was written.
-}
publishPlan ::
  O.MonadOrville m =>
  HumanId ->
  ProjectId ->
  MessageId ->
  Basis ->
  PlanDocument ->
  ((Message -> Message) -> m ()) ->
  (T.Text -> m ()) ->
  m ()
publishPlan asker project key basis document finish failed
  | problems@(_ : _) <- either id planProblems (planEntries document) = failed ("Plan validation failed. " <> T.unwords problems)
  | otherwise = do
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
            <> "."
        seen =
          case basisDraft basis of
            Just (DraftSeen (Just draft) edits) -> Just (draft, edits)
            _ -> Nothing
        generated =
          PlanBasis
            { basisRequirementsRevision = basisRequirements basis
            , basisPlanRevision = basisPlan basis
            , basisDecisionIds = basisDecisions basis
            }
      recorded <- recordProposedPlan asker project key seen generated document
      case recorded of
        Left reason | T.isPrefixOf "Plan validation failed." reason -> failed reason
        Left reason ->
          finish $ \x ->
            x
              { messageState = Just ReplyAnswered
              , messageBody = summary <> " It was not kept as the plan draft: " <> reason <> ". Ask again for a plan from the draft as it is now, or keep editing yours."
              , messageDetail = ""
              }
        Right made -> do
          stored <- O.findEntity DB.planTable made
          now <- currentBasis project
          let
            revised = maybe [] (\d -> basisChanges (DB.entity d) now {basisPlanRevision = planExtends (DB.entity d)}) stored
            staleText =
              if L.null revised
                then " It is a draft: review and edit it under Requirements & plan, then approve it to put its work in the queue."
                else " It is a draft planned from the project as it was when you asked, and " <> T.intercalate "; " revised <> ": confirm it against them under Requirements & plan before it can be approved."
          recordPlanNotice project made (T.strip (fromMaybe "" (documentSummary document)))
          finish (\x -> x {messageState = Just ReplyAnswered, messageBody = T.strip (summary <> staleText), messagePlan = Just made, messageDetail = ""})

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
            authorize = readAuthorized engine r
          reviewed <-
            case messageThread reply of
              ReviewThread _ run -> (E.runAccepted . DB.entity =<<) <$> db engine (O.findEntity DB.runTable run)
              _ -> pure Nothing
          -- Nothing of the repository is read before its authorization and identity are confirmed.
          authorized <- authorize
          commit <- either (pure . Left) (const (conversationCommit path config (DB.entity r) reviewed)) authorized
          case commit of
            Left reason -> pure (Left reason)
            Right c -> do
              records <- db engine (O.withTransaction (lockProjectRow project >> projectRecords project))
              focus <- db engine (focusOf project (messageThread reply))
              history <- db engine (historyBefore project (messageThread reply) (DB.entityKey question))
              let
                (requirements, draft, agreed, plan, queue, revisionSeen) = records
                decisions = [(decisionTitle d, decisionBody d) | d <- fmap DB.entity agreed]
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
                    , basisDecisions = L.sort (fmap DB.entityKey agreed)
                    , basisQueueRevision = if messageAsked reply == AskedPlan then Just revisionSeen else Nothing
                    , basisDraft = Nothing
                    }
              pure (Right (Prepared (CommitView path c authorize) basis brief human r))
    (_, Nothing, _) -> pure (Left "The project has no repository to read.")
    _ -> pure (Left "The message this reply answers is gone.")

repositoryOf :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Repository.Repository))
repositoryOf project = do
  engineer <- engineerOf project
  case engineer of
    Nothing -> pure Nothing
    Just e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey (e :: DB.Entity Engineer.Engineer))))

{- | Whether the conversation may still read the repository, asked before its
brief is made and before every read ('CommitView'): the same repository row,
still set up, at the same folder, under the same authorization ('Repository.repositoryGrant')
and with the same recognized Git directory ('Repository.repositoryGitIdentity'),
which the launcher's last answer confirmed is the very directory this service
sees there now ('Repository.SeenGitDirectory'). A repository put in its place,
even one holding the same commits, is a different directory, and is refused.
-}
readAuthorized :: Engine -> DB.Entity Repository.Repository -> IO (Either T.Text ())
readAuthorized engine authorized = do
  now <- db engine (O.findEntity DB.repositoryTable (DB.entityKey authorized))
  checkRepository authorized now

checkRepository :: DB.Entity Repository.Repository -> Maybe (DB.Entity Repository.Repository) -> IO (Either T.Text ())
checkRepository authorized now = do
  seen <- seenGitDirectory (Repository.repositoryPath before)
  pure $ case now of
    Nothing -> Left "The project's repository is no longer set up, so the Engineer cannot read it."
    Just current
      | Repository.repositorySetup (DB.entity current) /= Repository.SetupReady ->
          Left "The project's repository is not ready, so the Engineer cannot read it. Open the project to see why."
      | not (same (DB.entity current)) ->
          Left "The project's folder or its authorization changed after this reply was prepared, so the Engineer reads nothing more of it. Send the message again."
      | isNothing seen || seen /= Repository.repositorySeenGitDirectory (DB.entity current) ->
          Left "Lockstep has not confirmed that the project's folder still holds the repository it recognized, so the Engineer cannot read it now. Wait for the folder to be checked again, or open the project to see why."
      | otherwise -> Right ()
 where
  before = DB.entity authorized
  same current =
    Repository.repositoryPath current == Repository.repositoryPath before
      && Repository.repositoryGrant current == Repository.repositoryGrant before
      && Repository.repositoryGitIdentity current == Repository.repositoryGitIdentity before
      && isJust (Repository.repositoryGitIdentity current)
      && Repository.repositorySeenGitDirectory current == Repository.repositorySeenGitDirectory before

{- | The commit the conversation reads, of a repository that is set up: in a
result's review, exactly the reviewed (accepted) commit; otherwise what
Lockstep accepted last (its development head), or before any work, the base
branch's commit. It must be in the repository.
-}
conversationCommit :: FilePath -> ProjectConfiguration -> Repository.Repository -> Maybe CommitId -> IO (Either T.Text CommitId)
conversationCommit path config repository reviewed
  | Repository.repositorySetup repository /= Repository.SetupReady =
      pure (Left "The project's repository is not ready yet, so the Engineer cannot read it. Open the project to see why.")
  | otherwise =
      case reviewed <|> Repository.repositoryDevelopmentHead repository of
        Just c -> do
          held <- holdsCommit path (commitIdText c)
          pure (if held then Right c else Left "The commit the Engineer would read is no longer in the repository.")
        Nothing -> do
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
  m (Maybe Requirements, Maybe T.Text, [DB.Entity Decision], Maybe (Int32, [T.Text]), [T.Text], Int32)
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
    queueKey unit = case WorkUnit.workUnitSource . DB.entity <$> L.find ((== unit) . DB.entityKey) (queueUnits queue) of
      Just (WorkUnit.PlanSource _ _ key) -> entryKeyText key
      _ -> "existing-" <> identityText unit
    queueLines =
      [ "- " <> queueKey (DB.entityKey u) <> " [" <> columnLabel (WorkUnit.workUnitColumn (DB.entity u)) <> "] " <> titleOf u <> " requires " <> T.intercalate ", " [dependencyKindText (edgeKind edge) <> " " <> queueKey (edgePrerequisite edge) | edge <- queueEdges queue, edgeUnit edge == DB.entityKey u]
      | u <- queueUnits queue
      ]
  pure
    ( requirements
    , T.take 20000 . requirementsBody . DB.entity <$> draft
    , decisions
    , (\x -> (fromMaybe 0 (planNumber x), planLines (planDocument x))) <$> plan
    , queueLines
    , let Project.QueueRevision version = queueRevision queue in version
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
                , maybe
                    "Not accepted: your tools read the project as Lockstep accepted it last."
                    (\c -> "Accepted as commit " <> commitIdText c <> ". Your tools read exactly that commit, the result under review; the project as Lockstep accepted it last may be later.")
                    (E.runAccepted (DB.entity (summaryRun (evidenceSummary e))))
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
