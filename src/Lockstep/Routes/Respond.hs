{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | What the page handlers answer, and helpers shared by them.

Every page is rendered whole on the server. A change is a form POST
answered by a redirect to the page that shows its result (Post/Redirect/Get);
a refused change is answered with the page again and the reason, as 409 (it
conflicts with the stored state) or 422 (what was entered cannot be used).
-}
module Lockstep.Routes.Respond
  ( PageResponses
  , Respond
  , pageResponses
  , ownerHandler
  , formHandler
  , readSizedForm
  , withProject
  , viewName
  , formBody
  , redirect
  , ownerPage
  , ownerPageDocked
  , notFound
  , stateDirectory
  , installation
  , engineerSettings
  , hostHome
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Brigid.Types qualified as B
import Control.Exception (try)
import Data.Bifunctor (first)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Data.Type.Equality (type (~))
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Network.Wai.Parse qualified as Wai
import Orb qualified
import Shrubbery qualified
import System.IO (FilePath)

import Lockstep.Capacity (Installation, fromVmAllocation, loadInstallation, providerAccounts)
import Lockstep.Components.Attributes (classes)
import Lockstep.Components.Capacity (Inherited (..))
import Lockstep.Components.Common (shellFor)
import Lockstep.Components.Page (Active (..), Drawer, Shell (..), bareDocument, page)
import Lockstep.Config qualified as Config
import Lockstep.Data.Project qualified as Project
import Lockstep.Database qualified as DB
import Lockstep.Engine (effectiveSetting)
import Lockstep.Handler (OwnerSession, mkOwnerSession)
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Notices (outstandingCount)
import Lockstep.Projects (ProjectView (..), listProjectSummaries, loadProject)
import Lockstep.Routes.Common qualified as Common
import Lockstep.Session (Owner (..))
import Lockstep.Skills (allSkills, allSkillsOff)
import Lockstep.Types (Lockstep, getConfig)
import Lockstep.Validation qualified as V

type PageResponses =
  '[ Orb.Response200 E.HTML
   , Orb.Response303 Orb.NoContent
   , Orb.Response400 Orb.BadRequestMessage
   , Orb.Response404 E.HTML
   , Orb.Response409 E.HTML
   , Orb.Response422 E.HTML
   , Orb.Response500 Orb.InternalServerError
   ]

type Respond = Lockstep (Shrubbery.TaggedUnion PageResponses)

-- | A page handler without a request body, for the owner's session.
ownerHandler ::
  ( Orb.HandlerRequestBody route ~ Orb.NoRequestBody
  , Orb.HandlerRequestQuery route ~ Orb.NoRequestQuery
  , Orb.HandlerRequestHeaders route ~ Orb.NoRequestHeaders
  , Orb.HandlerResponses route ~ PageResponses
  , Orb.HandlerPermissionAction route ~ OwnerSession
  , Orb.HandlerMonad route ~ Lockstep
  ) =>
  String ->
  (Orb.HandlerRequest route -> Owner -> Respond) ->
  Orb.Handler route
ownerHandler name handle =
  Orb.Handler
    { Orb.handlerId = name
    , Orb.requestBody = Orb.EmptyRequestBody
    , Orb.requestQuery = Orb.EmptyRequestQuery
    , Orb.requestHeaders = Orb.EmptyRequestHeaders
    , Orb.handlerResponseBodies = pageResponses
    , Orb.mkPermissionAction = mkOwnerSession
    , Orb.handleRequest = handle
    }

-- | A page handler that reads a form, for the owner's session.
formHandler ::
  ( Orb.HandlerRequestQuery route ~ Orb.NoRequestQuery
  , Orb.HandlerRequestHeaders route ~ Orb.NoRequestHeaders
  , Orb.HandlerResponses route ~ PageResponses
  , Orb.HandlerPermissionAction route ~ OwnerSession
  , Orb.HandlerMonad route ~ Lockstep
  ) =>
  String ->
  V.Validator Orb.Form (Orb.HandlerRequestBody route) ->
  (Orb.HandlerRequest route -> Owner -> Respond) ->
  Orb.Handler route
formHandler name validator handle =
  Orb.Handler
    { Orb.handlerId = name
    , Orb.requestBody = formBody validator
    , Orb.requestQuery = Orb.EmptyRequestQuery
    , Orb.requestHeaders = Orb.EmptyRequestHeaders
    , Orb.handlerResponseBodies = pageResponses
    , Orb.mkPermissionAction = mkOwnerSession
    , Orb.handleRequest = handle
    }

-- | The owner's project, or not found: another workspace's project looks the same as none.
withProject :: Owner -> ProjectId -> (ProjectView -> Respond) -> Respond
withProject owner project continue = do
  found <- loadProject (DB.entityKey (ownerWorkspace owner)) project
  maybe (notFound owner) continue found

viewName :: ProjectView -> T.Text
viewName =
  Project.projectNameToText . Project.projectName . DB.entity . viewProject

