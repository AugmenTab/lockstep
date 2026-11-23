{- | Tasks in projects (contract C-P3.6 K1, K2, K5). A task is a C-P2.2 Ticket
plus a task row (what done looks like, priority, revision) and its dependencies
on other tasks of the same project. Creating and editing happen in one
transaction under the task lock; ready, block, unblock and cancel are the
C-P2.2 'decideTicket' with principal Human. Nothing here creates a Work Order,
schedules or runs anything.
-}
module Lockstep.Application.Tasks
  ( NewTask (..)
  , TaskEdit (..)
  , TaskDecision (..)
  , TaskView (..)
  , createTask
  , editTask
  , decideTask
  , cancelUnstartedIn
  , listTasks
  , listAllTasks
  , findTask
  , findTaskById
  , findTaskIn
  , projectTaskReader
  , findTaskWithProjectIn
  , fixFactOf
  , basisCandidates
  , mostImportantReadyTask
  , requestDigest
  ) where

import Data.List qualified as L
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import Text.Show (Show)

import Lockstep.Application.Command (IdempotencyKey, idempotencyKeyText)
import Lockstep.Application.Database (DatabaseRuntime, NotReadyReason, Readiness (..), checkReadiness, withDatabase)
import Lockstep.Application.Identity (newUuid)
import Lockstep.Application.Invalidations (invalidationOf)
import Lockstep.Application.Ledger (createTicketIn, decideTicketIn, reviseTicketIn, ticketFactsIn)
import Lockstep.Application.LedgerRefusal (LedgerError (..), LedgerRefusal (StaleRevision), ledgerRefusalCode)
import Lockstep.Application.PlanDocument (decodePlanDocumentText)
import Lockstep.Application.Profiles (sha256Hasher)
import Lockstep.Kernel.Dispatch (BasisSource (..), FixFact (..), PrerequisiteFact (..), basisCommits, prerequisiteSatisfied, readinessWith)
import Lockstep.Kernel.Evidence (mkHumanSignoff)
import Lockstep.Kernel.Identity (ProjectId (..), TaskId (..), TicketId (..), TransactionId, WorkOrderId, identityText, parseIdentity)
import Lockstep.Kernel.PhaseGate (GateRequirement (..), gateHolds, gateRequirements, unsignedHolds)
import Lockstep.Kernel.Plan (EdgeKind (HumanAcceptance), parseEdgeKind, unitKeyText)
import Lockstep.Kernel.Profile (Hasher (..), contentDigestText)
import Lockstep.Kernel.Task
  ( Priority
  , TaskReadiness
  , TaskTitle
  , createsCycleOf
  , mkAcceptance
  , mkTaskTitle
  , mostImportantReady
  , priorityValue
  , taskRequestText
  , taskRuleCode
  , taskTitleText
  )
import Lockstep.Kernel.Ticket (TicketInput (..))
import Lockstep.Kernel.Transaction (TxState (..))
import Lockstep.Kernel.Transition (Command (..), Principal (Human))
import Lockstep.Persistence.Execution qualified as Execution
import Lockstep.Persistence.Integrity (integrityViolation)
import Lockstep.Persistence.PhaseSignoffs qualified as Signoffs
import Lockstep.Persistence.Plans qualified as Plans
import Lockstep.Persistence.Projects qualified as Projects
import Lockstep.Persistence.Tasks qualified as Store
import Lockstep.Persistence.Transactions qualified as Transactions

data NewTask
  = NewTask
  { newTaskKey :: IdempotencyKey
  , newTaskProject :: T.Text
  , newTaskTitle :: T.Text
  , newTaskAcceptance :: T.Text
  , newTaskPriority :: Priority
  , newTaskDependencies :: [T.Text]
  }

data TaskEdit
  = TaskEdit
  { editTitle :: T.Text
  , editAcceptance :: T.Text
  , editPriority :: Priority
  , editDependencies :: [T.Text]
  }

