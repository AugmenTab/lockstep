{- | Phase 6 Update 5, owner decision DG08-U4-1: a human phase-gate signoff
is bound to the substantive revision of its prerequisite. A signoff
authorizes entry into one gated phase on one gate prerequisite exactly as the
approved plan states it (its content digest,
'Lockstep.Kernel.PhaseGate.GateRequirement'); 'Lockstep.Application.Tasks'
holds every unit of a gated phase until the requirement as the effective plan
now states it is signed off.

Two ways a signoff is recorded, both by a person only:

* the person's Done of the prerequisite's fix signs off every gate the
  effective plan has on it at that moment ('recordDoneSignoffsIn', inside the
  Done's own database transaction);
* the person's own signoff of one gate of the effective revision, for a
  prerequisite already Done ('signoffPhaseGate'): after a revision that
  changed the prerequisite, or one that added a gate on a prerequisite Done
  before it. Nothing is reopened or redone, and the earlier Done and signoffs
  stay exactly as recorded.

A request naming a revision that is not the effective one is refused; a
replayed key gives the recorded signoff; a second signoff of a requirement
already signed off settles to the recorded one (nothing is recorded under its
key, so a retry of it settles the same way, and the key itself binds no
request). Nothing is inferred: a Done
made before this record existed, or before its gate was in the plan, signs
off nothing new.
-}
module Lockstep.Application.PhaseSignoffs
  ( SignoffRequest (..)
  , SignoffView (..)
  , signoffPhaseGate
  , recordDoneSignoffsIn
  , requestText
  ) where

import Control.Monad (unless)
import Data.List qualified as L
import Data.Maybe (fromMaybe)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (Show, show)

import Lockstep.Application.Command (IdempotencyKey, idempotencyKeyText)
import Lockstep.Application.Conversation (Sender (..))
import Lockstep.Application.Database (DatabaseRuntime, NotReadyReason, Readiness (..), checkReadiness, withDatabase)
import Lockstep.Application.Identity (newUuid)
import Lockstep.Application.PlanDocument (decodePlanDocumentText)
import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Application.Tasks (TaskView (..), findTaskIn, fixFactOf)
import Lockstep.Kernel.Dispatch (FixFact (..))
import Lockstep.Kernel.Identity (PlanRevisionId, ProjectId (..), TaskId, TransactionId (..), Uuid, identityText, parseIdentity)
import Lockstep.Kernel.PhaseGate (GateRequirement (..), gateRequirements)
import Lockstep.Kernel.Plan (PlanDocument, unitKeyText)
import Lockstep.Kernel.Profile (Hasher (..), contentDigestText)
import Lockstep.Persistence.Dispatch qualified as Dispatches
import Lockstep.Persistence.Integrity (integrityViolation)
import Lockstep.Persistence.PhaseSignoffs qualified as Store
import Lockstep.Persistence.Plans qualified as Plans
import Lockstep.Persistence.Tasks qualified as Tasks
import Lockstep.Persistence.Transactions qualified as Transactions

-- | The person's signoff of one gate of the effective revision, named by its number and digest.
data SignoffRequest
  = SignoffRequest
  { signoffKey :: IdempotencyKey
  , signoffProject :: T.Text
  , signoffRevisionNumber :: Int
  , signoffRevisionDigest :: T.Text
  , signoffPrerequisite :: T.Text
  -- ^ The gate prerequisite's unit key.
  , signoffPhase :: T.Text
  -- ^ The gated phase.
  }
  deriving (Eq, Show)

data SignoffView
  = SignoffView
  { viewPrerequisite :: T.Text
  , viewPhase :: T.Text
  , viewDigest :: T.Text
  , viewSource :: T.Text
  , viewRecordedNow :: Bool
  -- ^ False for a replayed key, or a requirement already signed off.
  }
  deriving (Eq, Show)

whenReady :: DatabaseRuntime -> IO (Either NotReadyReason a) -> IO (Either NotReadyReason a)
whenReady runtime action = do
  readiness <- checkReadiness (Just runtime)
  case readiness of
    NotReady reason -> pure (Left reason)
    Ready _ -> action

refuse :: String -> Either T.Text a
refuse =
  Left . T.pack

sha256Text :: T.Text -> T.Text
sha256Text text =
  case sha256Hasher of
    Hasher f -> contentDigestText (f text)

-- | The canonical text of a signoff request (its idempotency digest).
requestText :: SignoffRequest -> T.Text
requestText r =
  T.concat
    [ T.pack "lockstep-phase-signoff 1\n"
    , T.pack "project " <> signoffProject r <> T.pack "\n"
    , T.pack "revision " <> T.pack (show (signoffRevisionNumber r)) <> T.pack " " <> signoffRevisionDigest r <> T.pack "\n"
    , T.pack "prerequisite " <> signoffPrerequisite r <> T.pack "\n"
    , T.pack "phase " <> signoffPhase r <> T.pack "\n"
    ]

viewOf :: Bool -> Store.SignoffRow -> SignoffView
viewOf now row =
  SignoffView
    { viewPrerequisite = Store.signoffRowPrerequisiteKey row
    , viewPhase = Store.signoffRowPhase row
    , viewDigest = Store.signoffRowDigest row
    , viewSource = Store.signoffRowSource row
    , viewRecordedNow = now
    }

-- | The effective revision's stored document; one that does not decode is an integrity violation.
documentOf :: Plans.RevisionRow -> O.Orville PlanDocument
documentOf revision =
  either (const (integrityViolation "the effective plan revision does not decode")) pure (decodePlanDocumentText (Plans.revisionRowDocument revision))

{- | Whether the person accepted the task's work: its latest fix is Done, or
its Ticket is done with no newer fix under way, accepted or invalidated
(R-U5-A7: a done Ticket alone is not read past newer work).
-}
doneIn :: TaskId -> O.Orville Bool
doneIn tid = do
  fix <- fixFactOf tid
  task <- findTaskIn tid
  let
    ticketDone = either (const False) ((== T.pack "done") . taskState) (fromMaybe (Left T.empty) task)
  pure (fix == FixDone || (ticketDone && fix `L.notElem` [FixUnderWay, FixAccepted, FixAcceptanceInvalidated]))

{- | The person's signoff of one gate of the effective revision. Refused:
@not-authorized@ (anyone but a person); @unknown-project@;
@no-effective-plan@; @superseded@ (a revision that is not the effective one)
and @stale-digest@ (its number with another digest), so an approval of a
superseded plan never authorizes the current one; @unknown-gate@ (the
effective plan has no gate on this prerequisite into this phase);
@prerequisite-not-done@ (the person has not accepted its work: their Done
signs it off then); @key-conflict@.
-}
signoffPhaseGate :: DatabaseRuntime -> Sender -> T.Text -> SignoffRequest -> IO (Either NotReadyReason (Either T.Text SignoffView))
signoffPhaseGate runtime sender actor request =
  whenReady runtime $
    case (sender, parseIdentity (signoffProject request)) of
      (SenderHuman _, _) | T.null (T.strip actor) -> pure (Right (refuse "not-authorized"))
      (SenderHuman _, Just project) -> do
        u <- newUuid
        withDatabase runtime . O.withTransaction $ do
          Tasks.lockTasks
          Plans.lockPlans
          Store.lockSignoffs
          let
            keyText = idempotencyKeyText (signoffKey request)
            digest = sha256Text (requestText request)
          byKey <- Store.findSignoffByKey keyText
          case byKey of
            Just row
              | Store.signoffRowRequestDigest row == digest -> pure (Right (viewOf False row))
              | otherwise -> pure (refuse "key-conflict")
            Nothing -> decided u project keyText digest
      (SenderHuman _, Nothing) -> pure (Right (refuse "unknown-project"))
      _ -> pure (Right (refuse "not-authorized"))
 where
  decided u project keyText digest = do
    plan <- Plans.findPlanOf project
    revisions <- maybe (pure []) (Plans.planRevisions . Plans.planRowId) plan
    effective <- Plans.effectiveRevision project
    case (plan, effective) of
      (Nothing, _) -> pure (refuse "no-effective-plan")
      (_, Nothing) -> pure (refuse "no-effective-plan")
      (Just _, Just revision)
        | fromIntegral (Plans.revisionRowNumber revision) /= signoffRevisionNumber request ->
            pure (refuse (if L.any ((== signoffRevisionNumber request) . fromIntegral . Plans.revisionRowNumber) revisions then "superseded" else "unknown-revision"))
        | Plans.revisionRowDigest revision /= signoffRevisionDigest request -> pure (refuse "stale-digest")
        | otherwise -> do
            document <- documentOf revision
            units <- Plans.revisionUnits (Plans.revisionRowId revision)
            let
              wanted r = unitKeyText (requirementPrerequisite r) == signoffPrerequisite request && requirementPhase r == signoffPhase request
              task = Plans.unitRowTask <$> L.find ((== signoffPrerequisite request) . Plans.unitRowKey) units
            case (L.find wanted (gateRequirements sha256Hasher document), task) of
              (Just requirement, Just tid) -> do
                done <- doneIn tid
                if not done
                  then pure (refuse "prerequisite-not-done")
                  else do
                    existing <- requirementRow project requirement
                    case existing of
                      Just row -> pure (Right (viewOf False row))
                      Nothing -> do
                        let
                          row = signoffRow u keyText digest project (Plans.revisionRowId revision) tid requirement (T.pack "signoff") Nothing actor
                        Store.insertSignoff row
                        pure (Right (viewOf True row))
              _ -> pure (refuse "unknown-gate")

requirementRow :: ProjectId -> GateRequirement -> O.Orville (Maybe Store.SignoffRow)
requirementRow project r =
  Store.findSignoffFor project (unitKeyText (requirementPrerequisite r)) (requirementPhase r) (requirementDigest r)

signoffRow :: Uuid -> T.Text -> T.Text -> ProjectId -> PlanRevisionId -> TaskId -> GateRequirement -> T.Text -> Maybe TransactionId -> T.Text -> Store.SignoffRow
signoffRow u keyText digest project revision tid r source tx actor =
  Store.SignoffRow
    { Store.signoffRowId = u
    , Store.signoffRowKey = keyText
    , Store.signoffRowRequestDigest = digest
    , Store.signoffRowProject = project
    , Store.signoffRowRevision = revision
    , Store.signoffRowPrerequisiteKey = unitKeyText (requirementPrerequisite r)
    , Store.signoffRowPrerequisiteTask = tid
    , Store.signoffRowPhase = requirementPhase r
    , Store.signoffRowDigest = requirementDigest r
    , Store.signoffRowSource = source
    , Store.signoffRowTransaction = tx
    , Store.signoffRowActor = T.take 200 actor
    }

{- | The person's Done of this transaction's fix (called inside the Done's
database transaction, after it applied): it signs off every gate the
effective plan has on the fix's unit, as the plan states that unit now. A fix
of a task the effective plan has no gate on records nothing. Serialized with
other signoff writers ('Store.lockSignoffs', taken last); a requirement
already signed off is left as it is.
-}
recordDoneSignoffsIn :: TransactionId -> O.Orville ()
recordDoneSignoffsIn txId = do
  tx <- Transactions.findTransaction txId
  task <- maybe (pure Nothing) (Tasks.findTaskRow . Transactions.txRowTask) tx
  case (tx, task) of
    (Just t, Just row) -> do
      let
        project = Tasks.rowProjectId row
        tid = Transactions.txRowTask t
      effective <- Plans.effectiveRevision project
      case effective of
        Nothing -> pure ()
        Just revision -> do
          document <- documentOf revision
          units <- Plans.revisionUnits (Plans.revisionRowId revision)
          -- R-U5-A2: the work was accepted against the unit as it stood when the scheduler handed it over. A
          -- requirement whose digest is not that one (the unit changed in between, e.g. withdrawn and re-added) is not
          -- signed off by this Done: its gate shows signoff-required. A person's own hand-over records no revision;
          -- the effective one stands for it (a residual, recorded in the Update 5 review).
          dispatched <- Dispatches.dispatchOfWorkOrder (Transactions.txRowWorkOrder t)
          handedDigests <-
            traverse
              (\d -> fmap (\u -> (Plans.unitRowKey u, Plans.unitRowDigest u)) <$> Plans.revisionUnits (Dispatches.dispatchRowRevision d))
              dispatched
          let
            keys = [Plans.unitRowKey u | u <- units, Plans.unitRowTask u == tid]
            acceptedAgainst r =
              case handedDigests of
                Nothing -> True
                Just digests -> L.lookup (unitKeyText (requirementPrerequisite r)) digests == Just (requirementDigest r)
            signed = [r | r <- gateRequirements sha256Hasher document, unitKeyText (requirementPrerequisite r) `L.elem` keys, acceptedAgainst r]
          unless (L.null signed) $ do
            Store.lockSignoffs
            traverse_
              ( \r -> do
                  existing <- requirementRow project r
                  case existing of
                    Just _ -> pure ()
                    Nothing -> do
                      u <- liftIO newUuid
                      let
                        requested = T.intercalate (T.pack "\n") [T.pack "done", identityText txId, unitKeyText (requirementPrerequisite r), requirementPhase r, requirementDigest r]
                        digest = sha256Text requested
                      Store.insertSignoff (signoffRow u (T.pack "done:" <> digest) digest project (Plans.revisionRowId revision) tid r (T.pack "done") (Just txId) (T.pack "Human"))
              )
              signed
    _ -> pure ()
