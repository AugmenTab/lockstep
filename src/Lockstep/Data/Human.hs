{-# LANGUAGE TypeFamilies #-}

-- | A person Lockstep knows. Initially the one local owner.
module Lockstep.Data.Human
  ( Human (..)
  , HumanId (..)
  , DisplayName
  , defaultDisplayName
  , displayNameFromText
  , displayNameToText
  , displayNameField
  , displayNameValidator
  , displayInitial
  ) where

import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Text (boundedName)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId (..))
import Lockstep.Validation qualified as V

newtype Human
  = Human
  { humanDisplayName :: DisplayName
  }

type instance Entity.EntityKey Human = HumanId

newtype DisplayName
  = DisplayName NET.NonEmptyText

-- | The name a new owner starts with.
defaultDisplayName :: DisplayName
defaultDisplayName =
  DisplayName (NET.new 'O' (T.pack "wner"))

displayNameFromText :: T.Text -> Either String DisplayName
displayNameFromText =
  fmap DisplayName . boundedName "Display name" displayNameLength

displayNameToText :: DisplayName -> T.Text
displayNameToText (DisplayName net) =
  NET.toText net

-- | The first letter, for the avatar.
displayInitial :: DisplayName -> T.Text
displayInitial (DisplayName net) =
  T.toUpper (T.singleton (NET.head net))

displayNameField :: O.FieldDefinition O.NotNull DisplayName
displayNameField =
  O.convertField
    (O.tryConvertSqlType displayNameToText displayNameFromText)
    (O.boundedTextField "display_name" displayNameLength)

displayNameValidator :: V.Validator Orb.FormField DisplayName
displayNameValidator =
  V.text `V.chain` V.eitherValidator displayNameFromText

displayNameLength :: Int32
displayNameLength =
  80
