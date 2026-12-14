{-# LANGUAGE TypeFamilies #-}

{- | The repository an Engineer is responsible for: the authorized folder, how
it came to Lockstep, whether setup has finished, and what was observed of it.
Identity is never a name: the observed physical directory, Git common
directory and authoritative remote are stored as unique keys.
-}
module Lockstep.Data.Repository
  ( Repository (..)
  , RepositoryId (..)
  , RepositoryOrigin (..)
  , repositoryOriginToText
  , repositoryOriginField
  , Access (..)
  , accessToText
  , originAccess
  , SetupState (..)
  , SetupStatus (..)
  , setupStatus
  , setupStatusField
  , setupMarshaller
  , Inspection (..)
  , inspectionSchema
  , physicalKey
  , remoteKey
  , MountGeneration (..)
  , mountGenerationField
  , FolderGrant (..)
  , nextFolderGrant
  , folderGrantField
  , grantToken
  , GitIdentity (..)
  , gitIdentityField
  , StagedDirectory (..)
  , stagedDirectoryField
  , developmentHeadField
  , SeenGitDirectory (..)
  , seenGitDirectoryField
  , candidateGitDirectoryField
  , writable
  ) where

import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Data.Commit (commitIdField)
import Lockstep.Data.Fleece (fleeceField)
import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.GitBasis (CommitId)
import Lockstep.Kernel.Identity (EngineerId, HumanId, RepositoryId (..), identityText)
import Lockstep.Kernel.Inventory (EntryContent (..), FolderInventory (..), InventoryEntry (..), entryKindFromText, entryKindText)
import Lockstep.Kernel.Repository
  ( AuthoritativeRemote (..)
  , PhysicalId (..)
  , RemoteIdentity (..)
  , RepositoryObservation (..)
  , remoteIdentityText
  )

data Repository
  = Repository
  { repositoryEngineerId :: EngineerId
  , repositoryPath :: HostPath
  , repositoryOrigin :: RepositoryOrigin
  , repositoryAuthorizedBy :: HumanId
  , repositorySetup :: SetupState
  , repositoryInspection :: Maybe Inspection
  , repositoryAwaits :: MountGeneration
  , repositoryGrant :: FolderGrant
  , repositoryGitIdentity :: Maybe GitIdentity
  , repositoryStaged :: Maybe StagedDirectory
  , repositoryWriteGrant :: Maybe HumanId
  {- ^ who allowed Lockstep to write to an adopted repository (its development
  branch and the objects it needs, never the checkout); an adopted repository
  is shared read-only until then, and again once that is revoked
  -}
  , repositoryDevelopmentHead :: Maybe CommitId
  , repositorySeenGitDirectory :: Maybe SeenGitDirectory
  , repositoryCandidateGitDirectory :: Maybe SeenGitDirectory
  {- ^ the Git directory as this service saw it before the request now awaited
  was made, to be confirmed by that request's answer
  -}
  }

type instance Entity.EntityKey Repository = RepositoryId

{- | The repository's Git directory as this service sees it
('Lockstep.Foundation.Filesystem.directoryIdentity'), recorded only once the
service saw the same directory before a request was made and again when the
launcher's answer to it, confirming that the folder holds the recognized Git
directory ('GitIdentity'), was taken: the answer is then about that directory.
Forgotten whenever the service starts (these numbers need not survive a
restart) until it is confirmed again. What reads the repository without the
launcher (the conversation, R4) reads only the Git directory that is still
this one.
-}
newtype SeenGitDirectory
  = SeenGitDirectory T.Text
  deriving (Eq)

seenGitDirectoryField :: O.FieldDefinition O.Nullable (Maybe SeenGitDirectory)
seenGitDirectoryField =
  O.nullableField (O.coerceField (O.unboundedTextField "git_directory_seen"))

-- | The Git directory seen before the request awaited now ('repositoryCandidateGitDirectory').
candidateGitDirectoryField :: O.FieldDefinition O.Nullable (Maybe SeenGitDirectory)
candidateGitDirectoryField =
  O.nullableField (O.coerceField (O.unboundedTextField "git_directory_candidate"))

{- | The directory in which Lockstep built a new project's repository and has
not yet published it, identified as the service sees it
('Lockstep.Foundation.Filesystem.directoryIdentity'). The host's identity of
that same directory is bound as the repository's 'GitIdentity' before the
directory becomes the folder's @.git@.
-}
newtype StagedDirectory
  = StagedDirectory T.Text
  deriving (Eq)

stagedDirectoryField :: O.FieldDefinition O.Nullable (Maybe StagedDirectory)
stagedDirectoryField =
  O.nullableField (O.coerceField (O.unboundedTextField "staged_directory"))

-- | The last commit Lockstep accepted on the development branch, which the branch must still be at.
developmentHeadField :: O.FieldDefinition O.Nullable (Maybe CommitId)
developmentHeadField =
  O.nullableField (commitIdField "development_head")

{- | The repository's Git directory as the host knows it (its device and inode
there, as the launcher reports them): a different Git directory put in the
same folder (a clone, even one sharing every commit) has another. Container
device and inode numbers are not used, as they need not stay the same.
-}
newtype GitIdentity
  = GitIdentity T.Text
  deriving (Eq)

