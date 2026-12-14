{- | The Inbox (R4): every question, approval, result ready for review and
proposed plan, recorded when it happens ('Lockstep.Data.Notice'), with whether
it still needs a response read from the work itself, so the Inbox, a
project's page and Home never disagree.

A question or approval needs a response only while its run still waits in
Needs attention since the moment it was recorded (and, for an approval, the
same Contract revision still waits); a result, while its Work Unit is still In
review with exactly that result (its last accepted run, accepted at that
moment: a result superseded by a later one, a revalidation say, needs nothing
more and keeps its history); a plan, while it is still a draft. An answer
given in either place is recorded with the entry it answered ('Receipt'), and
only that one, with who gave it.
-}
module Lockstep.Notices
  ( recordAttention
  , recordReview
  , recordPlanNotice
  , Receipt (..)
  , resolveRun
  , resolvePlan
  , backfillNotices
  , InboxEntry (..)
  , loadInbox
  , markRead
  , markUnread
  , outstandingByProject
  , outstandingCount
  ) where

import Control.Monad (unless)
import Data.Foldable (for_)
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing)
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Time qualified as Time
import Data.Traversable (for)
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Notice (Notice (..), NoticeKind (..), NoticeRead (..))
import Lockstep.Data.Planning (DocState (..), Plan (..))
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Engineering (Stage (..))
import Lockstep.Kernel.Identity (HumanId, NoticeId, PlanId, ProjectId, RunId, WorkspaceId)
import Lockstep.Kernel.Queue (Column (..))

{- | The run waits in Needs attention since its stage began: a question, or
an approval when a Contract revision waits for one. In the caller's
transaction (the run's row locked); recorded once per moment.
-}
recordAttention :: O.MonadOrville m => RunId -> E.Run -> m ()
recordAttention key run = do
  title <- unitTitle run
  let
    (kind, heading) =
      case E.runPendingRevision run of
        Just n -> (NoticeApproval, T.pack "Approve Contract revision " <> T.pack (show n) <> T.pack ": " <> title)
        Nothing -> (NoticeQuestion, title)
  record
    Notice
      { noticeProjectId = E.runProjectId run
      , noticeKind = kind
      , noticeUnit = Just (E.runUnitId run)
      , noticeRun = Just key
      , noticeEpisode = Just (E.runStageSince run)
      , noticeRevision = E.runPendingRevision run
      , noticePlan = Nothing
      , noticeTitle = heading
      , noticeBody = E.runMessage run
      , noticeResolution = T.empty
      , noticeResolvedBy = Nothing
      , noticeResolvedAt = Nothing
      }

-- | The run's result was technically accepted: its Work Unit waits In review. In the caller's transaction.
recordReview :: O.MonadOrville m => RunId -> E.Run -> m ()
recordReview key run = do
  title <- unitTitle run
  record
    Notice
      { noticeProjectId = E.runProjectId run
      , noticeKind = NoticeReview
      , noticeUnit = Just (E.runUnitId run)
      , noticeRun = Just key
      , noticeEpisode = Just (E.runStageSince run)
      , noticeRevision = Nothing
      , noticePlan = Nothing
      , noticeTitle = title
      , noticeBody = T.pack "The result passed its checks and review. Try it, then accept it or ask for a correction."
      , noticeResolution = T.empty
      , noticeResolvedBy = Nothing
      , noticeResolvedAt = Nothing
      }

-- | The Engineer proposed a plan, as a draft to review.
recordPlanNotice :: O.MonadOrville m => ProjectId -> PlanId -> T.Text -> m ()
recordPlanNotice project plan summary =
  void . O.insertEntity DB.noticeTable $
    Notice
      { noticeProjectId = project
      , noticeKind = NoticePlan
      , noticeUnit = Nothing
      , noticeRun = Nothing
      , noticeEpisode = Nothing
      , noticeRevision = Nothing
      , noticePlan = Just plan
      , noticeTitle = T.pack "Implementation plan proposed"
      , noticeBody = summary
      , noticeResolution = T.empty
      , noticeResolvedBy = Nothing
      , noticeResolvedAt = Nothing
      }

-- | Once per kind, run and moment.
record :: O.MonadOrville m => Notice -> m ()
record notice = do
  existing <-
    O.findFirstEntityBy DB.noticeTable . O.where_ $
      O.andExpr
        (O.fieldEquals DB.noticeKindField (noticeKind notice))
        (O.andExpr (O.fieldEquals DB.noticeRunField (noticeRun notice)) (O.fieldEquals DB.noticeEpisodeField (noticeEpisode notice)))
  when (isNothing existing) $
    O.insertEntity DB.noticeTable notice

unitTitle :: O.MonadOrville m => E.Run -> m T.Text
unitTitle run =
  maybe (T.pack "Work Unit") (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) <$> O.findEntity DB.workUnitTable (E.runUnitId run)

{- | Exactly what a person's decision answered: the run, the moment it
waited since (a question's or approval's episode, a result's acceptance) and,
for an approval, the Contract revision waiting then.
-}
data Receipt
  = Receipt
  { receiptRun :: RunId
  , receiptKinds :: [NoticeKind]
  , receiptEpisode :: Time.UTCTime
  , receiptRevision :: Maybe Int32
  }

{- | Records the answer with the entries it answered: the run's unanswered
entries of these kinds recorded for that very moment (and an approval, for
that revision). An entry of another moment, which the answer did not see, is
left as it was: never described as answered by it.
-}
resolveRun :: O.MonadOrville m => Receipt -> HumanId -> T.Text -> m ()
resolveRun receipt human resolution = do
  now <- liftIO Time.getCurrentTime
  open <- O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticeRunField (Just (receiptRun receipt))))
  for_ (L.filter (answers . DB.entity) open) $ \n ->
    O.updateEntity DB.noticeTable (DB.entityKey n) (DB.entity n) {noticeResolution = resolution, noticeResolvedBy = Just human, noticeResolvedAt = Just now}
 where
  answers n =
    noticeKind n `L.elem` receiptKinds receipt
      && isNothing (noticeResolvedAt n)
      && noticeEpisode n == Just (receiptEpisode receipt)
      && (noticeKind n /= NoticeApproval || noticeRevision n == receiptRevision receipt)

