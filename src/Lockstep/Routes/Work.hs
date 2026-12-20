{-# LANGUAGE TypeFamilies #-}

{- | Work Units: adding a direct request, the editor, saving, moving, and
dependencies. Every change names the revision the page showed; a change to a
unit that has changed since is refused as stale, and the page is shown again
with the latest queue. The rules (which moves are allowed, no cycles, no
cross-project dependencies) are checked on the server by
"Lockstep.WorkQueue".
-}
module Lockstep.Routes.Work
  ( NewWork (..)
  , newWork
  , CreateWork (..)
  , createWork
  , WorkUnitGet (..)
  , workUnitGet
  , WorkUnitSave (..)
  , workUnitSave
  , WorkUnitMove (..)
  , workUnitMove
  , DependencyAdd (..)
  , dependencyAdd
  , DependencyRemove (..)
  , dependencyRemove
  ) where

import Beeline.Routing qualified as R
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified

import Lockstep.Components.Board (ReturnTo (..), newWorkForm, returnToText, workEditor)
import Lockstep.Components.Page (Active (..), Drawer (..))
import Lockstep.Components.Pages (ProjectTab (..), projectPage)
import Lockstep.Data.Identity (identityValidator)
import Lockstep.Data.Project qualified as Project
import Lockstep.Data.WorkUnit qualified as WorkUnit
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Handler (OwnerSession)
import Lockstep.Kernel.Identity (DependencyId, ProjectId, WorkUnitId)
import Lockstep.Kernel.Queue (Column (..), DependencyKind (..), dependencyKindText)
import Lockstep.Projects (ProjectView (..))
import Lockstep.Routes.Common qualified as Common
import Lockstep.Routes.Respond (PageResponses, Respond, formHandler, installation, notFound, ownerHandler, ownerPage, redirect, viewName, withProject)
import Lockstep.Session (Owner (..))
import Lockstep.Types (Lockstep)
import Lockstep.Validation qualified as V
import Lockstep.WorkQueue (NewUnit (..), Outcome (..), Queue (..), UnitEdit (..), addDependency, createUnit, findOwnedUnit, moveUnit, removeDependency, saveUnit)

-- Adding work ------------------------------------------------------------------

newtype NewWork
  = NewWork {newWorkProject :: ProjectId}

newWork :: R.Router r => R.Builder r NewWork NewWork
newWork =
  Common.newWorkPath NewWork newWorkProject

instance Orb.HasHandler NewWork where
  type HandlerResponses NewWork = PageResponses
  type HandlerPermissionAction NewWork = OwnerSession
  type HandlerMonad NewWork = Lockstep

  routeHandler =
    ownerHandler "Work.New" $ \req owner ->
      withProject owner (newWorkProject (Orb.reqRoute req)) $ \view ->
        newWorkResponse Orb.return200 owner view (NewWorkRequest T.empty T.empty T.empty Backlog) Nothing

-- | What the form for new work sent, as typed.
data NewWorkRequest
  = NewWorkRequest
  { newWorkTitle :: T.Text
  , newWorkDescription :: T.Text
  , newWorkAcceptance :: T.Text
  , newWorkColumn :: Column
  }

newtype CreateWork
  = CreateWork {createWorkProject :: ProjectId}

createWork :: R.Router r => R.Builder r CreateWork CreateWork
createWork =
  Common.workPath CreateWork createWorkProject

instance Orb.HasHandler CreateWork where
  type HandlerRequestBody CreateWork = NewWorkRequest
  type HandlerResponses CreateWork = PageResponses
  type HandlerPermissionAction CreateWork = OwnerSession
  type HandlerMonad CreateWork = Lockstep

  routeHandler =
    formHandler
      "Work.Create"
      ( NewWorkRequest
          <$> V.optionalText F.titleField
          <*> V.optionalText F.descriptionField
          <*> V.optionalText F.acceptanceField
          <*> V.required F.columnField WorkUnit.columnValidator
      )
      $ \req owner ->
        withProject owner (createWorkProject (Orb.reqRoute req)) $ \view -> do
          let
            body = Orb.reqBody req
            project = DB.entityKey (viewProject view)
          case WorkUnit.workUnitTitleFromText (newWorkTitle body) of
            Left problem -> newWorkResponse Orb.return422 owner view body (Just (T.pack problem))
            Right title -> do
              created <-
                createUnit (DB.entityKey (ownerHuman owner)) project $
                  NewUnit
                    { newTitle = title
                    , newDescription = T.strip (newWorkDescription body)
                    , newAcceptance = T.strip (newWorkAcceptance body)
                    , newColumn = newWorkColumn body
                    }
              case created of
                Left problem -> newWorkResponse Orb.return422 owner view body (Just problem)
                Right _ -> redirect (Common.projectQueueLink project)

newWorkResponse :: (E.HTML -> Respond) -> Owner -> ProjectView -> NewWorkRequest -> Maybe T.Text -> Respond
newWorkResponse status owner view body problem =
  queuePage status owner view Nothing . Just $
    Drawer
      { drawerLabel = T.pack "Add work"
      , drawerClose = Common.projectQueueLink (DB.entityKey (viewProject view))
      , drawerWide = True
      , drawerContent =
          newWorkForm
            (viewName view)
            (DB.entityKey (viewProject view))
            (fmap ((,) True) problem)
            (newWorkTitle body, newWorkDescription body, newWorkAcceptance body, newWorkColumn body)
      }

-- The editor -------------------------------------------------------------------

newtype WorkUnitGet
  = WorkUnitGet {workUnitGetUnit :: WorkUnitId}

workUnitGet :: R.Router r => R.Builder r WorkUnitGet WorkUnitGet
workUnitGet =
  Common.workUnitPath WorkUnitGet workUnitGetUnit

instance Orb.HasHandler WorkUnitGet where
  type HandlerResponses WorkUnitGet = PageResponses
  type HandlerPermissionAction WorkUnitGet = OwnerSession
  type HandlerMonad WorkUnitGet = Lockstep

  routeHandler =
    ownerHandler "Work.Unit.Get" $ \req owner ->
      editorResponse Orb.return200 owner (workUnitGetUnit (Orb.reqRoute req)) Nothing

{- | The queue with the unit's editor open, loaded fresh, so after a refusal
the person sees the stored state and the reason.
-}
editorResponse :: (E.HTML -> Respond) -> Owner -> WorkUnitId -> Maybe (Bool, T.Text) -> Respond
editorResponse status owner unit message = do
  owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
  case owned of
    Nothing -> notFound owner
    Just (project, _) ->
      withProject owner (DB.entityKey project) $ \view ->
        case L.find ((== unit) . DB.entityKey) (queueUnits (viewQueue view)) of
          Nothing -> notFound owner
          Just current ->
            queuePage status owner view Nothing . Just $
              Drawer
                { drawerLabel = T.pack "Work Unit"
                , drawerClose = Common.projectQueueLink (DB.entityKey project)
                , drawerWide = True
                , drawerContent = workEditor (viewName view) (viewQueue view) current message
                }

data SaveRequest
  = SaveRequest
  { saveRevision :: WorkUnit.Revision
  , saveTitle :: T.Text
  , saveDescription :: T.Text
  , saveAcceptance :: T.Text
  , saveColumn :: Column
  }

newtype WorkUnitSave
  = WorkUnitSave {workUnitSaveUnit :: WorkUnitId}

workUnitSave :: R.Router r => R.Builder r WorkUnitSave WorkUnitSave
workUnitSave =
  Common.workUnitPath WorkUnitSave workUnitSaveUnit

instance Orb.HasHandler WorkUnitSave where
  type HandlerRequestBody WorkUnitSave = SaveRequest
  type HandlerResponses WorkUnitSave = PageResponses
  type HandlerPermissionAction WorkUnitSave = OwnerSession
  type HandlerMonad WorkUnitSave = Lockstep

  routeHandler =
    formHandler
      "Work.Unit.Save"
      ( SaveRequest
          <$> V.required F.revisionField WorkUnit.revisionValidator
          <*> V.optionalText F.titleField
          <*> V.optionalText F.descriptionField
          <*> V.optionalText F.acceptanceField
          <*> V.required F.columnField WorkUnit.columnValidator
      )
      $ \req owner -> do
        let
          unit = workUnitSaveUnit (Orb.reqRoute req)
          body = Orb.reqBody req
        ifOwned owner unit $
          case WorkUnit.workUnitTitleFromText (saveTitle body) of
            Left problem -> editorResponse Orb.return422 owner unit (Just (True, T.pack problem))
            Right title -> do
              outcome <-
                saveUnit unit (saveRevision body) $
                  UnitEdit
                    { editTitle = title
                    , editDescription = T.strip (saveDescription body)
                    , editAcceptance = T.strip (saveAcceptance body)
                    , editColumn = saveColumn body
                    }
              afterChange owner unit ReturnEditor outcome

-- Moving -----------------------------------------------------------------------

data MoveRequest
  = MoveRequest
  { moveRevision :: WorkUnit.Revision
  , moveQueueRevision :: Project.QueueRevision
  , moveColumn :: Column
  , movePosition :: Int
  , moveReturn :: ReturnTo
  }

newtype WorkUnitMove
  = WorkUnitMove {workUnitMoveUnit :: WorkUnitId}

workUnitMove :: R.Router r => R.Builder r WorkUnitMove WorkUnitMove
workUnitMove =
  Common.workMovePath WorkUnitMove workUnitMoveUnit

instance Orb.HasHandler WorkUnitMove where
  type HandlerRequestBody WorkUnitMove = MoveRequest
  type HandlerResponses WorkUnitMove = PageResponses
  type HandlerPermissionAction WorkUnitMove = OwnerSession
  type HandlerMonad WorkUnitMove = Lockstep

  routeHandler =
    formHandler
      "Work.Unit.Move"
      ( MoveRequest
          <$> V.required F.revisionField WorkUnit.revisionValidator
          <*> V.required F.queueRevisionField Project.queueRevisionValidator
          <*> V.required F.columnField WorkUnit.columnValidator
          <*> V.required F.positionField V.integral
          <*> V.withDefault ReturnQueue (V.optional F.returnField (V.boundedEnum returnToText))
      )
      $ \req owner -> do
        let
          unit = workUnitMoveUnit (Orb.reqRoute req)
          body = Orb.reqBody req
        ifOwned owner unit $
          afterChange owner unit (moveReturn body)
            =<< moveUnit unit (moveRevision body) (moveQueueRevision body) (moveColumn body) (movePosition body)

-- Dependencies -----------------------------------------------------------------

data DependencyRequest
  = DependencyRequest
  { dependencyRevision :: WorkUnit.Revision
  , dependencyPrerequisite :: WorkUnitId
  , dependencyKind :: DependencyKind
  }

newtype DependencyAdd
  = DependencyAdd {dependencyAddUnit :: WorkUnitId}

dependencyAdd :: R.Router r => R.Builder r DependencyAdd DependencyAdd
dependencyAdd =
  Common.workDependenciesPath DependencyAdd dependencyAddUnit

instance Orb.HasHandler DependencyAdd where
  type HandlerRequestBody DependencyAdd = DependencyRequest
  type HandlerResponses DependencyAdd = PageResponses
  type HandlerPermissionAction DependencyAdd = OwnerSession
  type HandlerMonad DependencyAdd = Lockstep

  routeHandler =
    formHandler
      "Work.Dependency.Add"
      ( DependencyRequest
          <$> V.required F.revisionField WorkUnit.revisionValidator
          <*> V.required F.prerequisiteField identityValidator
          <*> V.withDefault Technical (V.optional F.dependencyKindField (V.boundedEnum dependencyKindText))
      )
      $ \req owner -> do
        let
          unit = dependencyAddUnit (Orb.reqRoute req)
          body = Orb.reqBody req
        ifOwned owner unit $
          afterChange owner unit ReturnEditor
            =<< addDependency unit (dependencyRevision body) (dependencyPrerequisite body) (dependencyKind body)

data DependencyRemove
  = DependencyRemove
  { dependencyRemoveUnit :: WorkUnitId
  , dependencyRemoveDependency :: DependencyId
  }

dependencyRemove :: R.Router r => R.Builder r DependencyRemove DependencyRemove
dependencyRemove =
  Common.workDependencyRemovePath DependencyRemove dependencyRemoveUnit dependencyRemoveDependency

instance Orb.HasHandler DependencyRemove where
  type HandlerRequestBody DependencyRemove = WorkUnit.Revision
  type HandlerResponses DependencyRemove = PageResponses
  type HandlerPermissionAction DependencyRemove = OwnerSession
  type HandlerMonad DependencyRemove = Lockstep

  routeHandler =
    formHandler "Work.Dependency.Remove" (V.required F.revisionField WorkUnit.revisionValidator) $ \req owner -> do
      let
        route = Orb.reqRoute req
        unit = dependencyRemoveUnit route
      ifOwned owner unit $
        afterChange owner unit ReturnEditor
          =<< removeDependency unit (Orb.reqBody req) (dependencyRemoveDependency route)

-- Shared -----------------------------------------------------------------------

{- | After a change: see its result where it was made, or that page again
with the reason it was refused.
-}
afterChange :: Owner -> WorkUnitId -> ReturnTo -> Outcome -> Respond
afterChange owner unit returnTo outcome =
  case outcome of
    Applied ->
      case returnTo of
        ReturnEditor -> redirect (Common.workUnitLink unit)
        _ -> do
          owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
          case (owned, returnTo) of
            (Just (project, _), ReturnOverview) -> redirect (Common.projectLink (DB.entityKey project))
            (Just (project, _), _) -> redirect (Common.projectQueueLink (DB.entityKey project))
            (Nothing, _) -> notFound owner
    Missing -> notFound owner
    Stale -> refused (T.pack "This Work Unit or the queue's order changed since this page was shown. The latest version is shown now; make your change again.")
    Refused reason -> refused reason
 where
  refused reason =
    case returnTo of
      ReturnEditor -> editorResponse Orb.return409 owner unit (Just (True, reason))
      _ -> do
        owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
        case owned of
          Nothing -> notFound owner
          Just (project, _) ->
            withProject owner (DB.entityKey project) $ \view -> do
              found <- installation
              Orb.return409
                =<< ownerPage
                  owner
                  (ActiveProject (DB.entityKey project))
                  (viewName view)
                  [T.pack "Projects", viewName view]
                  Nothing
                  (projectPage view (if returnTo == ReturnOverview then OverviewTab found else QueueTab found) (Just (True, reason)))

-- | Only units of the owner's workspace can be changed; others are not found.
ifOwned :: Owner -> WorkUnitId -> Respond -> Respond
ifOwned owner unit continue = do
  owned <- findOwnedUnit (DB.entityKey (ownerWorkspace owner)) unit
  maybe (notFound owner) (const continue) owned

queuePage :: (E.HTML -> Respond) -> Owner -> ProjectView -> Maybe (Bool, T.Text) -> Maybe Drawer -> Respond
queuePage status owner view message drawer = do
  found <- installation
  status
    =<< ownerPage
      owner
      (ActiveProject (DB.entityKey (viewProject view)))
      (viewName view)
      [T.pack "Projects", viewName view, T.pack "Work queue"]
      drawer
      (projectPage view (QueueTab found) message)