gitIdentityField :: O.FieldDefinition O.Nullable (Maybe GitIdentity)
gitIdentityField =
  O.nullableField (O.coerceField (O.unboundedTextField "git_identity"))

{- | Folder requests are numbered in the order they are made. A setup attempt
waits for the answer to the request made for it (or a later one); an answer
to an earlier request is not about this attempt.
-}
newtype MountGeneration
  = MountGeneration Int64
  deriving (Eq, Ord)

mountGenerationField :: O.FieldDefinition O.NotNull MountGeneration
mountGenerationField =
  O.coerceField (O.setDefaultValue (O.bigIntegerDefault 0) (O.bigIntegerField "awaits_request"))

{- | How many times the owner has authorized a folder for this repository.
The launcher binds a folder to the directory it found for one authorization;
another directory at the same path needs a new one.
-}
newtype FolderGrant
  = FolderGrant Int32
  deriving (Eq)

nextFolderGrant :: FolderGrant -> FolderGrant
nextFolderGrant (FolderGrant n) =
  FolderGrant (n + 1)

folderGrantField :: O.FieldDefinition O.NotNull FolderGrant
folderGrantField =
  O.coerceField (O.setDefaultValue (O.integerDefault 0) (O.integerField "folder_grant"))

-- | The launcher's name for one authorization of the repository's folder.
grantToken :: RepositoryId -> FolderGrant -> T.Text
grantToken repository (FolderGrant n) =
  identityText repository <> T.pack "." <> T.pack (show n)

-- | Whether Lockstep created the repository or adopted the owner's existing one.
data RepositoryOrigin
  = CreatedByLockstep
  | AdoptedExisting
  deriving (Bounded, Enum, Eq)

repositoryOriginToText :: RepositoryOrigin -> T.Text
repositoryOriginToText origin =
  T.pack $
    case origin of
      CreatedByLockstep -> "created"
      AdoptedExisting -> "adopted"

repositoryOriginField :: O.FieldDefinition O.NotNull RepositoryOrigin
repositoryOriginField =
  enumField repositoryOriginToText "origin"

-- | How the folder is made available to the service.
data Access
  = ReadWrite
  | ReadOnly
  deriving (Eq)

accessToText :: Access -> T.Text
accessToText access =
  T.pack $
    case access of
      ReadWrite -> "rw"
      ReadOnly -> "ro"

