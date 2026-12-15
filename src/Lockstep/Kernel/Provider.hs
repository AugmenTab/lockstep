{- | The two providers an Engineer can work through, what each pinned CLI
supports, and the advanced options a person may set for an activity, pure.

Claude Code 2.1.312 and Codex 0.177.4 are the pinned CLIs
(@runtime/provider/Dockerfile@). What either supports is what its own help
and catalog say (docs/reset/r5/providers.md); an option a CLI does not
support is refused, never imitated. Nothing here can widen a role's tools,
pick an account or change its authority: an option is a finite, validated
value the invoker turns into one of the CLI's own settings.
-}
module Lockstep.Kernel.Provider
  ( Provider (..)
  , providerText
  , providerLabel
  , AuthKind (..)
  , authKindText
  , authKindLabel
  , authSupported
  , CodexModel (..)
  , codexModels
  , defaultModelFor
  , modelProblem
  , contextWindowOf
  , effortsOf
  , effortProblem
  , Verbosity (..)
  , verbosityText
  , Options (..)
  , noOptions
  , Option (..)
  , optionLabel
  , optionUnits
  , optionSupported
  , optionNotice
  , optionsProblem
  , mergeOptions
  , guidanceLimit
  , runtimeNameValid
  , Exchange (..)
  , Runtime (..)
  , signInMatches
  , AuthProgress (..)
  , mainRuntime
  ) where

import Control.Applicative ((<|>))
import Data.Char qualified as Char
import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (Show, show)

import Lockstep.Kernel.Engineering (Effort (..), Model, effortText, modelText)

data Provider
  = ClaudeCode
  | Codex
  deriving (Bounded, Enum, Eq, Ord, Show)

providerText :: Provider -> T.Text
providerText provider =
  T.pack $
    case provider of
      ClaudeCode -> "claude-code"
      Codex -> "codex"

providerLabel :: Provider -> T.Text
providerLabel provider =
  T.pack $
    case provider of
      ClaudeCode -> "Claude Code"
      Codex -> "Codex"

{- | How an account pays: a subscription (its own plan's limits; no money is
counted) or, only where a person opted in, metered API use with a spending
limit.
-}
data AuthKind
  = Subscription
  | Metered
  deriving (Bounded, Enum, Eq, Show)

authKindText :: AuthKind -> T.Text
authKindText kind =
  T.pack $
    case kind of
      Subscription -> "subscription"
      Metered -> "metered"

authKindLabel :: AuthKind -> T.Text
authKindLabel kind =
  T.pack $
    case kind of
      Subscription -> "Subscription"
      Metered -> "Metered API (opt-in)"

{- | Whether Lockstep can send work on an account of this kind, or why not.
Metered use is sent only where the CLI itself bounds what one invocation may
spend and reports what it cost: Claude Code's @--max-budget-usd@ and its
result's @total_cost_usd@. Codex reports tokens but no cost and has no
spending bound, so metered Codex is refused (its cost could not be
established before more is spent).
-}
authSupported :: Provider -> AuthKind -> Either T.Text ()
authSupported provider kind =
  case (provider, kind) of
    (_, Subscription) -> Right ()
    (ClaudeCode, Metered) -> Right ()
    (Codex, Metered) ->
      Left (T.pack "Metered Codex is not supported: Codex reports tokens but not what they cost, and cannot bound what one invocation spends, so Lockstep could not keep to a spending limit. Use a ChatGPT subscription account for Codex.")

-- | A model of the pinned Codex catalog: its name, and its context window (default and largest).
data CodexModel
  = CodexModel
  { codexSlug :: T.Text
  , codexWindow :: Int
  , codexMaxWindow :: Int
  }

