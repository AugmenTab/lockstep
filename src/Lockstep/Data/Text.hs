-- | Shared checks behind the application's short validated names and stored enumerations.
module Lockstep.Data.Text
  ( boundedName
  , enumField
  , enumFieldWithin
  , enumFieldDefaulting
  ) where

import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (show)

import Lockstep.Kernel.Enum (parseEnumText)

-- | Surrounding space removed; not empty; at most @limit@ characters.
boundedName :: String -> Int32 -> T.Text -> Either String NET.NonEmptyText
boundedName what limit raw =
  let
    stripped = T.strip raw
  in
    case NET.fromText stripped of
      Nothing -> Left (what <> " cannot be empty.")
      Just net
        | T.length stripped > fromIntegral limit ->
            Left (what <> " must be no longer than " <> show limit <> " characters.")
        | otherwise -> Right net

-- | A closed enumeration stored as its canonical text.
enumField :: (Bounded a, Enum a) => (a -> T.Text) -> String -> O.FieldDefinition O.NotNull a
enumField =
  enumFieldWithin 32

{- | 'enumField', with this value for every row that existed before the
column (a column added to a table that holds data needs one).
-}
enumFieldDefaulting :: (Bounded a, Enum a) => a -> (a -> T.Text) -> String -> O.FieldDefinition O.NotNull a
enumFieldDefaulting value toText name =
  O.convertField
    (O.tryConvertSqlType toText (\t -> maybe (Left ("unknown " <> name <> ": " <> T.unpack t)) Right (parseEnumText toText t)))
    (O.setDefaultValue (O.textDefault (toText value)) (O.boundedTextField name 32))

-- | A closed enumeration stored as its canonical text, in a column of this width.
enumFieldWithin :: (Bounded a, Enum a) => Int32 -> (a -> T.Text) -> String -> O.FieldDefinition O.NotNull a
enumFieldWithin width toText name =
  O.convertField
    (O.tryConvertSqlType toText (\t -> maybe (Left ("unknown " <> name <> ": " <> T.unpack t)) Right (parseEnumText toText t)))
    (O.boundedTextField name width)