{- | A new project's folder is written (its first commit, then Lockstep's
development branch); an adopted repository is only inspected, so it is
mounted read-only, until the owner allows Lockstep to write its development
branch there.
-}
originAccess :: RepositoryOrigin -> Access
originAccess origin =
  case origin of
    CreatedByLockstep -> ReadWrite
    AdoptedExisting -> ReadOnly

-- | Whether Lockstep may write to the repository (its development branch and objects).
writable :: Repository -> Bool
writable repository =
  case repositoryOrigin repository of
    CreatedByLockstep -> True
    AdoptedExisting -> isJust (repositoryWriteGrant repository)

{- | Where the repository's setup is. An adopted folder without Git (R4)
waits for its owner with the inventory they review
('NeedsVersionControl'); once they allow it, Lockstep starts version control
there with what that inventory includes ('StartingVersionControl'), then
inspects the repository like any other.
-}
data SetupState
  = AwaitingAccess
  | SetupReady
  | SetupFailed T.Text
  | NeedsVersionControl FolderInventory
  | StartingVersionControl FolderInventory
  deriving (Eq)

-- | The stored kind of a 'SetupState'; a failure's reason, or the inventory, is stored beside it.
data SetupStatus
  = StatusAwaitingAccess
  | StatusReady
  | StatusFailed
  | StatusNeedsVersionControl
  | StatusStartingVersionControl
  deriving (Bounded, Enum, Eq)

setupStatusText :: SetupStatus -> T.Text
setupStatusText status =
  T.pack $
    case status of
      StatusAwaitingAccess -> "awaiting-access"
      StatusReady -> "ready"
      StatusFailed -> "failed"
      StatusNeedsVersionControl -> "needs-version-control"
      StatusStartingVersionControl -> "starting-version-control"

setupStatus :: SetupState -> SetupStatus
setupStatus state =
  case state of
    AwaitingAccess -> StatusAwaitingAccess
    SetupReady -> StatusReady
    SetupFailed _ -> StatusFailed
    NeedsVersionControl _ -> StatusNeedsVersionControl
    StartingVersionControl _ -> StatusStartingVersionControl

setupStatusField :: O.FieldDefinition O.NotNull SetupStatus
setupStatusField =
  enumField setupStatusText "setup_status"

setupMarshaller :: O.SqlMarshaller SetupState SetupState
setupMarshaller =
  let
    failure state =
      case state of
        SetupFailed reason -> Just reason
        _ -> Nothing
    inventory state =
      case state of
        NeedsVersionControl i -> Just i
        StartingVersionControl i -> Just i
        _ -> Nothing
    lost = SetupFailed (T.pack "The folder's reviewed contents were not kept. Choose Try again to review them again.")
    fromColumns status reason reviewed =
      case status of
        StatusAwaitingAccess -> AwaitingAccess
        StatusReady -> SetupReady
        StatusFailed -> SetupFailed (fromMaybe T.empty reason)
        StatusNeedsVersionControl -> maybe lost NeedsVersionControl reviewed
        StatusStartingVersionControl -> maybe lost StartingVersionControl reviewed
  in
    fromColumns
      <$> O.marshallField setupStatus setupStatusField
      <*> O.marshallField failure (O.nullableField (O.unboundedTextField "setup_failure"))
      <*> O.marshallField inventory (O.nullableField (fleeceField inventorySchema "setup_inventory"))

inventorySchema :: FC.Fleece t => FC.Schema t FolderInventory
inventorySchema =
  FC.object $
    FC.constructor FolderInventory
      #+ FC.required "entries" inventoryEntries (FC.list entrySchema)
      #+ FC.required "complete" inventoryComplete FC.boolean

entrySchema :: FC.Fleece t => FC.Schema t InventoryEntry
entrySchema =
  FC.object $
    FC.constructor InventoryEntry
      #+ FC.required "path" entryPath FC.text
      #+ FC.required "kind" entryKind (FC.validateNamed (FC.unqualifiedName "EntryKind") entryKindText entryKindFromText FC.text)
      #+ FC.required "bytes" entryBytes FC.integer
      #+ FC.required "repository" entryRepository FC.boolean
      #+ FC.optional "content" entryContent contentSchema

