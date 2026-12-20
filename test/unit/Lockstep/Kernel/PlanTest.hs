module Lockstep.Kernel.PlanTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Flipstone.Prelude
import Test.QuickCheck qualified as QC
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))
import Test.Tasty.QuickCheck (testProperty)
import Text.Show (show)

import Lockstep.Data.Planning (PlanDocument (..), entryDocument, planEntries)
import Lockstep.Effects.CommitView (viewPath)
import Lockstep.Kernel.Identity (WorkUnitId (..), uuidFromWords)
import Lockstep.Kernel.Plan
  ( Change (..)
  , EntryKey
  , PhaseCode (..)
  , PlanDependency (..)
  , PlanEntry (..)
  , Reconciled (..)
  , UnitFacts (..)
  , entryKeyFor
  , entryKeyFromText
  , entryKeyText
  , parsePhaseCode
  , phasesOf
  , planProblems
  , reconcile
  , sortedEntries
  )
import Lockstep.Kernel.Queue (Column (..), DependencyKind (..))

-- | Every key the tests use is valid; an invalid one would become u0 and fail the test's assertions.
key :: String -> EntryKey
key raw =
  fromRight (entryKeyFor 0) (entryKeyFromText (T.pack raw))

entry :: String -> Int -> [Int] -> [String] -> PlanEntry
entry k phase sub deps =
  PlanEntry
    { entryKey = key k
    , entryPhase = PhaseCode phase sub
    , entryTitle = T.pack ("Unit " <> k)
    , entryDescription = T.pack ("Builds " <> k)
    , entryAcceptance = T.pack ("make test-" <> k)
    , entryDependencies = [PlanDependency (key d) Technical | d <- deps]
    }

unit :: Word64 -> WorkUnitId
unit n =
  WorkUnitId (uuidFromWords 0 n)

factsOf :: Word64 -> Column -> Bool -> PlanEntry -> [(WorkUnitId, DependencyKind)] -> UnitFacts
factsOf n column started e prerequisites =
  UnitFacts
    { factUnit = unit n
    , factColumn = column
    , factStarted = started
    , factTitle = entryTitle e
    , factDescription = entryDescription e
    , factAcceptance = entryAcceptance e
    , factPrerequisites = prerequisites
    }

-- | A plan whose prerequisites only point to earlier entries of the same or an earlier phase.
genPlan :: QC.Gen [PlanEntry]
genPlan = do
  count <- QC.chooseInt (1, 12)
  phases <- L.sort <$> QC.vectorOf count (QC.chooseInt (1, 4))
  let
    keys = ["u" <> show i | i <- [1 .. count]]
  entries <-
    traverse
      ( \(i, (k, phase)) -> do
          deps <- QC.sublistOf (L.take i keys)
          pure (entry k phase [i + 1] deps)
      )
      (L.zip [0 ..] (L.zip keys phases))
  QC.shuffle entries

