{-# LANGUAGE RoleAnnotations #-}

{- | Form validation in Artificer's pattern: a 'Validator' is an 'Applicative'
that accumulates one error per field, keyed by the same 'B.Name' the page's
input uses, so a form and its parser cannot disagree on a field's name. Domain
checks are chained onto the raw text with 'eitherValidator' and live with their
types. Handlers pass 'runValidator' to Orb's @FormDataRequestBody@.
-}
module Lockstep.Validation
  ( Validator
  , runValidator
  , FormErrors
  , formErrorMessages
  , Error (..)
  , valid
  , text
  , list
  , boundedEnum
  , integral
  , chain
  , maybeValidator
  , eitherValidator
  , required
  , optional
  , withDefault
  , optionalText
  , checkbox
  ) where

import Brigid.Types qualified as B
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.List.NonEmpty qualified as NEL
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Data.Text.Read qualified as TR
import Flipstone.Prelude
import Orb qualified

import Lockstep.Kernel.Enum (parseEnumText)

type role Validator nominal representational

newtype Validator input a
  = Validator
  { runValidatorInternal :: input -> Result a
  }

instance Functor (Validator input) where
  fmap f v = Validator (fmap f . runValidatorInternal v)

instance Applicative (Validator input) where
  pure = valid
  v <*> w =
    Validator $ \input ->
      runValidatorInternal v input <*> runValidatorInternal w input

data Error
  = NotFoundError
  | MultipleValuesError
  | UnexpectedFileError
  | ValidationError T.Text
  deriving (Eq)

-- | The errors of a form, one per field name.
newtype FormErrors
  = FormErrors (Map.Map T.Text Error)
  deriving (Semigroup, Monoid)

-- | Each field's name and a sentence a person can act on.
formErrorMessages :: FormErrors -> [(T.Text, T.Text)]
formErrorMessages (FormErrors errs) =
  let
    message err =
      T.pack $
        case err of
          NotFoundError -> "This field is required."
          MultipleValuesError -> "Only one value is allowed."
          UnexpectedFileError -> "A file is not allowed here."
          ValidationError reason -> T.unpack reason
  in
    fmap (fmap message) (Map.toList errs)

type role Result representational

data Result a
  = Success a
  | Failure FormErrors

instance Functor Result where
  fmap f result =
    case result of
      Success a -> Success (f a)
      Failure e -> Failure e

instance Applicative Result where
  pure = Success
  f <*> a =
    case (f, a) of
      (Success g, Success b) -> Success (g b)
      (Success _, Failure e) -> Failure e
      (Failure e, Success _) -> Failure e
      (Failure e, Failure e') -> Failure (e <> e')

runValidator :: Validator Orb.Form a -> Orb.Form -> Either FormErrors a
runValidator v form =
  case runValidatorInternal v form of
    Success a -> Right a
    Failure e -> Left e

valid :: a -> Validator input a
valid a =
  Validator (const (Success a))

-- | The key a field's own validator reports under, renamed by 'required' / 'optional'.
reserved :: T.Text
reserved =
  T.pack "reserved_for_errors"

failWith :: Error -> Result a
failWith =
  Failure . FormErrors . Map.singleton reserved

-- | Exactly one text value.
text :: Validator Orb.FormField T.Text
text =
  Validator $ \input ->
    case input of
      Orb.ParamField (t :| []) -> Success t
      Orb.ParamField _ -> failWith MultipleValuesError
      Orb.FileField _ -> failWith UnexpectedFileError

-- | Every value of a repeated field, each checked.
list :: Validator Orb.FormField a -> Validator Orb.FormField [a]
list v =
  Validator $ \input ->
    case input of
      Orb.ParamField ts -> traverse (runValidatorInternal v . Orb.ParamField . (:| [])) (NEL.toList ts)
      Orb.FileField _ -> failWith UnexpectedFileError

-- | One value, one of the type's canonical spellings.
boundedEnum :: (Bounded a, Enum a) => (a -> T.Text) -> Validator Orb.FormField a
boundedEnum toText =
  text `chain` maybeValidator (parseEnumText toText) (T.pack "Not one of the choices.")

-- | Plain decimal digits, at most nine of them.
integral :: Num a => Validator Orb.FormField a
integral =
  let
    digits t =
      case TR.decimal t of
        Right (n, rest) | T.null rest, T.length t <= 9 -> Just (fromInteger n)
        _ -> Nothing
  in
    text `chain` maybeValidator digits (T.pack "Not a number.")

chain :: Validator input a -> Validator a b -> Validator input b
chain v1 v2 =
  Validator $ \input ->
    case runValidatorInternal v1 input of
      Success a -> runValidatorInternal v2 a
      Failure e -> Failure e

maybeValidator :: (input -> Maybe a) -> T.Text -> Validator input a
maybeValidator fn err =
  Validator (maybe (failWith (ValidationError err)) Success . fn)

eitherValidator :: (input -> Either String a) -> Validator input a
eitherValidator fn =
  Validator (either (failWith . ValidationError . T.pack) Success . fn)

field :: B.Name -> Orb.Form -> Maybe Orb.FormField
field (B.Name name) =
  Map.lookup (NET.toText name)

infixr 5 `required`

required :: B.Name -> Validator Orb.FormField a -> Validator Orb.Form a
required name v =
  Validator $ \form ->
    case field name form of
      Just f -> rename name (runValidatorInternal v f)
      Nothing -> Failure (FormErrors (Map.singleton (B.nameToText name) NotFoundError))

infixr 5 `optional`

optional :: B.Name -> Validator Orb.FormField a -> Validator Orb.Form (Maybe a)
optional name v =
  Validator $ \form ->
    case field name form of
      Just f -> Just <$> rename name (runValidatorInternal v f)
      Nothing -> Success Nothing

-- | An absent field reads as the given value.
withDefault :: a -> Validator Orb.Form (Maybe a) -> Validator Orb.Form a
withDefault a =
  fmap (fromMaybe a)

-- | A text field as typed; absent reads as empty.
optionalText :: B.Name -> Validator Orb.Form T.Text
optionalText name =
  withDefault T.empty (optional name text)

-- | A checkbox: present (any value) is checked.
checkbox :: B.Name -> Validator Orb.Form Bool
checkbox name =
  Validator (Success . isJust . field name)

rename :: B.Name -> Result a -> Result a
rename name result =
  case result of
    Success a -> Success a
    Failure (FormErrors errs) ->
      Failure . FormErrors $
        case Map.lookup reserved errs of
          Just e -> Map.insert (B.nameToText name) e (Map.delete reserved errs)
          Nothing -> errs