pageResponses :: Orb.ResponseBodies PageResponses
pageResponses =
  Orb.responseBodies
    . Orb.addResponseBody200 Orb.textHtml renderLazyHTML
    . Orb.addResponseBody303 Orb.textPlain (const mempty)
    . Orb.addResponseSchema400 Orb.badRequestMessageSchema
    . Orb.addResponseBody404 Orb.textHtml renderLazyHTML
    . Orb.addResponseBody409 Orb.textHtml renderLazyHTML
    . Orb.addResponseBody422 Orb.textHtml renderLazyHTML
    . Orb.addResponseSchema500 Orb.internalServerErrorSchema
    $ Orb.noResponseBodies

{- | A form body. The forms the pages send always parse; a form that does not
(only a hand-made request sends one) is answered with a page naming its
problems.
-}
formBody :: V.Validator Orb.Form body -> Orb.RequestBody body PageResponses
formBody validator =
  Orb.FormDataRequestBody (first unreadableForm . V.runValidator validator)

{- | Orb's form decoder always uses WAI's default parameter budget.
Keep the same parser and validation for documents with a larger bound.
-}
readSizedForm :: Maybe Int -> V.Validator Orb.Form a -> (a -> Respond) -> Respond
readSizedForm budget validator handle = do
  request <- Orb.request
  let
    defaults = Wai.defaultParseRequestBodyOptions
    options = maybe defaults (flip Wai.setMaxRequestParmsSize defaults) budget
  parsed <- liftIO (try @Wai.RequestParseException (Wai.parseRequestBodyEx options Wai.lbsBackEnd request))
  case first T.show parsed >>= Orb.getForm of
    Left reason -> Orb.return400 (Orb.BadRequestMessage reason)
    Right fields -> either (Orb.return422 . unreadableForm) handle (V.runValidator validator fields)

unreadableForm :: V.FormErrors -> E.HTML
unreadableForm errors =
  bareDocument
    (T.pack "Form not understood")
    [ E.main
        [classes "panel session-page"]
        [ E.h1 [] [E.text (T.pack "Lockstep could not read that form")]
        , E.ul [] (fmap (\(field, message) -> E.li [] [E.text (field <> T.pack ": " <> message)]) (V.formErrorMessages errors))
        , E.a [classes "outline", A.href Common.homeLink] [E.text (T.pack "Go to Home")]
        ]
    ]

-- | See the result of a change at the given page.
redirect :: B.RelativeURL B.Get -> Lockstep (Shrubbery.TaggedUnion PageResponses)
redirect link =
  Orb.return303WithHeaders
    [(HTTP.hLocation, TE.encodeUtf8 (Common.linkText link))]
    Orb.NoContent

-- | A page in the owner's application shell, with the projects in its navigation.
ownerPage :: Owner -> Active -> T.Text -> [T.Text] -> Maybe Drawer -> [E.ChildHTML E.Division E.Main] -> Lockstep E.HTML
ownerPage owner active title crumbs drawer =
  ownerPageDocked owner active title crumbs drawer Nothing

-- | A page with the conversation with the project's Engineer beside it, when given.
ownerPageDocked :: Owner -> Active -> T.Text -> [T.Text] -> Maybe Drawer -> Maybe (E.ChildHTML E.Division E.Body) -> [E.ChildHTML E.Division E.Main] -> Lockstep E.HTML
ownerPageDocked owner active title crumbs drawer dock content = do
  projects <- listProjectSummaries (DB.entityKey (ownerWorkspace owner))
  outstanding <- outstandingCount (DB.entityKey (ownerWorkspace owner))
  pure (page (shellFor owner projects outstanding active title crumbs) {shellDock = dock} drawer content)

-- | A page that does not exist, or belongs to another workspace: they look the same.
notFound :: Owner -> Lockstep (Shrubbery.TaggedUnion PageResponses)
notFound owner =
  Orb.return404
    =<< ownerPage
      owner
      ActiveNone
      (T.pack "Not found")
      [T.pack "Not found"]
      Nothing
      [ E.div
          [classes "head"]
          [ E.div
              []
              [ E.h1 [] [E.text (T.pack "Not found")]
              , E.p [] [E.text (T.pack "This page does not exist, or it is not part of your workspace.")]
              ]
          , E.a [classes "outline", A.href Common.homeLink] [E.text (T.pack "Go to Home")]
          ]
      ]

-- | Where the service and the launcher exchange the folder access list.
stateDirectory :: Lockstep FilePath
stateDirectory =
  getConfig (Config.stateDirectory . Config.serverConfig)

-- | Every Engineer and the capacity they share, as the scheduler sees them now.
installation :: Lockstep (Maybe Installation)
installation = do
  directory <- stateDirectory
  vm <- getConfig (Config.vmAllocation . Config.serverConfig)
  loadInstallation directory (fromVmAllocation vm)

-- | What a project's Engineer inherits from the installation.
engineerSettings :: Owner -> Lockstep Inherited
engineerSettings owner = do
  setting <- effectiveSetting (DB.entityKey (ownerWorkspace owner))
  vm <- getConfig (Config.vmAllocation . Config.serverConfig)
  Inherited setting (fromVmAllocation vm) <$> providerAccounts <*> allSkills <*> allSkillsOff <*> liftIO Time.getCurrentTime

-- | The owner's home directory on the host, for paths written with @~@.
hostHome :: Lockstep (Maybe T.Text)
hostHome =
  getConfig (Config.hostHome . Config.serverConfig)
