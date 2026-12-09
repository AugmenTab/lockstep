{-# LANGUAGE OverloadedStrings #-}

{- | The one Orville column, route parameter and form validator shared by every
identity kind ('Lockstep.Kernel.Identity'): each is a newtype over the UUID.
-}
module Lockstep.Data.Identity
  ( identityField
  , identityParam
  , identityValidator
  , identitySchema
  ) where

import Beeline.Routing qualified as R
import Data.Coerce (Coercible)
import Data.Text qualified as T
import Data.Typeable (Typeable)
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O

import Lockstep.Kernel.Identity (UUID, identityText, parseIdentity)
import Lockstep.Validation qualified as V

identityField :: Coercible UUID identity => String -> O.FieldDefinition O.NotNull identity
identityField =
  O.coerceField . O.uuidField

-- | A path segment that is not a canonical id is no route (404); no handler sees it unparsed.
identityParam :: Coercible UUID identity => T.Text -> R.ParameterDefinition identity
identityParam name =
  R.convertParam
    (Just "uuid")
    (maybe (Left "not a canonical id") Right . parseIdentity)
    identityText
    (R.textParam name)

identityValidator :: Coercible UUID identity => V.Validator Orb.FormField identity
identityValidator =
  V.text `V.chain` V.maybeValidator parseIdentity "Not a valid reference."

-- | An identity in a stored JSON value: its canonical text, nothing else.
identitySchema :: (Coercible UUID identity, Typeable identity, FC.Fleece t) => FC.Schema t identity
identitySchema =
  FC.validate identityText (maybe (Left "not a canonical id") Right . parseIdentity) FC.text
