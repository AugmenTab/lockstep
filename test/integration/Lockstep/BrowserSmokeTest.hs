{- | The browser smoke test: real headless Chromium, driven through the Chrome
DevTools Protocol by test/browser/cdp.py (Python's standard library only; no
npm). It opens Lockstep the way the launcher does, drags cards both ways, is
refused an invalid move, uses the editor's keyboard controls, switches theme
and narrows the window, and saves screenshots in LOCKSTEP_SCREENSHOT_DIR
(default .local/reset/screenshots).
-}
module Lockstep.BrowserSmokeTest
  ( tests
  ) where

import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.Types qualified as AesonTypes
import Data.ByteString qualified as BS
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.Directory (createDirectoryIfMissing)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))
import Text.Show (show)

import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Identity (ProjectId (..), WorkUnitId (..), identityText, parseIdentity)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Session (findOwner, mintLaunchGrant)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, eventually, get, header, openSession, post, withService)

tests :: TestTree
tests =
  testGroup
    "R1 browser smoke (headless Chromium, no npm)"
    [ testCase "open, drag, refuse, keyboard controls, themes and a narrow window" smoke
    ]

smoke :: Assertion
smoke =
  withService $ \service -> do
    shots <- fromMaybe ".local/reset/screenshots" <$> lookupEnv "LOCKSTEP_SCREENSHOT_DIR"
    createDirectoryIfMissing True shots
    cookie <- openSession service
    created <-
      post
        service
        (Just cookie)
        "/projects/setup"
        [ ("mode", "direct")
        , ("action", "create")
        , ("kind", "new")
        , ("name", "Atlas")
        , ("description", "A demonstration project.")
        , ("repository", "create")
        , ("sources", "direct")
        ]
    project <-
      maybe (assertFailure ("creating the project answered " <> show (replyStatus created))) pure $
        header "Location" created >>= T.stripPrefix (T.pack "/projects/") >>= parseIdentity
    _ <- applyFolders service
    let
      projectPath = "/projects/" <> T.unpack (identityText (project :: ProjectId))
    for_ [("Alpha", "backlog"), ("Bravo", "ready"), ("Charlie", "ready")] $ \(title, column) ->
      post service (Just cookie) (projectPath <> "/work") [("title", title), ("column", column)]
    eventually "the repository to be ready" $ do
      page <- readPage service cookie projectPath
      pure (T.pack "Ready" `T.isInfixOf` page)
    token <- O.runOrville (servicePool service) (findOwner >>= traverse mintLaunchGrant)
    grant <- maybe (assertFailure "no owner") pure token
    bravo <- unitNamed service project "Bravo"
    let
      base = "http://127.0.0.1:" <> show (servicePort service)
      shot name = step "screenshot" [str "path" (shots <> "/" <> name <> ".png")]
      setTheme theme = step "eval" [str "label" ("theme." <> theme), str "expression" ("localStorage.setItem('lockstep-theme','" <> theme <> "'); document.documentElement.dataset.theme='" <> theme <> "'")]
      waitFor label expression = step "wait_for" [str "label" label, str "expression" expression]
      open label path = step "open" [str "label" label, str "url" (base <> path)]
      press selector = step "press" [str "selector" selector]
      drag from to atEnd = step "drag" [str "from" from, str "to" to, Key.fromString "at_end" .= atEnd]
      -- A page the server sent replaces the marked element; Sortable's own
      -- rearrangement and htmx's in-flight request do not.
      mark selector = step "eval" [str "label" "marked", str "expression" ("document.querySelector('" <> selector <> "').dataset.stale = 'yes'")]
      renewed selector = "document.querySelector('" <> selector <> ":not([data-stale])') !== null"
      viewport width height mobile = step "viewport" [num "width" width, num "height" height, Key.fromString "mobile" .= mobile]
      readyOrder = "[...document.querySelectorAll('.column-cards[data-column=\"ready\"] .work-card')].map(c => c.title).join(',')"
      card title = ".work-card[title=\"" <> title <> "\"]"
      steps =
        [ viewport 1440 900 False
        , open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "signed_in" "location.pathname === '/' && document.body.innerText.includes('Atlas')"
        , waitFor "fragment_cleared" "location.hash === ''"
        , setTheme "light"
        , shot "home-light"
        , open "overview" projectPath
        , waitFor "overview_ready" "document.body.innerText.includes('Next eligible') || document.body.innerText.includes('Bravo')"
        , shot "overview-light"
        , open "queue" (projectPath <> "/queue")
        , waitFor "queue_ready" (readyOrder <> " === 'Bravo,Charlie'")
        , waitFor "scripts_loaded" "typeof htmx === 'object' && typeof Sortable === 'function' && typeof _hyperscript === 'function'"
        , waitFor "board_bound" "document.querySelector('.column-cards[data-sortable=\"on\"]') !== null"
        , step "errors" [str "label" "page_error"]
        , -- Even the fullest column keeps room below its last card for a card dropped at the end.
          waitFor "room_below_last_card" "(function(){var l=document.querySelector('.column-cards[data-column=\"ready\"]'),cs=l.querySelectorAll('.work-card');return l.getBoundingClientRect().bottom - cs[cs.length-1].getBoundingClientRect().bottom >= 32;})()"
        , shot "queue-light"
        , -- Vertical drag: Charlie above Bravo. Each check waits for the page the server sent.
          mark "#move-form"
        , drag (card "Charlie") (card "Bravo") False
        , waitFor "reordered" (renewed "#move-form" <> " && " <> readyOrder <> " === 'Charlie,Bravo'")
        , -- Horizontal drag: Alpha from Backlog to the end of Ready.
          mark "#move-form"
        , drag (card "Alpha") ".column-cards[data-column=\"ready\"]" True
        , waitFor "moved_to_ready" (renewed "#move-form" <> " && " <> readyOrder <> " === 'Charlie,Bravo,Alpha'")
        , -- A refused move: into Done, which needs accepted work.
          mark "#move-form"
        , drag (card "Bravo") ".column-cards[data-column=\"done\"]" False
        , waitFor "refused_explained" (renewed "#move-form" <> " && document.body.innerText.includes('Only technically accepted work can be marked Done')")
        , waitFor "refused_kept" ("document.querySelector('.column-cards[data-column=\"done\"] .work-card') === null && " <> readyOrder <> " === 'Charlie,Bravo,Alpha'")
        , shot "queue-refused"
        , -- The theme toggle.
          press "[data-theme-toggle]"
        , waitFor "dark" "document.documentElement.dataset.theme === 'dark'"
        , -- The board itself turns dark (once the colour transitions end), without a reload.
          waitFor "dark_cards" "(function(){var c=getComputedStyle(document.querySelector('.work-card')).backgroundColor.match(/[0-9]+/g).map(Number);return c[0]+c[1]+c[2] < 200;})()"
        , shot "queue-dark"
        , -- Keyboard and plain controls: the editor's Move buttons.
          open "editor" ("/work/" <> T.unpack (identityText (bravo :: WorkUnitId)))
        , waitFor "editor_ready" "document.querySelector('#work-form') !== null"
        , shot "editor-dark"
        , mark "#work-form"
        , press "button[aria-label=\"Move priority up\"]"
        , -- Bravo is now first in Ready, so it can no longer move up.
          waitFor "moved_up" (renewed "#work-form" <> " && document.querySelector('button[aria-label=\"Move priority up\"]') === null")
        , setTheme "light"
        , open "setup" "/projects/new/guided"
        , waitFor "setup_ready" "document.body.innerText.includes('What you want to build')"
        , shot "setup-guided-light"
        , viewport 390 844 True
        , open "narrow" (projectPath <> "/queue")
        , waitFor "narrow_ready" "document.querySelector('.board') !== null"
        , waitFor "no_horizontal_page_scroll" "document.documentElement.scrollWidth <= window.innerWidth + 1"
        , shot "queue-narrow"
        , open "narrow_home" "/"
        , shot "home-narrow"
        , step "errors" [str "label" "page_error"]
        ]
    (code, out, err) <- readProcessWithExitCode "python3" ["-I", "test/browser/cdp.py"] (LBS8.unpack (Aeson.encode steps))
    let
      observed = [(k, v) | line <- L.lines out, (k, '\t' : v) <- [L.break (== '\t') line]]
      value key = L.lookup key observed
    case code of
      ExitSuccess -> pure ()
      ExitFailure _ ->
        assertFailure $
          "the browser driver failed: "
            <> fromMaybe err (value "error")
            <> "; conditions that never held: "
            <> L.unwords [k | (k, "false") <- observed]
            <> "; page errors: "
            <> L.intercalate " | " [v | ("page_error", v) <- observed]
            <> "; last page text: "
            <> L.take 600 (fromMaybe "" (lastText observed))
    [ key
      | key <-
          [ "signed_in"
          , "fragment_cleared"
          , "overview_ready"
          , "queue_ready"
          , "scripts_loaded"
          , "board_bound"
          , "room_below_last_card"
          , "reordered"
          , "moved_to_ready"
          , "refused_explained"
          , "refused_kept"
          , "dark"
          , "dark_cards"
          , "editor_ready"
          , "moved_up"
          , "setup_ready"
          , "narrow_ready"
          , "no_horizontal_page_scroll"
          ]
      , value key /= Just "true"
      ]
      @?= []
    [v | ("page_error", v) <- observed] @?= []
    assertBool "pages are protected by the content security policy" (maybe False ("script-src 'self'" `L.isInfixOf`) (value "queue.csp"))
    -- The browser's changes are the server's: Charlie, Bravo, then Alpha, in Ready; nothing in Done.
    ready <- titlesIn service project Ready
    done <- titlesIn service project Done
    (ready, done) @?= (["Bravo", "Charlie", "Alpha"], [])

