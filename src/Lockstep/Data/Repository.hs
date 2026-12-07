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
  ) where

import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Text (enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (EngineerId, HumanId, RepositoryId (..))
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
  }

type instance Entity.EntityKey Repository = RepositoryId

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

{- | A new project's folder is written (its first commit); an adopted
repository is only inspected in this release, so it is mounted read-only.
-}
originAccess :: RepositoryOrigin -> Access
originAccess origin =
  case origin of
    CreatedByLockstep -> ReadWrite
    AdoptedExisting -> ReadOnly

data SetupState
  = AwaitingAccess
  | SetupReady
  | SetupFailed T.Text
  deriving (Eq)

-- | The stored kind of a 'SetupState'; a failure's reason is stored beside it.
data SetupStatus
  = StatusAwaitingAccess
  | StatusReady
  | StatusFailed
  deriving (Bounded, Enum, Eq)

setupStatusText :: SetupStatus -> T.Text
setupStatusText status =
  T.pack $
    case status of
      StatusAwaitingAccess -> "awaiting-access"
      StatusReady -> "ready"
      StatusFailed -> "failed"

setupStatus :: SetupState -> SetupStatus
setupStatus state =
  case state of
    AwaitingAccess -> StatusAwaitingAccess
    SetupReady -> StatusReady
    SetupFailed _ -> StatusFailed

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
    fromColumns status reason =
      case status of
        StatusAwaitingAccess -> AwaitingAccess
        StatusReady -> SetupReady
        StatusFailed -> SetupFailed (fromMaybe T.empty reason)
  in
    fromColumns
      <$> O.marshallField setupStatus setupStatusField
      <*> O.marshallField failure (O.nullableField (O.unboundedTextField "setup_failure"))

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
