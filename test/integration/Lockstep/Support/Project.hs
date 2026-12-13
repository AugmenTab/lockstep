-- | Projects and Work Units through the served application, for the integration tests.
module Lockstep.Support.Project
  ( utf8
  , setupForm
  , createProject
  , loadView
  , setupState
  , waitForSetup
  , describeSetup
  , unitNamed
  , unitsByColumn
  , queueRevisionOf
  , revisionOf
  , move
  , moveSeen
  , addDependency
  , readyOrder
  , eligible
  , projectPath
  ) where

import Data.ByteString qualified as BS
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Test.Tasty.HUnit (assertFailure)
import Text.Show (show)

import Lockstep.Data.Project qualified as Project
import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Identity (ProjectId, WorkUnitId, identityText, parseIdentity)
import Lockstep.Kernel.Queue (Column (..), allColumns)
import Lockstep.Projects (ProjectView (..), loadProject)
import Lockstep.Session (Owner (..), findOwner)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, eventually, header, post)
import Lockstep.WorkQueue (Queue (..), nextEligible, unitsIn)

utf8 :: String -> BS.ByteString
utf8 =
  TE.encodeUtf8 . T.pack

projectPath :: ProjectId -> String
projectPath project =
  "/projects/" <> T.unpack (identityText project)

-- | The direct setup form with defaults for every field not given.
setupForm :: [(String, String)] -> [(String, String)]
setupForm given =
  let
    defaults =
      [ ("mode", "direct")
      , ("step", "0")
      , ("action", "create")
      , ("description", "")
      , ("location", "")
      , ("branch", "")
      , ("sources", "direct")
      , ("provider", "default")
      , ("environment", "auto")
      , ("constraints", "")
      , ("build", "")
      , ("test", "")
      , ("delivery", "local")
      ]
  in
    given <> L.filter (\(key, _) -> L.all ((/= key) . fst) given) defaults

createProject :: Service -> BS.ByteString -> [(String, String)] -> IO ProjectId
createProject service cookie given = do
  reply <- post service (Just cookie) "/projects/setup" (setupForm given)
  case (replyStatus reply, header "Location" reply >>= T.stripPrefix (T.pack "/projects/") >>= parseIdentity) of
    (303, Just project) -> pure project
    (status, _) -> assertFailure ("creating a project answered " <> show status <> ": " <> T.unpack (T.take 400 (replyBody reply)))

loadView :: Service -> ProjectId -> IO ProjectView
loadView service project = do
  view <-
    O.runOrville (servicePool service) $ do
      owner <- findOwner
      maybe (pure Nothing) (\o -> loadProject (DB.entityKey (ownerWorkspace o)) project) owner
  maybe (assertFailure "the project was not found in the owner's workspace") pure view

setupState :: Service -> ProjectId -> IO Repository.SetupState
setupState service project =
  Repository.repositorySetup . DB.entity . viewRepository <$> loadView service project

{- | The repository's setup state once it is no longer waiting for access.
The launcher answers each request meanwhile: a new project's repository is
bound in three answers (built, bound, confirmed).
-}
waitForSetup :: Service -> ProjectId -> IO Repository.SetupState
waitForSetup service project = do
  eventually "the repository setup to finish" $ do
    _ <- applyFolders service
    state <- setupState service project
    pure $ case state of
      Repository.AwaitingAccess -> False
      Repository.StartingVersionControl _ -> False
      _ -> True
  setupState service project

-- | A setup state, for a failure's message.
describeSetup :: Repository.SetupState -> String
describeSetup state =
  case state of
    Repository.AwaitingAccess -> "still waiting"
    Repository.SetupReady -> "ready"
    Repository.SetupFailed reason -> "failed: " <> T.unpack reason
    Repository.NeedsVersionControl _ -> "waiting for its owner to start version control"
    Repository.StartingVersionControl _ -> "starting version control"

unitNamed :: Service -> ProjectId -> String -> IO WorkUnitId
unitNamed service project title = do
  view <- loadView service project
  case L.find ((== T.pack title) . WorkUnit.workUnitTitleToText . WorkUnit.workUnitTitle . DB.entity) (queueUnits (viewQueue view)) of
    Just unit -> pure (DB.entityKey unit)
    Nothing -> assertFailure ("no Work Unit titled " <> title)

-- | Every column's titles and stored positions, in stored order.
unitsByColumn :: Service -> ProjectId -> IO [(Column, [(T.Text, Int32)])]
unitsByColumn service project = do
  view <- loadView service project
  let
    entry unit =
      let
        WorkUnit.Position n = WorkUnit.workUnitPosition (DB.entity unit)
      in
        (WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity unit)), n)
  pure [(column, fmap entry (unitsIn column (viewQueue view))) | column <- allColumns]

revisionOf :: Service -> WorkUnitId -> IO String
revisionOf service unit = do
  found <- O.runOrville (servicePool service) (O.findEntity DB.workUnitTable unit)
  case found of
    Just u ->
      let
        WorkUnit.Revision n = WorkUnit.workUnitRevision (DB.entity u)
      in
        pure (show n)
    Nothing -> assertFailure "the Work Unit is gone"

queueRevisionOf :: Service -> ProjectId -> IO String
queueRevisionOf service project = do
  view <- loadView service project
  let
    Project.QueueRevision n = queueRevision (viewQueue view)
  pure (show n)

projectOf :: Service -> WorkUnitId -> IO ProjectId
projectOf service unit = do
  found <- O.runOrville (servicePool service) (O.findEntity DB.workUnitTable unit)
  maybe (assertFailure "the Work Unit is gone") (pure . WorkUnit.workUnitProjectId . DB.entity) found

-- | A move from a board showing the current queue.
move :: Service -> BS.ByteString -> WorkUnitId -> String -> Int -> IO Reply
move service cookie unit column position = do
  project <- projectOf service unit
  seen <- queueRevisionOf service project
  moveSeen service cookie unit seen column position

-- | A move from a board that showed the given queue revision.
moveSeen :: Service -> BS.ByteString -> WorkUnitId -> String -> String -> Int -> IO Reply
moveSeen service cookie unit seen column position = do
  revision <- revisionOf service unit
  post
    service
    (Just cookie)
    ("/work/" <> T.unpack (identityText unit) <> "/move")
    [("revision", revision), ("queue_revision", seen), ("column", column), ("position", show position)]

addDependency :: Service -> BS.ByteString -> WorkUnitId -> WorkUnitId -> IO Reply
addDependency service cookie unit prerequisite = do
  revision <- revisionOf service unit
  post service (Just cookie) ("/work/" <> T.unpack (identityText unit) <> "/dependencies") [("revision", revision), ("prerequisite", T.unpack (identityText prerequisite)), ("dependency_kind", "technical")]

readyOrder :: Service -> ProjectId -> IO [WorkUnitId]
readyOrder service project =
  fmap DB.entityKey . unitsIn Ready . viewQueue <$> loadView service project

eligible :: Service -> ProjectId -> IO (Maybe WorkUnitId)
eligible service project =
  nextEligible . viewQueue <$> loadView service project
