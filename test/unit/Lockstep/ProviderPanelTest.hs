module Lockstep.ProviderPanelTest
  ( tests
  ) where

import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Data.ByteString.Lazy qualified as LBS
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

import Lockstep.Components.Engineering (providerSettings)
import Lockstep.Data.Schedule qualified as S
import Lockstep.Database qualified as DB
import Lockstep.Effects.Provider (Ending (..))
import Lockstep.Kernel.Identity (parseIdentity)
import Lockstep.Kernel.Provider (AuthKind (..), Provider (..))
import Lockstep.ProviderAccount (Account (..), Check (..))

address :: T.Text
address =
  T.pack "https://claude.com/cai/oauth/authorize?code=true&state=abc"

signIn :: T.Text -> Maybe Ending -> Check
signIn output ending =
  Check {checkName = T.pack "signin-1", checkOutput = output, checkEnding = ending}

printed :: T.Text
printed =
  T.pack "Opening browser to sign in\8230\nIf the browser didn't open, visit: " <> address <> T.pack "\nPaste code here if prompted > "

-- | An account record as the page gets it: the main Claude account, or another by its short name.
withAccount :: T.Text -> Provider -> (DB.Entity S.ProviderAccount -> Assertion) -> Assertion
withAccount name provider check =
  case parseIdentity (T.pack "6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e11") of
    Nothing -> assertFailure "the fixed account id does not parse"
    Just key ->
      let
        epoch = Time.UTCTime (Time.fromGregorian 2026 12 1) 0
      in
        check (DB.Entity key epoch epoch (S.newAccount name (T.pack "An account") provider Subscription epoch))

render :: DB.Entity S.ProviderAccount -> Maybe Check -> Maybe Check -> T.Text
render account status signingIn =
  TE.decodeUtf8 . LBS.toStrict . renderLazyHTML $
    (E.div [] (providerSettings account Account {accountStatus = status, accountSignedIn = Nothing, accountSignIn = signingIn}) :: E.ChildHTML E.Division E.Division)

-- | The main Claude account's panel.
panel :: Maybe Check -> Maybe Check -> (T.Text -> Assertion) -> Assertion
panel status signingIn check =
  withAccount S.mainAccountName ClaudeCode (\a -> check (render a status signingIn))

occurrences :: String -> T.Text -> Int
occurrences needle =
  T.count (T.pack needle)

tests :: TestTree
tests =
  testGroup
    "Lockstep.Components.Engineering provider panel"
    [ testCase "a sign-in that has not printed its address yet: the panel refreshes and shows what was printed" $
        panel Nothing (Just (signIn (T.pack "Opening browser to sign in\8230") Nothing)) $ \html -> do
          occurrences "hx-trigger=\"every 2s\"" html @?= 1
          occurrences "hx-select=\"#provider-account\"" html @?= 1
          assertBool "the output is shown" (occurrences "signin-output" html == 1)
          occurrences "name=\"code\"" html @?= 0
    , testCase "a sign-in waiting for its code: a link to the address, a code field, and nothing refreshes under the person" $
        panel Nothing (Just (signIn printed Nothing)) $ \html -> do
          occurrences "hx-trigger" html @?= 0
          occurrences "target=\"_blank\"" html @?= 1
          occurrences "rel=\"noopener\"" html @?= 1
          occurrences "name=\"code\"" html @?= 1
          occurrences "href=\"https://claude.com/cai/oauth/authorize?code=true&state=abc\"" html @?= 1
    , testCase "a check running while the sign-in waits for its code: only the Signed in line refreshes" $
        panel (Just (Check (T.pack "status-1") T.empty Nothing)) (Just (signIn printed Nothing)) $ \html -> do
          occurrences "hx-trigger=\"every 2s\"" html @?= 1
          occurrences "hx-select=\"#provider-status\"" html @?= 1
          occurrences "hx-select=\"#provider-account\"" html @?= 0
          occurrences "name=\"code\"" html @?= 1
    , testCase "an address with a character that could end the link's attribute is not linked" $
        panel Nothing (Just (signIn (T.pack "visit: https://claude.com/x\"onclick=\"y") Nothing)) $ \html -> do
          occurrences "target=\"_blank\"" html @?= 0
          occurrences "signin-output" html @?= 1
    , testCase "an ended sign-in: no link or code field, and nothing refreshes" $
        panel Nothing (Just (signIn printed (Just (EndedExited 0)))) $ \html -> do
          occurrences "hx-trigger" html @?= 0
          occurrences "target=\"_blank\"" html @?= 0
          occurrences "name=\"code\"" html @?= 0
          assertBool "the ending is said" (occurrences "This sign-in has ended" html == 1)
    , testCase "another account's panel has its own names and posts to its own actions" $
        withAccount (T.pack "claude2") ClaudeCode $ \a -> do
          let
            html = render a Nothing (Just (signIn (T.pack "Starting") Nothing))
          occurrences "hx-select=\"#provider-account-claude2\"" html @?= 1
          occurrences "id=\"provider-account\"" html @?= 0
          occurrences "/settings/accounts/6f1c1a52-4a51-4c1e-9b51-2a8a3c1d0e11/sign-in" html @?= 1
    , testCase "a Codex device sign-in: the page and the printed code are shown, nothing is typed here, and the panel refreshes until it ends" $
        withAccount (T.pack "codex1") Codex $ \a -> do
          let
            html = render a Nothing (Just (signIn (T.pack "Open https://auth.openai.com/codex/device and enter ABCD-1234") Nothing))
          occurrences "name=\"code\"" html @?= 0
          occurrences "href=\"https://auth.openai.com/codex/device\"" html @?= 1
          occurrences "ABCD-1234" html @?= 1
          occurrences "hx-trigger=\"every 2s\"" html @?= 1
    ]
