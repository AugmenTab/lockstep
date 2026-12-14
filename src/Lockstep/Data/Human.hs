{-# LANGUAGE TypeFamilies #-}

-- | A person Lockstep knows. Initially the one local owner.
module Lockstep.Data.Human
  ( Human (..)
  , HumanId (..)
  , newHuman
  , DisplayName
  , defaultDisplayName
  , displayNameFromText
  , displayNameToText
  , displayNameField
  , displayNameValidator
  , displayInitial
  , ProgressNotices (..)
  , progressNoticesText
  , progressNoticesLabel
  , progressNoticesField
  , clockTimeFromText
  , clockTimeField
  ) where

import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Text (boundedName, enumFieldDefaulting)
import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId (..))
import Lockstep.Validation qualified as V

{- | A person, with their own notification preferences (R5). Quiet hours and
the briefing time are recorded as the person set them; this release neither
sends notifications outside the Inbox nor prepares briefings on a schedule,
so they change nothing yet, and no preference hides a decision a person must
make, a provider warning or engineering evidence.
-}
data Human
  = Human
  { humanDisplayName :: DisplayName
  , humanProgressNotices :: ProgressNotices
  , humanQuietFrom :: T.Text
  -- ^ when quiet hours begin, as HH:MM (local time), or empty for none
  , humanQuietUntil :: T.Text
  -- ^ when they end, as HH:MM, or empty
  , humanBriefingTime :: T.Text
  -- ^ when the person prefers a briefing, as HH:MM, or empty
  }

type instance Entity.EntityKey Human = HumanId

-- | A new person: routine progress waits for their next briefing.
newHuman :: DisplayName -> Human
newHuman name =
  Human
    { humanDisplayName = name
    , humanProgressNotices = ProgressInBriefing
    , humanQuietFrom = T.empty
    , humanQuietUntil = T.empty
    , humanBriefingTime = T.empty
    }

-- | Where routine progress (work started, Ready work finished) reaches the person.
data ProgressNotices
  = -- | as an Inbox entry, when it happens
    ProgressInInbox
  | -- | only in the person's next Catch me up briefing (every recorded event is in it)
    ProgressInBriefing
  deriving (Bounded, Enum, Eq)

progressNoticesText :: ProgressNotices -> T.Text
progressNoticesText choice =
  T.pack $
    case choice of
      ProgressInInbox -> "inbox"
      ProgressInBriefing -> "briefing"

progressNoticesLabel :: ProgressNotices -> T.Text
progressNoticesLabel choice =
  T.pack $
    case choice of
      ProgressInInbox -> "Immediately in the Inbox"
      ProgressInBriefing -> "In my next briefing"

progressNoticesField :: O.FieldDefinition O.NotNull ProgressNotices
progressNoticesField =
  enumFieldDefaulting ProgressInBriefing progressNoticesText "progress_notices"

-- | A time of day as typed (HH:MM, 24-hour), kept as typed; empty is none.
clockTimeFromText :: String -> T.Text -> Either T.Text T.Text
clockTimeFromText label typed
  | T.null trimmed = Right T.empty
  | T.length trimmed == 5
  , Just _ <- Time.parseTimeM False Time.defaultTimeLocale "%H:%M" (T.unpack trimmed) :: Maybe Time.TimeOfDay =
      Right trimmed
  | otherwise = Left (T.pack (label <> " must be a time such as 07:30 or 22:00, or empty."))
 where
  trimmed = T.strip typed

clockTimeField :: String -> O.FieldDefinition O.NotNull T.Text
clockTimeField name =
  O.setDefaultValue (O.textDefault T.empty) (O.boundedTextField name 5)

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
