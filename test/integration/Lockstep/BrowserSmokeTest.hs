{- | The browser smoke test: real headless Chromium, driven through the Chrome
DevTools Protocol by test/browser/cdp.py (Python's standard library only; no
npm). It opens Lockstep the way the launcher does, drags cards both ways, is
refused an invalid move, uses the editor's keyboard controls, switches theme
and narrows the window, and saves screenshots in LOCKSTEP_SCREENSHOT_DIR
(default .local/reset/screenshots).
-}
module Lockstep.BrowserSmokeTest
  ( tests
  , drive
  , step
  , str
  ) where

import Control.Concurrent (threadDelay)
import Control.Monad (forever)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.Types qualified as AesonTypes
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
import UnliftIO.Async (withAsync)
import UnliftIO.Exception (tryAny)

import Lockstep.Data.Repository qualified as Repository
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Engine.Machinery (Machinery (..))
import Lockstep.Kernel.Identity (ProjectId (..), WorkUnitId (..), identityText, parseIdentity)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Session (findOwner, mintLaunchGrant)
import Lockstep.Support.Project (waitForSetup)
import Lockstep.Support.Service (Reply (..), Service (..), applyFolders, header, inertMachinery, measureHost, openSession, post, withServiceUsing)
import System.IO (writeFile)

tests :: TestTree
tests =
  testGroup
    "R1 browser smoke (headless Chromium, no npm)"
    [ testCase "open, drag, refuse, keyboard controls, themes and a narrow window" smoke
    , testCase "Engineer controls preserve an open conversation, pending reply, tab and edits across refusal and retry" controlPages
    , testCase "continuous engineering: Pause all, Engineers, limits, providers, models, and a question answered beside the live panel" capacityPages
    , testCase "R4: Talk to Engineer, Requirements & plan, the Inbox, and a folder without Git reviewed and started" conversationPages
    , testCase "R5: notification preferences, integrations, Skills, an Engineer's current work, progress in the Inbox and Catch me up" r5Pages
    ]

