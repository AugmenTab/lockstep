module Lockstep.ProviderPanelTest
  ( tests
  ) where

import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Data.ByteString.Lazy qualified as LBS
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

import Lockstep.Components.Engineering (providerSettings)
import Lockstep.Effects.Provider (Ending (..))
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

panel :: Maybe Check -> Maybe Check -> T.Text
panel status signingIn =
  TE.decodeUtf8 . LBS.toStrict . renderLazyHTML $
    (E.div [] (providerSettings Account {accountStatus = status, accountSignedIn = Nothing, accountSignIn = signingIn}) :: E.ChildHTML E.Division E.Division)

occurrences :: String -> T.Text -> Int
occurrences needle =
  T.count (T.pack needle)

tests :: TestTree
tests =
  testGroup
    "Lockstep.Components.Engineering provider panel"
    [ testCase "a sign-in that has not printed its address yet: the panel refreshes and shows what was printed" $ do
        let
          html = panel Nothing (Just (signIn (T.pack "Opening browser to sign in\8230") Nothing))
        occurrences "hx-trigger=\"every 2s\"" html @?= 1
        occurrences "hx-select=\"#provider-account\"" html @?= 1
        assertBool "the output is shown" (occurrences "signin-output" html == 1)
        occurrences "name=\"code\"" html @?= 0
    , testCase "a sign-in waiting for its code: a link to the address, a code field, and nothing refreshes under the person" $ do
        let
          html = panel Nothing (Just (signIn printed Nothing))
        occurrences "hx-trigger" html @?= 0
        occurrences "target=\"_blank\"" html @?= 1
        occurrences "rel=\"noopener\"" html @?= 1
        occurrences "name=\"code\"" html @?= 1
        occurrences "href=\"https://claude.com/cai/oauth/authorize?code=true&state=abc\"" html @?= 1
    , testCase "a check running while the sign-in waits for its code: only the Signed in line refreshes" $ do
        let
          html = panel (Just (Check (T.pack "status-1") T.empty Nothing)) (Just (signIn printed Nothing))
        occurrences "hx-trigger=\"every 2s\"" html @?= 1
        occurrences "hx-select=\"#provider-status\"" html @?= 1
        occurrences "hx-select=\"#provider-account\"" html @?= 0
        occurrences "name=\"code\"" html @?= 1
    , testCase "an address with a character that could end the link's attribute is not linked" $ do
        let
          html = panel Nothing (Just (signIn (T.pack "visit: https://claude.com/x\"onclick=\"y") Nothing))
        occurrences "target=\"_blank\"" html @?= 0
        occurrences "signin-output" html @?= 1
    , testCase "an ended sign-in: no link or code field, and nothing refreshes" $ do
        let
          html = panel Nothing (Just (signIn printed (Just (EndedExited 0))))
        occurrences "hx-trigger" html @?= 0
        occurrences "target=\"_blank\"" html @?= 0
        occurrences "name=\"code\"" html @?= 0
        assertBool "the ending is said" (occurrences "This sign-in has ended" html == 1)
    ]
