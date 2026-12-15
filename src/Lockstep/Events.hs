{- | A project's events, numbered in the order they are committed
("Lockstep.Data.Bard"). Recording one takes the counter row's lock for the
rest of the caller's transaction, so numbers are given one transaction at a
time and a number becomes visible only after every smaller one: a boundary
read from the counter never skips an event committed late.
-}
module Lockstep.Events
  ( ensureCounter
  , recordEvent
  , currentBoundary
  , eventsBetween
  ) where

import Data.Foldable (for_)
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr

import Lockstep.Data.Bard (EventCounter (..), EventKind, ProjectEvent (..))
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Identity (ProjectId, RunId, WorkUnitId)

-- | The counter row, made once (at start, before anything is recorded).
ensureCounter :: O.MonadOrville m => m ()
ensureCounter = do
  found <- O.findFirstEntityBy DB.eventCounterTable mempty
  when (isNothing found) (O.insertEntity DB.eventCounterTable (EventCounter 0))

{- | The event, with the next number: in the caller's transaction when there
is one (then the counter's lock is held until it commits), in its own
otherwise; never the counter's update without the event, or the reverse.
-}
recordEvent :: O.MonadOrville m => ProjectId -> EventKind -> Maybe WorkUnitId -> Maybe RunId -> T.Text -> m ()
recordEvent project kind unit run text = O.withTransaction $ do
  counter <- O.findFirstEntityBy DB.eventCounterTable (O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing))
  for_ counter $ \row -> do
    let
      next = counterLast (DB.entity row) + 1
    O.updateEntity DB.eventCounterTable (DB.entityKey row) (EventCounter next)
    O.insertEntity
      DB.projectEventTable
      ProjectEvent
        { eventSequence = next
        , eventProject = project
        , eventKind = kind
        , eventUnit = unit
        , eventRun = run
        , eventText = T.take 2000 text
        }

-- | The last event committed now: every event up to it is visible.
currentBoundary :: O.MonadOrville m => m Int64
currentBoundary =
  maybe 0 (counterLast . DB.entity) <$> O.findFirstEntityBy DB.eventCounterTable mempty

-- | The project's events after the first number, up to and including the second, in order.
eventsBetween :: O.MonadOrville m => ProjectId -> Int64 -> Int64 -> m [ProjectEvent]
eventsBetween project from to =
  fmap DB.entity
    <$> O.findEntitiesBy
      DB.projectEventTable
      ( O.where_
          ( O.andExpr
              (O.fieldEquals DB.eventProjectField project)
              (O.andExpr (O.fieldGreaterThan DB.eventSequenceField from) (O.fieldLessThanOrEqualTo DB.eventSequenceField to))
          )
          <> O.orderBy (O.orderByField DB.eventSequenceField O.ascendingOrder)
      )