data TaskDecision
  = MarkReady
  | BlockTask T.Text
  | UnblockTask
  | CancelTask
  deriving (Eq, Show)

data TaskView
  = TaskView
  { taskId :: T.Text
  , taskProject :: T.Text
  , taskTitle :: T.Text
  , taskAcceptance :: T.Text
  , taskPriority :: Int
  , taskState :: T.Text
  , taskBlockReason :: Maybe T.Text
  , taskDependencies :: [T.Text]
  , taskReadinessOf :: TaskReadiness
  , taskRevision :: Int64
  , taskTicketRevision :: Int
  , taskKey :: TaskId
  -- ^ The typed identities 'taskId' and 'taskProject' are the text of (frozen-test boundaries).
  , taskProjectKey :: ProjectId
  }
  deriving (Eq, Show)

maxDependencies :: Int
maxDependencies =
  20

whenReady :: DatabaseRuntime -> IO (Either NotReadyReason a) -> IO (Either NotReadyReason a)
whenReady runtime action = do
  readiness <- checkReadiness (Just runtime)
  case readiness of
    NotReady reason -> pure (Left reason)
    Ready _ -> action

refuse :: String -> Either T.Text a
refuse =
  Left . T.pack

{- | A Ledger step inside a task transaction: its refusal is the task's
refusal code; stored state that does not reproduce aborts the transaction
(an integrity violation, never a refusal the caller could act on).
-}
ledgerStep :: Either LedgerError a -> O.Orville (Either T.Text a)
ledgerStep result =
  case result of
    Right value -> pure (Right value)
    Left (LedgerRefusedBy refusal) -> pure (Left (ledgerRefusalCode refusal))
    Left (LedgerCorrupt message) -> integrityViolation (T.unpack message)

{- | A task's Ticket: the two are made together with one UUID (C-P3.6 K2), so
the Ticket of a task is the identity of the same UUID, as a Ticket.
-}
taskTicket :: TaskId -> TicketId
taskTicket (TaskId u) =
  TicketId u

{- | C-P6.5 S1: where a task's fix stands, and its transaction: none without a
hand-over; under way from the hand-over until it is accepted, done or stopped.
-}
fixOf :: TaskId -> O.Orville (FixFact, Maybe Transactions.TransactionRow)
fixOf tid = do
  admission <- Execution.findAdmissionByTask tid
  case admission of
    Nothing -> pure (NoFix, Nothing)
    Just a -> do
      tx <- Transactions.findTransactionByWorkOrder (Execution.admissionRowWorkOrder a)
      -- C-P6.7 V3: an accepted fix that stopped counting satisfies nothing.
      invalid <- maybe (pure Nothing) (invalidationOf . Transactions.txRowId) tx
      pure (maybe FixUnderWay (stateFact invalid . Transactions.txRowState) tx, tx)
 where
  stateFact invalid state =
    case state of
      Running _ -> FixUnderWay
      Halted _ _ -> FixUnderWay
      Accepted
        | isJust invalid -> FixAcceptanceInvalidated
        | otherwise -> FixAccepted
      Done -> FixDone
      Stopped _ -> FixStopped

-- | C-P6.5 S1: where a task's fix stands, inside the caller's transaction.
fixFactOf :: TaskId -> O.Orville FixFact
fixFactOf tid =
  fst <$> fixOf tid

{- | The effective plan's units and edges of a project, by task: which units
are provisional, each edge's kind, and (Update 4, A-U3-1) the human gates that
hold each unit of a gated phase.
-}
data PlanLinks
  = PlanLinks
  { linkProvisional :: [(TaskId, Bool)]
  , linkEdges :: [((TaskId, TaskId), EdgeKind)]
  , linkGates :: [(TaskId, [TaskId])]
  -- ^ DG-08: each unit of a gated phase, with the gates' prerequisites whose Done releases it.
  , linkUnsigned :: [(TaskId, [TaskId])]
  {- ^ Update 5 (DG08-U4-1): each unit of a gated phase, with the gate
  prerequisites whose requirement as the effective plan now states it has no
  recorded signoff ('Lockstep.Kernel.PhaseGate.unsignedHolds').
  -}
  }