{- | The models Codex 0.177.4's bundled catalog lists (@codex debug models
--bundled@, the listed ones), in its order. Lockstep gives Codex a catalog
made from the same one ('runtime/provider/Dockerfile'), so a model outside
it is refused here rather than at the provider.
-}
codexModels :: [CodexModel]
codexModels =
  [ CodexModel (T.pack "gpt-6.3-astra") 272000 872000
  , CodexModel (T.pack "gpt-6.2-sol") 500000 872000
  , CodexModel (T.pack "gpt-6.2-astra") 272000 872000
  , CodexModel (T.pack "gpt-6.1-terra") 500000 872000
  , CodexModel (T.pack "gpt-6.1-sol") 500000 872000
  , CodexModel (T.pack "gpt-6-astra") 272000 872000
  , CodexModel (T.pack "gpt-6-sol") 272000 872000
  , CodexModel (T.pack "gpt-6-luna") 272000 872000
  , CodexModel (T.pack "gpt-5.6-sol") 272000 872000
  , CodexModel (T.pack "gpt-5.6-terra") 272000 872000
  , CodexModel (T.pack "gpt-5.6-luna") 272000 872000
  , CodexModel (T.pack "gpt-5.5") 272000 272000
  ]

-- | What a new activity on the provider uses until a person chooses: the CLI's own first choice.
defaultModelFor :: Provider -> T.Text
defaultModelFor provider =
  T.pack $
    case provider of
      ClaudeCode -> "opus"
      Codex -> "gpt-6.3-astra"

{- | Why the model cannot be used with the provider, or Nothing. Claude Code
takes an alias or a model's full name (it says itself whether the account may
use it); Codex only a model of its pinned catalog.
-}
modelProblem :: Provider -> Model -> Maybe T.Text
modelProblem provider model =
  case provider of
    ClaudeCode
      | T.isPrefixOf (T.pack "gpt-") name || T.isPrefixOf (T.pack "codex-") name ->
          Just (T.pack "The model " <> name <> T.pack " is a Codex model; choose a Claude model (such as opus or sonnet) for a Claude Code account.")
      | otherwise -> Nothing
    Codex
      | L.any ((== name) . codexSlug) codexModels -> Nothing
      | otherwise ->
          Just
            ( T.pack "Codex 0.177.4 does not offer the model "
                <> name
                <> T.pack ". Choose one of: "
                <> T.intercalate (T.pack ", ") (fmap codexSlug codexModels)
                <> T.pack "."
            )
 where
  name = modelText model

-- | The model's context window and the largest it may be set to, where the catalog says.
contextWindowOf :: Provider -> Model -> Maybe (Int, Int)
contextWindowOf provider model =
  case provider of
    ClaudeCode -> Nothing
    Codex -> (\m -> (codexWindow m, codexMaxWindow m)) <$> L.find ((== modelText model) . codexSlug) codexModels

{- | The effort levels the CLI takes. Codex's own @ultra@ ("automatic task
delegation") and @persistent@ levels start other agents or keep working past
the request, so they are not offered.
-}
effortsOf :: Provider -> [Effort]
effortsOf provider =
  case provider of
    ClaudeCode -> [minBound .. maxBound]
    Codex -> [EffortLow, EffortMedium, EffortHigh, EffortXHigh, EffortMax]

effortProblem :: Provider -> Effort -> Maybe T.Text
effortProblem provider effort
  | effort `L.elem` effortsOf provider = Nothing
  | otherwise = Just (providerLabel provider <> T.pack " does not take the effort " <> effortText effort <> T.pack ".")

-- | Codex's answer length (its @model_verbosity@).
data Verbosity
  = VerbosityLow
  | VerbosityMedium
  | VerbosityHigh
  deriving (Bounded, Enum, Eq, Show)

verbosityText :: Verbosity -> T.Text
verbosityText verbosity =
  T.pack $
    case verbosity of
      VerbosityLow -> "low"
      VerbosityMedium -> "medium"
      VerbosityHigh -> "high"

{- | An activity's advanced options; each left out is the CLI's own default
(or inherited, where a configuration has a parent).
-}
data Options
  = Options
  { optionContextTokens :: Maybe Int
  -- ^ the context window the model is given, in tokens
  , optionCompactTokens :: Maybe Int
  -- ^ how full the context may get, in tokens, before the CLI compacts it
  , optionOutputTokens :: Maybe Int
  -- ^ the most tokens one answer may have
  , optionVerbosity :: Maybe Verbosity
  , optionGuidance :: T.Text
  -- ^ the person's guidance for the activity, added to its instructions (never above them)
  }
  deriving (Eq, Show)