tests :: TestTree
tests =
  testGroup
    "Lockstep.Kernel.Plan"
    [ testCase "an entry identifier is lowercase letters, digits and . _ -" $ do
        fmap entryKeyText (entryKeyFromText (T.pack "parse-input.v2")) @?= Right (T.pack "parse-input.v2")
        assertBool "uppercase" (isLeft (entryKeyFromText (T.pack "Parse")))
        assertBool "space" (isLeft (entryKeyFromText (T.pack "parse input")))
        assertBool "empty" (isLeft (entryKeyFromText (T.pack "  ")))
        assertBool "leading dash" (isLeft (entryKeyFromText (T.pack "-x")))
        assertBool "too long" (isLeft (entryKeyFromText (T.replicate 65 (T.pack "a"))))
    , testCase "phases and subphases order as numbers" $ do
        let
          code p s = fromRight (PhaseCode 0 []) (parsePhaseCode (T.pack p) (T.pack s))
        assertBool "10 after 9" (code "10" "1" > code "9" "1")
        assertBool "2.10 after 2.9" (code "1" "2.10" > code "1" "2.9")
        assertBool "not a number" (isLeft (parsePhaseCode (T.pack "one") (T.pack "1")))
        assertBool "zero" (isLeft (parsePhaseCode (T.pack "0") (T.pack "1")))
        assertBool "bad subphase" (isLeft (parsePhaseCode (T.pack "1") (T.pack "1..2")))
        fmap fst (phasesOf [entry "b" 10 [1] [], entry "a" 9 [1] [], entry "c" 2 [1] []]) @?= [2, 9, 10]
    , testCase "a well-formed plan has no problems" $
        planProblems [entry "setup" 1 [1] [], entry "parse" 1 [2] ["setup"], entry "report" 2 [1] ["parse", "setup"]] @?= []
    , testCase "validate complete plans at the supported boundaries" $ do
        let
          chain n = [entry (show i) 1 [i] [show (i - 1) | i > 1] | i <- [1 .. n]]
          joined n = chain n <> [entry "join" 2 [1] (fmap show [1 .. n])]
        fmap (planProblems . chain) [6, 42, 60] @?= [[], [], []]
        assertBool "overflow" (not (L.null (planProblems (chain 61))))
        planProblems (joined 20) @?= []
        assertBool "fan-in" (not (L.null (planProblems (joined 21))))
    , testCase "an empty plan is refused" $
        assertBool "empty" (not (L.null (planProblems [])))
    , testCase "duplicate identifiers are refused" $
        assertBool "duplicate" (L.any (T.isInfixOf (T.pack "share the identifier a")) (planProblems [entry "a" 1 [1] [], entry "a" 1 [2] []]))
    , testCase "a missing, self or later-phase prerequisite is refused" $ do
        let
          problems = planProblems [entry "a" 1 [1] ["ghost"], entry "b" 1 [2] ["b"], entry "c" 1 [3] ["d"], entry "d" 2 [1] []]
        assertBool "missing" (L.any (T.isInfixOf (T.pack "not in this plan")) problems)
        assertBool "self" (L.any (T.isInfixOf (T.pack "cannot depend on itself")) problems)
        assertBool "later phase" (L.any (T.isInfixOf (T.pack "in a later phase")) problems)
    , testCase "a cycle is refused and named" $ do
        let
          problems = planProblems [entry "a" 1 [1] ["c"], entry "b" 1 [2] ["a"], entry "c" 1 [3] ["b"]]
        assertBool (show problems) (L.any (T.isInfixOf (T.pack "form a cycle")) problems)
    , testCase "blank text and missing acceptance are refused" $ do
        let
          blank = (entry "a" 1 [1] []) {entryAcceptance = T.pack "  ", entryDescription = T.empty}
          problems = planProblems [blank]
        assertBool "acceptance" (L.any (T.isInfixOf (T.pack "no acceptance requirements")) problems)
        assertBool "description" (L.any (T.isInfixOf (T.pack "no description")) problems)
    , testProperty "plans whose prerequisites point backwards are well formed, in any order" $
        QC.forAll genPlan $
          \plan -> planProblems plan QC.=== []
    , testProperty "a prerequisite back to a later entry of the same phase makes a cycle" $
        QC.forAll genPlan $ \plan ->
          let
            ordered = sortedEntries plan
            withDeps = [e | e <- ordered, not (L.null (entryDependencies e))]
          in
            case [(e, d) | e <- withDeps, d <- L.take 1 (entryDependencies e)] of
              [] -> QC.discard
              (e, d) : _ ->
                let
                  target = dependsOn d
                  looped = [if entryKey x == target then x {entryDependencies = entryDependencies x <> [PlanDependency (entryKey e) Technical], entryPhase = entryPhase e} else x | x <- plan]
                in
                  QC.counterexample (show (planProblems looped)) (L.any (T.isInfixOf (T.pack "cycle")) (planProblems looped))
    , testCase "a plan document reads back to the same entries" $ do
        let
          plan = [entry "setup" 1 [1] [], entry "parse" 1 [2, 1] ["setup"]]
        fmap (fmap entryKey) (planEntries (PlanDocument Nothing (fmap entryDocument plan))) @?= Right (fmap entryKey plan)
        fmap (fmap entryPhase) (planEntries (PlanDocument Nothing (fmap entryDocument plan))) @?= Right (fmap entryPhase plan)
    , testCase "new entries are added, unchanged ones kept" $ do
        let
          setup = entry "setup" 1 [1] []
          parse = entry "parse" 1 [2] ["setup"]
          linked = Map.fromList [(key "setup", factsOf 1 Done True setup [])]
          result = reconcile linked [setup, parse]
        reconciledRefusals result @?= []
        fmap describe (reconciledChanges result) @?= ["retained setup", "added parse"]
    , testCase "an unstarted queued unit may change; a started one may not" $ do
        let
          setup = entry "setup" 1 [1] []
          changed = setup {entryTitle = T.pack "Set up the project"}
          waiting = reconcile (Map.fromList [(key "setup", factsOf 1 Backlog False setup [])]) [changed]
          started = reconcile (Map.fromList [(key "setup", factsOf 1 InProgress True setup [])]) [changed]
        reconciledRefusals waiting @?= []
        fmap describe (reconciledChanges waiting) @?= ["amended setup"]
        assertBool "started refused" (not (L.null (reconciledRefusals started)))
    , testCase "a changed prerequisite among the plan's units is a change" $ do
        let
          setup = entry "setup" 1 [1] []
          parse = entry "parse" 1 [2] []
          linked = Map.fromList [(key "setup", factsOf 1 Ready False setup []), (key "parse", factsOf 2 Ready False parse [])]
          result = reconcile linked [setup, parse {entryDependencies = [PlanDependency (key "setup") Technical]}]
        fmap describe (reconciledChanges result) @?= ["retained setup", "amended parse"]
    , testCase "a person's prerequisite outside the plan is not the plan's to change" $ do
        let
          setup = entry "setup" 1 [1] []
          linked = Map.fromList [(key "setup", factsOf 1 Ready False setup [(unit 99, Technical)])]
        fmap describe (reconciledChanges (reconcile linked [setup])) @?= ["retained setup"]
    , testCase "leaving out a queued unit is refused" $ do
        let
          setup = entry "setup" 1 [1] []
          parse = entry "parse" 1 [2] []
          result = reconcile (Map.fromList [(key "setup", factsOf 1 Backlog False setup [])]) [parse]
        assertBool "dropped" (L.any (T.isInfixOf (T.pack "does not remove queued work")) (reconciledRefusals result))
    , testCase "conversation paths stay inside the repository" $ do
        viewPath (T.pack "/workspace/src/main.c") @?= Right (T.pack "src/main.c")
        viewPath (T.pack "./src//x.c") @?= Right (T.pack "src/x.c")
        viewPath (T.pack ".") @?= Right T.empty
        assertBool "parent" (isLeft (viewPath (T.pack "src/../../etc/passwd")))
        assertBool "plain" (isRight (viewPath (T.pack "README.md")))
    ]
 where
  describe change =
    case change of
      Added e -> "added " <> T.unpack (entryKeyText (entryKey e))
      Retained e _ -> "retained " <> T.unpack (entryKeyText (entryKey e))
      Amended e _ -> "amended " <> T.unpack (entryKeyText (entryKey e))
