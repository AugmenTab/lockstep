module Lockstep.Database.Functions
  ( updateUpdatedAtFunction
  ) where

import Orville.PostgreSQL qualified as O

updateUpdatedAtFunction :: O.FunctionDefinition
updateUpdatedAtFunction =
  O.mkTriggerFunction
    "update_updated_at"
    O.plpgsql
    "BEGIN NEW.updated_at = NOW(); RETURN NEW; END"
