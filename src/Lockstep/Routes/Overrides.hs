{- | The form fields that configure each activity, read the same way for the
installation (Settings) and for one Engineer (its project's Settings), and
whole numbers within bounds, as typed.
-}
module Lockstep.Routes.Overrides
  ( RoleFields
  , RoleTyped (..)
  , roleFieldsValidator
  , defaultValidator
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

import Lockstep.Capacity (overridableRoles)
import Lockstep.Data.Schedule qualified as S
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Effort, Role (Planner), activityLabel, effortText, parseModel)
import Lockstep.Kernel.Enum (parseEnumText)
import Lockstep.Kernel.Identity (ProviderAccountId, parseIdentity)
import Lockstep.Kernel.Provider (Options (..), guidanceLimit, noOptions, verbosityText)
import Lockstep.Validation qualified as V

-- | One activity's fields, as typed.
data RoleTyped
  = RoleTyped
  { typedAccount :: T.Text
  , typedModel :: T.Text
  , typedEffortLevel :: T.Text
  , typedContext :: T.Text
  , typedCompact :: T.Text
  , typedOutput :: T.Text
  , typedVerbosity :: T.Text
  , typedFallback :: T.Text
  , typedGuidance :: T.Text
  }

-- | Each activity with its fields, as typed.
type RoleFields = [(Role, RoleTyped)]

-- The singleton uses the existing override codec. Its role tag is ignored by the resolver.
defaultValidator :: V.Validator Orb.Form RoleFields
defaultValidator =
  (\typed -> [(Planner, typed)])
    <$> ( RoleTyped
            <$> V.optionalText (F.defaultField "account")
            <*> V.optionalText (F.defaultField "model")
            <*> V.optionalText (F.defaultField "effort")
            <*> V.optionalText (F.defaultField "context")
            <*> V.optionalText (F.defaultField "compact")
            <*> V.optionalText (F.defaultField "output")
            <*> V.optionalText (F.defaultField "verbosity")
            <*> V.optionalText (F.defaultField "fallback")
            <*> V.optionalText (F.defaultField "guidance")
        )

roleFieldsValidator :: V.Validator Orb.Form RoleFields
roleFieldsValidator =
  traverse
    ( \role ->
        (,) role
          <$> ( RoleTyped
                  <$> V.optionalText (F.roleAccountField role)
                  <*> V.optionalText (F.roleModelField role)
                  <*> V.optionalText (F.roleEffortField role)
                  <*> V.optionalText (F.roleContextField role)
                  <*> V.optionalText (F.roleCompactField role)
                  <*> V.optionalText (F.roleOutputField role)
                  <*> V.optionalText (F.roleVerbosityField role)
                  <*> V.optionalText (F.roleFallbackField role)
                  <*> V.optionalText (F.roleGuidanceField role)
              )
    )
    overridableRoles

{- | The overrides the fields ask for: none for an activity left blank. An
account must be one of the installation's; a fallback is one of them, @off@
(explicitly none, whatever is inherited) or blank (inherited). Whether its
provider offers the model, effort and options, and whether the fallback may be
used, is checked against the configuration that results
('Lockstep.Capacity.configurationProblems').
-}
roleOverrides :: [ProviderAccountId] -> RoleFields -> Either T.Text (Maybe [S.RoleOverride])
roleOverrides accounts fields = do
  overrides <- traverse override fields
  pure $ case L.filter chosen overrides of
    [] -> Nothing
    some -> Just some
 where
  chosen o = isJust (S.overrideModel o) || isJust (S.overrideEffort o) || isJust (S.overrideAccount o) || isJust (S.overrideOptions o) || isJust (S.overrideFallback o)
  override (role, typed) = do
    let
      named part = activityLabel role <> T.pack (" " <> part)
    model <-
      if T.null (T.strip (typedModel typed))
        then Right Nothing
        else maybe (Left (named "model: give a model name or alias, or leave it blank.")) (Right . Just) (parseModel (T.strip (typedModel typed)))
    chosenEffort <- typedEffort (typedEffortLevel typed)
    account <- typedAccountOf (named "account") (typedAccount typed)
    fallback <-
      if T.strip (typedFallback typed) == T.pack "off"
        then Right (Just S.FallbackOff)
        else fmap S.FallbackTo <$> typedAccountOf (named "fallback account") (typedFallback typed)
    context <- optionalNumber (named "context window") (typedContext typed)
    compact <- optionalNumber (named "compaction threshold") (typedCompact typed)
    output <- optionalNumber (named "output limit") (typedOutput typed)
    verbosity <-
      if T.null (T.strip (typedVerbosity typed))
        then Right Nothing
        else maybe (Left (named "verbosity: choose low, medium or high.")) (Right . Just) (parseEnumText verbosityText (T.strip (typedVerbosity typed)))
    let
      guidance = T.strip (typedGuidance typed)
      options = Options context compact output verbosity guidance
    if T.length guidance > guidanceLimit
      then Left (named ("guidance can be at most " <> show guidanceLimit <> " characters."))
      else
        if isJust account && fmap S.FallbackTo account == fallback
          then Left (named "fallback must be another account than the activity's own.")
          else pure (S.RoleOverride role model chosenEffort account (if options == noOptions then Nothing else Just options) fallback)
  typedAccountOf label typed
    | T.null (T.strip typed) = Right Nothing
    | otherwise =
        case parseIdentity (T.strip typed) of
          Just key | key `L.elem` accounts -> Right (Just key)
          _ -> Left (label <> T.pack ": choose one of the accounts, or leave it blank.")
  optionalNumber label typed
    | T.null (T.strip typed) = Right Nothing
    | otherwise =
        case readMaybe (T.unpack (T.filter (/= ',') (T.strip typed))) :: Maybe Int of
          Just n | n > 0 -> Right (Just n)
          _ -> Left (label <> T.pack ": give a whole number of tokens, or leave it blank.")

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
