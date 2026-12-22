module Lockstep.RoutingTest
  ( tests
  ) where

import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (isJust, isNothing, listToMaybe)
import Data.Text qualified as T
import Data.Time qualified as Time
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

import Lockstep.Capacity (configurationProblems, effectiveRoles)
import Lockstep.Components.Engineering (roleModelRows)
import Lockstep.Data.Engineer qualified as Engineer
import Lockstep.Data.Engineering qualified as E
import Lockstep.Data.Schedule qualified as S
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Engineering (Effort (..), Model, Role (..), parseModel)
import Lockstep.Kernel.Identity (ProjectId (..), ProviderAccountId (..), WorkspaceId (..), parseIdentity)
import Lockstep.Kernel.Provider (AuthKind (..), Options (..), Provider (..), Verbosity (..), authSupported, noOptions, optionsProblem)

{- | Three connected accounts (the main Claude account, a second Claude
account and a Codex account), an account id no record has, and the models
the tests choose.
-}
data Fixture
  = Fixture
  { mainId :: ProviderAccountId
  , secondId :: ProviderAccountId
  , codexId :: ProviderAccountId
  , goneId :: ProviderAccountId
  , meteredId :: ProviderAccountId
  , workspace :: WorkspaceId
  , project :: ProjectId
  , opus :: Model
  , sonnet :: Model
  , astra :: Model
  , older :: Model
  }

fixture :: Maybe Fixture
fixture = do
  main <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e11")
  second <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e12")
  codex <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e13")
  gone <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e14")
  space <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e15")
  owned <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e16")
  metered <- parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e17")
  Fixture main second codex gone metered space owned
    <$> parseModel (T.pack "opus")
    <*> parseModel (T.pack "sonnet")
    <*> parseModel (T.pack "gpt-6.3-astra")
    <*> parseModel (T.pack "gpt-5.5")

withFixture :: (Fixture -> Assertion) -> Assertion
withFixture check =
  maybe (assertFailure "the fixed ids or models do not parse") check fixture

accounts :: Fixture -> [DB.Entity S.ProviderAccount]
accounts f =
  [ account (mainId f) S.mainAccountName ClaudeCode Subscription
  , account (secondId f) (T.pack "second") ClaudeCode Subscription
  , account (codexId f) (T.pack "codex") Codex Subscription
  , account (meteredId f) (T.pack "console") ClaudeCode Metered
  ]
 where
  epoch = Time.UTCTime (Time.fromGregorian 2026 12 1) 0
  account key name provider auth =
    DB.Entity key epoch epoch (S.newAccount name name provider auth epoch)

installation :: Fixture -> [S.RoleOverride] -> E.ProviderSetting
installation f roles =
  E.ProviderSetting
    { E.settingWorkspaceId = workspace f
    , E.settingModel = opus f
    , E.settingEffort = Just EffortHigh
    , E.settingAttempts = 3
    , E.settingSupersessions = 2
    , E.settingUnreadable = 2
    , E.settingTokens = 1000000
    , E.settingRoles = if L.null roles then Nothing else Just roles
    }

override :: Role -> S.RoleOverride
override role =
  S.RoleOverride role Nothing Nothing Nothing Nothing Nothing

-- | The activity's effective configuration for an Engineer with these overrides (or for the installation).
configFor :: Fixture -> [S.RoleOverride] -> Maybe [S.RoleOverride] -> Role -> Maybe S.RoleConfig
configFor f roles own role =
  L.find ((== role) . S.configRole) (effectiveRoles (installation f roles) (accounts f) (fmap engineer own) (mainId f))
 where
  engineer overrides = (Engineer.newEngineer (project f) 0) {Engineer.engineerOverrides = Just overrides}

contains :: String -> Maybe T.Text -> Bool
contains needle =
  maybe False (T.isInfixOf (T.pack needle))