noLinks :: PlanLinks
noLinks =
  PlanLinks [] [] [] []

planLinks :: ProjectId -> O.Orville PlanLinks
planLinks project = do
  effective <- Plans.effectiveRevision project
  case effective of
    Nothing -> pure noLinks
    Just revision -> do
      units <- Plans.revisionUnits (Plans.revisionRowId revision)
      edges <- Plans.revisionEdges (Plans.revisionRowId revision)
      -- The approved document is the gates' authority; one that does not decode is never read as "no gate".
      document <- either (const (integrityViolation "the effective plan revision does not decode")) pure (decodePlanDocumentText (Plans.revisionRowDocument revision))
      -- DG08-U4-1: the signoffs recorded for the project, matched to what the effective plan's gates require now.
      signoffs <- Signoffs.projectSignoffs project
      let
        taskOf k = Plans.unitRowTask <$> L.find ((== k) . Plans.unitRowKey) units
        taskOfKey = taskOf . unitKeyText
        holdsOf = traverse (\(u, ps) -> (,) <$> taskOfKey u <*> traverse taskOfKey ps)
        recorded r =
          L.any
            ( \s ->
                Signoffs.signoffRowPrerequisiteKey s == unitKeyText (requirementPrerequisite r)
                  && Signoffs.signoffRowPhase s == requirementPhase r
                  && Signoffs.signoffRowDigest s == requirementDigest r
            )
            signoffs
        signed = L.filter recorded (gateRequirements sha256Hasher document)
      -- A gate whose unit or prerequisite has no task could release nothing: an integrity violation, never read as open.
      gates <- maybe (integrityViolation "a gated unit of the effective plan has no task") pure (holdsOf (gateHolds document))
      unsigned <- maybe (integrityViolation "a gated unit of the effective plan has no task") pure (holdsOf (unsignedHolds sha256Hasher document signed))
      pure
        PlanLinks
          { linkProvisional = [(Plans.unitRowTask u, Plans.unitRowProvisional u) | u <- units]
          , -- A stored kind that does not read is no kind: the edge then needs the person's Done (S1).
            linkEdges =
              [ ((dependent, prerequisite), kind)
              | e <- edges
              , Just dependent <- [taskOf (Plans.edgeRowDependent e)]
              , Just prerequisite <- [taskOf (Plans.edgeRowPrerequisite e)]
              , Just kind <- [parseEdgeKind (Plans.edgeRowKind e)]
              ]
          , linkGates = gates
          , linkUnsigned = unsigned
          }

{- | The plan links a task's readiness needs. Update 4 (A-U3-1): always read,
because a unit of a gated phase is held by the gate even when it has no
dependency at all.
-}
linksFor :: Store.TaskRow -> O.Orville PlanLinks
linksFor row =
  planLinks (Store.rowProjectId row)

-- | DG-08: the gate prerequisites that hold this task (none outside a gated phase).
gatePrerequisitesOf :: PlanLinks -> TaskId -> [TaskId]
gatePrerequisitesOf links tid =
  fromMaybe [] (L.lookup tid (linkGates links))

-- | A task's prerequisites (its dependencies, given) as S1 reads them, each with its fix's transaction.
prerequisitesOf :: PlanLinks -> Store.TaskRow -> [TaskId] -> O.Orville (Either T.Text [(PrerequisiteFact, Maybe Transactions.TransactionRow)])
prerequisitesOf links row deps = do
  let
    tid = Store.rowTaskId row
  facts <-
    traverse
      ( \d -> do
          ticket <- ticketFactsIn (taskTicket d) >>= ledgerStep
          (fix, tx) <- fixOf d
          pure $
            fmap
              ( \(state, _, _, title) ->
                  ( PrerequisiteFact
                      { prerequisiteTitle = title
                      , prerequisiteTicketState = state
                      , -- DG-08: a gate prerequisite needs the person's Done, whatever edge (if any) reaches it.
                        prerequisiteEdge = if d `L.elem` gatePrerequisitesOf links tid then Just HumanAcceptance else L.lookup (tid, d) (linkEdges links)
                      , prerequisiteProvisional = fromMaybe False (L.lookup d (linkProvisional links))
                      , prerequisiteFix = fix
                      }
                  , tx
                  )
              )
              ticket
      )
      deps
  pure (sequenceA facts)

