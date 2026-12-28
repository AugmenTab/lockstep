{- | The application shell of prototype 07: navigation, the top bar with the
breadcrumb and theme switch, the page's content and, when open, the drawer.

Links and forms also work without JavaScript. Project tabs and controls select
content inside the shell. Refusals use the same targets as successful changes.
-}
module Lockstep.Components.Page
  ( Shell (..)
  , Active (..)
  , NavProject (..)
  , Drawer (..)
  , page
  , bareDocument
  , renderPage
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (ariaLabel, buttonType, classes, contentText, elementId)
import Lockstep.Components.Icon (Icon (..), icon, logo)
import Lockstep.Kernel.Identity (ProjectId (..), identityText)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Static qualified as Static

-- | Which navigation entry is current.
data Active
  = ActiveHome
  | ActiveInbox
  | ActiveEngineers
  | ActiveSettings
  | ActiveProject ProjectId
  | ActiveNone
  deriving (Eq)

-- | A project in the navigation.
data NavProject
  = NavProject
  { navProjectId :: ProjectId
  , navProjectName :: T.Text
  , navProjectInitial :: T.Text
  , navProjectState :: T.Text
  , navProjectStateText :: T.Text
  }

data Shell
  = Shell
  { shellTitle :: T.Text
  , shellActive :: Active
  , shellProjects :: [NavProject]
  , shellWorkspaceName :: T.Text
  , shellInitial :: T.Text
  , shellCrumbs :: [T.Text]
  , shellInbox :: Int
  -- ^ Inbox entries that still need a response
  , shellDock :: Maybe (E.ChildHTML E.Division E.Body)
  -- ^ the conversation with a project's Engineer, beside the page
  }

-- | The drawer's content and where closing it leads.
data Drawer
  = Drawer
  { drawerLabel :: T.Text
  , drawerClose :: B.RelativeURL B.Get
  , drawerWide :: Bool
  , drawerContent :: [E.ChildHTML E.Aside E.Main]
  }

renderPage :: E.HTML -> LBS.ByteString
renderPage =
  renderLazyHTML

page :: Shell -> Maybe Drawer -> [E.ChildHTML E.Division E.Main] -> E.HTML
page shell drawer content =
  document
    (shellTitle shell)
    [ E.div
        [A.class_ (HTML.Class (T.pack (if isJust (shellDock shell) then "app with-conversation" else "app")))]
        ( [ sidebar shell
          , E.main
              ([classes "main", A.id (elementId 'w' "orkspace")] <> [A.customData (T.pack "project") (identityText project) | ActiveProject project <- [shellActive shell]])
              ( [ topbar shell
                , E.div [classes "content", A.id (elementId 'c' "ontent")] content
                ]
                  <> maybe [] drawerElements drawer
              )
          ]
            <> maybe [] pure (shellDock shell)
        )
    ]

-- | A page outside the application shell (opening a session, a session that ended).
bareDocument :: T.Text -> [E.ChildHTML E.Body E.Html] -> E.HTML
bareDocument =
  document

document :: T.Text -> [E.ChildHTML E.Body E.Html] -> E.HTML
document title body =
  E.html
    [A.lang Nothing]
    [ E.head
        []
        [ E.meta [A.customAttribute (T.pack "charset") (T.pack "utf-8")]
        , E.meta [A.customAttribute (T.pack "name") (T.pack "viewport"), contentText (T.pack "width=device-width, initial-scale=1")]
        , E.meta [A.customAttribute (T.pack "name") (T.pack "htmx-config"), contentText htmxConfig]
        , E.title [] [E.text (title <> T.pack " · Lockstep")]
        , -- No icon file: an empty one, so the browser does not request /favicon.ico.
          E.link [A.customAttribute (T.pack "rel") (T.pack "icon"), A.customAttribute (T.pack "href") (T.pack "data:,")]
        , stylesheet Static.picoCss
        , stylesheet Static.lockstepCss
        , E.script [A.src (asset Static.themeJs)] Nothing
        , deferred Static.htmxJs
        , deferred Static.hyperscriptJs
        , deferred Static.sortableJs
        , deferred Static.lockstepJs
        ]
    , E.body [A.hxBoost True] body
    ]
 where
  stylesheet a = E.link [A.rel HTML.Rel_Stylesheet, A.href (asset a)]
  deferred a = E.script [A.src (asset a), A.defer] Nothing
  asset = Common.staticLink . Static.assetName

{- | Refused changes (4xx) are shown like any page; server errors are not
swapped. htmx's own inline indicator styles are off (the page allows no
inline styles).
-}
htmxConfig :: T.Text
htmxConfig =
  T.pack
    "{\"historyCacheSize\":0,\"includeIndicatorStyles\":false,\"responseHandling\":[{\"code\":\"204\",\"swap\":false},{\"code\":\"[23]..\",\"swap\":true},{\"code\":\"4..\",\"swap\":true,\"error\":false},{\"code\":\"...\",\"swap\":false,\"error\":true}]}"