tests :: TestTree
tests =
  testGroup
    "R5: provider routing and effective configuration"
    [ testCase "with nothing chosen, every activity is the installation default's model and effort on the main account" $
        withFixture $ \f -> do
          let
            configs = effectiveRoles (installation f []) (accounts f) Nothing (mainId f)
          fmap S.configRole configs @?= [Conversation, Planner, Implementer, Reviewer, Bard]
          fmap S.configAccount configs @?= fmap (const (mainId f)) configs
          fmap S.configModel configs @?= fmap (const (opus f)) configs
          fmap S.configEffort configs @?= fmap (const (Just EffortHigh)) configs
          fmap S.configOptions configs @?= fmap (const Nothing) configs
          fmap S.configFallback configs @?= fmap (const Nothing) configs
          for_ configs $ \c -> assertBool "installation account" (contains "Account from Installation default" (S.configOrigin c))
    , testCase "one Engineer account overrides installation activities while deliberate activity choices win" $
        withFixture $ \f -> do
          let
            route role account = (override role) {S.overrideAccount = Just account}
            own = (Engineer.newEngineer (project f) 0) {Engineer.engineerDefaults = Just [route Planner (codexId f)], Engineer.engineerOverrides = Just [route Reviewer (secondId f)]}
            configs = effectiveRoles (installation f [route Implementer (mainId f)]) (accounts f) (Just own) (mainId f)
          for_ configs $ \c -> S.configAccount c @?= (if S.configRole c == Reviewer then secondId f else codexId f)
    , testCase "planning routed to a Codex account is given Codex's own default model and says why; the other activities stay" $
        withFixture $ \f -> do
          let
            roles = [(override Planner) {S.overrideAccount = Just (codexId f)}]
            planning = configFor f roles Nothing Planner
            implementation = configFor f roles Nothing Implementer
          fmap S.configAccount planning @?= Just (codexId f)
          fmap S.configModel planning @?= Just (astra f)
          let
            origin = planning >>= S.configOrigin
          assertBool "the origin names the installation's planning choice" (contains "Installation default for planning" origin)
          assertBool "the origin says the inherited model was replaced" (contains "is not offered by" origin && contains "gpt-6.3-astra" origin)
          fmap S.configAccount implementation @?= Just (mainId f)
          fmap S.configModel implementation @?= Just (opus f)
    , testCase "a run's evidence names each activity's model as the run fixed it: Codex's for planning routed there, never the installation's one model" $
        withFixture $ \f -> do
          let
            roles = [(override Planner) {S.overrideAccount = Just (codexId f)}]
            fixed = traverse (configFor f roles Nothing) [Planner, Implementer]
          roleModelRows fixed (opus f) Nothing @?= [(T.pack "Planner model", T.pack "gpt-6.3-astra \183 effort high"), (T.pack "Implementer model", T.pack "opus \183 effort high")]
          roleModelRows Nothing (opus f) (Just EffortHigh) @?= [(T.pack "Model", T.pack "opus \183 effort high")]
    , testCase "an Engineer's override wins part by part; what it leaves out (account, options, guidance, fallback) is inherited" $
        withFixture $ \f -> do
          let
            roles =
              [ (override Implementer)
                  { S.overrideAccount = Just (secondId f)
                  , S.overrideOptions = Just noOptions {optionCompactTokens = Just 150000, optionGuidance = T.pack "Keep changes small."}
                  , S.overrideFallback = Just (S.FallbackTo (mainId f))
                  }
              ]
            own =
              [ (override Implementer)
                  { S.overrideModel = Just (sonnet f)
                  , S.overrideOptions = Just noOptions {optionContextTokens = Just 400000}
                  }
              ]
            implementation = configFor f roles (Just own) Implementer
            review = configFor f roles (Just own) Reviewer
          fmap S.configAccount implementation @?= Just (secondId f)
          fmap S.configModel implementation @?= Just (sonnet f)
          fmap S.configEffort implementation @?= Just (Just EffortHigh)
          fmap S.configOptions implementation
            @?= Just (Just (Options (Just 400000) (Just 150000) Nothing Nothing (T.pack "Keep changes small.")))
          fmap S.configFallback implementation @?= Just (Just (mainId f))
          for_ ["Account from Installation default for", "Model from This project's setting", "Context from This project's setting", "Compaction from Installation default for", "Fallback from Installation default for"] $ \part -> assertBool part (contains part (implementation >>= S.configOrigin))
          fmap S.configAccount review @?= Just (mainId f)
          assertBool "installation model" (contains "Model from Installation default" (review >>= S.configOrigin))
    , testCase "effort alone leaves model and account origins intact and incompatible inherited output is explained" $
        withFixture $ \f -> do
          let
            effortOnly = (override Planner) {S.overrideEffort = Just EffortHigh}
            origin = configFor f [] (Just [effortOnly]) Planner >>= S.configOrigin
            output = (override Planner) {S.overrideOptions = Just noOptions {optionOutputTokens = Just 8000}}
            routed = (override Planner) {S.overrideAccount = Just (codexId f)}
            inherited = configFor f [output] (Just [routed]) Planner
          for_ ["Account from Installation default", "Model from Installation default", "Effort from This project's setting"] $ \part -> assertBool part (contains part origin)
          fmap S.configOptions inherited @?= Just Nothing
          assertBool "the omission is visible" (contains "output limit omitted" (inherited >>= S.configOrigin))
          for_ (configFor f [] (Just [output {S.overrideAccount = Just (codexId f)}]) Planner) $ \c ->
            assertBool "explicit unsupported output rejected" (not (L.null (configurationProblems (accounts f) c)))
    , testCase "a configuration whose account is gone, or whose provider lacks its model or option, is a problem before it is sent" $
        withFixture $ \f -> do
          let
            roles =
              [ (override Reviewer) {S.overrideAccount = Just (goneId f)}
              , (override Planner) {S.overrideAccount = Just (codexId f)}
              , (override Bard) {S.overrideOptions = Just noOptions {optionVerbosity = Just VerbosityLow}}
              ]
            problems role = maybe [] (configurationProblems (accounts f)) (configFor f roles Nothing role)
          problems Reviewer @?= [T.pack "Independent review: its account no longer exists."]
          problems Planner @?= []
          let
            codexOpus = (\c -> configurationProblems (accounts f) c {S.configModel = opus f}) <$> configFor f roles Nothing Planner
          fmap L.length codexOpus @?= Just 1
          assertBool "the Codex problem names the model" (contains "does not offer the model opus" (codexOpus >>= listToMaybe))
          let
            bard = problems Bard
          L.length bard @?= 1
          assertBool "Claude Code has no verbosity" (contains "Unavailable" (listToMaybe bard))
          problems Implementer @?= []
    , testCase "options a CLI lacks, or values outside what it takes, are refused rather than imitated" $
        withFixture $ \f -> do
          assertBool "Codex has no output limit" (contains "Unavailable" (optionsProblem Codex (astra f) noOptions {optionOutputTokens = Just 8000}))
          assertBool "Claude Code has no verbosity" (isJust (optionsProblem ClaudeCode (opus f) noOptions {optionVerbosity = Just VerbosityHigh}))
          optionsProblem ClaudeCode (opus f) noOptions {optionContextTokens = Just 10000}
            @?= Just (T.pack "Context window limit must be between 50000 and 1000000 tokens.")
          optionsProblem ClaudeCode (opus f) noOptions {optionCompactTokens = Just 200000, optionOutputTokens = Just 32000} @?= Nothing
          assertBool "gpt-5.5's window is at most 272000" (isJust (optionsProblem Codex (older f) noOptions {optionContextTokens = Just 300000}))
          assertBool "gpt-6.3-astra's window may be 300000" (isNothing (optionsProblem Codex (astra f) noOptions {optionContextTokens = Just 300000}))
          assertBool "guidance is bounded" (isJust (optionsProblem ClaudeCode (opus f) noOptions {optionGuidance = T.replicate 4001 (T.pack "a")}))
    , testCase "R5 review B3: a model chosen with its account (or more specifically) is kept and refused if the provider lacks it; only an inherited one is substituted, and disclosed" $
        withFixture $ \f -> do
          let
            problems roles own role = maybe [] (configurationProblems (accounts f)) (configFor f roles own role)
            -- The installation routes planning to Codex and, at the same level, explicitly chooses opus for it.
            sameLevel = [(override Planner) {S.overrideAccount = Just (codexId f), S.overrideModel = Just (opus f)}]
          fmap S.configModel (configFor f sameLevel Nothing Planner) @?= Just (opus f)
          assertBool "an explicit incompatible model is refused, never replaced" (L.any (T.isInfixOf (T.pack "does not offer the model opus")) (problems sameLevel Nothing Planner))
          -- The Engineer chooses opus for planning that the installation routed to Codex: more specific, so explicit too.
          let
            routed = [(override Planner) {S.overrideAccount = Just (codexId f)}]
            ownModel = Just [(override Planner) {S.overrideModel = Just (opus f)}]
          fmap S.configModel (configFor f routed ownModel Planner) @?= Just (opus f)
          assertBool "a more specific explicit model is refused at save and claim" (not (L.null (problems routed ownModel Planner)))
          -- The Engineer routes planning to Codex itself, inheriting the installation's opus: substituted, disclosed, valid.
          let
            ownAccount = Just [(override Planner) {S.overrideAccount = Just (codexId f)}]
            substituted = configFor f [] ownAccount Planner
          fmap S.configModel substituted @?= Just (astra f)
          assertBool "the origin keeps the level and discloses the substitution" (contains "This project's setting" (substituted >>= S.configOrigin) && contains "the inherited model is not offered by" (substituted >>= S.configOrigin))
          problems [] ownAccount Planner @?= []
    , testCase "R5 review B3: an explicit Off overrides an inherited fallback; blank inherits it" $
        withFixture $ \f -> do
          let
            roles = [(override Implementer) {S.overrideFallback = Just (S.FallbackTo (secondId f))}]
          fmap S.configFallback (configFor f roles Nothing Implementer) @?= Just (Just (secondId f))
          fmap S.configFallback (configFor f roles (Just [override Implementer]) Implementer) @?= Just (Just (secondId f))
          fmap S.configFallback (configFor f roles (Just [(override Implementer) {S.overrideFallback = Just S.FallbackOff}]) Implementer) @?= Just Nothing
          fmap S.configFallback (configFor f [(override Implementer) {S.overrideFallback = Just S.FallbackOff}] Nothing Implementer) @?= Just Nothing
    , testCase "R5 review B3: a fallback that is metered, another provider's, the account itself or gone is a problem at save and claim" $
        withFixture $ \f -> do
          let
            withFallback other = [(override Implementer) {S.overrideFallback = Just (S.FallbackTo other)}]
            problems other = maybe [] (configurationProblems (accounts f)) (configFor f (withFallback other) Nothing Implementer)
          problems (secondId f) @?= []
          assertBool "metered" (L.any (T.isInfixOf (T.pack "is metered")) (problems (meteredId f)))
          assertBool "another provider" (L.any (T.isInfixOf (T.pack "is a Codex account")) (problems (codexId f)))
          assertBool "itself" (L.any (T.isInfixOf (T.pack "another account than its own")) (problems (mainId f)))
          assertBool "gone" (L.any (T.isInfixOf (T.pack "fallback account no longer exists")) (problems (goneId f)))
    , testCase "metered use only where the CLI bounds one invocation's spending and reports its cost" $ do
        authSupported ClaudeCode Subscription @?= Right ()
        authSupported Codex Subscription @?= Right ()
        authSupported ClaudeCode Metered @?= Right ()
        case authSupported Codex Metered of
          Left why -> assertBool "the refusal says why" (T.isInfixOf (T.pack "Metered Codex is not supported") why)
          Right () -> assertFailure "metered Codex was accepted"
    ]
