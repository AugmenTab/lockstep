module Lockstep.Database.Triggers
  ( updatedAtTrigger
  ) where

import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

updatedAtTrigger :: O.FunctionDefinition -> O.TriggerDefinition
updatedAtTrigger =
  O.beforeUpdate "trigger_update_updated_at" . O.functionName
