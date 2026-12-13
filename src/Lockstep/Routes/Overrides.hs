{- | The form fields that choose a model for each activity, read the same way
for the installation (Settings) and for one Engineer (its project's Settings),
and whole numbers within bounds, as typed.
-}
module Lockstep.Routes.Overrides
  ( RoleFields
  , roleFieldsValidator
  , roleOverrides
  , typedEffort
  , wholeNumber
  ) where

import Data.List qualified as L
import Data.Maybe (isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Text.Read (readMaybe)
import Text.Show (show)

import Lockstep.Capacity (overridableRoles, overrideFor)
import Lockstep.Data.Schedule qualified as S
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Effort, Role, effortText, parseModel, roleLabel)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Validation qualified as V

-- | Each activity with its model and effort, as typed.
type RoleFields = [(Role, T.Text, T.Text)]

roleFieldsValidator :: V.Validator Orb.Form RoleFields
roleFieldsValidator =
  traverse
    (\role -> (,,) role <$> V.optionalText (F.roleModelField role) <*> V.optionalText (F.roleEffortField role))
    overridableRoles

{- | The overrides the fields ask for: none for an activity left blank. An
account already chosen for an activity, which no form shows, is kept.
-}
roleOverrides :: Maybe [S.RoleOverride] -> RoleFields -> Either T.Text (Maybe [S.RoleOverride])
roleOverrides existing fields = do
  overrides <- traverse override fields
  pure $ case L.filter chosen overrides of
    [] -> Nothing
    some -> Just some
 where
  chosen o = isJust (S.overrideModel o) || isJust (S.overrideEffort o) || isJust (S.overrideAccount o)
  override (role, typedModel, effort) = do
    model <-
      if T.null (T.strip typedModel)
        then Right Nothing
        else maybe (Left (roleLabel role <> T.pack ": give a model name or alias Claude Code accepts, or leave it blank.")) (Right . Just) (parseModel (T.strip typedModel))
    chosenEffort <- typedEffort effort
    pure (S.RoleOverride role model chosenEffort (overrideFor role existing >>= S.overrideAccount))

-- | An effort level; blank is none.
typedEffort :: T.Text -> Either T.Text (Maybe Effort)
typedEffort typed
  | T.null (T.strip typed) = Right Nothing
  | otherwise = maybe (Left (T.pack "Choose one of the effort levels.")) (Right . Just) (parseEnumText effortText (T.strip typed))

wholeNumber :: Num a => String -> Integer -> Integer -> T.Text -> Either T.Text a
wholeNumber label low high typed =
  case readMaybe (T.unpack (T.strip typed)) :: Maybe Integer of
    Just n | n >= low && n <= high -> Right (fromInteger n)
    _ -> Left (T.pack (label <> " must be a whole number from " <> show low <> " to " <> show high <> "."))