{- | C-P6.5 S8 (R-P6.5-1), Update 2 R6.1: what a fix of the task is built on,
read when it is handed over and again when its basis stage runs: the accepted
commit of every prerequisite whose latest fix is accepted or Done, with that
fix's transaction, whatever kind of dependency reached it
('Lockstep.Kernel.Dispatch.basisCommits' has the rules and refusals). A unit of
the project's effective plan must build on recorded results only. The outer
'Left' is a Ticket that does not replay.
-}
basisCandidates :: TaskId -> O.Orville (Either T.Text (Either T.Text [(TransactionId, T.Text)]))
basisCandidates tid = do
  found <- Store.findTaskRow tid
  case found of
    -- R-U2-9: a task that is not there gives no basis at all, never the checkout.
    Nothing -> pure (Right (refuse "unknown-task"))
    Just row -> do
      deps <- Store.dependenciesOf tid
      links <- linksFor row
      -- Only the task's dependencies give a basis; a gate holds the start, it gives no commit (DG-08).
      prerequisites <- prerequisitesOf links row deps
      pure $ do
        ps <- prerequisites
        let
          planned = isJust (L.lookup tid (linkProvisional links))
          sources = [BasisSource (satisfied p) (prerequisiteFix p) (tx >>= Transactions.txRowAccepted) | (p, tx) <- ps]
          -- Exactly the prerequisites whose commits 'basisCommits' returns, in its order.
          bases =
            [ (Transactions.txRowId t, c)
            | (p, Just t) <- ps
            , prerequisiteFix p `L.elem` [FixAccepted, FixDone]
            , Just c <- [Transactions.txRowAccepted t]
            ]
        pure (bases <$ basisCommits planned sources)
 where
  satisfied p =
    prerequisiteTicketState p /= T.pack "canceled" && prerequisiteSatisfied p

-- | The view of a stored task: its row, its Ticket's facts and its prerequisites' facts (C-P6.5 S1).
loadView :: Store.TaskRow -> O.Orville (Either T.Text TaskView)
loadView row = do
  deps <- Store.dependenciesOf (Store.rowTaskId row)
  links <- linksFor row
  loadViewWith links row deps