-- | The text of the last page the driver reported.
lastText :: [(String, String)] -> Maybe String
lastText =
  L.foldl' (\found (k, v) -> if ".text" `L.isSuffixOf` k then Just v else found) Nothing

-- | One driver step: its operation and its other fields.
step :: String -> [AesonTypes.Pair] -> Aeson.Value
step op rest =
  Aeson.object (str "op" op : rest)

str :: String -> String -> AesonTypes.Pair
str key value =
  Key.fromString key .= value

num :: String -> Int -> AesonTypes.Pair
num key value =
  Key.fromString key .= value

readPage :: Service -> BS.ByteString -> String -> IO T.Text
readPage service cookie path =
  replyBody <$> get service (Just cookie) path

unitNamed :: Service -> ProjectId -> String -> IO WorkUnitId
unitNamed service project title = do
  units <- O.runOrville (servicePool service) (O.findEntitiesBy DB.workUnitTable mempty)
  case L.find (\u -> WorkUnit.workUnitProjectId (DB.entity u) == project && WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle (DB.entity u)) == T.pack title) units of
    Just unit -> pure (DB.entityKey unit)
    Nothing -> assertFailure ("no Work Unit titled " <> title)

titlesIn :: Service -> ProjectId -> Column -> IO [String]
titlesIn service project column = do
  units <- O.runOrville (servicePool service) (O.findEntitiesBy DB.workUnitTable mempty)
  pure
    [ T.unpack (WorkUnit.workUnitTitleToText (WorkUnit.workUnitTitle u))
    | u <- L.sortOn WorkUnit.workUnitPosition (fmap DB.entity units)
    , WorkUnit.workUnitProjectId u == project
    , WorkUnit.workUnitColumn u == column
    ]
