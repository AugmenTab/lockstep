-- | A JSONB column holding a Fleece-typed value (Artificer's @Util.Orville.Fleece@).
module Lockstep.Data.Fleece
  ( fleeceField
  ) where

import Data.ByteString.Lazy qualified as LBS
import Data.Text.Encoding qualified as TE
import Fleece.Aeson qualified as FA
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

fleeceField :: (forall t. FC.Fleece t => FC.Schema t a) -> String -> O.FieldDefinition O.NotNull a
fleeceField schema fieldName =
  let
    toText = TE.decodeUtf8Lenient . LBS.toStrict . FA.encode schema
    fromText = FA.decode schema . LBS.fromStrict . TE.encodeUtf8
  in
    O.convertField
      (O.tryConvertSqlType toText fromText)
      (O.jsonbField fieldName)