{- | 'loadView' with the project's plan links already read (R-P6.5-12: a
listing reads them once per project). Update 4 (A-U3-1): the readiness also
waits for every gate prerequisite holding the task, so the scheduler and a
person's own hand-over both wait for the signoff; they are not dependencies.
-}
loadViewWith :: PlanLinks -> Store.TaskRow -> [TaskId] -> O.Orville (Either T.Text TaskView)
loadViewWith links row deps = do
  facts <- ticketFactsIn (taskTicket (Store.rowTaskId row))
  own <- ledgerStep facts
  let
    tid = Store.rowTaskId row
    gated = [g | g <- gatePrerequisitesOf links tid, g `L.notElem` deps]
    unsigned = fromMaybe [] (L.lookup tid (linkUnsigned links))
    -- DG08-U4-1: a gate prerequisite that is Done but whose current requirement has no signoff still holds the
    -- task, as a prerequisite of its own the person's signoff satisfies (never the old Done alone).
    signoffNeeded (d, p)
      | d `L.elem` unsigned && prerequisiteTicketState p /= T.pack "canceled" && prerequisiteSatisfied p =
          [ p
              { prerequisiteTitle = prerequisiteTitle p <> T.pack " (phase signoff)"
              , -- A state the readiness knows: waiting for the person's signoff (so the task reads "Waiting for").
                prerequisiteTicketState = T.pack "ready-for-signoff"
              , prerequisiteEdge = Just HumanAcceptance
              , prerequisiteFix = NoFix
              }
          ]
      | otherwise = []
  prerequisites <- prerequisitesOf links row (deps <> gated)
  pure $ do
    (state, reason, revision, _) <- own
    ordinary <- fmap fst <$> prerequisites
    let
      prerequisiteFacts = ordinary <> L.concatMap signoffNeeded (L.zip (deps <> gated) ordinary)
    pure
      TaskView
        { taskKey = Store.rowTaskId row
        , taskProjectKey = Store.rowProjectId row
        , taskId = identityText (Store.rowTaskId row)
        , taskProject = identityText (Store.rowProjectId row)
        , taskTitle = Store.rowTitle row
        , taskAcceptance = Store.rowAcceptance row
        , taskPriority = fromIntegral (Store.rowPriority row)
        , taskState = state
        , taskBlockReason = reason
        , taskDependencies = fmap identityText deps
        , taskReadinessOf = readinessWith state reason prerequisiteFacts
        , taskRevision = Store.rowRevision row
        , taskTicketRevision = revision
        }

{- | Each dependency must be another task of the project, at most 20, no
repeats. The given texts are parsed here, once; one that is not a task
identity is @unknown-dependency@.
-}
checkDependencies :: ProjectId -> Maybe TaskId -> [T.Text] -> O.Orville (Either T.Text [TaskId])
checkDependencies projectId self raw
  | L.length raw > maxDependencies = pure (refuse "too-many-dependencies")
  | otherwise =
      case traverse parseIdentity raw of
        Nothing -> pure (refuse "unknown-dependency")
        Just ids
          | Just s <- self, s `L.elem` ids -> pure (refuse "dependency-self")
          | otherwise -> do
              rows <- traverse Store.findTaskRow (L.nub ids)
              pure $
                if L.all (maybe False ((== projectId) . Store.rowProjectId)) rows
                  then Right (L.nub ids)
                  else refuse "unknown-dependency"

-- | The creation digest's canonical request (C-C.R1 R9), the identities in their canonical text.
requestDigest :: ProjectId -> TaskTitle -> T.Text -> Priority -> [TaskId] -> T.Text
requestDigest projectId title acceptance priority dependencies =
  sha256Text (taskRequestText (identityText projectId) title acceptance priority (fmap identityText dependencies))

