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
  , Allowance (..)
  , AllowanceWait (..)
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
  , claimAdmits
  , cooldownAfter
  , defaultLimits
  , fitsWithin
  , largerAllocation
  , limitsProblem
  , noAllocation
  , providerAdmits
  , rateLimited
  , reserveAllowance
  , reservedForVerifiers
  , schedule
  , shortfall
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
  Candidate (project n) Running False (Just start) vm noAllocation

-- | A running Engineer whose run works, holding its development VM.
working :: Word64 -> Candidate
working n =
  (eager n) {candidateWriting = True, candidateWork = Nothing, candidateHeld = vm}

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
      <*> genAllocation
      <*> QC.elements [noAllocation, vm]
  genAllocation = Allocation <$> QC.chooseInt (1, 4) <*> QC.elements [1024, 2048, 4096] <*> QC.chooseInt (8, 32)

-- | No Engineer holds a writer or a VM yet: what is dispatched is all that is reserved.
genIdle :: QC.Gen [Candidate]
genIdle =
  fmap (\c -> c {candidateWriting = False, candidateHeld = noAllocation}) <$> genCandidates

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
    , testProperty "what is held (VMs not yet confirmed stopped included) and what is dispatched fit the budget together" . QC.forAll genCandidates $ \candidates ->
        let
          held = L.foldl' addAllocation (reservedForVerifiers limits) (fmap candidateHeld candidates)
          growth c = shortfall (candidateHeld c) (largerAllocation (candidateHeld c) (candidateAllocation c))
          total = L.foldl' addAllocation held [growth c | (c, Dispatch _) <- L.zip candidates (decisions limits Open candidates)]
        in
          not (fitsWithin (limitBudget limits) held) || fitsWithin (limitBudget limits) total
    , testProperty "the claim decides exactly as the schedule: what it dispatches is admitted, nothing else" . QC.forAll genCandidates $ \candidates ->
        L.and
          [ isNothing (claimAdmits limits Open candidates (candidateProject c) w) == (d == Dispatch w)
          | (c, d) <- L.zip candidates (decisions limits Open candidates)
          , Just w <- [candidateWork c]
          ]
    , testCase "the claim counts every writer and every VM still held" $ do
        claimAdmits limits Open [working 1, eager 2] (project 2) start @?= Nothing
        claimAdmits limits Open [working 1, working 2, eager 3] (project 3) start @?= Just (NoSlot 2)
        claimAdmits limits {limitEngineers = 3} Open [working 1, working 2, eager 3] (project 3) start @?= Just (NoCapacity (Allocation 2 2048 0))
        -- A VM stopping but not yet confirmed stopped still holds what it was started with.
        claimAdmits limits Open [(eager 1) {candidateWork = Nothing, candidateHeld = vm}, working 2, eager 3] (project 3) start @?= Just (NoCapacity (Allocation 2 2048 0))
        -- Its own VM, held at another size, is counted once: only the growth is added.
        claimAdmits limits Open [working 1, (eager 2) {candidateHeld = vm, candidateAllocation = Allocation 1 1024 8}] (project 2) start @?= Nothing
    , testCase "a claim made while a higher-priority Engineer waits for capacity is refused; one for other work is refused" $ do
        let
          big = (eager 1) {candidateAllocation = Allocation 6 2048 16}
        claimAdmits limits Open [big, eager 2] (project 2) start @?= Just (BehindHigherPriority (project 1))
        assertBool "other work than the Engineer's next" (isJust (claimAdmits limits Open [eager 1] (project 1) continue))
        claimAdmits limits Open [(eager 1) {candidateIntent = Paused}] (project 1) start @?= Just PausedByPerson
        claimAdmits limits ProviderUncertain [eager 1] (project 1) start @?= Just (GateClosed ProviderUncertain)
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
          state = ProviderState {providerConcurrency = 2, providerRunning = 1, providerCooldownUntil = Nothing, providerSignInNeeded = False, providerHeld = False, providerUncertain = False}
        providerAdmits (at 0) state {providerUncertain = True} @?= Left ProviderUnsettled
        providerAdmits (at 0) state {providerHeld = True} @?= Left ProviderHeld
        providerAdmits (at 0) state {providerSignInNeeded = True} @?= Left ProviderSignedOut
        providerAdmits (at 0) state @?= Right ()
        providerAdmits (at 0) state {providerRunning = 2} @?= Left (ProviderBusy 2)
        providerAdmits (at 0) state {providerCooldownUntil = Just (at 60)} @?= Left (ProviderCoolingDown (at 60))
        providerAdmits (at 60) state {providerCooldownUntil = Just (at 60)} @?= Right ()
        fmap (`cooldownAfter` at 0) [1, 2, 3, 9] @?= fmap at [300, 900, 3600, 3600]
    , testCase "an allowance is reserved, never beyond what is neither used nor reserved, and not at all while usage is unknown" $ do
        let
          allowance = Allowance {allowanceTokens = Just 1000, allowanceKnown = 600, allowanceReserved = 300, allowanceUnknown = 0}
        reserveAllowance allowance {allowanceTokens = Nothing} 500 @?= Right 0
        reserveAllowance allowance 500 @?= Right 100
        reserveAllowance allowance 40 @?= Right 40
        reserveAllowance allowance {allowanceReserved = 400} 500 @?= Left AllowanceUsed
        reserveAllowance allowance {allowanceKnown = 1200, allowanceReserved = 0} 500 @?= Left AllowanceUsed
        reserveAllowance allowance {allowanceUnknown = 1} 500 @?= Left AllowanceUnknown
    , testProperty "invocations admitted one after another never reserve more than remains" . QC.forAll ((,) <$> QC.chooseInt (0, 5000) <*> QC.listOf (QC.chooseInt (1, 3000))) $ \(total, asks) ->
        let
          admit reserved ask =
            case reserveAllowance (Allowance (Just total) 0 reserved 0) ask of
              Right r -> reserved + r
              Left _ -> reserved
        in
          L.foldl' admit 0 asks <= max 0 total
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