sidebar :: Shell -> E.ChildHTML E.Division E.Body
sidebar shell =
  E.aside
    [classes "side", A.id (elementId 's' "ide"), ariaLabel (T.pack "Main navigation")]
    [ E.div [classes "brand"] [E.span [classes "logo"] [logo], E.text (T.pack "Lockstep")]
    , E.nav
        [classes "nav", ariaLabel (T.pack "Global")]
        [ navLink (shellActive shell == ActiveHome) Common.homeLink Home (T.pack "Home") Nothing
        , navLink (shellActive shell == ActiveInbox) Common.inboxLink Inbox (T.pack "Inbox") (if shellInbox shell > 0 then Just (T.pack (show (shellInbox shell))) else Nothing)
        , navLink (shellActive shell == ActiveEngineers) Common.engineersLink EngineerIcon (T.pack "Engineers") Nothing
        ]
    , E.div
        [classes "project-heading"]
        [ E.span [classes "label"] [E.text (T.pack "Projects")]
        , E.a [A.href Common.newProjectLink, ariaLabel (T.pack "New project"), A.title (T.pack "New project")] [E.text (T.pack "+")]
        ]
    , E.nav
        [classes "nav project-nav", ariaLabel (T.pack "Projects")]
        (fmap (projectLink (shellActive shell)) (shellProjects shell))
    , E.div
        [classes "side-bottom"]
        [ E.nav [classes "nav", ariaLabel (T.pack "Installation")] [navLink (shellActive shell == ActiveSettings) Common.settingsLink SettingsIcon (T.pack "Settings") Nothing]
        , E.div
            [classes "profile"]
            [ E.div [classes "avatar"] [E.text (shellInitial shell)]
            , E.div [] [E.div [classes "profile-name"] [E.text (shellWorkspaceName shell)], E.small [] [E.text (T.pack "Owner · Local")]]
            ]
        ]
    ]

navLink :: Bool -> B.RelativeURL B.Get -> Icon -> T.Text -> Maybe T.Text -> E.ChildHTML E.Nav grandparent
navLink current link i label count =
  E.a
    ( [A.href link]
        <> (if current then [classes "active", A.aria_current HTML.CurrentPage] else [])
    )
    [ icon i
    , E.text label
    , maybe E.noElement (\c -> E.span [classes "count"] [E.text c]) count
    ]

projectLink :: Active -> NavProject -> E.ChildHTML E.Nav E.Aside
projectLink active p =
  let
    current = active == ActiveProject (navProjectId p)
  in
    E.a
      ( [A.href (Common.projectLink (navProjectId p))]
          <> (if current then [classes "active", A.aria_current HTML.CurrentPage] else [])
      )
      [ E.span [classes "proj-symbol"] [E.text (navProjectInitial p)]
      , E.text (navProjectName p)
      , E.span [classes ("dot " <> T.unpack (navProjectState p)), A.title (navProjectStateText p)] []
      ]

topbar :: Shell -> E.ChildHTML E.Main E.Division
topbar shell =
  E.header
    [classes "topbar"]
    [ E.div
        [classes "crumb"]
        ( E.button
            [ classes "mobile-toggle"
            , buttonType
            , ariaLabel (T.pack "Open navigation")
            , A.customAttribute (T.pack "_") (T.pack "on click toggle .visible on #side")
            ]
            [E.text (T.pack "\9776")]
            : crumbs (shellActive shell) (shellCrumbs shell)
        )
    , E.div
        [classes "top-right"]
        [ E.button
            [ classes "theme-toggle"
            , buttonType
            , A.customData (T.pack "theme-toggle") T.empty
            , ariaLabel (T.pack "Toggle light or dark theme")
            , A.title (T.pack "Toggle light or dark theme")
            ]
            [E.span [classes "when-dark"] [icon Sun], E.span [classes "when-light"] [icon Moon]]
        ]
    ]

crumbs :: Active -> [T.Text] -> [E.ChildHTML E.Division E.Header]
crumbs active items =
  case items of
    [] -> []
    [lastItem] -> [E.strong [] [E.text lastItem]]
    item : rest ->
      let
        link = case active of
          ActiveSettings -> Common.settingsLink
          ActiveProject project | item /= T.pack "Projects" -> Common.projectLink project
          _ -> Common.homeLink
      in
        E.a [A.href link] [E.text item] : icon Arrow : crumbs active rest

drawerElements :: Drawer -> [E.ChildHTML E.Main E.Division]
drawerElements drawer =
  [ E.a [classes "drawer-mask open", A.href (drawerClose drawer), ariaLabel (T.pack "Close details"), A.tabindex HTML.NotReachable] []
  , E.aside
      [ classes (if drawerWide drawer then "drawer open work-drawer" else "drawer open")
      , A.id (elementId 'd' "rawer")
      , A.role HTML.RoleDialog
      , ariaLabel (drawerLabel drawer)
      ]
      ( E.div
          [classes "drawer-top"]
          [ E.span [classes "label"] [E.text (drawerLabel drawer)]
          , E.a [A.href (drawerClose drawer), ariaLabel (T.pack "Close details")] [icon Close]
          ]
          : drawerContent drawer
      )
  ]
