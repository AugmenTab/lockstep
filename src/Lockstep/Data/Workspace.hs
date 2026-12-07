{-# LANGUAGE TypeFamilies #-}

-- | The owner's personal workspace: its projects and installation defaults.
module Lockstep.Data.Workspace
  ( Workspace (..)
  , WorkspaceId (..)
  , WorkspaceName
  , defaultWorkspaceName
  , workspaceNameFromText
  , workspaceNameToText
  , workspaceNameField
  , workspaceNameValidator
  , SetupPreference (..)
  , setupPreferenceToText
  , setupPreferenceLabel
  , setupPreferenceField
  , setupPreferenceValidator
  , allSetupPreferences
  ) where

import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Text (boundedName, enumField)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId, WorkspaceId (..))
import Lockstep.Validation qualified as V

data Workspace
  = Workspace
  { workspaceName :: WorkspaceName
  , workspaceOwnerId :: HumanId
  , workspaceProjectsDirectory :: HostPath
  , workspaceSetupPreference :: SetupPreference
  }

type instance Entity.EntityKey Workspace = WorkspaceId

newtype WorkspaceName
  = WorkspaceName NET.NonEmptyText

defaultWorkspaceName :: WorkspaceName
defaultWorkspaceName =
  WorkspaceName (NET.new 'P' (T.pack "ersonal workspace"))

workspaceNameFromText :: T.Text -> Either String WorkspaceName
workspaceNameFromText =
  fmap WorkspaceName . boundedName "Workspace name" 80

workspaceNameToText :: WorkspaceName -> T.Text
workspaceNameToText (WorkspaceName net) =
  NET.toText net

workspaceNameField :: O.FieldDefinition O.NotNull WorkspaceName
workspaceNameField =
  O.convertField
    (O.tryConvertSqlType workspaceNameToText workspaceNameFromText)
    (O.boundedTextField "name" 80)

workspaceNameValidator :: V.Validator Orb.FormField WorkspaceName
workspaceNameValidator =
  V.text `V.chain` V.eitherValidator workspaceNameFromText

-- | How project creation starts.
data SetupPreference
  = AskEachTime
  | AlwaysGuided
  | AlwaysDirect
  deriving (Bounded, Enum, Eq)

setupPreferenceToText :: SetupPreference -> T.Text
setupPreferenceToText preference =
  T.pack $
    case preference of
      AskEachTime -> "ask"
      AlwaysGuided -> "guided"
      AlwaysDirect -> "direct"

setupPreferenceLabel :: SetupPreference -> T.Text
setupPreferenceLabel preference =
  T.pack $
    case preference of
      AskEachTime -> "Ask each time"
      AlwaysGuided -> "Guided setup"
      AlwaysDirect -> "Direct configuration"

setupPreferenceField :: O.FieldDefinition O.NotNull SetupPreference
setupPreferenceField =
  enumField setupPreferenceToText "setup_preference"

setupPreferenceValidator :: V.Validator Orb.FormField SetupPreference
setupPreferenceValidator =
  V.boundedEnum setupPreferenceToText

allSetupPreferences :: [SetupPreference]
allSetupPreferences =
  [minBound .. maxBound]
