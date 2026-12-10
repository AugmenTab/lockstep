-- | The Orville column and stored JSON form of a Git commit id ('Lockstep.Kernel.GitBasis.CommitId').
module Lockstep.Data.Commit
  ( commitIdField
  , commitIdSchema
  ) where

import Data.Text qualified as T
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Kernel.GitBasis (CommitId, commitIdFromText, commitIdText)

commitIdField :: String -> O.FieldDefinition O.NotNull CommitId
commitIdField =
  O.convertField
    (O.tryConvertSqlType commitIdText (\t -> maybe (Left ("not a commit id: " <> T.unpack (T.take 64 t))) Right (commitIdFromText t)))
    . (`O.boundedTextField` 40)

commitIdSchema :: FC.Fleece t => FC.Schema t CommitId
commitIdSchema =
  FC.validate commitIdText (\t -> maybe (Left ("not a commit id: " <> T.unpack (T.take 64 t))) Right (commitIdFromText t)) FC.text