createTask :: DatabaseRuntime -> NewTask -> IO (Either NotReadyReason (Either T.Text TaskView))
createTask runtime request =
  whenReady runtime $
    case (mkTaskTitle (newTaskTitle request), mkAcceptance (newTaskAcceptance request), parseIdentity (newTaskProject request)) of
      (Left e, _, _) -> pure (Right (Left (taskRuleCode e)))
      (_, Left e, _) -> pure (Right (Left (taskRuleCode e)))
      (_, _, Nothing) -> pure (Right (Left (T.pack "unknown-project")))
      (Right title, Right acceptance, Just projectId) -> do
        u <- newUuid
        let
          priority = newTaskPriority request
          -- A request naming a dependency that is not a task identity matches no stored request.
          dependencies = L.sort . L.nub <$> traverse parseIdentity (newTaskDependencies request)
          digest = requestDigest projectId title acceptance priority <$> dependencies
        withDatabase runtime . O.withTransaction $ do
          Store.lockTasks
          existing <- Store.findTaskByKey (idempotencyKeyText (newTaskKey request))
          case existing of
            Just row
              | Store.rowProjectId row /= projectId -> pure (refuse "key-conflict")
              | otherwise ->
                  case Store.rowCreationDigest row of
                    Just stored
                      | Just stored == digest -> loadView row
                      | otherwise -> pure (refuse "key-conflict")
                    Nothing -> do
                      -- C-C.R1 R9: a row made before migration 17 replays only when the
                      -- request is shown equal to it, which needs a task never edited since.
                      stored <- L.sort <$> Store.dependenciesOf (Store.rowTaskId row)
                      if Store.rowRevision row == 1
                        && Store.rowTitle row == taskTitleText title
                        && Store.rowAcceptance row == acceptance
                        && fromIntegral (Store.rowPriority row) == priorityValue priority
                        && Just stored == dependencies
                        then loadView row
                        else pure (refuse "key-conflict")
            Nothing -> do
              project <- Projects.findProjectById projectId
              case project of
                Nothing -> pure (refuse "unknown-project")
                Just _ -> do
                  deps <- checkDependencies projectId Nothing (newTaskDependencies request)
                  case deps of
                    Left code -> pure (Left code)
                    Right ids -> do
                      made <- createTicketIn u (taskTitleText title) >>= ledgerStep
                      case made of
                        Left code -> pure (Left code)
                        Right _ -> do
                          let
                            newId = TaskId u
                          Store.insertTask newId projectId (idempotencyKeyText (newTaskKey request)) acceptance (priorityValue priority) (requestDigest projectId title acceptance priority ids)
                          Store.replaceDependencies newId ids
                          Store.findTaskRow newId >>= maybe (pure (refuse "unknown-task")) loadView

editTask :: DatabaseRuntime -> T.Text -> Int64 -> TaskEdit -> IO (Either NotReadyReason (Either T.Text TaskView))
editTask runtime rawId expected edit =
  whenReady runtime $
    case (parseIdentity rawId, mkTaskTitle (editTitle edit), mkAcceptance (editAcceptance edit)) of
      (Nothing, _, _) -> pure (Right (refuse "unknown-task"))
      (_, Left e, _) -> pure (Right (Left (taskRuleCode e)))
      (_, _, Left e) -> pure (Right (Left (taskRuleCode e)))
      (Just tid, Right title, Right acceptance) ->
        withDatabase runtime . O.withTransaction $ do
          Store.lockTasks
          found <- Store.findTaskRow tid
          case found of
            Nothing -> pure (refuse "unknown-task")
            Just row
              | Store.rowRevision row /= expected -> pure (refuse "stale-revision")
              | otherwise -> do
                  deps <- checkDependencies (Store.rowProjectId row) (Just tid) (editDependencies edit)
                  edges <- Store.projectEdges (Store.rowProjectId row)
                  case deps of
                    Left code -> pure (Left code)
                    Right ids
                      | createsCycleOf edges tid ids -> pure (refuse "dependency-cycle")
                      | otherwise -> do
                          revised <-
                            if taskTitleText title /= Store.rowTitle row
                              then fmap (const ()) <$> (reviseTicketIn (taskTicket tid) (taskTitleText title) >>= ledgerStep)
                              else pure (Right ())
                          case revised of
                            Left code -> pure (Left code)
                            Right () -> do
                              updated <- Store.updateTask tid expected acceptance (priorityValue (editPriority edit))
                              if not updated
                                then pure (refuse "stale-revision")
                                else do
                                  Store.replaceDependencies tid ids
                                  Store.findTaskRow tid >>= maybe (pure (refuse "unknown-task")) loadView

