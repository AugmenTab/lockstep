{-# LANGUAGE OverloadedStrings #-}

{- | What the pages show of engineering, read from the records the Supervisor
("Lockstep.Engine") writes: a project's current or latest run with what its
running invocation is doing, a run's evidence (Contract revisions,
invocations, checks, the change and what the checks generated) and where its
artifact is kept. Nothing here changes a run.
-}
module Lockstep.Runs
  ( RunSummary (..)
  , Activity (..)
  , latestRun
  , projectRuns
  , RunEvidence (..)
  , runEvidence
  , changeDiff
  , artifactDirectory
  , artifactPath
  , verifiedArtifact
  , runArtifactOf
  , sha256Hex
  , plainName
  , repositoryPathOf
  , repositoryOfProject
  ) where

import Control.Applicative ((<|>))
import Control.Exception (IOException, evaluate, onException)
import Control.Exception.Safe (try)
import Control.Monad.Trans.Resource (ResourceT, allocate)
import Crypto.Hash qualified as Hash
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (removeFile)
import System.FilePath (takeFileName)
import System.IO (FilePath, IOMode (ReadMode), SeekMode (AbsoluteSeek), hClose, hFileSize, hSeek, openBinaryTempFile, withBinaryFile)

import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.HostPath (hostPathToFilePath)
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.GitSupervisor (commitDiff)
import Lockstep.Effects.Provider (Stream (..), readStream)
import Lockstep.Kernel.Engineering (Role, Stage (..), reportedUsage, usageTotal)
import Lockstep.Kernel.GitBasis (CommitId, commitIdText)
import Lockstep.Kernel.Identity (ProjectId, RunId, WorkUnitId, identityText)

-- | A run as the project's pages show it.
data RunSummary
  = RunSummary
  { summaryRun :: DB.Entity E.Run
  , summaryUnitTitle :: T.Text
  , summaryActivity :: Maybe Activity
  -- ^ the invocation running now, if any
  , summaryNow :: Time.UTCTime
  }

-- | What the running invocation has done so far, from the provider's stream.
data Activity
  = Activity
  { activityRole :: Role
  , activitySteps :: [T.Text]
  -- ^ the latest steps, most recent last
  , activityTokens :: Maybe Int
  }

{- | The project's run that is working, else one that waits (for a person, or
paused), else its most recent one. At most one works at a time; any number may
wait.
-}
latestRun :: O.MonadOrville m => ProjectId -> m (Maybe RunSummary)
latestRun project = do
  working <- newest (Planning :| [Implementing, Verifying, Reviewing, Accepting])
  waiting <- newest (Attention :| [Paused])
  latest <- newest (minBound :| [minBound .. maxBound])
  traverse summarize (working <|> waiting <|> latest)
 where
  newest stages =
    O.findFirstEntityBy DB.runTable $
      O.where_ (O.andExpr (O.fieldEquals DB.runProjectField project) (O.fieldIn DB.runStageField stages))
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)

-- | The project's runs, most recent first (at most 50).
projectRuns :: O.MonadOrville m => ProjectId -> m [RunSummary]
projectRuns project = do
  found <-
    O.findEntitiesBy DB.runTable $
      O.where_ (O.fieldEquals DB.runProjectField project)
        <> O.orderBy (O.orderByField DB.runStageSinceField O.descendingOrder)
        <> O.limit 50
  traverse summarize found

summarize :: O.MonadOrville m => DB.Entity E.Run -> m RunSummary
summarize r = do
  title <- unitTitleOf (E.runUnitId (DB.entity r))
  running <-
    O.findFirstEntityBy DB.invocationTable $
      O.where_
        ( O.andExpr
            (DB.invocationOfRun (DB.entityKey r))
            (O.fieldEquals E.invocationStateField E.InvocationRunning)
        )
  activity <- liftIO (traverse activityOf running)
  now <- liftIO Time.getCurrentTime
  pure
    RunSummary
      { summaryRun = r
      , summaryUnitTitle = title
      , summaryActivity = activity
      , summaryNow = now
      }

