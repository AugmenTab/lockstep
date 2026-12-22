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
import Lockstep.Effects.Provider (Ending (..), endingUsage)
import Lockstep.Kernel.Engineering (Reported (..), Usage (..), noUsage)
import Lockstep.Kernel.Identity (parseIdentity)
import Lockstep.Kernel.Provider (AuthKind (..), Provider (..))
import Lockstep.ProviderAccount (Account (..), Check (..), withoutEscapes)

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
    [ testCase "a provider request refused before its CLI started used nothing, and that is known; one refused after it ran used what it reported" $ do
        let
          reported = ReportedPartial (Usage 900 40 0 0)
          refused = EndedRefused (T.pack "tools")
        -- Seen live: a refused Bard request counted as unknown usage, and its account's next briefing waited for good.
        endingUsage refused False ReportedNone @?= ReportedFinal noUsage
        endingUsage refused True reported @?= reported
        endingUsage refused True ReportedNone @?= ReportedNone
        endingUsage (EndedExited 0) False ReportedNone @?= ReportedNone
        endingUsage EndedLost True reported @?= reported
    , testCase "Codex's coloured sign-in output, as read, is plain text: its address becomes the sign-in link" $ do
        let
          esc = T.singleton '\ESC'
          coloured =
            T.pack "Welcome to Codex [v"
              <> esc
              <> T.pack "[90m0.177.4"
              <> esc
              <> T.pack "[0m]\n   "
              <> esc
              <> T.pack "[94mhttps://auth.openai.com/codex/device"
              <> esc
              <> T.pack "[0m\n   "
              <> esc
              <> T.pack "[94m1RS1-KHEB2"
              <> esc
              <> T.pack "[0m\n"
          plain = withoutEscapes coloured
        plain @?= T.pack "Welcome to Codex [v0.177.4]\n   https://auth.openai.com/codex/device\n   1RS1-KHEB2\n"
        withAccount (T.pack "codex1") Codex $ \account -> do
          let
            html = render account Nothing (Just (signIn plain Nothing))
          assertBool "the address is a link" (T.pack "href=\"https://auth.openai.com/codex/device\"" `T.isInfixOf` html)
          occurrences "class=\"copy-device\"" html @?= 1
          assertBool "the code is shown" (T.pack "1RS1-KHEB2" `T.isInfixOf` html)
    , testCase "a sign-in that has not printed its address yet: the panel refreshes and shows what was printed" $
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
    , testCase "a Codex device sign-in: the page and the printed code stand still to be copied; only the line saying it waits refreshes" $
        withAccount (T.pack "codex1") Codex $ \a -> do
          let
            html = render a Nothing (Just (signIn (T.pack "Open https://auth.openai.com/codex/device and enter ABCD-1234") Nothing))
          occurrences "name=\"code\"" html @?= 0
          occurrences "href=\"https://auth.openai.com/codex/device\"" html @?= 1
          occurrences "ABCD-1234" html @?= 1
          occurrences "hx-trigger=\"every 2s\"" html @?= 1
          occurrences "hx-select=\"#provider-account-codex1\"" html @?= 0
          occurrences "hx-select=\"#provider-signin-progress-codex1\"" html @?= 1
          occurrences "id=\"provider-signin-progress-codex1\"" html @?= 1
    , testCase "a Codex sign-in that has ended: the line that was refreshing says so, refreshes no more, and asks for a check" $
        withAccount (T.pack "codex1") Codex $ \a -> do
          let
            html = render a Nothing (Just (signIn (T.pack "Open https://auth.openai.com/codex/device and enter ABCD-1234") (Just (EndedExited 0))))
          occurrences "hx-trigger" html @?= 0
          occurrences "id=\"provider-signin-progress-codex1\"" html @?= 1
          assertBool "it asks for a check" (occurrences "Press Check again" html == 1)
    , testCase "a Codex sign-in that has not printed its address yet: the panel refreshes until it does" $
        withAccount (T.pack "codex1") Codex $ \a -> do
          let
            html = render a Nothing (Just (signIn (T.pack "Welcome to Codex") Nothing))
          occurrences "hx-select=\"#provider-account-codex1\"" html @?= 1
    ]
