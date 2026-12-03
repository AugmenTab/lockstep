{-# LANGUAGE OverloadedStrings #-}

{- | Phase 6 Update 3, R-U2-8: the one finite rule for where a person's cancel
of a live fix stands. A hand-over that never started settles as canceled
(nothing ran); an uncertain outcome waits for the person and is never assumed
away; a newer hand-over settles the older cancel as not canceled; a settled
cancel settles nothing more; nothing is decided by time.
-}
module Lockstep.Kernel.CancellationTest
  ( tests
  ) where

import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

import Lockstep.Kernel.Cancellation (CancelDisposition (..), CancelFacts (..), FixStart (..), cancelDisposition, dispositionCode, settles)
import Lockstep.Kernel.Transaction (Stage (..), TxState (..))

facts :: FixStart -> CancelFacts
facts start =
  CancelFacts {factSettled = False, factSuperseded = False, factStart = start, factUncertain = False}

tests :: TestTree
tests =
  testGroup
    "R-U2-8 the cancel disposition rule"
    [ testCase "a hand-over that never started settles canceled: its fix never started" $ do
        cancelDisposition (facts NotStarted) @?= CancelNeverStarted
        settles CancelNeverStarted @?= Just ("canceled", "its fix never started")
    , testCase "a running or halted fix waits for its safe point; a stopped one settles canceled" $ do
        cancelDisposition (facts (StartedAs (Running StageBasis))) @?= CancelWaitsForSafePoint
        cancelDisposition (facts (StartedAs (Halted StageDiscovery "no-helper"))) @?= CancelWaitsForSafePoint
        cancelDisposition (facts (StartedAs (Stopped "person-stop"))) @?= CancelAfterStop
        settles CancelAfterStop @?= Just ("canceled", "its fix stopped first")
        settles CancelWaitsForSafePoint @?= Nothing
    , testCase "an uncertain outcome waits for the person and is never settled by the rule (R-U2-1 kept)" $ do
        cancelDisposition (facts (StartedAs (Halted StageDiscovery "ancestor-rejected"))) {factUncertain = True} @?= CancelWaitsForPerson
        settles CancelWaitsForPerson @?= Nothing
    , testCase "accepted or Done first: not canceled; the person decides" $ do
        cancelDisposition (facts (StartedAs Accepted)) @?= CancelAfterAccepted
        cancelDisposition (facts (StartedAs Done)) @?= CancelAfterDone
        fmap fst (settles CancelAfterAccepted) @?= Just "not-canceled"
        fmap fst (settles CancelAfterDone) @?= Just "not-canceled"
    , testCase "a newer hand-over supersedes the cancel, even one that never started (R-U2-3 kept)" $ do
        cancelDisposition (facts NotStarted) {factSuperseded = True} @?= CancelSuperseded
        cancelDisposition (facts (StartedAs (Running StageBasis))) {factSuperseded = True} @?= CancelSuperseded
        fmap fst (settles CancelSuperseded) @?= Just "not-canceled"
    , testCase "a settled cancel settles nothing more, whatever its fix does now" $
        traverse_
          (\s -> cancelDisposition (facts s) {factSettled = True, factSuperseded = True} @?= CancelAlreadySettled)
          [NotStarted, StartedAs (Running StageBasis), StartedAs Accepted]
    , testCase "every disposition has its own code" $
        fmap dispositionCode [minBound .. maxBound]
          @?= ["already-settled", "superseded", "never-started", "stopped", "accepted", "done", "waiting-for-you", "stopping"]
    ]