{- | K2 as C-C.R1 R7 enforces it: one transaction under the task lock; the
C-P2.2 Ticket decision runs inside it. A Ticket revision outside the stored
range is refused before anything is read or recorded (C-C.R1 R3).
-}
decideTask :: DatabaseRuntime -> T.Text -> T.Text -> Int -> TaskDecision -> IO (Either NotReadyReason (Either T.Text TaskView))
decideTask runtime session rawId expected decision =
  whenReady runtime $
    case parseIdentity rawId of
      Just tid
        | expected < 0 || expected > 2147483647 -> pure (Right (refuse "revision-out-of-range"))
        | otherwise ->
            withDatabase runtime . O.withTransaction $ do
              Store.lockTasks
              found <- Store.findTaskRow tid
              fix <- fixFactOf tid
              case (found, input) of
                (Nothing, _) -> pure (refuse "unknown-task")
                (Just _, Left code) -> pure (Left code)
                -- C-P6.5 S10: no cancel while the fix is handed over, running, halted or accepted; stop it first.
                (Just _, Right (TicketCancel _))
                  | fix `L.elem` [FixUnderWay, FixAccepted, FixAcceptanceInvalidated] -> pure (refuse "fix-active")
                (Just row, Right ticketInput) -> do
                  decided <- decideTicketIn (taskTicket tid) expected (Command Human ticketInput)
                  case decided of
                    Left (LedgerRefusedBy (StaleRevision _)) -> pure (refuse "stale-revision")
                    Left (LedgerRefusedBy _) -> pure (refuse "not-allowed-now")
                    Left (LedgerCorrupt message) -> integrityViolation (T.unpack message)
                    Right _ -> loadView row
      _ -> pure (Right (refuse "unknown-task"))
 where
  input =
    case decision of
      MarkReady -> Right TicketAccept
      UnblockTask -> Right TicketUnblock
      BlockTask reason
        | T.null (T.strip reason) -> refuse "reason-empty"
        | otherwise -> Right (TicketBlock (T.strip reason))
      CancelTask ->
        maybe (refuse "not-allowed-now") (Right . TicketCancel) (mkHumanSignoff (T.pack "canceled in the application (" <> session <> T.pack ")"))

{- | R-U2-8 (Update 3): cancels the task of a hand-over that never started,
inside the caller's database transaction. The caller holds the hand-over's
start lock ('Transactions.lockWorkOrder'), so no start can happen until this
transaction ends, and the start refuses once its cancel is settled. Checked
again here under the task lock: the hand-over has no transaction
(@fix-started@ otherwise) and is still the task's latest (@superseded@
otherwise). A task already canceled is the same task.
-}
cancelUnstartedIn :: T.Text -> TaskId -> WorkOrderId -> O.Orville (Either T.Text TaskView)
cancelUnstartedIn session tid workOrder = do
  Store.lockTasks
  found <- Store.findTaskRow tid
  admission <- Execution.findAdmissionByTask tid
  tx <- Transactions.findTransactionByWorkOrder workOrder
  case (found, admission, tx) of
    (Nothing, _, _) -> pure (refuse "unknown-task")
    (_, _, Just _) -> pure (refuse "fix-started")
    (Just row, Just a, Nothing)
      | Execution.admissionRowWorkOrder a == workOrder -> do
          current <- loadView row
          case current of
            Left code -> pure (Left code)
            Right view
              | taskState view == T.pack "canceled" -> pure (Right view)
              | otherwise ->
                  case mkHumanSignoff (T.pack "canceled in the application (" <> session <> T.pack "); its hand-over never started") of
                    Nothing -> pure (refuse "not-allowed-now")
                    Just signoff -> do
                      decided <- decideTicketIn (taskTicket tid) (taskTicketRevision view) (Command Human (TicketCancel signoff))
                      case decided of
                        Left (LedgerRefusedBy (StaleRevision _)) -> pure (refuse "stale-revision")
                        Left (LedgerRefusedBy _) -> pure (refuse "not-allowed-now")
                        Left (LedgerCorrupt message) -> integrityViolation (T.unpack message)
                        Right _ -> loadView row
    (Just _, Just _, Nothing) -> pure (refuse "superseded")
    -- R-U3-6: no hand-over at all is not a newer one.
    (Just _, Nothing, Nothing) -> pure (refuse "not-admitted")

listTasks :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason [TaskView])
listTasks runtime rawProject =
  whenReady runtime $
    case parseIdentity rawProject of
      Nothing -> pure (Right [])
      Just projectId -> withDatabase runtime (Store.projectTaskRows projectId >>= views)

