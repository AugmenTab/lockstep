module Lockstep.Kernel.ScheduleTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Test.QuickCheck qualified as QC
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))
import Test.Tasty.QuickCheck (testProperty)

import Lockstep.Kernel.Identity (ProjectId (..), RunId (..), WorkUnitId (..), uuidFromWords)
import Lockstep.Kernel.Schedule
  ( Allocation (..)
  , Candidate (..)
  , Decision (..)
  , Gate (..)
  , HostSize (..)
  , Intent (..)
  , Limits (..)
  , ProviderState (..)
  , ProviderWait (..)
  , Waiting (..)
  , Work (..)
  , addAllocation
  , admits
  , cooldownAfter
  , defaultLimits
  , fitsWithin
  , limitsProblem
  , providerAdmits
  , rateLimited
  , reservedForVerifiers
  , schedule
  , signInRequired
  )

project :: Word64 -> ProjectId
project =
  ProjectId . uuidFromWords 0

start :: Work
start =
  StartUnit (WorkUnitId (uuidFromWords 1 1))

continue :: Work
continue =
  ContinueRun (RunId (uuidFromWords 2 1))

vm :: Allocation
vm =
  Allocation 2 2048 16

limits :: Limits
limits =
  defaultLimits vm

-- | A running Engineer with work to start.
eager :: Word64 -> Candidate
eager n =
  Candidate (project n) Running False (Just start) vm

decisions :: Limits -> Gate -> [Candidate] -> [Decision]
decisions l gate =
  fmap snd . schedule l gate

genCandidates :: QC.Gen [Candidate]
genCandidates = do
  count <- QC.chooseInt (0, 6)
  traverse genCandidate (L.take count [1 ..])
 where
  genCandidate n =
    Candidate (project n)
      <$> QC.elements [minBound .. maxBound]
      <*> QC.arbitrary
      <*> QC.elements [Nothing, Just start, Just continue]
      <*> (Allocation <$> QC.chooseInt (1, 4) <*> QC.elements [1024, 2048, 4096] <*> QC.chooseInt (8, 32))

-- | No Engineer holds a writer yet: what is dispatched is all that is reserved.
genIdle :: QC.Gen [Candidate]
genIdle =
  fmap (\c -> c {candidateWriting = False}) <$> genCandidates

