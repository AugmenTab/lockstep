{- | The Work Queue's order (R1-B4), against the real service and PostgreSQL:
positions in a column stay 0, 1, 2, ... after every change, a move made from an
out-of-date board is refused, and concurrent moves of one project apply one at
a time.
-}
module Lockstep.QueueOrderTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, testCase, (@?=))
import UnliftIO qualified

import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Support.Project (createProject, move, moveSeen, projectPath, queueRevisionOf, unitNamed, unitsByColumn)
import Lockstep.Support.Service (Reply (..), Service (..), openSession, post, withService)

tests :: TestTree
tests =
  testGroup
    "Work Queue order (real PostgreSQL)"
    [ testCase "taking the first or a middle card out, then adding one, keeps positions dense" removeThenInsert
    , testCase "repeated moves between Backlog and Ready keep both columns dense and in order" horizontalMoves
    , testCase "a move from a board showing an older order is refused" staleBoard
    , testCase "concurrent moves: one applies, the others are refused, the order stays dense" concurrentMoves
    ]

-- | The column's titles and positions.
inColumn :: Service -> ProjectId -> Column -> IO [(T.Text, Int32)]
inColumn service project column =
  fromMaybe [] . L.lookup column <$> unitsByColumn service project

-- | The change was made (the page redirects back to the board).
accepted :: IO Reply -> Assertion
accepted request = do
  reply <- request
  replyStatus reply @?= 303

dense :: [String] -> [(T.Text, Int32)]
dense titles =
  L.zip (fmap T.pack titles) [0 ..]

removeThenInsert :: Assertion
removeThenInsert =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Order"), ("kind", "new"), ("repository", "create")]
    let
      add title = post service (Just cookie) (projectPath project <> "/work") [("title", title), ("column", "ready")]
      ready = inColumn service project Ready
      backlog = inColumn service project Backlog
    for_ ["A", "B", "C", "D"] (accepted . add)
    ready >>= (@?= dense ["A", "B", "C", "D"])
    -- The first card leaves Ready.
    a <- unitNamed service project "A"
    accepted (move service cookie a "backlog" 0)
    ready >>= (@?= dense ["B", "C", "D"])
    accepted (add "E")
    ready >>= (@?= dense ["B", "C", "D", "E"])
    -- A middle card leaves Ready.
    c <- unitNamed service project "C"
    accepted (move service cookie c "backlog" 0)
    ready >>= (@?= dense ["B", "D", "E"])
    backlog >>= (@?= dense ["C", "A"])
    accepted (add "F")
    ready >>= (@?= dense ["B", "D", "E", "F"])

horizontalMoves :: Assertion
horizontalMoves =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Order"), ("kind", "new"), ("repository", "create")]
    let
      add title = post service (Just cookie) (projectPath project <> "/work") [("title", title), ("column", "ready")]
      columns =
        (,) <$> inColumn service project Backlog <*> inColumn service project Ready
    for_ ["A", "B", "C"] (accepted . add)
    a <- unitNamed service project "A"
    b <- unitNamed service project "B"
    -- Back and forth, to different places each time.
    accepted (move service cookie a "backlog" 0)
    accepted (move service cookie b "backlog" 1)
    columns >>= (@?= (dense ["A", "B"], dense ["C"]))
    accepted (move service cookie a "ready" 1)
    columns >>= (@?= (dense ["B"], dense ["C", "A"]))
    accepted (move service cookie b "ready" 0)
    columns >>= (@?= ([], dense ["B", "C", "A"]))
    accepted (move service cookie a "backlog" 5)
    accepted (move service cookie a "ready" 0)
    columns >>= (@?= ([], dense ["A", "B", "C"]))

staleBoard :: Assertion
staleBoard =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Order"), ("kind", "new"), ("repository", "create")]
    let
      add title = post service (Just cookie) (projectPath project <> "/work") [("title", title), ("column", "ready")]
      ready = inColumn service project Ready
    for_ ["A", "B", "C"] (accepted . add)
    shown <- queueRevisionOf service project
    a <- unitNamed service project "A"
    c <- unitNamed service project "C"
    -- Someone else moves C to the top; A's revision is unchanged, but the board's order is not.
    accepted (move service cookie c "ready" 0)
    ready >>= (@?= dense ["C", "A", "B"])
    stale <- moveSeen service cookie a shown "ready" 2
    replyStatus stale @?= 409
    assertBool "the refusal says the order changed" (T.pack "order changed" `T.isInfixOf` replyBody stale)
    ready >>= (@?= dense ["C", "A", "B"])
    -- A new card also changes the order a board showed.
    before <- queueRevisionOf service project
    accepted (add "D")
    staleAgain <- moveSeen service cookie a before "ready" 0
    replyStatus staleAgain @?= 409

concurrentMoves :: Assertion
concurrentMoves =
  withService $ \service -> do
    cookie <- openSession service
    project <- createProject service cookie [("name", "Order"), ("kind", "new"), ("repository", "create")]
    let
      titles = ["A", "B", "C", "D", "E", "F"]
      add title = post service (Just cookie) (projectPath project <> "/work") [("title", title), ("column", "ready")]
      ready = inColumn service project Ready
    for_ titles (accepted . add)
    shown <- queueRevisionOf service project
    units <- traverse (unitNamed service project) titles
    -- Six boards showing the same order each move a different card to the top at once.
    replies <- UnliftIO.pooledMapConcurrently (\unit -> moveSeen service cookie unit shown "ready" 0) units
    let
      statuses = fmap replyStatus replies
    (L.length (L.filter (== 303) statuses), L.length (L.filter (== 409) statuses)) @?= (1, 5)
    final <- ready
    fmap snd final @?= [0 .. 5]
    L.sort (fmap fst final) @?= fmap T.pack titles