activityOf :: DB.Entity E.Invocation -> IO Activity
activityOf i = do
  let
    invocation = DB.entity i
  stream <- readStream (E.invocationExchangeOf invocation)
  pure
    Activity
      { activityRole = E.invocationRole invocation
      , activitySteps = L.reverse (L.take 8 (L.reverse (streamActivity stream)))
      , activityTokens = fmap usageTotal (reportedUsage (streamUsage stream))
      }

unitTitleOf :: O.MonadOrville m => WorkUnitId -> m T.Text
unitTitleOf unit =
  maybe "Work Unit" (WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) <$> O.findEntity DB.workUnitTable unit

-- | Everything recorded about one run, for the person who reviews it.
data RunEvidence
  = RunEvidence
  { evidenceSummary :: RunSummary
  , evidenceContracts :: [E.ContractRevision]
  -- ^ every revision, in order
  , evidenceInvocations :: [E.Invocation]
  -- ^ in the order they began
  , evidenceChecks :: [E.CheckResult]
  -- ^ in the order they ran
  , evidenceDiff :: Maybe T.Text
  -- ^ the change from the basis to the candidate, once there is one
  , evidenceArtifact :: Maybe E.Artifact
  -- ^ the artifact of the result's verification, as 'runArtifactOf' finds it
  }

-- | The run, if it is the project's.
runEvidence :: O.MonadOrville m => ProjectId -> RunId -> m (Maybe RunEvidence)
runEvidence project key = do
  found <- O.findEntity DB.runTable key
  case found of
    Just r | E.runProjectId (DB.entity r) == project -> do
      summary <- summarize r
      contracts <-
        O.findEntitiesBy DB.contractTable $
          O.where_ (O.fieldEquals DB.contractRunField key)
            <> O.orderBy (O.orderByField DB.contractRevisionField O.ascendingOrder)
      invocations <-
        O.findEntitiesBy DB.invocationTable $
          O.where_ (DB.invocationOfRun key)
            <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
      checks <-
        O.findEntitiesBy DB.checkResultTable $
          O.where_ (O.fieldEquals DB.checkRunField key)
            <> O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder)
      path <- repositoryPathOf project
      let
        run = DB.entity r
      diff <-
        case (path, E.runCandidate run) of
          (Just repository, Just candidate) -> Just <$> liftIO (changeDiff repository (E.runBasis run) candidate)
          _ -> pure Nothing
      artifact <- runArtifactOf r
      pure . Just $
        RunEvidence
          { evidenceSummary = summary
          , evidenceContracts = fmap DB.entity contracts
          , evidenceInvocations = fmap DB.entity invocations
          , evidenceChecks = fmap DB.entity checks
          , evidenceDiff = diff
          , evidenceArtifact = artifact
          }
    _ -> pure Nothing

-- | The change from the basis to the candidate, as Git shows it (at most 200 KB).
changeDiff :: FilePath -> CommitId -> CommitId -> IO T.Text
changeDiff path basis candidate = do
  shown <- commitDiff path (commitIdText basis) (commitIdText candidate)
  pure $ case shown of
    Left code -> "(the diff could not be shown: " <> code <> ")"
    Right bytes
      | BS.length bytes > 200000 -> TE.decodeUtf8With lenientDecode (BS.take 200000 bytes) <> "\n(the diff is longer; it was cut here)"
      | otherwise -> TE.decodeUtf8With lenientDecode bytes

{- | Where one verification's artifact is kept: under the state directory,
by run, by its SHA-256 (so a later verification never overwrites it).
-}
artifactPath :: FilePath -> RunId -> T.Text -> Maybe FilePath
artifactPath stateDirectory key digest =
  if T.length digest == 64 && T.all (`L.elem` ("0123456789abcdef" :: String)) digest
    then Just (artifactDirectory stateDirectory key <> "/" <> T.unpack digest)
    else Nothing

artifactDirectory :: FilePath -> RunId -> FilePath
artifactDirectory stateDirectory key =
  stateDirectory <> "/artifacts/" <> T.unpack (identityText key)