noOptions :: Options
noOptions =
  Options Nothing Nothing Nothing Nothing T.empty

-- | The options a person can set, each to explain and to refuse where unsupported.
data Option
  = ContextWindow
  | AutoCompact
  | OutputLimit
  | Verbosity
  | Advisor
  deriving (Bounded, Enum, Eq, Show)

optionLabel :: Option -> T.Text
optionLabel option =
  T.pack $
    case option of
      ContextWindow -> "Context window limit"
      AutoCompact -> "Auto-compaction threshold"
      OutputLimit -> "Output token limit"
      Verbosity -> "Answer length (verbosity)"
      Advisor -> "Advisor"

optionUnits :: Option -> T.Text
optionUnits option =
  T.pack $
    case option of
      ContextWindow -> "tokens"
      AutoCompact -> "tokens"
      OutputLimit -> "tokens"
      Verbosity -> "low, medium or high"
      Advisor -> ""

{- | Whether the pinned CLI has the option. The advisor is never offered:
Claude Code 2.1.312's advisor tool is experimental (it is turned off for every
invocation) and Codex 0.177.4 has none; Lockstep does not imitate one with
other agents.
-}
optionSupported :: Provider -> Option -> Bool
optionSupported provider option =
  case (provider, option) of
    (_, Advisor) -> False
    (ClaudeCode, Verbosity) -> False
    (Codex, OutputLimit) -> False
    _ -> True

-- | What the option does with this provider, or why it is unavailable.
optionNotice :: Provider -> Option -> T.Text
optionNotice provider option =
  T.pack $
    case (provider, option) of
      (_, Advisor) -> "Unavailable: Claude Code's advisor is experimental and Codex has none; Lockstep does not imitate one with other agents."
      (ClaudeCode, ContextWindow) -> "Claude Code's CLAUDE_CODE_MAX_CONTEXT_TOKENS: 50,000 to 1,000,000 tokens."
      (Codex, ContextWindow) -> "Codex's model_context_window: 50,000 tokens up to the model's largest window."
      (ClaudeCode, AutoCompact) -> "Claude Code's --autocompact: 100,000 to 1,000,000 tokens."
      (Codex, AutoCompact) -> "Codex's model_auto_compact_token_limit: 20,000 tokens up to the context window."
      (ClaudeCode, OutputLimit) -> "Claude Code's CLAUDE_CODE_MAX_OUTPUT_TOKENS: 4,000 to 128,000 tokens."
      (Codex, OutputLimit) -> "Unavailable: Codex 0.177.4 has no output token limit."
      (Codex, Verbosity) -> "Codex's model_verbosity."
      (ClaudeCode, Verbosity) -> "Unavailable: Claude Code has no verbosity setting."

-- | The longest guidance an activity may be given.
guidanceLimit :: Int
guidanceLimit =
  4000

{- | Why the options cannot be used for this provider and model, or Nothing:
an option the CLI lacks, or a value outside what it takes.
-}
optionsProblem :: Provider -> Model -> Options -> Maybe T.Text
optionsProblem provider model options =
  firstProblem
    [ unsupported ContextWindow (isJust (optionContextTokens options))
    , unsupported AutoCompact (isJust (optionCompactTokens options))
    , unsupported OutputLimit (isJust (optionOutputTokens options))
    , unsupported Verbosity (isJust (optionVerbosity options))
    , optionContextTokens options >>= within ContextWindow 50000 contextMax
    , optionCompactTokens options >>= within AutoCompact compactMin compactMax
    , optionOutputTokens options >>= within OutputLimit 4000 128000
    , if T.length (optionGuidance options) > guidanceLimit
        then Just (T.pack "Guidance can be at most " <> T.pack (show guidanceLimit) <> T.pack " characters.")
        else Nothing
    ]
 where
  firstProblem = L.foldr (<|>) Nothing
  unsupported option set
    | set && not (optionSupported provider option) = Just (optionLabel option <> T.pack ": " <> optionNotice provider option)
    | otherwise = Nothing
  window = contextWindowOf provider model
  contextMax =
    case provider of
      ClaudeCode -> 1000000
      Codex -> maybe 272000 snd window
  (compactMin, compactMax) =
    case provider of
      ClaudeCode -> (100000, 1000000)
      Codex -> (20000, fromMaybe (maybe 272000 fst window) (optionContextTokens options))
  within option low high value
    | value < low || value > high =
        Just (optionLabel option <> T.pack " must be between " <> T.pack (show low) <> T.pack " and " <> T.pack (show high) <> T.pack " " <> optionUnits option <> T.pack ".")
    | otherwise = Nothing