resolvePlan :: O.MonadOrville m => PlanId -> HumanId -> T.Text -> m ()
resolvePlan plan human resolution = do
  now <- liftIO Time.getCurrentTime
  open <- O.findEntitiesBy DB.noticeTable (O.where_ (O.fieldEquals DB.noticePlanField (Just plan)))
  for_ [n | n <- open, isNothing (noticeResolvedAt (DB.entity n))] $ \n ->
    O.updateEntity DB.noticeTable (DB.entityKey n) (DB.entity n) {noticeResolution = resolution, noticeResolvedBy = Just human, noticeResolvedAt = Just now}

{- | Entries for what waits now but was never recorded (it began before the
Inbox existed): every run in Needs attention, and every Work Unit In review
with the run that delivered it. Idempotent.
-}
backfillNotices :: O.MonadOrville m => m ()
backfillNotices = do
  waiting <- O.findEntitiesBy DB.runTable (O.where_ (O.fieldEquals DB.runStageField Attention))
  for_ waiting $ \r -> recordAttention (DB.entityKey r) (DB.entity r)
  accepted <- O.findEntitiesBy DB.runTable (O.where_ (O.fieldEquals DB.runStageField Accepted))
  for_ accepted $ \r -> do
    current <- currentResult (DB.entityKey r) (DB.entity r)
    when current $
      recordReview (DB.entityKey r) (DB.entity r)

{- | Whether the run's accepted result is the one its Work Unit waits In
review with: the unit's last accepted run.
-}
currentResult :: O.MonadOrville m => RunId -> E.Run -> m Bool
currentResult key run = do
  unit <- O.findEntity DB.workUnitTable (E.runUnitId run)
  latest <-
    O.findFirstEntityBy DB.runTable $
      O.where_ (O.andExpr (O.fieldEquals DB.runUnitField (E.runUnitId run)) (O.fieldEquals DB.runStageField Accepted))
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)
  pure $
    E.runStage run == Accepted
      && fmap (WorkUnit.workUnitColumn . DB.entity) unit == Just InReview
      && fmap DB.entityKey latest == Just key

-- | One Inbox entry as a person sees it.
data InboxEntry
  = InboxEntry
  { entryNotice :: DB.Entity Notice
  , entryProject :: T.Text
  , entryOpen :: Bool
  -- ^ it still needs a response
  , entryRead :: Bool
  }