tests :: TestTree
tests =
  testGroup
    "Lockstep.Kernel.Schedule"
    [ testCase "two Engineers are dispatched; the third waits for a place, and those below it wait behind it" $
        decisions limits Open (fmap eager [1, 2, 3, 4])
          @?= [Dispatch start, Dispatch start, Wait (NoSlot 2), Wait (BehindHigherPriority (project 3))]
    , testCase "an Engineer too big for the budget is not overtaken by a smaller one below it" $
        decisions limits Open [(eager 1) {candidateAllocation = Allocation 6 2048 16}, eager 2]
          @?= [Wait (NoCapacity (Allocation 2 0 0)), Wait (BehindHigherPriority (project 1))]
    , testCase "an Engineer with nothing to do holds nothing up" $
        decisions limits Open [(eager 1) {candidateWork = Nothing}, eager 2, eager 3]
          @?= [Wait NoEligibleWork, Dispatch start, Dispatch start]
    , testCase "an idle Engineer takes no new work, but a run its person answered goes on" $ do
        decisions limits Open [(eager 1) {candidateIntent = Idle}] @?= [Wait NotAuthorized]
        decisions limits Open [(eager 1) {candidateIntent = Idle, candidateWork = Just continue}] @?= [Dispatch continue]
    , testCase "a paused Engineer neither starts nor continues" $
        decisions limits Open [(eager 1) {candidateIntent = Paused, candidateWork = Just w} | w <- [start, continue]]
          @?= [Wait PausedByPerson, Wait PausedByPerson]
    , testCase "a closed gate dispatches nothing" $
        for_ [AllPaused, Draining, ProviderUncertain] $ \gate ->
          assertBool "nothing is dispatched" (L.all isWaiting (decisions limits gate [eager 1, (eager 2) {candidateWork = Just continue}]))
    , testProperty "what is dispatched fits the budget and the Engineers allowed at once, the verifiers reserved" . QC.forAll genIdle $ \candidates ->
        let
          chosen = [candidateAllocation c | (c, Dispatch _) <- L.zip candidates (decisions limits Open candidates)]
          reserved = L.foldl' addAllocation (reservedForVerifiers limits) chosen
        in
          L.length chosen <= limitEngineers limits && fitsWithin (limitBudget limits) reserved
    , testProperty "a project with a writer is never dispatched again" . QC.forAll genCandidates $ \candidates ->
        L.and [isWaiting d | (c, d) <- L.zip candidates (decisions limits Open candidates), candidateWriting c]
    , testProperty "the claim's own check admits whatever the schedule dispatches first" . QC.forAll genIdle $ \candidates ->
        case [candidateAllocation c | (c, Dispatch _) <- L.zip candidates (decisions limits Open candidates)] of
          own : _ -> isNothing (admits limits [] own)
          [] -> True
    , testCase "the claim's check counts every writer" $ do
        assertBool "a second fits" (isNothing (admits limits [vm] vm))
        admits limits [vm, vm] vm @?= Just (NoSlot 2)
        admits limits {limitEngineers = 3} [vm, vm] vm @?= Just (NoCapacity (Allocation 2 2048 0))
    , testCase "limits the computer cannot give, or that hold no Engineer, are refused" $ do
        let
          host = HostSize 10 32768 500
        assertBool "the defaults fit" (isNothing (limitsProblem (Just host) vm limits))
        assertBool "too little for one Engineer" (isJust (limitsProblem Nothing vm limits {limitBudget = Allocation 3 6144 96}))
        assertBool "too much for the computer" (isJust (limitsProblem (Just (HostSize 6 32768 500)) vm limits))
        assertBool "three verifiers" (isJust (limitsProblem Nothing vm limits {limitVerifiers = 3}))
    , testCase "the provider's concurrency and cooldown" $ do
        let
          at = Time.UTCTime (Time.fromGregorian 2026 1 1)
          state = ProviderState {providerConcurrency = 2, providerRunning = 1, providerCooldownUntil = Nothing, providerSignInNeeded = False}
        providerAdmits (at 0) state {providerSignInNeeded = True} @?= Left ProviderSignedOut
        providerAdmits (at 0) state @?= Right ()
        providerAdmits (at 0) state {providerRunning = 2} @?= Left (ProviderBusy 2)
        providerAdmits (at 0) state {providerCooldownUntil = Just (at 60)} @?= Left (ProviderCoolingDown (at 60))
        providerAdmits (at 60) state {providerCooldownUntil = Just (at 60)} @?= Right ()
        fmap (`cooldownAfter` at 0) [1, 2, 3, 9] @?= fmap at [300, 900, 3600, 3600]
    , testCase "a limit of the account is told from a failure of the work" $ do
        fmap (rateLimited . T.pack) ["You have hit your usage limit.", "HTTP 429 Too Many Requests", "API is Overloaded"] @?= [True, True, True]
        fmap (rateLimited . T.pack) ["You are not signed in.", "the token allowance"] @?= [False, False]
        fmap (signInRequired . T.pack) ["Failed to authenticate. API Error: 401 OAuth access token has expired.", "Not logged in \183 Please run /login"] @?= [True, True]
        fmap (signInRequired . T.pack) ["The provider exited with status 1; nothing it said is used. Check the provider's sign-in in Settings.", "HTTP 429"] @?= [False, False]
    ]

isWaiting :: Decision -> Bool
isWaiting decision =
  case decision of
    Dispatch _ -> False
    Wait _ -> True
