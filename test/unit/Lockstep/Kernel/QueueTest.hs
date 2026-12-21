module Lockstep.Kernel.QueueTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Maybe (isJust)
import Flipstone.Prelude
import Test.QuickCheck qualified as QC
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))
import Test.Tasty.QuickCheck (testProperty)

import Lockstep.Kernel.Identity (WorkUnitId (..), uuidFromWords)
import Lockstep.Kernel.Queue
  ( Card (..)
  , Column (..)
  , DependencyKind (..)
  , DependencyRefusal (..)
  , Edge (..)
  , MoveRefusal (..)
  , allColumns
  , dependencyRefusal
  , firstEligible
  , moveRefusal
  , placeAt
  , reaches
  , unsatisfiedPrerequisites
  )

unit :: Word64 -> WorkUnitId
unit n =
  WorkUnitId (uuidFromWords 0 n)

genUnit :: QC.Gen WorkUnitId
genUnit =
  unit <$> QC.chooseBoundedIntegral (1, 8)

genColumn :: QC.Gen Column
genColumn =
  QC.elements allColumns

genKind :: QC.Gen DependencyKind
genKind =
  QC.elements [minBound .. maxBound]

-- | Up to eight distinct cards in some order, each in some column.
genCards :: QC.Gen [Card]
genCards = do
  ids <- QC.shuffle (fmap unit [1 .. 8])
  count <- QC.chooseInt (0, 8)
  traverse (\i -> Card i <$> genColumn) (L.take count ids)

-- | Edges between the cards, added one at a time through the refusal rules.
genAcceptedEdges :: [Card] -> QC.Gen [Edge]
genAcceptedEdges cards = do
  attempts <- QC.listOf ((,,) <$> genUnit <*> genUnit <*> genKind)
  pure $
    L.foldl'
      (\edges (u, p, k) -> if isJust (dependencyRefusal cards edges u p) then edges else edges <> [Edge u p k])
      []
      attempts

tests :: TestTree
tests =
  testGroup
    "Lockstep.Kernel.Queue"
    [ testCase "a waiting foundation blocks its fan-out, chain and join but leaves an independent root" $ do
        let
          cards = Card (unit 1) NeedsAttention : fmap (\n -> Card (unit n) Ready) [2 .. 5]
          link u v = Edge (unit u) (unit v) Technical
        firstEligible cards [link 2 1, link 3 1, link 4 1] @?= Just (unit 5)
        firstEligible cards [link 2 1, link 3 2, link 4 2, link 4 3] @?= Just (unit 5)
    , testCase "the first eligible card skips blocked Ready cards but keeps their place" $ do
        let
          cards = [Card (unit 1) Backlog, Card (unit 2) Ready, Card (unit 3) Ready, Card (unit 4) Backlog]
          edges = [Edge (unit 2) (unit 4) Technical]
        firstEligible cards edges @?= Just (unit 3)
    , testCase "a technical prerequisite is satisfied in review; human approval needs Done" $ do
        let
          cards = [Card (unit 1) Ready, Card (unit 2) InReview]
        firstEligible cards [Edge (unit 1) (unit 2) Technical] @?= Just (unit 1)
        firstEligible cards [Edge (unit 1) (unit 2) HumanApproval] @?= Nothing
    , testCase "a prerequisite outside the project is refused, and never satisfied" $ do
        let
          cards = [Card (unit 1) Ready]
        dependencyRefusal cards [] (unit 1) (unit 9) @?= Just PrerequisiteNotInProject
        unsatisfiedPrerequisites cards [Edge (unit 1) (unit 9) Technical] (unit 1) @?= [Edge (unit 1) (unit 9) Technical]
    , testCase "self, duplicate and cyclic dependencies are refused" $ do
        let
          cards = fmap (\n -> Card (unit n) Backlog) [1, 2, 3]
          edges = [Edge (unit 1) (unit 2) Technical, Edge (unit 2) (unit 3) Technical]
        dependencyRefusal cards edges (unit 1) (unit 1) @?= Just SelfDependency
        dependencyRefusal cards edges (unit 1) (unit 2) @?= Just AlreadyDependent
        dependencyRefusal cards edges (unit 3) (unit 1) @?= Just WouldCreateCycle
        dependencyRefusal cards edges (unit 1) (unit 3) @?= Nothing
    , testCase "people move work only between Backlog and Ready" $ do
        moveRefusal Backlog Ready @?= Nothing
        moveRefusal Ready Backlog @?= Nothing
        moveRefusal Ready InProgress @?= Just EngineerSelectsWork
        moveRefusal Ready InReview @?= Just RequiresVerifiedReview
        moveRefusal Backlog Done @?= Just RequiresTechnicalAcceptance
        moveRefusal Ready NeedsAttention @?= Just AttentionNeedsQuestion
        moveRefusal InProgress Backlog @?= Just ActiveWorkUsesControls
        moveRefusal Done Ready @?= Just LeavesThroughEditor
    , testCase "placing clamps the index and removes the earlier copy" $ do
        placeAt 1 'c' "abc" @?= "acb"
        placeAt 99 'a' "abc" @?= "bca"
        placeAt (-3) 'z' "ab" @?= "zab"
    , testProperty "dependencies accepted one at a time never form a cycle" $
        QC.forAll genCards $ \cards ->
          QC.forAll (genAcceptedEdges cards) $ \edges ->
            L.all (\e -> not (reaches edges (edgePrerequisite e) (edgeUnit e))) edges
    , testProperty "accepted dependencies stay within the project's cards" $
        QC.forAll genCards $ \cards ->
          QC.forAll (genAcceptedEdges cards) $ \edges ->
            let
              known i = L.any ((== i) . cardId) cards
            in
              L.all (\e -> known (edgeUnit e) && known (edgePrerequisite e)) edges
    , testProperty "the first eligible card is the earliest Ready card with every prerequisite satisfied" $
        QC.forAll genCards $ \cards ->
          QC.forAll (genAcceptedEdges cards) $ \edges ->
            let
              eligible card = cardColumn card == Ready && L.null (unsatisfiedPrerequisites cards edges (cardId card))
            in
              firstEligible cards edges QC.=== fmap cardId (L.find eligible cards)
    , testProperty "no card outside Ready is ever eligible" $
        QC.forAll genCards $ \cards ->
          QC.forAll (genAcceptedEdges cards) $ \edges ->
            case firstEligible cards edges of
              Nothing -> QC.property True
              Just i -> fmap cardColumn (L.find ((== i) . cardId) cards) QC.=== Just Ready
    , testProperty "moves within a column are always allowed; moves into execution columns never" $
        QC.forAll ((,) <$> genColumn <*> genColumn) $ \(from, to) ->
          case moveRefusal from to of
            Nothing -> from == to || (from `L.elem` [Backlog, Ready] && to `L.elem` [Backlog, Ready])
            Just _ -> from /= to
    , testProperty "placing keeps every other item, in order, and the item exactly once" $
        QC.forAll ((,,) <$> QC.chooseInt (-3, 12) <*> QC.chooseInt (0, 9) <*> QC.sublistOf [0 .. 9 :: Int]) $ \(index, item, items) ->
          let
            placed = placeAt index item items
          in
            L.length (L.filter (== item) placed) == 1
              && L.filter (/= item) placed == L.filter (/= item) items
              && L.elemIndex item placed == Just (min (max 0 index) (L.length (L.filter (/= item) items)))
    ]