contentSchema :: FC.Fleece t => FC.Schema t EntryContent
contentSchema =
  FC.object $
    FC.constructor EntryContent
      #+ FC.required "blob" contentBlob FC.text
      #+ FC.required "executable" contentExecutable FC.boolean

-- | What was observed of the repository when it was set up.
data Inspection
  = Inspection
  { inspectionObservation :: RepositoryObservation
  , inspectionBranch :: Maybe T.Text
  , inspectionHead :: Maybe T.Text
  , inspectionDirty :: Bool
  }
  deriving (Eq)

physicalKey :: PhysicalId -> T.Text
physicalKey physical =
  T.pack (show (physicalDevice physical) <> ":" <> show (physicalInode physical))

remoteKey :: Inspection -> Maybe T.Text
remoteKey =
  fmap (remoteIdentityText . authoritativeIdentity) . observedAuthoritative . inspectionObservation

inspectionSchema :: FC.Fleece t => FC.Schema t Inspection
inspectionSchema =
  FC.object $
    FC.constructor Inspection
      #+ FC.required "observation" inspectionObservation observationSchema
      #+ FC.optional "branch" inspectionBranch FC.text
      #+ FC.optional "head" inspectionHead FC.text
      #+ FC.required "dirty" inspectionDirty FC.boolean

observationSchema :: FC.Fleece t => FC.Schema t RepositoryObservation
observationSchema =
  FC.object $
    FC.constructor RepositoryObservation
      #+ FC.required "common_dir" observedCommonDir FC.text
      #+ FC.required "physical" observedPhysical physicalSchema
      #+ FC.optional "authoritative" observedAuthoritative authoritativeSchema
      #+ FC.required "other_remotes" observedOtherRemotes (FC.list FC.text)

physicalSchema :: FC.Fleece t => FC.Schema t PhysicalId
physicalSchema =
  FC.object $
    FC.constructor PhysicalId
      #+ FC.required "device" physicalDevice FC.integer
      #+ FC.required "inode" physicalInode FC.integer

authoritativeSchema :: FC.Fleece t => FC.Schema t AuthoritativeRemote
authoritativeSchema =
  FC.object $
    FC.constructor AuthoritativeRemote
      #+ FC.required "name" authoritativeName FC.text
      #+ FC.required "identity" authoritativeIdentity remoteIdentitySchema

-- | A network remote's host and path, or a local remote's physical directory and display path.
data RawRemote
  = RawRemote
  { rawHost :: Maybe T.Text
  , rawPath :: Maybe T.Text
  , rawPhysical :: Maybe PhysicalId
  , rawDisplay :: Maybe T.Text
  }

remoteIdentitySchema :: FC.Fleece t => FC.Schema t RemoteIdentity
remoteIdentitySchema =
  let
    toRaw identity =
      case identity of
        NetworkIdentity host path -> RawRemote (Just host) (Just path) Nothing Nothing
        LocalIdentity physical display -> RawRemote Nothing Nothing (Just physical) (Just display)
    fromRaw raw =
      case raw of
        RawRemote (Just host) (Just path) Nothing Nothing -> Right (NetworkIdentity host path)
        RawRemote Nothing Nothing (Just physical) (Just display) -> Right (LocalIdentity physical display)
        _ -> Left "a remote is either a network host and path or a local directory"
  in
    FC.validateNamed (FC.unqualifiedName "RemoteIdentity") toRaw fromRaw $
      FC.object $
        FC.constructor RawRemote
          #+ FC.optional "host" rawHost FC.text
          #+ FC.optional "path" rawPath FC.text
          #+ FC.optional "physical" rawPhysical physicalSchema
          #+ FC.optional "display" rawDisplay FC.text