-- | The more specific options over the more general: each value set in the first wins.
mergeOptions :: Options -> Options -> Options
mergeOptions own inherited =
  Options
    { optionContextTokens = optionContextTokens own <|> optionContextTokens inherited
    , optionCompactTokens = optionCompactTokens own <|> optionCompactTokens inherited
    , optionOutputTokens = optionOutputTokens own <|> optionOutputTokens inherited
    , optionVerbosity = optionVerbosity own <|> optionVerbosity inherited
    , optionGuidance = if T.null (T.strip (optionGuidance own)) then optionGuidance inherited else optionGuidance own
    }

{- | Where one invocation is: the runtime of the account it was admitted on
(the account's fixed runtime name, and its provider), and its own name there.
-}
data Exchange
  = Exchange
  { exchangeRuntime :: T.Text
  , exchangeProvider :: Provider
  , exchangeName :: T.Text
  }
  deriving (Eq, Show)

{- | An account's runtime: its fixed name, its provider, and the account it
is bound to (the account's durable identity): the launcher binds the
runtime's credentials volume to that identity and this installation, and
refuses a volume bound to anything else.
-}
data Runtime
  = Runtime
  { runtimeName :: T.Text
  , runtimeProvider :: Provider
  , runtimeAccount :: T.Text
  }
  deriving (Eq, Ord, Show)

{- | Whether the sign-in method the CLI's own status reports (its method,
and the source of its key) is exactly the one the account is authorized for.
A subscription is Claude Code's @claude.ai@ or Codex's @chatgpt@ sign-in;
metered Claude Code is its Anthropic Console sign-in alone, which Claude Code
2.1.312's status reports as an @api_key@ it manages itself (key source
@/login managed key@): a key from the environment, or any other or unknown
method, is not. Metered Codex is never authorized. Nothing that does not
match is sent. The invoker applies the same rule before every run
(@runtime/provider/invoker@, @method_matches@).
-}
signInMatches :: Provider -> AuthKind -> T.Text -> T.Text -> Bool
signInMatches provider kind method keySource =
  case (provider, kind) of
    (ClaudeCode, Subscription) -> method == T.pack "claude.ai"
    (ClaudeCode, Metered) -> method == T.pack "api_key" && keySource == T.pack "/login managed key"
    (Codex, Subscription) -> method == T.pack "chatgpt"
    (Codex, Metered) -> False

{- | Where a sign-in or sign-out stands in its account's exchange, as seen
with the account's row locked (so it is not being published at that moment).
-}
data AuthProgress
  = -- | its request is not there: never published, or removed once it had ended
    AuthUnpublished
  | -- | published and not confirmed ended: it may run
    AuthRunning
  | -- | its receipt confirms it ended
    AuthEnded
  deriving (Eq, Show)

-- | The runtime of the account R2 signed in, and of every invocation recorded before R5.
mainRuntime :: T.Text
mainRuntime =
  T.pack "main"

{- | An account's runtime name (its credentials volume, its provider
container, its exchange folder): lowercase letters and digits, starting with
a letter, at most 24. Fixed when the account is made.
-}
runtimeNameValid :: T.Text -> Bool
runtimeNameValid name =
  not (T.null name)
    && T.length name <= 24
    && T.all (\c -> Char.isAsciiLower c || Char.isDigit c) name
    && maybe False (Char.isAsciiLower . fst) (T.uncons name)