listAllTasks :: DatabaseRuntime -> IO (Either NotReadyReason [TaskView])
listAllTasks runtime =
  whenReady runtime (withDatabase runtime (Store.allTaskRows >>= views))

{- | Views of rows. A row whose Ticket cannot be replayed is an integrity
violation (reported as corrupt data with its code), never shown wrongly and
never silently left out.
-}
views :: [Store.TaskRow] -> O.Orville [TaskView]
views rows = do
  withDeps <- traverse (\r -> (,) r <$> Store.dependenciesOf (Store.rowTaskId r)) rows
  -- R-P6.5-12: each project's plan links once. Update 4 (A-U3-1): for every listed project, since a gate holds
  -- units without dependencies too.
  links <- traverse (\p -> (,) p <$> planLinks p) (L.nub (fmap Store.rowProjectId rows))
  traverse
    (\(r, deps) -> loadViewWith (fromMaybe noLinks (L.lookup (Store.rowProjectId r) links)) r deps >>= orViolation r)
    withDeps

-- | One row's view; a Ticket that does not replay aborts the read.
replayed :: Store.TaskRow -> O.Orville TaskView
replayed row =
  loadView row >>= orViolation row

orViolation :: Store.TaskRow -> Either T.Text TaskView -> O.Orville TaskView
orViolation row =
  either (\code -> integrityViolation ("task " <> T.unpack (identityText (Store.rowTaskId row)) <> " does not replay: " <> T.unpack code)) pure

findTask :: DatabaseRuntime -> T.Text -> IO (Either NotReadyReason (Maybe TaskView))
findTask runtime rawId =
  maybe (pure (Right Nothing)) (findTaskById runtime) (parseIdentity rawId)

-- | 'findTask' for a task identity.
findTaskById :: DatabaseRuntime -> TaskId -> IO (Either NotReadyReason (Maybe TaskView))
findTaskById runtime tid =
  whenReady runtime . withDatabase runtime $ do
    found <- Store.findTaskRow tid
    case found of
      Nothing -> pure Nothing
      Just row -> Just <$> replayed row

-- | A task as it stands, inside the caller's transaction (C-P4.1 X6); a Ticket that does not replay is its code.
findTaskIn :: TaskId -> O.Orville (Maybe (Either T.Text TaskView))
findTaskIn tid =
  fmap (fmap snd) <$> findTaskWithProjectIn tid

{- | Update 4 (R-U4-2): a reader of tasks of one project that reads the project's
plan links once (the dispatcher looks at every unit of a plan on each pass).
-}
projectTaskReader :: ProjectId -> O.Orville (TaskId -> O.Orville (Maybe (Either T.Text TaskView)))
projectTaskReader project = do
  links <- planLinks project
  pure $ \tid -> do
    found <- Store.findTaskRow tid
    traverse
      ( \row ->
          if Store.rowProjectId row == project
            then Store.dependenciesOf tid >>= loadViewWith links row
            else loadView row
      )
      found

-- | 'findTaskIn' with the task's project identity, typed (the view carries it as text).
findTaskWithProjectIn :: TaskId -> O.Orville (Maybe (Either T.Text (ProjectId, TaskView)))
findTaskWithProjectIn tid =
  Store.findTaskRow tid >>= traverse (\row -> fmap ((,) (Store.rowProjectId row)) <$> loadView row)

-- | The SHA-256 of a canonical request text, as 64 lowercase hex.
sha256Text :: T.Text -> T.Text
sha256Text text =
  case sha256Hasher of
    Hasher f -> contentDigestText (f text)

-- | The most important task that is ready to work on, from a list in the project order.
mostImportantReadyTask :: [TaskView] -> Maybe TaskView
mostImportantReadyTask tasks =
  mostImportantReady [(t, taskPriority t, n, taskReadinessOf t) | (n, t) <- L.zip [0 :: Int ..] tasks]
