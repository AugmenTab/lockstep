{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}

{- | Reviewing results as a person does it: one changed file of a result,
feedback and review marks, the results waiting reviewed and accepted
together, and delivering an accepted result locally. Every action is checked
again here and by "Lockstep.Review" and "Lockstep.Engine"; a refused one
shows the page again with the reason.
-}
module Lockstep.Routes.Review
  ( RunFileGet (..)
  , runFileGet
  , RunMarkPost (..)
  , runMarkPost
  , RunCommentsPost (..)
  , runCommentsPost
  , CommentActionPost (..)
  , commentActionPost
  , GroupReviewGet (..)
  , groupReviewGet
  , GroupAcceptPost (..)
  , groupAcceptPost
  , RunDeliveriesPost (..)
  , runDeliveriesPost
  , DeliveryGet (..)
  , deliveryGet
  , DeliveryReceivedPost (..)
  , deliveryReceivedPost
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Brigid.HTML.Render.ByteString (renderLazyHTML)
import Control.Exception (IOException, try)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Char qualified as Char
import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O
import Orville.PostgreSQL.Expr qualified as Expr

import Lockstep.Components.Attributes (classes)
import Lockstep.Components.Page (Active (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Data.Engineering qualified as Eng
import Lockstep.Data.Review (Delivery (..), DeliveryKind (..), deliveryKindText)
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Effects.Changes (sourceArchive)
import Lockstep.Engine (Decided (..), acceptGroup)
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession, mkOwnerSession)
import Lockstep.Kernel.GitBasis (commitIdFromText, commitIdShort, commitIdText)
import Lockstep.Kernel.Identity (DeliveryId (..), ProjectId, ReviewCommentId, RunId, parseIdentity)
import Lockstep.Kernel.Queue (Column (..))
import Lockstep.Kernel.Review (Side, sideText)
import Lockstep.Projects (ProjectView (..), loadProject)
import Lockstep.Review (CommentInput (..), Result (..), Shown (..), addComment, deliveryAuthority, loadFile, loadResult, readable, resolveComment, reviewable, toggleMark)
import Lockstep.Routes.Common (CommentAction (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Engineering (reviewResponse)
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, notFound, ownerHandler, ownerPage, redirect, stateDirectory, viewName, withProject)
import Lockstep.Runs (artifactPath, runArtifactOf, sha256Hex)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V
import Lockstep.WorkQueue (lockProject)

-- | The project's page, on one of its Review tabs.
reviewPage :: (E.HTML -> Respond) -> Owner -> ProjectView -> ProjectTab -> Maybe (Bool, T.Text) -> Respond
reviewPage status owner view tab message =
  status
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view, T.pack "Review & delivery"]
      Nothing
      (projectPage view tab message)

-- | The run's result, for the owner, within the project; or the page saying there is none.
withResult :: Owner -> ProjectId -> RunId -> (ProjectView -> Result -> Respond) -> Respond
withResult owner project run continue =
  withProject owner project $ \view -> do
    found <- loadResult (DB.entityKey (ownerHuman owner)) project run
    maybe (notFound owner) (continue view) found

-- One changed file ----------------------------------------------------------------

data RunFileGet
  = RunFileGet
  { fileProject :: ProjectId
  , fileRun :: RunId
  , fileIndexOf :: Int
  }

runFileGet :: R.Router r => R.Builder r RunFileGet RunFileGet
runFileGet =
  Common.runFilePath RunFileGet fileProject fileRun fileIndexOf

instance Orb.HasHandler RunFileGet where
  type HandlerResponses RunFileGet = PageResponses
  type HandlerPermissionAction RunFileGet = OwnerSession
  type HandlerMonad RunFileGet = Lockstep

  routeHandler =
    ownerHandler "Review.File" $ \req owner -> do
      let
        route = Orb.reqRoute req
      fileResponse Orb.return200 owner (fileProject route) (fileRun route) (fileIndexOf route) Nothing

fileResponse :: (E.HTML -> Respond) -> Owner -> ProjectId -> RunId -> Int -> Maybe (Bool, T.Text) -> Respond
fileResponse status owner project run index message =
  withResult owner project run $ \view result -> do
    shown <- loadFile project result index
    case shown of
      Left reason -> reviewResponse Orb.return409 owner project (Just run) (Just (True, reason))
      Right file -> reviewPage status owner view (FileTab result file) message

data RunMarkPost
  = RunMarkPost
  { markProjectOf :: ProjectId
  , markRunOf :: RunId
  , markIndexOf :: Int
  }

runMarkPost :: R.Router r => R.Builder r RunMarkPost RunMarkPost
runMarkPost =
  Common.runMarkPath RunMarkPost markProjectOf markRunOf markIndexOf

-- | What the page showed, as a form sends it back: the exact result, and the file's change.
shownForm :: V.Validator Orb.Form Shown
shownForm =
  Shown
    <$> V.optionalText F.resultField
    <*> V.optional F.fileIdentityField V.text

instance Orb.HasHandler RunMarkPost where
  type HandlerRequestBody RunMarkPost = Shown
  type HandlerResponses RunMarkPost = PageResponses
  type HandlerPermissionAction RunMarkPost = OwnerSession
  type HandlerMonad RunMarkPost = Lockstep

  routeHandler =
    formHandler "Review.Mark" shownForm $ \req owner -> do
      let
        route = Orb.reqRoute req
        project = markProjectOf route
        run = markRunOf route
        index = markIndexOf route
      withResult owner project run $ \_ result -> do
        marked <- toggleMark (DB.entityKey (ownerHuman owner)) project result index (Orb.reqBody req)
        case marked of
          Right () -> redirect (Common.runFileLink project run index)
          Left reason -> fileResponse Orb.return409 owner project run index (Just (True, reason))

-- Feedback --------------------------------------------------------------------------

data RunCommentsPost
  = RunCommentsPost
  { commentsProject :: ProjectId
  , commentsRun :: RunId
  }

runCommentsPost :: R.Router r => R.Builder r RunCommentsPost RunCommentsPost
runCommentsPost =
  Common.runCommentsPath RunCommentsPost commentsProject commentsRun

-- | Feedback as typed: the file's place, its side and line (none of them: general), the text, and what the page showed.
commentForm :: V.Validator Orb.Form CommentInput
commentForm =
  CommentInput
    <$> V.optional F.fileField V.integral
    <*> V.optional F.sideField (V.boundedEnum sideText :: V.Validator Orb.FormField Side)
    <*> V.optional F.lineField V.integral
    <*> V.optionalText F.bodyField
    <*> shownForm

instance Orb.HasHandler RunCommentsPost where
  type HandlerRequestBody RunCommentsPost = CommentInput
  type HandlerResponses RunCommentsPost = PageResponses
  type HandlerPermissionAction RunCommentsPost = OwnerSession
  type HandlerMonad RunCommentsPost = Lockstep

  routeHandler =
    formHandler "Review.Comment" commentForm $ \req owner -> do
      let
        route = Orb.reqRoute req
        project = commentsProject route
        run = commentsRun route
        input = Orb.reqBody req
      withResult owner project run $ \_ result -> do
        added <- addComment (DB.entityKey (ownerHuman owner)) project result input
        case (added, inputFile input) of
          (Right (), Just index) -> redirect (Common.runFileLink project run index)
          (Right (), Nothing) -> redirect (Common.runLink project run)
          (Left reason, Just index) -> fileResponse Orb.return422 owner project run index (Just (True, reason))
          (Left reason, Nothing) -> reviewResponse Orb.return422 owner project (Just run) (Just (True, reason))

data CommentActionPost
  = CommentActionPost
  { actionProject :: ProjectId
  , actionRun :: RunId
  , actionComment :: ReviewCommentId
  , actionChoice :: CommentAction
  }

commentActionPost :: R.Router r => R.Builder r CommentActionPost CommentActionPost
commentActionPost =
  Common.commentActionPath CommentActionPost actionProject actionRun actionComment actionChoice

instance Orb.HasHandler CommentActionPost where
  type HandlerRequestBody CommentActionPost = ()
  type HandlerResponses CommentActionPost = PageResponses
  type HandlerPermissionAction CommentActionPost = OwnerSession
  type HandlerMonad CommentActionPost = Lockstep

  routeHandler =
    formHandler "Review.CommentAction" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
        project = actionProject route
      withProject owner project $ \_ -> do
        done <- resolveComment (DB.entityKey (ownerHuman owner)) project (actionComment route) (actionChoice route == ResolveComment)
        case done of
          Right () -> redirect (Common.runLink project (actionRun route))
          Left reason -> reviewResponse Orb.return409 owner project (Just (actionRun route)) (Just (True, reason))

-- Reviewing together ----------------------------------------------------------------

newtype GroupReviewGet
  = GroupReviewGet {groupProject :: ProjectId}

groupReviewGet :: R.Router r => R.Builder r GroupReviewGet GroupReviewGet
groupReviewGet =
  Common.groupReviewPath GroupReviewGet groupProject

instance Orb.HasHandler GroupReviewGet where
  type HandlerResponses GroupReviewGet = PageResponses
  type HandlerPermissionAction GroupReviewGet = OwnerSession
  type HandlerMonad GroupReviewGet = Lockstep

  routeHandler =
    ownerHandler "Review.Group" $ \req owner ->
      groupResponse Orb.return200 owner (groupProject (Orb.reqRoute req)) Nothing

groupResponse :: (E.HTML -> Respond) -> Owner -> ProjectId -> Maybe (Bool, T.Text) -> Respond
groupResponse status owner project message =
  withProject owner project $ \view -> do
    waiting <- reviewable project
    reviewPage status owner view (GroupTab waiting) message

newtype GroupAcceptPost
  = GroupAcceptPost {acceptProject :: ProjectId}

groupAcceptPost :: R.Router r => R.Builder r GroupAcceptPost GroupAcceptPost
groupAcceptPost =
  Common.groupReviewPath GroupAcceptPost acceptProject

-- | The results confirmed, each as @run:result@, and whether the person confirmed the list.
data GroupForm
  = GroupForm
  { groupDecided :: [T.Text]
  , groupConfirmed :: Bool
  }

instance Orb.HasHandler GroupAcceptPost where
  type HandlerRequestBody GroupAcceptPost = GroupForm
  type HandlerResponses GroupAcceptPost = PageResponses
  type HandlerPermissionAction GroupAcceptPost = OwnerSession
  type HandlerMonad GroupAcceptPost = Lockstep

  routeHandler =
    formHandler
      "Review.GroupAccept"
      (GroupForm <$> V.withDefault [] (V.optional F.decidedField (V.list V.text)) <*> V.checkbox F.confirmField)
      $ \req owner -> do
        let
          project = acceptProject (Orb.reqRoute req)
          form = Orb.reqBody req
          parsed =
            traverse
              ( \t ->
                  let
                    (run, result) = T.breakOn (T.pack ":") t
                  in
                    Decided <$> parseIdentity run <*> commitIdFromText (T.drop 1 result)
              )
              (groupDecided form)
        withProject owner project $ \_ ->
          case parsed of
            _ | not (groupConfirmed form) -> groupResponse Orb.return422 owner project (Just (True, T.pack "Confirm that you looked at the results listed."))
            Nothing -> groupResponse Orb.return422 owner project (Just (True, T.pack "The chosen results could not be read; look at them again."))
            Just decisions -> do
              accepted <- acceptGroup (DB.entityKey (ownerHuman owner)) project decisions
              case accepted of
                Right _ -> redirect (Common.projectReviewLink project)
                Left reason -> groupResponse Orb.return409 owner project (Just (True, reason))

-- Delivery ---------------------------------------------------------------------------

data RunDeliveriesPost
  = RunDeliveriesPost
  { deliveriesProject :: ProjectId
  , deliveriesRun :: RunId
  }

runDeliveriesPost :: R.Router r => R.Builder r RunDeliveriesPost RunDeliveriesPost
runDeliveriesPost =
  Common.runDeliveriesPath RunDeliveriesPost deliveriesProject deliveriesRun

-- | What is to be delivered, of the exact result the page showed.
data DeliveryForm
  = DeliveryForm
  { deliveryFormKind :: Maybe DeliveryKind
  , deliveryFormResult :: T.Text
  }

{- | Why the result cannot be delivered now, or nothing: only a Work Unit's
current result, accepted by a person (Done), exactly the one shown.
-}
deliveryRefusal :: Result -> T.Text -> Maybe T.Text
deliveryRefusal result shown
  | not (resultCurrent result) = Just (T.pack "Only the Work Unit's current result can be delivered; this one is historical.")
  | WorkUnit.workUnitColumn (DB.entity (resultUnit result)) /= Done = Just (T.pack "Accept the result first: only work a person accepted (Done) is delivered.")
  | commitIdText (resultOf result) /= shown = Just (T.pack "The result changed since the page was shown; look at it again.")
  | otherwise = Nothing

instance Orb.HasHandler RunDeliveriesPost where
  type HandlerRequestBody RunDeliveriesPost = DeliveryForm
  type HandlerResponses RunDeliveriesPost = PageResponses
  type HandlerPermissionAction RunDeliveriesPost = OwnerSession
  type HandlerMonad RunDeliveriesPost = Lockstep

  routeHandler =
    formHandler
      "Review.Deliver"
      (DeliveryForm <$> V.optional F.deliveryKindField (V.boundedEnum deliveryKindText) <*> V.optionalText F.resultField)
      $ \req owner -> do
        let
          route = Orb.reqRoute req
          project = deliveriesProject route
          run = deliveriesRun route
          form = Orb.reqBody req
          refused reason = reviewResponse Orb.return409 owner project (Just run) (Just (True, reason))
        withResult owner project run $ \view result -> do
          artifact <- runArtifactOf (resultRun result)
          let
            base = plainFolder (viewName view) <> T.pack "-" <> commitIdShort (resultOf result)
            named =
              case deliveryFormKind form of
                Just SourceArchive -> Right (SourceArchive, base <> T.pack ".tar.gz")
                Just VerifiedArtifact -> maybe (Left (T.pack "This result has no verified artifact to deliver.")) (\a -> Right (VerifiedArtifact, Eng.artifactName a)) artifact
                Nothing -> Left (T.pack "Choose what to deliver.")
          case (deliveryRefusal result (T.strip (deliveryFormResult form)), named) of
            (Just reason, _) -> refused reason
            (_, Left reason) -> refused reason
            (Nothing, Right (kind, name)) -> do
              O.insertEntity
                DB.deliveryTable
                Delivery
                  { deliveryProject = project
                  , deliveryUnit = DB.entityKey (resultUnit result)
                  , deliveryRun = run
                  , deliveryResult = resultOf result
                  , deliveryKind = kind
                  , deliveryHuman = DB.entityKey (ownerHuman owner)
                  , deliveryName = name
                  , deliverySha256 = Nothing
                  , deliveryBytes = Nothing
                  , deliveryOfferedAt = Nothing
                  , deliveryFailure = Nothing
                  , deliveryOffers = Just 0
                  , deliveryReceivedAt = Nothing
                  }
              redirect (Common.runLink project run)

-- | A name of letters, digits, dots, dashes and underscores only.
plainFolder :: T.Text -> T.Text
plainFolder name =
  let
    kept = T.map (\c -> if Char.isAsciiLower c || Char.isAsciiUpper c || Char.isDigit c || c `L.elem` ['.', '-', '_'] then c else '-') (T.strip name)
  in
    if T.null (T.filter Char.isAlphaNum kept) then T.pack "project" else T.take 60 kept

data DeliveryGet
  = DeliveryGet
  { deliveryGetProject :: ProjectId
  , deliveryGetDelivery :: DeliveryId
  }

deliveryGet :: R.Router r => R.Builder r DeliveryGet DeliveryGet
deliveryGet =
  Common.deliveryPath DeliveryGet deliveryGetProject deliveryGetDelivery

type DeliveryResponses =
  '[ Orb.Response200 LBS.ByteString
   , Orb.Response303 Orb.NoContent
   , Orb.Response404 E.HTML
   , Orb.Response409 E.HTML
   , Orb.Response500 Orb.InternalServerError
   ]

{- | A prepared delivery, offered to the browser: its bytes made from the
commit's tree exactly or read from the kept artifact (its digest checked);
then, with the project's row and the delivery's locked (a correction or
acceptance takes the same project lock), its result checked again (the Work
Unit's current result, Done, the very one prepared: 'deliveryAuthority') and
the bytes checked to be those of any earlier offer; only then is the offer
recorded and the response given. What Lockstep knows is recorded: that the
response was offered, not that it arrived; it may be downloaded again while
the result stays current, and the person says when they received it. A
refusal or failure is recorded as one, never as delivered.
-}
instance Orb.HasHandler DeliveryGet where
  type HandlerResponses DeliveryGet = DeliveryResponses
  type HandlerPermissionAction DeliveryGet = OwnerSession
  type HandlerMonad DeliveryGet = Lockstep

  routeHandler =
    Orb.Handler
      { Orb.handlerId = "Review.Delivery"
      , Orb.requestBody = Orb.EmptyRequestBody
      , Orb.requestQuery = Orb.EmptyRequestQuery
      , Orb.requestHeaders = Orb.EmptyRequestHeaders
      , Orb.handlerResponseBodies =
          Orb.responseBodies
            . Orb.addResponseBody200 (BS8.pack "application/octet-stream") id
            . Orb.addResponseBody303 Orb.textPlain (const mempty)
            . Orb.addResponseBody404 Orb.textHtml renderLazyHTML
            . Orb.addResponseBody409 Orb.textHtml renderLazyHTML
            . Orb.addResponseSchema500 Orb.internalServerErrorSchema
            $ Orb.noResponseBodies
      , Orb.mkPermissionAction = mkOwnerSession
      , Orb.handleRequest = \req owner -> do
          let
            route = Orb.reqRoute req
            project = deliveryGetProject route
          view <- loadProject (DB.entityKey (ownerWorkspace owner)) project
          found <- maybe (pure Nothing) (const (O.findEntity DB.deliveryTable (deliveryGetDelivery route))) view
          case found of
            Just entity | deliveryProject (DB.entity entity) == project -> do
              let
                key = DB.entityKey entity
                d = DB.entity entity
                fail' reason = do
                  recordFailure key reason
                  Orb.return409 =<< deliveryNotice owner "Not delivered" reason
              result <- loadResult (DB.entityKey (ownerHuman owner)) project (deliveryRun d)
              case result of
                Nothing -> fail' (T.pack "The result is no longer there.")
                Just r ->
                  case deliveryRefusal r (commitIdText (deliveryResult d)) of
                    Just reason -> fail' reason
                    Nothing -> do
                      bytes <- deliveryBytesOf project r d
                      case bytes of
                        Left reason -> fail' reason
                        Right content -> do
                          offered <- offer project key content
                          case offered of
                            Left reason -> fail' reason
                            Right () ->
                              Orb.return200WithHeaders
                                [(CI.mk (BS8.pack "Content-Disposition"), TE.encodeUtf8 (T.pack "attachment; filename=\"" <> plainFolder (deliveryName d) <> T.pack "\""))]
                                (LBS.fromStrict content)
            _ -> Orb.return404 =<< deliveryNotice owner "Not found" (T.pack "There is no such delivery in your workspace.")
      }

-- | The delivery's row, locked.
lockedDelivery :: O.MonadOrville m => DeliveryId -> m (Maybe (DB.Entity Delivery))
lockedDelivery key =
  O.findFirstEntityBy DB.deliveryTable $
    O.where_ (O.fieldEquals (O.coerceField DB.entityIdField) key)
      <> O.forRowLock (Expr.rowLockingClause Expr.updateStrength Nothing Nothing)

recordFailure :: O.MonadOrville m => DeliveryId -> T.Text -> m ()
recordFailure key reason =
  O.withTransaction $ do
    found <- lockedDelivery key
    for_ found $ \e -> O.updateEntity DB.deliveryTable key (DB.entity e) {deliveryFailure = Just reason}

{- | Records the offer of these bytes, or why not: in one transaction with the
project's row locked (as a correction or acceptance locks it) and then the
delivery's, its result is checked again ('deliveryAuthority'), and the bytes
must be those of any earlier offer.
-}
offer :: O.MonadOrville m => ProjectId -> DeliveryId -> BS.ByteString -> m (Either T.Text ())
offer project key content = do
  now <- liftIO Time.getCurrentTime
  O.withTransaction $ do
    lockProject project
    found <- lockedDelivery key
    case found of
      Nothing -> pure (Left (T.pack "The delivery is no longer there."))
      Just e -> do
        let
          d = DB.entity e
          digest = sha256Hex content
        refused <- deliveryAuthority d
        case refused of
          Just reason -> pure (Left reason)
          Nothing
            | maybe False (/= digest) (deliverySha256 d) ->
                pure (Left (T.pack "The bytes made now are not those offered before (SHA-256 " <> fromMaybe T.empty (deliverySha256 d) <> T.pack "), so they were not offered."))
            | otherwise ->
                Right ()
                  <$ O.updateEntity
                    DB.deliveryTable
                    key
                    d
                      { deliverySha256 = Just digest
                      , deliveryBytes = Just (fromIntegral (BS.length content))
                      , deliveryOfferedAt = Just now
                      , deliveryOffers = Just (fromMaybe 0 (deliveryOffers d) + 1)
                      , deliveryFailure = Nothing
                      }

data DeliveryReceivedPost
  = DeliveryReceivedPost
  { receivedProject :: ProjectId
  , receivedDelivery :: DeliveryId
  }

deliveryReceivedPost :: R.Router r => R.Builder r DeliveryReceivedPost DeliveryReceivedPost
deliveryReceivedPost =
  Common.deliveryPath DeliveryReceivedPost receivedProject receivedDelivery

{- | The person says they received the delivery in full (Lockstep cannot know
it): recorded only for one that was offered.
-}
instance Orb.HasHandler DeliveryReceivedPost where
  type HandlerRequestBody DeliveryReceivedPost = ()
  type HandlerResponses DeliveryReceivedPost = PageResponses
  type HandlerPermissionAction DeliveryReceivedPost = OwnerSession
  type HandlerMonad DeliveryReceivedPost = Lockstep

  routeHandler =
    formHandler "Review.DeliveryReceived" (V.valid ()) $ \req owner -> do
      let
        route = Orb.reqRoute req
        project = receivedProject route
      withProject owner project $ \_ -> do
        now <- liftIO Time.getCurrentTime
        recorded <- O.withTransaction $ do
          found <- lockedDelivery (receivedDelivery route)
          case found of
            Just e
              | deliveryProject (DB.entity e) == project
              , isJust (deliveryOfferedAt (DB.entity e)) -> do
                  O.updateEntity DB.deliveryTable (DB.entityKey e) (DB.entity e) {deliveryReceivedAt = Just (fromMaybe now (deliveryReceivedAt (DB.entity e)))}
                  pure (Right (deliveryRun (DB.entity e)))
            Just e | deliveryProject (DB.entity e) == project -> pure (Left (Just (deliveryRun (DB.entity e))))
            _ -> pure (Left Nothing)
        case recorded of
          Right run -> redirect (Common.runLink project run)
          Left (Just run) -> reviewResponse Orb.return409 owner project (Just run) (Just (True, T.pack "This delivery was never offered to your browser, so it cannot have been received: download it first."))
          Left Nothing -> notFound owner

-- | The delivery's bytes: the exact source of the result, or its verified artifact as kept.
deliveryBytesOf :: ProjectId -> Result -> Delivery -> Lockstep (Either T.Text BS.ByteString)
deliveryBytesOf project result d =
  case deliveryKind d of
    SourceArchive -> do
      path <- readable project
      case path of
        Left reason -> pure (Left reason)
        Right repository -> do
          made <- liftIO (sourceArchive repository (resultOf result) (T.takeWhile (/= '.') (deliveryName d)))
          after <- readable project
          pure (after >> either (\e -> Left (T.pack "The source archive could not be made: " <> e)) Right made)
    VerifiedArtifact -> do
      directory <- stateDirectory
      recorded <- runArtifactOf (resultRun result)
      case recorded of
        Just artifact
          | Just path <- artifactPath directory (Eng.artifactRunId artifact) (Eng.artifactSha256 artifact) -> do
              bytes <- liftIO (try (BS.readFile path))
              pure $ case bytes of
                Right content | sha256Hex content == Eng.artifactSha256 artifact -> Right content
                Right _ -> Left (T.pack "The kept artifact is no longer the one its verification built.")
                Left (_ :: IOException) -> Left (T.pack "The kept artifact could not be read.")
        _ -> pure (Left (T.pack "This result has no verified artifact."))

deliveryNotice :: Owner -> String -> T.Text -> Lockstep E.HTML
deliveryNotice owner title body =
  ownerPage
    owner
    ActiveNone
    (T.pack title)
    [T.pack title]
    Nothing
    [ E.div
        [classes "head"]
        [E.div [] [E.h1 [] [E.text (T.pack title)], E.p [] [E.text body]]]
    ]