-- | The workspace's entries, newest first, each with whether it needs a response and whether this person read it.
loadInbox :: O.MonadOrville m => WorkspaceId -> HumanId -> m [InboxEntry]
loadInbox workspace human = do
  projects <- O.findEntitiesBy DB.projectTable (O.where_ (O.fieldEquals DB.workspaceIdField workspace))
  let
    names = Map.fromList [(DB.entityKey p, Project.projectNameToText (Project.projectName (DB.entity p))) | p <- projects]
  notices <-
    case fmap DB.entityKey projects of
      [] -> pure []
      first : rest ->
        O.findEntitiesBy DB.noticeTable $
          O.where_ (O.fieldIn DB.noticeProjectField (first :| rest))
            <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
  reads <- O.findEntitiesBy DB.noticeReadTable (O.where_ (O.fieldEquals DB.noticeReadHumanField human))
  let
    seen = Set.fromList (fmap (readNotice . DB.entity) reads)
  for notices $ \n -> do
    open <- needsResponse (DB.entity n)
    pure
      InboxEntry
        { entryNotice = n
        , entryProject = Map.findWithDefault T.empty (noticeProjectId (DB.entity n)) names
        , entryOpen = open
        , entryRead = Set.member (DB.entityKey n) seen
        }

needsResponse :: O.MonadOrville m => Notice -> m Bool
needsResponse notice
  | isJust (noticeResolvedAt notice) = pure False
  | otherwise =
      case (noticeKind notice, noticeRun notice, noticePlan notice) of
        (NoticePlan, _, Just plan) -> maybe False ((== DocDraft) . planState . DB.entity) <$> O.findEntity DB.planTable plan
        (NoticeReview, Just run, _) -> do
          found <- O.findEntity DB.runTable run
          case found of
            Nothing -> pure False
            Just r
              | Just (E.runStageSince (DB.entity r)) /= noticeEpisode notice -> pure False
              | otherwise -> currentResult run (DB.entity r)
        (kind, Just run, _) -> do
          found <- O.findEntity DB.runTable run
          pure $ case found of
            Just r ->
              E.runStage (DB.entity r) == Attention
                && Just (E.runStageSince (DB.entity r)) == noticeEpisode notice
                && (kind /= NoticeApproval || E.runPendingRevision (DB.entity r) == noticeRevision notice)
            Nothing -> False
        _ -> pure False

-- | The person has read these entries.
markRead :: O.MonadOrville m => HumanId -> [NoticeId] -> m ()
markRead human keys = do
  existing <- O.findEntitiesBy DB.noticeReadTable (O.where_ (O.fieldEquals DB.noticeReadHumanField human))
  let
    seen = Set.fromList (fmap (readNotice . DB.entity) existing)
  for_ (L.nub keys) $ \key ->
    unless (Set.member key seen) $
      O.insertEntity DB.noticeReadTable (NoticeRead key human)

-- | The person has not read this entry after all.
markUnread :: O.MonadOrville m => HumanId -> NoticeId -> m ()
markUnread human key =
  O.deleteEntities DB.noticeReadTable . Just $
    O.andExpr (O.fieldEquals DB.noticeReadNoticeField key) (O.fieldEquals DB.noticeReadHumanField human)

-- | How many entries of each project still need a response.
outstandingByProject :: [InboxEntry] -> Map.Map ProjectId Int
outstandingByProject entries =
  Map.fromListWith (+) [(noticeProjectId (DB.entity (entryNotice e)), 1) | e <- entries, entryOpen e]

{- | How many of the workspace's entries still need a response (the
navigation's count): only entries without a recorded answer are checked.
-}
outstandingCount :: O.MonadOrville m => WorkspaceId -> m Int
outstandingCount workspace = do
  projects <- O.findEntitiesBy DB.projectTable (O.where_ (O.fieldEquals DB.workspaceIdField workspace))
  case fmap DB.entityKey projects of
    [] -> pure 0
    first : rest -> do
      unanswered <-
        O.findEntitiesBy DB.noticeTable . O.where_ $
          O.andExpr (O.fieldIn DB.noticeProjectField (first :| rest)) (O.fieldIsNull DB.noticeResolvedAtField)
      L.length . L.filter id <$> traverse (needsResponse . DB.entity) unanswered
