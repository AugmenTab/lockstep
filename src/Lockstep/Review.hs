{-# LANGUAGE OverloadedStrings #-}

{- | Reviewing one exact result: its changed files (basis to result), each
file's diff and exact source on either side, the feedback people left (on
this result, or on an earlier result of the same Work Unit, shown as that
result's), and the person's review marks (carried to this result only when
the file is exactly the same before and after: 'markState').

The repository is read only while its authorization holds and Lockstep has
confirmed the folder holds the repository it recognized, asked before and
after each read ('readable'). Nothing here engineers, accepts or corrects.
-}
module Lockstep.Review
  ( Result (..)
  , loadResult
  , resultCommit
  , FileView (..)
  , loadFile
  , Shown (..)
  , CommentInput (..)
  , addComment
  , resolveComment
  , toggleMark
  , deliveryAuthority
  , reviewable
  , readable
  ) where

import Data.List qualified as L
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.IO (FilePath)
import Text.Show (show)

import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.Review (Delivery (..), ReviewComment (..), ReviewMark (..), commentLimit)
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Changes (Blob (..), changedFiles, fileDiff, readBlob)
import Lockstep.Engine (lastAccepted)
import Lockstep.Kernel.Engineering (Stage (..))
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
import Lockstep.Kernel.Identity (HumanId, ProjectId, ReviewCommentId, RunId)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Review (FileChange (..), Hunk, Marked (..), Side (..), contextAround, fileIdentity, lineAt, parseHunks)
import Lockstep.Projects (seenGitDirectory)
import Lockstep.Runs (repositoryOfProject, sha256Hex)

{- | The project's repository folder, if it may be read now: set up, and the
folder's Git directory the very one Lockstep recognized and confirmed.
-}
readable :: O.MonadOrville m => ProjectId -> m (Either T.Text FilePath)
readable project = do
  found <- repositoryOfProject project
  case found of
    Nothing -> pure (Left "The project has no repository to read.")
    Just r -> do
      let
        repository = DB.entity r
      seen <- liftIO (seenGitDirectory (Repository.repositoryPath repository))
      pure $ case () of
        _
          | Repository.repositorySetup repository /= Repository.SetupReady ->
              Left "The project's repository is not ready, so its files cannot be shown. Open the project to see why."
          | isNothing seen || seen /= Repository.repositorySeenGitDirectory repository ->
              Left "Lockstep has not confirmed that the project's folder still holds the repository it recognized, so its files cannot be shown now."
          | otherwise -> Right (hostPathToFilePath (Repository.repositoryPath repository))

-- | A read of the repository, only while it may be read: asked before and again after.
whileReadable :: O.MonadOrville m => ProjectId -> (FilePath -> IO (Either T.Text a)) -> m (Either T.Text a)
whileReadable project action = do
  before <- readable project
  case before of
    Left reason -> pure (Left reason)
    Right path -> do
      read' <- liftIO (action path)
      after <- readable project
      pure (after >> read')

-- | What a run's result is: the commit accepted, else its latest candidate.
resultCommit :: E.Run -> Maybe CommitId
resultCommit run =
  case E.runAccepted run of
    Just c -> Just c
    Nothing -> E.runCandidate run

-- | One run's result as it is reviewed.
data Result
  = Result
  { resultRun :: DB.Entity E.Run
  , resultUnit :: DB.Entity WorkUnit.WorkUnit
  , resultOf :: CommitId
  , resultCurrent :: Bool
  {- ^ the Work Unit's current result: its last technically accepted run,
  In review or Done; any other result is historical
  -}
  , resultChanges :: Either T.Text ([FileChange], Bool)
  , resultComments :: [DB.Entity ReviewComment]
  -- ^ every comment on the Work Unit's results, oldest first
  , resultMarks :: [Marked]
  -- ^ the person's marks on the Work Unit's results
  }

-- | The run's result, if the run is the project's and has one.
loadResult :: O.MonadOrville m => HumanId -> ProjectId -> RunId -> m (Maybe Result)
loadResult human project key = do
  found <- O.findEntity DB.runTable key
  case found of
    Just r
      | E.runProjectId (DB.entity r) == project
      , Just commit <- resultCommit (DB.entity r) -> do
          unit <- O.findEntity DB.workUnitTable (E.runUnitId (DB.entity r))
          case unit of
            Nothing -> pure Nothing
            Just u -> do
              latest <- lastAccepted (DB.entityKey u)
              changes <- whileReadable project (\path -> changedFiles path (E.runBasis (DB.entity r)) commit)
              comments <-
                O.findEntitiesBy DB.reviewCommentTable $
                  O.where_ (O.fieldEquals DB.commentUnitField (DB.entityKey u))
                    <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
              marks <-
                O.findEntitiesBy DB.reviewMarkTable $
                  O.where_ (O.andExpr (O.fieldEquals DB.markUnitField (DB.entityKey u)) (O.fieldEquals DB.markHumanField human))
              pure . Just $
                Result
                  { resultRun = r
                  , resultUnit = u
                  , resultOf = commit
                  , resultCurrent =
                      fmap DB.entityKey latest == Just key
                        && isJust (E.runAccepted (DB.entity r))
                        && WorkUnit.workUnitColumn (DB.entity u) `L.elem` [InReview, Done]
                  , resultChanges = changes
                  , resultComments = comments
                  , resultMarks = [Marked (markResult m) (markPath m) (markOldBlob m) (markNewBlob m) (markIdentity m) | m <- fmap DB.entity marks]
                  }
    _ -> pure Nothing

-- | One changed file of a result: its diff and its source on either side.
data FileView
  = FileView
  { fileChange :: FileChange
  , fileIndex :: Int
  , fileHunks :: [Hunk]
  , fileCut :: Bool
  , fileOld :: Either T.Text Blob
  , fileNew :: Either T.Text Blob
  }

-- | The result's changed file at this place in its list (from 0).
loadFile :: O.MonadOrville m => ProjectId -> Result -> Int -> m (Either T.Text FileView)
loadFile project result index =
  case resultChanges result of
    Left reason -> pure (Left reason)
    Right (changes, _) ->
      case L.drop index changes of
        change : _ | index >= 0 ->
          whileReadable project $ \path -> do
            let
              run = DB.entity (resultRun result)
            diff <- fileDiff path (E.runBasis run) (resultOf result) (L.nub (changePath change : maybe [] pure (changeOldPath change)))
            old <- readBlob path (changeOldBlob change)
            new <- readBlob path (changeNewBlob change)
            pure $ fmap (\(text, cut) -> FileView change index (parseHunks text) cut old new) diff
        _ -> pure (Left "That file is not one of this result's changes.")

{- | What a form says it was shown: the exact result, and for a file the
whole identity of its change ('fileIdentity').
-}
data Shown
  = Shown
  { shownResult :: T.Text
  , shownFile :: Maybe T.Text
  }

-- | Why a form is no longer about what is here: another result, or another change at that place.
staleness :: Result -> Maybe FileChange -> Shown -> Maybe T.Text
staleness result change shown
  | shownResult shown /= commitIdText (resultOf result) =
      Just "The result changed since the page was shown, so this was not recorded: look at the result again."
  | Just c <- change
  , shownFile shown /= Just (fileIdentity c) =
      Just "That file of the result is not the one the page showed, so this was not recorded: look at it again."
  | otherwise = Nothing

-- | Feedback as typed: general, or on one line of one side of one changed file; and what the page showed.
data CommentInput
  = CommentInput
  { inputFile :: Maybe Int
  , inputSide :: Maybe Side
  , inputLine :: Maybe Int
  , inputBody :: T.Text
  , inputShown :: Shown
  }

{- | The person's feedback on the result: anchored to the line as it is in the
exact result (or basis) they were shown, with its context's digest, or
general. Refused when the line is not there, or when the result or the file is
not the one the page showed (its anchor is never moved onto another).
-}
addComment :: O.MonadOrville m => HumanId -> ProjectId -> Result -> CommentInput -> m (Either T.Text ())
addComment human project result input
  | T.null body = pure (Left "Write the feedback.")
  | T.length body > commentLimit = pure (Left ("Feedback can be at most " <> T.pack (show commentLimit) <> " characters."))
  | otherwise =
      case (inputFile input, inputSide input, inputLine input) of
        (Nothing, _, _) -> maybe (save Nothing Nothing Nothing Nothing Nothing) (pure . Left) (staleness result Nothing (inputShown input))
        (Just index, Just side, Just line) -> do
          shown <- loadFile project result index
          case shown of
            Left reason -> pure (Left reason)
            Right view | Just stale <- staleness result (Just (fileChange view)) (inputShown input) -> pure (Left stale)
            Right view ->
              case (if side == OldSide then fileOld view else fileNew view) of
                Right (TextBlob text) ->
                  let
                    lines' = T.lines text
                  in
                    case lineAt line lines' of
                      Just exact ->
                        save
                          (Just (changePath (fileChange view)))
                          (Just side)
                          (Just (fromIntegral line))
                          (Just exact)
                          (Just (sha256Hex (encodeUtf8 (contextAround line lines'))))
                      Nothing -> pure (Left "That line is not in the file on that side.")
                Right _ -> pure (Left "That side of the file is not text, so a line of it cannot be commented on; leave general feedback instead.")
                Left reason -> pure (Left reason)
        _ -> pure (Left "Choose the side and the line, or leave general feedback.")
 where
  body = T.strip (inputBody input)
  run = DB.entity (resultRun result)
  save path side line text context =
    Right ()
      <$ O.insertEntity
        DB.reviewCommentTable
        ReviewComment
          { commentProject = project
          , commentUnit = DB.entityKey (resultUnit result)
          , commentRun = DB.entityKey (resultRun result)
          , commentResult = resultOf result
          , commentBasis = E.runBasis run
          , commentPath = path
          , commentSide = side
          , commentLine = line
          , commentLineText = text
          , commentContext = context
          , commentBody = body
          , commentAuthor = human
          , commentResolvedBy = Nothing
          , commentResolvedAt = Nothing
          }

-- | The feedback is resolved (or open again); its anchor and text never change.
resolveComment :: O.MonadOrville m => HumanId -> ProjectId -> ReviewCommentId -> Bool -> m (Either T.Text ())
resolveComment human project key resolved = do
  found <- O.findEntity DB.reviewCommentTable key
  case found of
    Just c | commentProject (DB.entity c) == project -> do
      now <- liftIO Time.getCurrentTime
      Right ()
        <$ O.updateEntity
          DB.reviewCommentTable
          key
          (DB.entity c)
            { commentResolvedBy = if resolved then Just human else Nothing
            , commentResolvedAt = if resolved then Just now else Nothing
            }
    _ -> pure (Left "That feedback is not this project's.")

{- | The person marks the file of this result reviewed, or takes their mark
back: only the file of the exact result the page showed (a run's later
candidate, or another change at that place, is refused).
-}
toggleMark :: O.MonadOrville m => HumanId -> ProjectId -> Result -> Int -> Shown -> m (Either T.Text ())
toggleMark human project result index shown =
  case resultChanges result of
    Left reason -> pure (Left reason)
    Right (changes, _) ->
      case L.drop index changes of
        change : _ | Just stale <- staleness result (Just change) shown, index >= 0 -> pure (Left stale)
        change : _ | index >= 0 -> do
          let
            run = DB.entityKey (resultRun result)
          existing <-
            O.findFirstEntityBy DB.reviewMarkTable $
              O.where_
                ( O.andExpr
                    (O.fieldEquals DB.markHumanField human)
                    ( O.andExpr
                        (O.fieldEquals DB.markRunField run)
                        (O.andExpr (O.fieldEquals DB.markResultField (resultOf result)) (O.fieldEquals DB.markPathField (changePath change)))
                    )
                )
          case existing of
            Just m -> Right () <$ O.deleteEntity DB.reviewMarkTable (DB.entityKey m)
            Nothing ->
              Right ()
                <$ O.insertEntity
                  DB.reviewMarkTable
                  ReviewMark
                    { markHuman = human
                    , markProject = project
                    , markUnit = DB.entityKey (resultUnit result)
                    , markRun = run
                    , markResult = resultOf result
                    , markPath = changePath change
                    , markOldBlob = changeOldBlob change
                    , markNewBlob = changeNewBlob change
                    , markIdentity = Just (fileIdentity change)
                    }
        _ -> pure (Left "That file is not one of this result's changes.")

{- | Why the delivery may not be offered now, or nothing: its result must
still be the Work Unit's current result (its last technically accepted run,
that very commit) and the Work Unit accepted by a person (Done). Read under
the caller's lock of the project's row, which a correction and an acceptance
also take, so neither can change it before the offer is recorded.
-}
deliveryAuthority :: O.MonadOrville m => Delivery -> m (Maybe T.Text)
deliveryAuthority d = do
  unit <- O.findEntity DB.workUnitTable (deliveryUnit d)
  latest <- lastAccepted (deliveryUnit d)
  pure $ case (unit, latest) of
    (Just u, Just r)
      | DB.entityKey r /= deliveryRun d || E.runAccepted (DB.entity r) /= Just (deliveryResult d) ->
          Just "This result is no longer the Work Unit's current result, so it was not offered."
      | WorkUnit.workUnitColumn (DB.entity u) /= Done ->
          Just "The Work Unit is no longer accepted (Done), so its result was not offered."
      | otherwise -> Nothing
    _ -> Just "The result is no longer there."

{- | The project's results waiting for a person, in Work Queue order: each In
review Work Unit with its current (last technically accepted) run.
-}
reviewable :: O.MonadOrville m => ProjectId -> m [(DB.Entity WorkUnit.WorkUnit, DB.Entity E.Run)]
reviewable project = do
  everything <- O.findEntitiesBy DB.workUnitTable (O.where_ (O.fieldEquals DB.workUnitProjectField project))
  let
    units = L.sortOn (WorkUnit.workUnitPosition . DB.entity) (L.filter ((== InReview) . WorkUnit.workUnitColumn . DB.entity) everything)
  found <- traverse (\u -> fmap ((,) u) <$> lastAccepted (DB.entityKey u)) units
  pure [(u, r) | Just (u, r) <- found, E.runStage (DB.entity r) == Accepted]