{- | The R5 pages that need no model's answer (the service's machinery refuses
every call, so a started Engineer asks about each Ready unit): the owner
chooses routine progress in the Inbox, the Engineer's current work is shown
with its step, attempts, tokens and account, each run's start reaches the
Inbox, and the project's Catch me up and Home count what was recorded since
the owner's last check-in, without starting a briefing.
-}
r5Pages :: Assertion
r5Pages =
  withAtlas $ \service project grant shots -> do
    let
      base = "http://127.0.0.1:" <> show (servicePort service)
      projectPath = "/projects/" <> T.unpack (identityText project)
      shot name = step "screenshot" [str "path" (shots <> "/r5-" <> name <> ".png")]
      waitFor label expression = step "wait_for" [str "label" label, str "expression" expression]
      open label path = step "open" [str "label" label, str "url" (base <> path)]
      press selector = step "press" [str "selector" selector]
      shows' text = "document.body.innerText.includes('" <> text <> "')"
      reloading condition = "(" <> condition <> ") || (location.reload(), false)"
      viewport width height mobile = step "viewport" [num "width" width, num "height" height, Key.fromString "mobile" .= mobile]
      steps =
        [ viewport 1440 1000 False
        , open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "home" (shows' "Atlas")
        , open "notifications" "/settings/notifications"
        , waitFor "notifications_ready" (shows' "Routine progress")
        , step "eval" [str "label" "chosen", str "expression" "(function(){var s=document.querySelector('select[name=\"progress_notices\"]');s.value='inbox';return s.value;})()"]
        , step "type" [str "selector" "input[name='quiet_from']", str "text" "22:00"]
        , step "type" [str "selector" "input[name='quiet_until']", str "text" "07:00"]
        , press "form[action='/settings/notifications'] .setting-footer button"
        , waitFor "notifications_saved" "document.querySelector('select[name=\"progress_notices\"]').value === 'inbox' && document.querySelector('input[name=\"quiet_from\"]').value === '22:00'"
        , shot "settings-notifications"
        , open "integrations" "/settings/integrations"
        , waitFor "integrations_ready" (shows' "Nothing here is connected")
        , shot "settings-integrations"
        , open "skills" "/settings/engineering"
        , waitFor "skills_ready" (shows' "Minimal implementation")
        , shot "settings-skills"
        , open "overview" projectPath
        , press ("form[action='" <> projectPath <> "/engineering/start'] button")
        , waitFor "working" (shows' "Pause")
        , open "engineers" "/engineers"
        , waitFor "current_work" (reloading (shows' "attempt "))
        , shot "engineers-current-work"
        , open "inbox" "/inbox/all/all"
        , waitFor "progress_in_inbox" (reloading (shows' "Started: Bravo"))
        , shot "inbox-progress"
        , open "catch_up" (projectPath <> "/bard")
        , waitFor "catch_up_ready" (shows' "Catch me up")
        , shot "catch-me-up"
        , open "home_catch_up" "/"
        , waitFor "home_counts_changes" (shows' "since your last check-in")
        , shot "home-catch-up"
        , viewport 390 844 True
        ]
          <> L.concat
            [ [ open ("narrow_" <> name) path
              , waitFor ("fits_" <> name) "document.documentElement.scrollWidth <= window.innerWidth + 1"
              , shot ("narrow-" <> name)
              ]
            | (name, path) <- [("notifications", "/settings/notifications"), ("engineers", "/engineers"), ("catch-up", projectPath <> "/bard")]
            ]
          <> [step "errors" [str "label" "page_error"]]
    observed <- withAsync (forever (measureHost service >> tryAny (applyFolders service) >> threadDelay 300000)) (const (drive steps))
    [ key
      | key <-
          [ "home"
          , "notifications_ready"
          , "notifications_saved"
          , "integrations_ready"
          , "skills_ready"
          , "working"
          , "current_work"
          , "progress_in_inbox"
          , "catch_up_ready"
          , "home_counts_changes"
          , "fits_notifications"
          , "fits_engineers"
          , "fits_catch-up"
          ]
      , L.lookup key observed /= Just "true"
      ]
      @?= []
    [v | ("page_error", v) <- observed] @?= []
    -- Nothing on these pages asked the Bard for anything.
    briefings <- O.runOrville (servicePool service) (O.findEntitiesBy DB.briefingTable mempty)
    L.length briefings @?= 0

{- | The R4 pages. The service's machinery refuses every model call, so a
message's reply fails honestly and can be sent again; a folder without Git is
reviewed and then started by a press of its button.
-}
conversationPages :: Assertion
conversationPages =
  withAtlas $ \service project grant shots -> do
    cookie <- openSession service
    let
      notes = serviceRoot service <> "/notes"
    createDirectoryIfMissing True (notes <> "/src")
    writeFile (notes <> "/README.md") "The owner's notes.\n"
    writeFile (notes <> "/src/app.py") "print('hello')\n"
    writeFile (notes <> "/.env") "TOKEN=not-for-git\n"
    adopted <-
      post service (Just cookie) "/projects/setup" [("mode", "direct"), ("action", "create"), ("kind", "existing"), ("name", "Notes"), ("description", "Notes without Git."), ("repository", "local"), ("location", notes), ("sources", "direct")]
    notesProject <-
      maybe (assertFailure ("adopting the folder answered " <> show (replyStatus adopted))) pure $
        header "Location" adopted >>= T.stripPrefix (T.pack "/projects/") >>= parseIdentity
    let
      base = "http://127.0.0.1:" <> show (servicePort service)
      projectPath = "/projects/" <> T.unpack (identityText project)
      notesPath = "/projects/" <> T.unpack (identityText (notesProject :: ProjectId))
      shot name = step "screenshot" [str "path" (shots <> "/r4-" <> name <> ".png")]
      waitFor label expression = step "wait_for" [str "label" label, str "expression" expression]
      open label path = step "open" [str "label" label, str "url" (base <> path)]
      press selector = step "press" [str "selector" selector]
      shows' text = "document.body.innerText.includes('" <> text <> "')"
      reloading condition = "(" <> condition <> ") || (location.reload(), false)"
      viewport width height mobile = step "viewport" [num "width" width, num "height" height, Key.fromString "mobile" .= mobile]
      steps =
        [ viewport 1440 1000 False
        , open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "home" (shows' "Atlas")
        , open "talk" (projectPath <> "/talk")
        , waitFor "talk_ready" "document.querySelector('#conversation-input') !== null"
        , step "type" [str "selector" "#conversation-input", str "text" "How should the parser be structured?"]
        , step "eval" [str "label" "transport", str "expression" "window.input=document.querySelector('#conversation-input');window.sent=0;window.dropped=false;document.addEventListener('htmx:beforeRequest',e=>{if(e.detail.elt===input.form)sent++});document.addEventListener('htmx:beforeSwap',e=>{if(e.detail.target.id==='conversation-transcript'&&!dropped){dropped=true;e.stopImmediatePropagation();e.preventDefault()}},true);input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,isComposing:true}))"]
        , step "key" [str "key" "Enter", Key.fromString "repeat" .= True]
        , step "key" [str "key" "Enter", Key.fromString "shift" .= True]
        , waitFor "newline" "sent===0 && input.value.endsWith('\\n')"
        , step "key" [str "key" "Enter"]
        , waitFor "lost" "dropped && sent===1 && input.value.includes('parser') && !input.form.querySelector('button:disabled')"
        , step "type" [str "selector" "#conversation-input", str "text" "Different question"]
        , step "key" [str "key" "Enter"]
        , waitFor "conflict" "sent===2 && input.value==='Different question' && document.querySelector('#talk-feedback').innerText.includes('different message')"
        , shot "conflict"
        , step "type" [str "selector" "#conversation-input", str "text" "How should the parser be structured?"]
        , step "key" [str "key" "Enter"]
        , waitFor "received" "sent===3 && !input.value && document.querySelectorAll('.mine').length===1"
        , waitFor "message_kept" (shows' "How should the parser be structured?")
        , waitFor "reply_settled" (shows' "Send again")
        , step "eval" [str "label" "remember_dock", str "expression" "window.keptDock=document.querySelector('#conversation-dock'); window.keptInput=document.querySelector('#conversation-input'); keptInput.value='next draft'; keptInput.setSelectionRange(2,5); true"]
        , press ".tabs a:nth-child(2)"
        , waitFor "same_dock" "location.pathname.endsWith('/queue') && keptDock===document.querySelector('#conversation-dock') && keptInput===document.querySelector('#conversation-input') && keptInput.value==='next draft' && keptInput.selectionStart===2 && keptInput.selectionEnd===5"
        , step "eval" [str "label" "recall", str "expression" "keptInput.value=''; keptInput.focus()"]
        , step "key" [str "key" "ArrowUp"]
        , waitFor "recalled" "keptInput.value==='How should the parser be structured?'"
        , press ".tabs a:nth-child(3)"
        , waitFor "requirements_tab" "keptDock.isConnected && document.querySelector('.doc-nav .active').pathname.endsWith('/requirements')"
        , press ".doc-nav a[href$='/plan']"
        , waitFor "nested" "keptDock.isConnected && document.querySelector('.doc-nav .active').pathname.endsWith('/plan') && document.querySelector('.conversation-head a').href===location.href"
        , step "eval" [str "label" "history", str "expression" "history.back()"]
        , waitFor "nested_back" "keptDock.isConnected && document.querySelector('.doc-nav .active').pathname.endsWith('/requirements')"
        , step "eval" [str "label" "history", str "expression" "history.back()"]
        , waitFor "queue_back" "keptDock.isConnected && document.querySelector('.tabs .active').pathname.endsWith('/queue') && document.querySelector('.crumb').innerText.includes('Work queue') && !!document.querySelector('#board')"
        , viewport 390 844 True
        , step "eval" [str "label" "back", str "expression" "history.back()"]
        , waitFor "history_dock" "location.pathname.endsWith('/talk') && document.querySelector('.tabs a:first-child.active') && document.querySelector('.crumb').innerText.includes('Talk to Engineer') && keptDock===document.querySelector('#conversation-dock') && keptInput.value==='How should the parser be structured?'"
        , viewport 1440 1000 False
        , waitFor "failure_shown" "document.querySelector('.conversation-failed') !== null"
        , shot "talk"
        , step "eval" [str "label" "history", str "expression" "history.forward()"]
        , waitFor "forward" "keptDock.isConnected && document.querySelector('.tabs .active').pathname.endsWith('/queue') && document.title.includes('Work queue')"
        , press ".conversation-head a"
        , waitFor "closed" "!document.querySelector('#conversation-dock') && !!document.querySelector('#board')"
        , step "eval" [str "label" "history", str "expression" "history.back()"]
        , waitFor "reopened" "document.querySelector('#conversation-input').value==='How should the parser be structured?' && document.querySelector('.tabs .active').pathname.endsWith('/queue')"
        , press ".work-card a"
        , waitFor "details" "!!document.querySelector('#work-form') && document.querySelector('#conversation-input').value.includes('parser')"
        , press "#drawer a[href$='/talk']"
        , waitFor "unit_thread" "location.pathname.startsWith('/work/') && !document.querySelector('#conversation-input').value && !document.querySelector('.mine')"
        , step "type" [str "selector" "#conversation-input", str "text" "Unit draft only"]
        , press ".conversation-context a"
        , waitFor "project_again" "location.pathname.startsWith('/projects/') && document.querySelector('#conversation-input').value==='How should the parser be structured?'"
        , step "eval" [str "label" "history", str "expression" "history.back()"]
        , waitFor "unit_back" "location.pathname.startsWith('/work/') && document.querySelector('#conversation-input').value==='Unit draft only'"
        , press ".conversation-context a"
        , waitFor "original_draft" "document.querySelector('#conversation-input').value.includes('parser')"
        , step "tab" [str "name" "second"]
        , viewport 1440 1000 False
        , open "another_tab" (projectPath <> "/talk")
        , waitFor "separate" "document.querySelectorAll('.mine').length===1 && !document.querySelector('#conversation-input').value"
        , step "type" [str "selector" "#conversation-input", str "text" "Question in second tab"]
        , waitFor "second_input" "document.activeElement.id==='conversation-input' && document.activeElement.value==='Question in second tab'"
        , step "key" [str "key" "Enter"]
        , waitFor "second_terminal" "document.querySelectorAll('.mine').length===2 && document.querySelectorAll('.conversation-failed').length===2"
        , step "tab" [str "name" "main"]
        , waitFor "draft_intact" "document.querySelector('#conversation-input').value.includes('parser')"
        , step "type" [str "selector" "#conversation-input", str "text" "Question in first tab"]
        , step "key" [str "key" "Enter"]
        , waitFor "causal" "Array.from(document.querySelectorAll('.mine > p'),n=>n.textContent).join('|')==='How should the parser be structured?|Question in second tab|Question in first tab' && document.querySelectorAll('.conversation-failed').length===3"
        , open "requirements" (projectPath <> "/documents/requirements")
        , waitFor "requirements_ready" (shows' "Requirements")
        , shot "requirements"
        , open "plan" (projectPath <> "/documents/plan")
        , waitFor "plan_ready" (shows' "plan")
        , shot "plan"
        , open "inbox" "/inbox"
        , waitFor "inbox_ready" (shows' "Inbox")
        , shot "inbox"
        , open "review" notesPath
        , waitFor "review_shown" (reloading (shows' "Start version control here" <> " && " <> shows' ".env"))
        , shot "folder-review"
        , press "#repository-status form button[type=submit]"
        , waitFor "started" (reloading (shows' "Latest commit"))
        , shot "folder-started"
        , viewport 390 844 True
        ]
          <> L.concat
            [ [ open ("narrow_" <> name) path
              , waitFor ("fits_" <> name) "document.documentElement.scrollWidth <= window.innerWidth + 1"
              , shot ("narrow-" <> name)
              ]
            | (name, path) <- [("talk", projectPath <> "/talk"), ("inbox", "/inbox"), ("plan", projectPath <> "/documents/plan")]
            ]
          <> [step "errors" [str "label" "page_error"]]
    observed <- withAsync (forever (measureHost service >> tryAny (applyFolders service) >> threadDelay 300000)) (const (drive steps))
    [ key
      | key <-
          ["home", "talk_ready", "message_kept", "reply_settled", "same_dock", "recalled", "history_dock", "failure_shown", "requirements_ready", "plan_ready", "inbox_ready", "review_shown", "started", "fits_talk", "fits_inbox", "fits_plan"]
      , L.lookup key observed /= Just "true"
      ]
      @?= []
    [v | ("page_error", v) <- observed] @?= []
    committed <- readProcessWithExitCode "git" ["-C", notes, "ls-tree", "-r", "--name-only", "HEAD"] ""
    committed @?= (ExitSuccess, "README.md\nsrc/app.py\n", "")

{- | The pages of continuous engineering. The service's machinery refuses
everything, so once started the Engineer takes each Ready unit and asks about
it: real questions, without a VM or a provider.
-}
capacityPages :: Assertion
capacityPages =
  withAtlas $ \service project grant shots -> do
    let
      base = "http://127.0.0.1:" <> show (servicePort service)
      projectPath = "/projects/" <> T.unpack (identityText project)
      shot name = step "screenshot" [str "path" (shots <> "/r3-" <> name <> ".png")]
      waitFor label expression = step "wait_for" [str "label" label, str "expression" expression]
      open label path = step "open" [str "label" label, str "url" (base <> path)]
      press selector = step "press" [str "selector" selector]
      -- Long enough for a theme's colours to finish changing.
      settle = step "eval" [str "label" "settled", str "expression" "new Promise(r => setTimeout(() => r('yes'), 700))"]
      shows' text = "document.body.innerText.includes('" <> text <> "')"
      viewport width height mobile = step "viewport" [num "width" width, num "height" height, Key.fromString "mobile" .= mobile]
      theme name = step "eval" [str "label" "theme", str "expression" ("localStorage.setItem('lockstep-theme','" <> name <> "'); document.documentElement.dataset.theme='" <> name <> "'")]
      steps =
        [ viewport 1440 1000 False
        , open "session" ("/session/new#" <> T.unpack grant)
        , waitFor "home" ("location.pathname === '/' && " <> shows' "Pause all")
        , theme "dark"
        , settle
        , shot "home-dark"
        , press "form[action='/engineers/all/pause'] button"
        , waitFor "paused_all" (shows' "Resume all")
        , press "form[action='/engineers/all/resume'] button"
        , waitFor "resumed_all" (shows' "Pause all")
        , open "engineers" "/engineers"
        , waitFor "engineers_ready" (shows' "1. Atlas Engineer")
        , shot "engineers-dark"
        , theme "light"
        , settle
        , shot "engineers-light"
        , open "resources" "/settings/resources"
        , waitFor "resources_ready" (shows' "Shared resource limits")
        , step "type" [str "selector" "input[name='engineers']", str "text" "3"]
        , shot "resources-light"
        , press "form[action='/settings/resources'] .setting-footer button"
        , waitFor "resources_saved" (shows' "0 of 3")
        , open "providers" "/settings/providers"
        , waitFor "providers_ready" (shows' "Invocations at once")
        , shot "providers-light"
        , open "models" "/settings/models"
        , waitFor "models_ready" (shows' "Planning model")
        , shot "models-light"
        , open "project_settings" (projectPath <> "/settings")
        , waitFor "project_settings_ready" (shows' "Development VM CPUs")
        , step "eval" [str "label" "scrolled", str "expression" "document.querySelector('form[action$=\"/engineer\"]').scrollIntoView()"]
        , shot "project-settings-light"
        , open "overview" projectPath
        , press ("form[action='" <> projectPath <> "/engineering/start'] button")
        , waitFor "working" (shows' "Pause")
        , open "questions" projectPath
        , waitFor "asked" "document.querySelector('textarea[name=\"answer\"]') !== null || (location.reload(), false)"
        , shot "overview-question-light"
        , -- What the person types stays while the panel beside it updates itself.
          step "type" [str "selector" "textarea[name='answer']", str "text" "A long considered answer"]
        , step "eval" [str "label" "waited", str "expression" "new Promise(r => setTimeout(() => r('yes'), 5000))"]
        , waitFor "answer_kept" "document.querySelector('textarea[name=\"answer\"]').value === 'A long considered answer'"
        , -- A panel that asks again every two seconds is not replaced while what it shows is unchanged: the same element stays for six seconds.
          waitFor "panel_kept" "(function () { var el = document.getElementById('engineer-run'); if (!el || (el.getAttribute('hx-trigger') || '').indexOf('every') !== 0) { return false; } if (!el.__kept) { el.__kept = Date.now(); return false; } return Date.now() - el.__kept > 6000; })()"
        , viewport 390 844 True
        ]
          <> L.concat
            [ [ open ("narrow_" <> name) path
              , waitFor ("fits_" <> name) "document.documentElement.scrollWidth <= window.innerWidth + 1"
              , shot ("narrow-" <> name)
              ]
            | (name, path) <- [("engineers", "/engineers"), ("overview", projectPath), ("resources", "/settings/resources"), ("settings", projectPath <> "/settings")]
            ]
          <> [step "errors" [str "label" "page_error"]]
    -- The launcher's watcher, as ./lockstep runs it: what the service asks about the folder is answered, and this computer is measured.
    observed <- withAsync (forever (measureHost service >> tryAny (applyFolders service) >> threadDelay 300000)) (const (drive steps))
    [ key
      | key <-
          [ "home"
          , "paused_all"
          , "resumed_all"
          , "engineers_ready"
          , "resources_ready"
          , "resources_saved"
          , "providers_ready"
          , "models_ready"
          , "project_settings_ready"
          , "working"
          , "asked"
          , "answer_kept"
          , "panel_kept"
          , "fits_engineers"
          , "fits_overview"
          , "fits_resources"
          , "fits_settings"
          ]
      , L.lookup key observed /= Just "true"
      ]
      @?= []
    [v | ("page_error", v) <- observed] @?= []

-- | Keep a scripted reply open and give Stop a visible settlement window.
controlPages :: Assertion
controlPages =
  withAtlasUsing delayed $ \service project grant _ -> do
    bravo <- unitNamed service project "Bravo"
    let
      path = "/projects/" <> T.unpack (identityText project)
      open url = step "open" [str "label" "open", str "url" ("http://127.0.0.1:" <> show (servicePort service) <> url)]
      check label expression = step "wait_for" [str "label" ("check_" <> label), str "expression" expression, num "timeout" 25]
      evaluate expression = step "eval" [str "label" "setup", str "expression" expression]
      click selector = step "press" [str "selector" selector]
      control action = ".engineer-controls form[action$='/engineering/" <> action <> "'] button"
      present action = "!!document.querySelector(\"" <> control action <> "\")"
      preserve = "window.mainNode=document.querySelector('#content');window.selected=document.querySelector('.tabs .active');window.beforeURL=location.href;true"
      kept = "mainNode===document.querySelector('#content') && selected===document.querySelector('.tabs .active') && location.href===beforeURL"
      makeDraft = "window.draftNode=document.querySelector('#conversation-input');draftNode.value='line\\n'.repeat(50)+'unfinished';draftNode.setSelectionRange(2,7);draftNode.scrollTop=80;window.savedTop=draftNode.scrollTop;window.oldRevision=document.querySelector('.engineer-controls input[name=revision]').value;true"
      draft = "draftNode===document.querySelector('#conversation-input') && draftNode.value.endsWith('unfinished') && draftNode.selectionStart===2 && draftNode.selectionEnd===7 && draftNode.scrollTop===savedTop && savedTop>0"
      cyclePage (label, url, field) =
        [ open url
        , evaluate preserve
        , evaluate (if L.null field then "true" else "window.editNode=document.querySelector('" <> field <> "');editNode.value='73';true")
        , click (control "start")
        , check (label <> "_started") (present "stop")
        , click (control "stop")
        , check (label <> "_stopped") (present "start" <> " && " <> kept <> if L.null field then "" else " && editNode.isConnected && editNode.value==='73'")
        ]
      steps =
        [ step "viewport" [num "width" 1440, num "height" 1000, Key.fromString "mobile" .= False]
        , open ("/session/new#" <> T.unpack grant)
        , check "home" "location.pathname==='/' && document.body.innerText.includes('Atlas')"
        , open (path <> "/talk")
        , check "compose" "!!document.querySelector('#conversation-input')"
        , step "type" [str "selector" "#conversation-input", str "text" "Please consider this question."]
        , click "form.conversation-compose button[type=submit]"
        , check "in_flight" "!!document.querySelector('#conversation-transcript[hx-trigger]')"
        , evaluate preserve
        , evaluate makeDraft
        , click (control "start")
        , check "working" "!!document.querySelector('#engineer-run .stop-engineer')"
        , evaluate "document.querySelector('.engineer-controls form[action$=\"/stop\"] input[name=revision]').value=oldRevision"
        , click (control "stop")
        , check "refusal" "document.querySelector('.engineer-controls').innerText.includes('try again')"
        , click "#engineer-run .stop-engineer"
        , check "pending" ("document.querySelector('.engineer-controls').innerText.includes('Stop requested') && !!document.querySelector('#conversation-transcript[hx-trigger]') && " <> kept <> " && " <> draft)
        , check "settled" (present "start" <> " && " <> kept <> " && " <> draft)
        , check "reply_finished" ("!!document.querySelector('.conversation-failed') && " <> draft)
        , open ("/work/" <> T.unpack (identityText bravo) <> "/talk")
        , evaluate preserve
        , evaluate makeDraft
        , check "ready_before_start" "!!document.querySelector('#board [data-column=ready] .next-card') && !document.querySelector('#board .stop-engineer')"
        , evaluate "window.filterNode=document.querySelector('#queue-search');filterNode.value='a';filterNode.dispatchEvent(new Event('input',{bubbles:true}));window.controls=document.querySelector('.engineer-controls');window.board=document.querySelector('#board');board.scrollLeft=50;window.offset=board.scrollLeft;true"
        , -- Another tab changes the queue without changing the idle controls.
          evaluate ("fetch('" <> path <> "/work',{method:'POST',body:new URLSearchParams({title:'Remote edit',column:'backlog'})}).then(r=>r.status)")
        , check "related_only" "controls===document.querySelector('.engineer-controls') && document.querySelector('.work-card[title=\"Remote edit\"]').hidden && document.querySelector('#board').scrollLeft===offset"
        , evaluate "window.initialRevision=document.querySelector('#move-form [name=queue_revision]').value;true"
        , click (control "start")
        , check "running_again" "document.querySelector('#board [data-column=in-progress] .stop-engineer')?.form?.action.endsWith('/engineering/stop') && document.querySelector('#move-form [name=queue_revision]').value!==initialRevision"
        , evaluate "window.runningCard=document.querySelector('#board .stop-engineer').closest('.work-card').title;true"
        , click ".work-card .stop-engineer"
        , check "card_stop" (present "start" <> " && " <> kept <> " && " <> draft <> " && filterNode===document.querySelector('#queue-search') && filterNode.value==='a' && !document.querySelector('#board .stop-engineer') && Array.from(document.querySelectorAll('#board [data-column=ready] .work-card')).some(c=>c.title===runningCard)")
        , open (path <> "/talk")
        , click (control "start")
        , check "detail_running" "!!document.querySelector('#engineer-run .stop-engineer')"
        , evaluate "location.assign(document.querySelector('#engineer-run a.outline').href)"
        , check "evidence" "!!document.querySelector('#evidence a')"
        , evaluate "location.assign(document.querySelector('#evidence a').href)"
        , check "detail_chat" "!!document.querySelector('#conversation-input') && !!document.querySelector('#evidence + .panel .stop-engineer')"
        , evaluate preserve
        , evaluate makeDraft
        , click "#evidence + .panel .stop-engineer"
        , check "evidence_stop" (present "start" <> " && " <> kept <> " && " <> draft)
        , open "/"
        , click "form[action='/engineers/all/pause'] button"
        , check "paused" "document.body.innerText.includes('Resume all')"
        ]
          <> L.concatMap cyclePage [("engineers", "/engineers", ""), ("queue", path <> "/queue", "#queue-search"), ("settings", path <> "/settings", "input[name=cpus]"), ("review", path <> "/review", "")]
          <> [step "errors" [str "label" "page_error"]]
    observed <- withAsync (forever (measureHost service >> tryAny (applyFolders service) >> threadDelay 300000)) (const (drive steps))
    [(k, v) | (k, v) <- observed, (L.isPrefixOf "check_" k && v /= "true") || k == "page_error"] @?= []
 where
  delayed =
    inertMachinery
      { converse = \view request cancel -> threadDelay 16000000 >> converse inertMachinery view request cancel
      , holdDevelopment = \project size -> threadDelay 8000000 >> holdDevelopment inertMachinery project size
      }

-- | A service with the project Atlas (Alpha in Backlog, Bravo and Charlie Ready), its repository ready, and a grant to sign in with.
withAtlas :: (Service -> ProjectId -> T.Text -> String -> IO a) -> IO a
withAtlas = withAtlasUsing inertMachinery

withAtlasUsing :: Machinery -> (Service -> ProjectId -> T.Text -> String -> IO a) -> IO a
withAtlasUsing machinery action =
  withServiceUsing (const (pure machinery)) $ \service -> do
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
    setup <- waitForSetup service project
    case setup of
      Repository.SetupReady -> pure ()
      _ -> assertFailure "the repository is not ready"
    token <- O.runOrville (servicePool service) (findOwner >>= traverse mintLaunchGrant)
    grant <- maybe (assertFailure "no owner") pure token
    action service project grant shots

{- | Runs the driver's steps in the browser: what it observed. A failed step
fails the test, saying which conditions never held.
-}
drive :: [Aeson.Value] -> IO [(String, String)]
drive steps = do
  (code, out, err) <- readProcessWithExitCode "python3" ["-I", "test/browser/cdp.py"] (LBS8.unpack (Aeson.encode steps))
  let
    observed = [(k, v) | line <- L.lines out, (k, '\t' : v) <- [L.break (== '\t') line]]
  case code of
    ExitSuccess -> do
      let
        labels = [label | Aeson.Object fields <- steps, AesonTypes.parseMaybe (Aeson..: Key.fromString "op") fields == Just ("wait_for" :: String), Just label <- [AesonTypes.parseMaybe (Aeson..: Key.fromString "label") fields]]
        failures = [label | label <- L.nub labels, [v | (k, v) <- observed, k == label] /= L.replicate (L.length (L.filter (== label) labels)) "true"]
      L.lookup "done" observed @?= Just "ok"
      [errText | ("page_error", errText) <- observed] @?= []
      failures @?= []
      pure observed
    ExitFailure _ ->
      assertFailure $
        "the browser driver failed: "
          <> fromMaybe err (L.lookup "error" observed)
          <> "; conditions that never held: "
          <> L.unwords [k | (k, "false") <- observed]
          <> "; page errors: "
          <> L.intercalate " | " [v | ("page_error", v) <- observed]
          <> "; last page text: "
          <> L.take 600 (fromMaybe "" (lastText observed))

smoke :: Assertion
smoke =
  withAtlas $ \service project grant shots -> do
    bravo <- unitNamed service project "Bravo"
    let
      projectPath = "/projects/" <> T.unpack (identityText project)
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
    observed <- drive steps
    let
      value key = L.lookup key observed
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