{- | The run's artifact a person may download (R2-B4): the one built by the
verification of the result (accepted, or else the latest candidate), with its
file name; Nothing when there is none.
-}
runArtifactOf :: O.MonadOrville m => DB.Entity E.Run -> m (Maybe E.Artifact)
runArtifactOf r =
  case E.runAccepted (DB.entity r) <|> E.runCandidate (DB.entity r) of
    Nothing -> pure Nothing
    Just result ->
      fmap DB.entity
        <$> O.findFirstEntityBy
          DB.artifactTable
          ( O.where_ (O.andExpr (O.fieldEquals DB.artifactRunField (DB.entityKey r)) (O.fieldEquals DB.artifactCandidateField result))
              <> O.orderBy (O.orderByField DB.insertedAtField O.descendingOrder)
          )

{- | Hash exactly the chunks written to a private snapshot. Unlink it
immediately so only this response can read it. The request scope closes
the handle even if an offer is refused or the client disconnects.
-}
verifiedArtifact :: FilePath -> E.Artifact -> ResourceT IO (Either T.Text LBS.ByteString)
verifiedArtifact directory artifact =
  case artifactPath directory (E.artifactRunId artifact) (E.artifactSha256 artifact) of
    Nothing -> pure (Left invalid)
    Just file -> do
      result <- try $ do
        (_, snapshot) <- allocate openSnapshot hClose
        liftIO $ withBinaryFile file ReadMode $ \input -> do
          size <- hFileSize input
          valid <- if size == toInteger (E.artifactSize artifact) then copy input snapshot size Hash.hashInit else pure False
          if valid
            then hSeek snapshot AbsoluteSeek 0 >> Right <$> LBS.hGetContents snapshot
            else pure (Left invalid)
      pure (either unreadable id result)
 where
  openSnapshot = do
    (path, output) <- openBinaryTempFile (artifactDirectory directory (E.artifactRunId artifact)) ".download"
    removeFile path `onException` hClose output
    pure output
  invalid = "The kept artifact is no longer the one its verification built."
  unreadable :: IOException -> Either T.Text LBS.ByteString
  unreadable _ = Left "The kept artifact could not be read or its download snapshot could not be created."
  copy input output remaining context = do
    bytes <- BS.hGetSome input 65536
    let
      count = toInteger (BS.length bytes)
    if BS.null bytes
      then pure (remaining == 0 && TE.decodeLatin1 (convertToBase Base16 (Hash.hashFinalize context :: Hash.Digest Hash.SHA256)) == E.artifactSha256 artifact)
      else
        if count > remaining
          then pure False
          else do
            BS.hPut output bytes
            evaluate (Hash.hashUpdate context bytes) >>= copy input output (remaining - count)

-- | Lowercase hex SHA-256.
sha256Hex :: BS.ByteString -> T.Text
sha256Hex bytes =
  TE.decodeLatin1 (convertToBase Base16 (Hash.hash bytes :: Hash.Digest Hash.SHA256))

-- | A file name that is one plain name, or Nothing.
plainName :: T.Text -> Maybe T.Text
plainName name =
  let
    file = T.unpack name
  in
    if takeFileName file == file && not (L.null file) && file /= "." && file /= ".." then Just name else Nothing

-- | The project's repository folder, as the service sees it.
repositoryPathOf :: O.MonadOrville m => ProjectId -> m (Maybe FilePath)
repositoryPathOf project =
  fmap (hostPathToFilePath . Repository.repositoryPath . DB.entity) <$> repositoryOfProject project

-- | The project's repository record (its Engineer's).
repositoryOfProject :: O.MonadOrville m => ProjectId -> m (Maybe (DB.Entity Repository.Repository))
repositoryOfProject project = do
  engineer <- O.findFirstEntityBy DB.engineerTable (O.where_ (O.fieldEquals DB.engineerProjectField project))
  case engineer of
    Nothing -> pure Nothing
    Just e -> O.findFirstEntityBy DB.repositoryTable (O.where_ (O.fieldEquals DB.repositoryEngineerField (DB.entityKey e)))
