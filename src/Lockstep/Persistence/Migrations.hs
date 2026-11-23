{-# LANGUAGE QuasiQuotes #-}

{- | The production migration list. Append only: an applied migration's SQL
must never change (its checksum is verified on every run).
-}
module Lockstep.Persistence.Migrations
  ( migrations
  ) where

import Data.String.Interpolate qualified as Interpolate

import Lockstep.Persistence.Migration (Migration, sequentialMigrations)

migrations :: [Migration]
migrations =
  sequentialMigrations
    [
      ( [Interpolate.i|record service starts|]
      , [Interpolate.i|
CREATE TABLE lockstep_service_starts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  started_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
|]
      )
    ,
      ( [Interpolate.i|operator sign-in tokens and sessions|]
      , [Interpolate.i|
CREATE TABLE lockstep_operator_sign_in_tokens (
  digest bytea PRIMARY KEY CHECK (octet_length(digest) = 32),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz
);
CREATE TABLE lockstep_operator_sessions (
  digest bytea PRIMARY KEY CHECK (octet_length(digest) = 32),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz
);
|]
      )
    ,
      ( [Interpolate.i|workspace and command receipts|]
      , [Interpolate.i|
CREATE TABLE lockstep_workspace (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  revision bigint NOT NULL CHECK (revision >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO lockstep_workspace (name, revision) VALUES ('Lockstep', 0);
CREATE TABLE lockstep_command_receipts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE,
  envelope_version integer NOT NULL,
  command_kind text NOT NULL,
  payload_digest bytea NOT NULL CHECK (octet_length(payload_digest) = 32),
  actor text NOT NULL,
  expected_revision bigint NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('applied', 'refused_stale')),
  resulting_revision bigint NOT NULL,
  accepted_at timestamptz NOT NULL DEFAULT now()
);
|]
      )
    ,
      ( [Interpolate.i|background jobs|]
      , [Interpolate.i|
ALTER TABLE lockstep_command_receipts DROP CONSTRAINT lockstep_command_receipts_outcome_check;
ALTER TABLE lockstep_command_receipts ADD CONSTRAINT lockstep_command_receipts_outcome_check
  CHECK (outcome IN ('applied', 'refused_stale', 'queued'));
CREATE TABLE lockstep_jobs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  receipt_id bigint NOT NULL UNIQUE REFERENCES lockstep_command_receipts (id),
  kind text NOT NULL CHECK (kind = 'noop'),
  state text NOT NULL CHECK (state IN ('queued', 'running', 'succeeded', 'failed')),
  steps_total integer NOT NULL CHECK (steps_total BETWEEN 1 AND 20),
  step_millis integer NOT NULL CHECK (step_millis BETWEEN 0 AND 5000),
  fail_at_step integer CHECK (fail_at_step BETWEEN 1 AND steps_total),
  steps_done integer NOT NULL DEFAULT 0,
  attempts integer NOT NULL DEFAULT 0,
  owner text,
  lease_until timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  started_at timestamptz,
  finished_at timestamptz,
  last_error text,
  recovered_count integer NOT NULL DEFAULT 0
);
|]
      )
    ,
      ( [Interpolate.i|job outcome digests|]
      , [Interpolate.i|
ALTER TABLE lockstep_jobs ADD COLUMN outcome_digest bytea CHECK (octet_length(outcome_digest) = 32);
|]
      )
    ,
      ( [Interpolate.i|engineers, repository ownership and identity decisions|]
      , [Interpolate.i|
CREATE TABLE lockstep_engineers (
  id uuid PRIMARY KEY,
  name text NOT NULL UNIQUE CHECK (name ~ '^[a-z][a-z0-9-]{0,39}$'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_repositories (
  id uuid PRIMARY KEY,
  owner_engineer_id uuid NOT NULL REFERENCES lockstep_engineers (id),
  common_dir text NOT NULL,
  physical_id text NOT NULL,
  authoritative_remote text,
  authoritative_identity text,
  other_remotes text NOT NULL,
  observation_digest bytea NOT NULL CHECK (octet_length(observation_digest) = 32),
  registered_at timestamptz NOT NULL DEFAULT now(),
  released_at timestamptz CHECK (released_at IS NULL),
  CHECK ((authoritative_remote IS NULL) = (authoritative_identity IS NULL))
);
CREATE UNIQUE INDEX lockstep_repositories_active_owner ON lockstep_repositories (owner_engineer_id) WHERE released_at IS NULL;
CREATE UNIQUE INDEX lockstep_repositories_active_physical ON lockstep_repositories (physical_id) WHERE released_at IS NULL;
CREATE UNIQUE INDEX lockstep_repositories_active_common_dir ON lockstep_repositories (common_dir) WHERE released_at IS NULL;
CREATE UNIQUE INDEX lockstep_repositories_active_remote ON lockstep_repositories (authoritative_identity) WHERE released_at IS NULL;
CREATE TABLE lockstep_identity_decisions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation text NOT NULL CHECK (operation IN ('engineer-add', 'repository-register')),
  engineer_name text NOT NULL,
  requested_path text,
  requested_remote text,
  outcome text NOT NULL CHECK (outcome IN ('accepted', 'refused')),
  refusal_code text,
  engineer_id uuid,
  repository_id uuid,
  observation text,
  decided_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((outcome = 'refused') = (refusal_code IS NOT NULL))
);
|]
      )
    ,
      ( [Interpolate.i|profiles, repository default profiles and profile decisions|]
      , [Interpolate.i|
CREATE FUNCTION lockstep_refuse_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'lockstep: % rows are immutable', TG_TABLE_NAME;
END;
$$;
CREATE TABLE lockstep_profiles (
  profile_id text NOT NULL CHECK (profile_id ~ '^[a-z][a-z0-9-]{0,63}$'),
  version integer NOT NULL CHECK (version >= 1),
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  document text NOT NULL,
  added_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (profile_id, version)
);
CREATE TABLE lockstep_repository_profiles (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  repository_id uuid NOT NULL REFERENCES lockstep_repositories (id),
  profile_id text NOT NULL,
  set_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_profile_decisions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation text NOT NULL CHECK (operation IN ('profile-add', 'repository-set-profile')),
  profile_id text,
  version integer,
  digest text,
  engineer_name text,
  repository_id uuid,
  outcome text NOT NULL CHECK (outcome IN ('accepted', 'unchanged', 'refused')),
  refusal_code text,
  decided_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((outcome = 'refused') = (refusal_code IS NOT NULL))
);
CREATE TRIGGER lockstep_profiles_immutable BEFORE UPDATE OR DELETE ON lockstep_profiles FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_profiles_no_truncate BEFORE TRUNCATE ON lockstep_profiles FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_repository_profiles_immutable BEFORE UPDATE OR DELETE ON lockstep_repository_profiles FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_repository_profiles_no_truncate BEFORE TRUNCATE ON lockstep_repository_profiles FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_profile_decisions_immutable BEFORE UPDATE OR DELETE ON lockstep_profile_decisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_profile_decisions_no_truncate BEFORE TRUNCATE ON lockstep_profile_decisions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|durable tickets, work orders, events, effect intents and schedule decisions|]
      , [Interpolate.i|
CREATE TABLE lockstep_subjects (
  id uuid PRIMARY KEY,
  kind text NOT NULL CHECK (kind IN ('ticket', 'work-order')),
  revision integer NOT NULL CHECK (revision >= 1),
  state text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_tickets (
  id uuid PRIMARY KEY REFERENCES lockstep_subjects (id),
  title text NOT NULL,
  content_revision integer NOT NULL CHECK (content_revision >= 1)
);
CREATE TABLE lockstep_work_orders (
  id uuid PRIMARY KEY REFERENCES lockstep_subjects (id),
  kind text NOT NULL,
  ticket_id uuid NOT NULL REFERENCES lockstep_tickets (id),
  ticket_content_revision integer NOT NULL CHECK (ticket_content_revision >= 1),
  repository_id uuid NOT NULL REFERENCES lockstep_repositories (id),
  priority integer NOT NULL CHECK (priority BETWEEN 0 AND 999),
  admitted_at timestamptz NOT NULL DEFAULT now(),
  classes text NOT NULL,
  path_classes text NOT NULL,
  non_behavioural_rationale text,
  binding_approver text NOT NULL,
  effective_digest text NOT NULL CHECK (effective_digest ~ '^[0-9a-f]{64}$'),
  binding_digest text NOT NULL CHECK (binding_digest ~ '^[0-9a-f]{64}$')
);
CREATE TABLE lockstep_work_order_dependencies (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES lockstep_work_orders (id),
  depends_on uuid NOT NULL REFERENCES lockstep_work_orders (id),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (work_order_id, depends_on)
);
CREATE TABLE lockstep_work_order_profile_sources (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES lockstep_work_orders (id),
  position integer NOT NULL CHECK (position >= 1),
  level text NOT NULL CHECK (level IN ('baseline', 'repository-default', 'specialization')),
  profile_id text NOT NULL,
  version integer NOT NULL CHECK (version >= 1),
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (work_order_id, position)
);
CREATE TABLE lockstep_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subject_id uuid NOT NULL REFERENCES lockstep_subjects (id),
  sequence integer NOT NULL CHECK (sequence >= 1),
  principal text NOT NULL CHECK (principal IN ('human', 'supervisor', 'scheduler', 'delivery-adapter')),
  command text NOT NULL,
  state_after text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (subject_id, sequence)
);
CREATE TABLE lockstep_decision_refusals (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subject_id uuid NOT NULL REFERENCES lockstep_subjects (id),
  expected_revision integer NOT NULL,
  principal text NOT NULL,
  command text NOT NULL,
  refusal_code text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_effect_intents (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation_id uuid NOT NULL UNIQUE,
  subject_id uuid NOT NULL REFERENCES lockstep_subjects (id),
  basis_revision integer NOT NULL CHECK (basis_revision >= 1),
  effect_key text NOT NULL CHECK (effect_key ~ '^[a-z][a-z0-9-]{0,63}$'),
  event_id bigint NOT NULL REFERENCES lockstep_events (id),
  spec_name text NOT NULL CHECK (spec_name ~ '^[a-z][a-z0-9-]{0,63}$'),
  effect_class text NOT NULL CHECK (effect_class IN ('repeatable', 'idempotent', 'queryable', 'unqueryable')),
  retry_budget integer NOT NULL CHECK (retry_budget BETWEEN 0 AND 3),
  key_lifetime_seconds bigint,
  refuses_changed_parameters boolean,
  lookup_authoritative boolean,
  lookup_excludes_late_application boolean,
  parameters text NOT NULL,
  parameters_digest text NOT NULL CHECK (parameters_digest ~ '^[0-9a-f]{64}$'),
  state text NOT NULL CHECK (state IN ('pending', 'claimed', 'dispatched', 'confirmed-applied', 'confirmed-not-applied', 'outcome-unknown', 'settled', 'abandoned')),
  generation integer NOT NULL DEFAULT 0 CHECK (generation >= 0),
  dispatches integer NOT NULL DEFAULT 0 CHECK (dispatches >= 0),
  lease_owner text,
  lease_until timestamptz,
  outcome_text text,
  settled_applied boolean,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (subject_id, basis_revision, effect_key),
  CHECK ((effect_class = 'repeatable' AND key_lifetime_seconds IS NULL AND lookup_authoritative IS NULL)
      OR (effect_class = 'idempotent' AND key_lifetime_seconds >= 1 AND refuses_changed_parameters AND lookup_authoritative IS NULL)
      OR (effect_class = 'queryable' AND key_lifetime_seconds IS NULL AND lookup_authoritative IS NOT NULL AND lookup_excludes_late_application IS NOT NULL)
      OR (effect_class = 'unqueryable' AND retry_budget = 0 AND key_lifetime_seconds IS NULL AND lookup_authoritative IS NULL))
);
CREATE FUNCTION lockstep_refuse_intent_identity_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (OLD.operation_id, OLD.subject_id, OLD.basis_revision, OLD.effect_key, OLD.event_id, OLD.spec_name, OLD.effect_class,
      OLD.retry_budget, OLD.key_lifetime_seconds, OLD.refuses_changed_parameters, OLD.lookup_authoritative,
      OLD.lookup_excludes_late_application, OLD.parameters, OLD.parameters_digest)
     IS DISTINCT FROM
     (NEW.operation_id, NEW.subject_id, NEW.basis_revision, NEW.effect_key, NEW.event_id, NEW.spec_name, NEW.effect_class,
      NEW.retry_budget, NEW.key_lifetime_seconds, NEW.refuses_changed_parameters, NEW.lookup_authoritative,
      NEW.lookup_excludes_late_application, NEW.parameters, NEW.parameters_digest) THEN
    RAISE EXCEPTION 'lockstep: an effect intent''s identity, spec and parameters are immutable';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER lockstep_effect_intents_identity BEFORE UPDATE ON lockstep_effect_intents FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_intent_identity_change();
CREATE TRIGGER lockstep_effect_intents_no_delete BEFORE DELETE ON lockstep_effect_intents FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_effect_intents_no_truncate BEFORE TRUNCATE ON lockstep_effect_intents FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_effect_observations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation_id uuid NOT NULL REFERENCES lockstep_effect_intents (operation_id),
  generation integer NOT NULL,
  observation text NOT NULL,
  accepted boolean NOT NULL,
  refusal_code text,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  CHECK (accepted = (refusal_code IS NULL))
);
CREATE TABLE lockstep_gate_evidence (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES lockstep_work_orders (id),
  artifact text NOT NULL,
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  verifiers text NOT NULL,
  approval text NOT NULL CHECK (approval IN ('none', 'supervisor', 'human')),
  principal text NOT NULL CHECK (principal IN ('human', 'supervisor')),
  recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_schedule_decisions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rendering text NOT NULL,
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  selected_work_order uuid REFERENCES lockstep_work_orders (id),
  recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_work_units (
  id uuid PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES lockstep_work_orders (id),
  ticket_id uuid NOT NULL REFERENCES lockstep_tickets (id),
  repository_id uuid NOT NULL REFERENCES lockstep_repositories (id),
  engineer_id uuid NOT NULL REFERENCES lockstep_engineers (id),
  plan_ref text,
  admitted_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_events_immutable BEFORE UPDATE OR DELETE ON lockstep_events FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_events_no_truncate BEFORE TRUNCATE ON lockstep_events FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_decision_refusals_immutable BEFORE UPDATE OR DELETE ON lockstep_decision_refusals FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_decision_refusals_no_truncate BEFORE TRUNCATE ON lockstep_decision_refusals FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_effect_observations_immutable BEFORE UPDATE OR DELETE ON lockstep_effect_observations FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_effect_observations_no_truncate BEFORE TRUNCATE ON lockstep_effect_observations FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_gate_evidence_immutable BEFORE UPDATE OR DELETE ON lockstep_gate_evidence FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_gate_evidence_no_truncate BEFORE TRUNCATE ON lockstep_gate_evidence FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_schedule_decisions_immutable BEFORE UPDATE OR DELETE ON lockstep_schedule_decisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_schedule_decisions_no_truncate BEFORE TRUNCATE ON lockstep_schedule_decisions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_work_order_profile_sources_immutable BEFORE UPDATE OR DELETE ON lockstep_work_order_profile_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_work_order_profile_sources_no_truncate BEFORE TRUNCATE ON lockstep_work_order_profile_sources FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_work_order_dependencies_immutable BEFORE UPDATE OR DELETE ON lockstep_work_order_dependencies FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_work_order_dependencies_no_truncate BEFORE TRUNCATE ON lockstep_work_order_dependencies FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|effect recovery records|]
      , [Interpolate.i|
CREATE TABLE lockstep_effect_recoveries (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation_id uuid NOT NULL REFERENCES lockstep_effect_intents (operation_id),
  generation integer NOT NULL CHECK (generation >= 1),
  decision text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_effect_recoveries_immutable BEFORE UPDATE OR DELETE ON lockstep_effect_recoveries FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_effect_recoveries_no_truncate BEFORE TRUNCATE ON lockstep_effect_recoveries FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|effect resolution records|]
      , [Interpolate.i|
CREATE TABLE lockstep_effect_resolutions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation_id uuid NOT NULL REFERENCES lockstep_effect_intents (operation_id),
  generation integer NOT NULL CHECK (generation >= 0),
  basis text NOT NULL CHECK (basis IN ('lookup', 'human-attested', 'human-retry', 'late-observation')),
  decision text NOT NULL,
  duplication_acknowledged boolean NOT NULL DEFAULT false,
  recorded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_effect_resolutions_immutable BEFORE UPDATE OR DELETE ON lockstep_effect_resolutions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_effect_resolutions_no_truncate BEFORE TRUNCATE ON lockstep_effect_resolutions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|sandbox effect destination|]
      , [Interpolate.i|
CREATE TABLE lockstep_sandbox_applications (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  operation_id uuid NOT NULL,
  effect text NOT NULL,
  parameters text NOT NULL,
  applied_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE lockstep_sandbox_keys (
  operation_id uuid PRIMARY KEY,
  parameters text NOT NULL
);
CREATE TABLE lockstep_sandbox_queryable (
  operation_id uuid PRIMARY KEY,
  outcome text NOT NULL CHECK (outcome IN ('applied', 'fenced'))
);
|]
      )
    ,
      ( [Interpolate.i|effect activations, first dispatch times, human abandon and carry records|]
      , [Interpolate.i|
ALTER TABLE lockstep_effect_intents ADD COLUMN first_dispatched_at timestamptz;
ALTER TABLE lockstep_effect_intents ADD COLUMN activation_generation integer NOT NULL DEFAULT 1 CHECK (activation_generation >= 1);
ALTER TABLE lockstep_effect_resolutions DROP CONSTRAINT lockstep_effect_resolutions_basis_check;
ALTER TABLE lockstep_effect_resolutions ADD CONSTRAINT lockstep_effect_resolutions_basis_check
  CHECK (basis IN ('lookup', 'human-attested', 'human-retry', 'late-observation', 'human-abandon', 'human-carry'));
|]
      )
    ,
      ( [Interpolate.i|projects|]
      , [Interpolate.i|
CREATE TABLE lockstep_projects (
  id uuid PRIMARY KEY,
  creation_key text NOT NULL UNIQUE CHECK (creation_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 80),
  outcome text NOT NULL CHECK (char_length(outcome) <= 2000),
  setup text NOT NULL CHECK (setup IN ('organized', 'connected', 'setup-failed')),
  setup_refusal text,
  folder text,
  engineer_name text,
  repository_id uuid UNIQUE REFERENCES lockstep_repositories (id),
  revision bigint NOT NULL DEFAULT 1 CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((setup = 'setup-failed') = (setup_refusal IS NOT NULL)),
  CHECK ((setup = 'connected') = (repository_id IS NOT NULL AND folder IS NOT NULL))
);
CREATE UNIQUE INDEX lockstep_projects_name ON lockstep_projects (lower(name));
|]
      )
    ,
      ( [Interpolate.i|project tasks and their dependencies|]
      , [Interpolate.i|
CREATE TABLE lockstep_project_tasks (
  ticket_id uuid PRIMARY KEY REFERENCES lockstep_tickets (id),
  project_id uuid NOT NULL REFERENCES lockstep_projects (id),
  creation_key text NOT NULL UNIQUE CHECK (creation_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  acceptance text NOT NULL CHECK (char_length(acceptance) <= 4000),
  priority integer NOT NULL CHECK (priority BETWEEN 0 AND 999),
  revision bigint NOT NULL DEFAULT 1 CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX lockstep_project_tasks_project ON lockstep_project_tasks (project_id);
CREATE TABLE lockstep_task_dependencies (
  task_id uuid NOT NULL REFERENCES lockstep_project_tasks (ticket_id),
  depends_on uuid NOT NULL REFERENCES lockstep_project_tasks (ticket_id),
  PRIMARY KEY (task_id, depends_on),
  CHECK (task_id <> depends_on)
);
|]
      )
    ,
      ( [Interpolate.i|receipts of human decisions made in the browser|]
      , [Interpolate.i|
CREATE TABLE lockstep_decision_receipts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  subject uuid NOT NULL,
  choice text NOT NULL CHECK (choice IN ('put-back', 'cancel', 'happened', 'did-not-happen', 'try-again', 'give-up')),
  expected integer NOT NULL CHECK (expected >= 0),
  outcome text NOT NULL CHECK (outcome IN ('applied', 'refused')),
  refusal_code text,
  actor text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((outcome = 'refused') = (refusal_code IS NOT NULL))
);
CREATE INDEX lockstep_decision_receipts_subject ON lockstep_decision_receipts (subject);
CREATE TRIGGER lockstep_decision_receipts_immutable BEFORE UPDATE OR DELETE ON lockstep_decision_receipts FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_decision_receipts_no_truncate BEFORE TRUNCATE ON lockstep_decision_receipts FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|decision attempt markers and the ledger basis of decision receipts|]
      , [Interpolate.i|
CREATE TABLE lockstep_decision_attempts (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  subject uuid NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_decision_attempts_immutable BEFORE UPDATE OR DELETE ON lockstep_decision_attempts FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_decision_attempts_no_truncate BEFORE TRUNCATE ON lockstep_decision_attempts FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
ALTER TABLE lockstep_decision_receipts ADD COLUMN ledger_basis text CHECK (ledger_basis IS NULL OR outcome = 'applied');
|]
      )
    ,
      ( [Interpolate.i|creation digests of projects and tasks|]
      , [Interpolate.i|
ALTER TABLE lockstep_projects ADD COLUMN creation_digest text CHECK (creation_digest ~ '^[0-9a-f]{64}$');
ALTER TABLE lockstep_project_tasks ADD COLUMN creation_digest text CHECK (creation_digest ~ '^[0-9a-f]{64}$');
|]
      )
    ,
      ( [Interpolate.i|projects Lockstep may work in, and bugs handed to it|]
      , [Interpolate.i|
CREATE TABLE lockstep_execution_enablements (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  project_id uuid NOT NULL UNIQUE REFERENCES lockstep_projects (id),
  repository_id uuid NOT NULL REFERENCES lockstep_repositories (id),
  engineer_name text NOT NULL,
  folder text NOT NULL,
  profile_id text NOT NULL,
  profile_version integer NOT NULL CHECK (profile_version >= 1),
  profile_digest text NOT NULL CHECK (profile_digest ~ '^[0-9a-f]{64}$'),
  actor text NOT NULL,
  enabled_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_execution_enablements_immutable BEFORE UPDATE OR DELETE ON lockstep_execution_enablements FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_execution_enablements_no_truncate BEFORE TRUNCATE ON lockstep_execution_enablements FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_bug_admissions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  task_id uuid NOT NULL UNIQUE REFERENCES lockstep_project_tasks (ticket_id),
  project_id uuid NOT NULL REFERENCES lockstep_projects (id),
  work_order_id uuid NOT NULL UNIQUE REFERENCES lockstep_work_orders (id),
  effective_digest text NOT NULL CHECK (effective_digest ~ '^[0-9a-f]{64}$'),
  actor text NOT NULL,
  admitted_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_bug_admissions_immutable BEFORE UPDATE OR DELETE ON lockstep_bug_admissions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_bug_admissions_no_truncate BEFORE TRUNCATE ON lockstep_bug_admissions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|human requests and their conversations|]
      , [Interpolate.i|
CREATE TABLE lockstep_human_requests (
  id uuid PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  work_order_id uuid NOT NULL REFERENCES lockstep_work_orders (id),
  engineer_name text NOT NULL,
  contract_digest text CHECK (contract_digest IS NULL OR contract_digest ~ '^[0-9a-f]{64}$'),
  kind text NOT NULL CHECK (kind IN ('clarification', 'decision')),
  choices text NOT NULL,
  question text NOT NULL CHECK (char_length(question) BETWEEN 1 AND 4000),
  evidence text NOT NULL CHECK (char_length(evidence) BETWEEN 1 AND 4000),
  requested_authority text NOT NULL CHECK (char_length(requested_authority) BETWEEN 1 AND 4000),
  revision integer NOT NULL CHECK (revision >= 1),
  state text NOT NULL CHECK (state IN ('open', 'answered', 'withdrawn')),
  answer text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((state = 'answered') = (answer IS NOT NULL)),
  CHECK ((kind = 'clarification') = (choices = ''))
);
CREATE TABLE lockstep_conversation_messages (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  request_id uuid NOT NULL REFERENCES lockstep_human_requests (id),
  sequence integer NOT NULL CHECK (sequence >= 1),
  idempotency_key text NOT NULL UNIQUE CHECK (idempotency_key ~ '^[A-Za-z0-9_-]{16,64}$'),
  payload_digest text NOT NULL CHECK (payload_digest ~ '^[0-9a-f]{64}$'),
  kind text NOT NULL CHECK (kind IN ('opened', 'human', 'planner', 'decision', 'revision', 'withdrawal')),
  principal text NOT NULL,
  sender_evidence text NOT NULL,
  channel text NOT NULL CHECK (channel IN ('application', 'cli', 'engine')),
  request_revision integer NOT NULL CHECK (request_revision >= 1),
  body text NOT NULL,
  choice text,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (request_id, sequence),
  CHECK ((kind = 'decision') = (choice IS NOT NULL))
);
CREATE TRIGGER lockstep_conversation_messages_immutable BEFORE UPDATE OR DELETE ON lockstep_conversation_messages FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_conversation_messages_no_truncate BEFORE TRUNCATE ON lockstep_conversation_messages FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|coding transactions, their records and invocations|]
      , [Interpolate.i|
CREATE TABLE lockstep_transactions (
  id uuid PRIMARY KEY,
  work_order_id uuid NOT NULL UNIQUE REFERENCES lockstep_work_orders (id),
  task_id uuid NOT NULL REFERENCES lockstep_project_tasks (ticket_id),
  engineer_name text NOT NULL,
  folder text NOT NULL,
  state text NOT NULL CHECK (state IN ('running', 'halted', 'accepted', 'done', 'stopped')),
  stage text NOT NULL CHECK (stage IN ('basis', 'discovery', 'reproduction', 'candidate', 'challenge-pre', 'freeze', 'implement', 'verify', 'challenge-post', 'review', 'accept')),
  halt_code text,
  candidates_made integer NOT NULL DEFAULT 0 CHECK (candidates_made BETWEEN 0 AND 10),
  attempts_made integer NOT NULL DEFAULT 0 CHECK (attempts_made BETWEEN 0 AND 10),
  basis_commit text CHECK (basis_commit IS NULL OR basis_commit ~ '^[0-9a-f]{40}$'),
  branch text,
  freeze_commit text CHECK (freeze_commit IS NULL OR freeze_commit ~ '^[0-9a-f]{40}$'),
  candidate_commit text CHECK (candidate_commit IS NULL OR candidate_commit ~ '^[0-9a-f]{40}$'),
  accepted_commit text CHECK (accepted_commit IS NULL OR accepted_commit ~ '^[0-9a-f]{40}$'),
  contract_digest text CHECK (contract_digest IS NULL OR contract_digest ~ '^[0-9a-f]{64}$'),
  revision integer NOT NULL CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((state IN ('halted', 'stopped')) = (halt_code IS NOT NULL))
);
CREATE TRIGGER lockstep_transactions_no_delete BEFORE DELETE ON lockstep_transactions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_transactions_no_truncate BEFORE TRUNCATE ON lockstep_transactions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_transaction_records (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  transaction_id uuid NOT NULL REFERENCES lockstep_transactions (id),
  sequence integer NOT NULL CHECK (sequence >= 1),
  kind text NOT NULL CHECK (kind ~ '^[a-z][a-z0-9-]{0,63}$'),
  principal text NOT NULL CHECK (principal IN ('human', 'supervisor')),
  stage text NOT NULL,
  body text NOT NULL CHECK (octet_length(body) <= 4194304),
  body_digest text NOT NULL CHECK (body_digest ~ '^[0-9a-f]{64}$'),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (transaction_id, sequence)
);
CREATE TRIGGER lockstep_transaction_records_immutable BEFORE UPDATE OR DELETE ON lockstep_transaction_records FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_transaction_records_no_truncate BEFORE TRUNCATE ON lockstep_transaction_records FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_invocations (
  id uuid PRIMARY KEY,
  transaction_id uuid NOT NULL REFERENCES lockstep_transactions (id),
  stage text NOT NULL,
  what text NOT NULL CHECK (what ~ '^[a-z][a-z0-9-]{0,63}$'),
  runner text NOT NULL CHECK (runner IN ('direct', 'container')),
  adapter text NOT NULL,
  argv text NOT NULL,
  started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  finished_at timestamptz,
  outcome text,
  exit_code integer,
  millis integer,
  stdout_bytes integer,
  stderr_bytes integer,
  stdout_digest text,
  stderr_digest text,
  stdout_tail text,
  stderr_tail text,
  CHECK ((finished_at IS NULL) = (outcome IS NULL))
);
CREATE FUNCTION lockstep_invocation_finish_once() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.finished_at IS NOT NULL
     OR NEW.id <> OLD.id OR NEW.transaction_id <> OLD.transaction_id OR NEW.stage <> OLD.stage
     OR NEW.what <> OLD.what OR NEW.runner <> OLD.runner OR NEW.adapter <> OLD.adapter
     OR NEW.argv <> OLD.argv OR NEW.started_at <> OLD.started_at THEN
    RAISE EXCEPTION 'lockstep: an invocation is finished exactly once and never changed';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_invocations_finish_once BEFORE UPDATE ON lockstep_invocations FOR EACH ROW EXECUTE FUNCTION lockstep_invocation_finish_once();
CREATE TRIGGER lockstep_invocations_no_delete BEFORE DELETE ON lockstep_invocations FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_invocations_no_truncate BEFORE TRUNCATE ON lockstep_invocations FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|C-P4.R1: a role's answer kept with its invocation; one writer per Engineer|]
      , [Interpolate.i|
ALTER TABLE lockstep_invocations
  ADD COLUMN tx_revision integer CHECK (tx_revision IS NULL OR tx_revision >= 1),
  ADD COLUMN answer text CHECK (answer IS NULL OR octet_length(answer) <= 262144),
  ADD COLUMN answer_digest text CHECK (answer_digest IS NULL OR answer_digest ~ '^[0-9a-f]{64}$'),
  ADD CONSTRAINT lockstep_invocations_answer_with_digest CHECK ((answer IS NULL) = (answer_digest IS NULL));
CREATE OR REPLACE FUNCTION lockstep_invocation_finish_once() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.finished_at IS NOT NULL
     OR NEW.id <> OLD.id OR NEW.transaction_id <> OLD.transaction_id OR NEW.stage <> OLD.stage
     OR NEW.what <> OLD.what OR NEW.runner <> OLD.runner OR NEW.adapter <> OLD.adapter
     OR NEW.argv <> OLD.argv OR NEW.started_at <> OLD.started_at
     OR NEW.tx_revision IS DISTINCT FROM OLD.tx_revision THEN
    RAISE EXCEPTION 'lockstep: an invocation is finished exactly once and never changed';
  END IF;
  RETURN NEW;
END $$;
CREATE UNIQUE INDEX lockstep_transactions_one_writer ON lockstep_transactions (engineer_name) WHERE state IN ('running', 'halted');
|]
      )
    ,
      ( [Interpolate.i|C-P6.1: backlog sources, the provenance of imported tasks, and import records|]
      , [Interpolate.i|
CREATE TABLE lockstep_backlog_sources (
  id uuid PRIMARY KEY,
  project_id uuid NOT NULL REFERENCES lockstep_projects (id),
  provider text NOT NULL CHECK (provider IN ('canonical', 'jira', 'shortcut')),
  locator text NOT NULL CHECK (char_length(locator) BETWEEN 1 AND 200 AND locator !~ '[[:space:][:cntrl:]]'),
  source_revision bigint NOT NULL CHECK (source_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (provider, locator)
);
CREATE FUNCTION lockstep_refuse_backlog_source_identity_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (OLD.id, OLD.project_id, OLD.provider, OLD.locator, OLD.created_at)
     IS DISTINCT FROM (NEW.id, NEW.project_id, NEW.provider, NEW.locator, NEW.created_at)
     OR NEW.source_revision < OLD.source_revision THEN
    RAISE EXCEPTION 'lockstep: % rows are immutable (identity, owner and revision order)', TG_TABLE_NAME;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_backlog_sources_identity BEFORE UPDATE ON lockstep_backlog_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_backlog_source_identity_change();
CREATE TRIGGER lockstep_backlog_sources_no_delete BEFORE DELETE ON lockstep_backlog_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_backlog_sources_no_truncate BEFORE TRUNCATE ON lockstep_backlog_sources FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_task_sources (
  task_id uuid PRIMARY KEY REFERENCES lockstep_project_tasks (ticket_id),
  source_id uuid NOT NULL REFERENCES lockstep_backlog_sources (id),
  source_key text NOT NULL CHECK (char_length(source_key) BETWEEN 1 AND 100 AND source_key ~ '^[A-Za-z0-9._:/\#-]+$'),
  item_revision bigint NOT NULL CHECK (item_revision >= 0),
  content_digest text NOT NULL CHECK (content_digest ~ '^[0-9a-f]{64}$'),
  blockers text NOT NULL,
  criteria text NOT NULL,
  task_revision bigint NOT NULL CHECK (task_revision >= 1),
  imported_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (source_id, source_key)
);
CREATE FUNCTION lockstep_refuse_task_source_identity_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (OLD.task_id, OLD.source_id, OLD.source_key, OLD.imported_at)
     IS DISTINCT FROM (NEW.task_id, NEW.source_id, NEW.source_key, NEW.imported_at)
     OR NEW.item_revision < OLD.item_revision THEN
    RAISE EXCEPTION 'lockstep: % rows are immutable (identity and revision order)', TG_TABLE_NAME;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_task_sources_identity BEFORE UPDATE ON lockstep_task_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_task_source_identity_change();
CREATE FUNCTION lockstep_refuse_task_source_other_project() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (SELECT project_id FROM lockstep_project_tasks WHERE ticket_id = NEW.task_id)
     IS DISTINCT FROM (SELECT project_id FROM lockstep_backlog_sources WHERE id = NEW.source_id) THEN
    RAISE EXCEPTION 'lockstep: a task''s source must belong to the task''s project';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_task_sources_same_project BEFORE INSERT ON lockstep_task_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_task_source_other_project();
CREATE TRIGGER lockstep_task_sources_no_delete BEFORE DELETE ON lockstep_task_sources FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_task_sources_no_truncate BEFORE TRUNCATE ON lockstep_task_sources FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_backlog_imports (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_id uuid NOT NULL REFERENCES lockstep_backlog_sources (id),
  document_digest text NOT NULL CHECK (document_digest ~ '^[0-9a-f]{64}$'),
  source_revision bigint NOT NULL CHECK (source_revision >= 0),
  created integer NOT NULL CHECK (created >= 0),
  updated integer NOT NULL CHECK (updated >= 0),
  unchanged integer NOT NULL CHECK (unchanged >= 0),
  refused integer NOT NULL CHECK (refused >= 0),
  decision text NOT NULL,
  imported_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_backlog_imports_immutable BEFORE UPDATE OR DELETE ON lockstep_backlog_imports FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_backlog_imports_no_truncate BEFORE TRUNCATE ON lockstep_backlog_imports FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|C-P6.3: the Planner's attempts to answer a person's questions|]
      , [Interpolate.i|
CREATE TABLE lockstep_clarifications (
  id uuid PRIMARY KEY,
  request_id uuid NOT NULL REFERENCES lockstep_human_requests (id),
  message_sequence integer NOT NULL CHECK (message_sequence >= 1),
  request_revision integer NOT NULL CHECK (request_revision >= 1),
  started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  finished_at timestamptz,
  outcome text CHECK (outcome IN ('answered', 'failed', 'no-helper', 'uncertain')),
  code text CHECK (code IS NULL OR char_length(code) BETWEEN 1 AND 200),
  answer_digest text CHECK (answer_digest IS NULL OR answer_digest ~ '^[0-9a-f]{64}$'),
  UNIQUE (request_id, message_sequence),
  CHECK ((finished_at IS NULL) = (outcome IS NULL)),
  CHECK ((outcome = 'answered') = (answer_digest IS NOT NULL))
);
CREATE FUNCTION lockstep_clarification_finish_once() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.finished_at IS NOT NULL
     OR (NEW.id, NEW.request_id, NEW.message_sequence, NEW.request_revision, NEW.started_at)
        IS DISTINCT FROM (OLD.id, OLD.request_id, OLD.message_sequence, OLD.request_revision, OLD.started_at) THEN
    RAISE EXCEPTION 'lockstep: % rows are immutable (a clarification is finished exactly once)', TG_TABLE_NAME;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_clarifications_finish_once BEFORE UPDATE ON lockstep_clarifications FOR EACH ROW EXECUTE FUNCTION lockstep_clarification_finish_once();
CREATE TRIGGER lockstep_clarifications_no_delete BEFORE DELETE ON lockstep_clarifications FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_clarifications_no_truncate BEFORE TRUNCATE ON lockstep_clarifications FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|C-P6.4: Master Plans, their immutable revisions, the owner's decisions, units, edges, reconciliations and Planner drafts|]
      , [Interpolate.i|
CREATE TABLE lockstep_plans (
  id uuid PRIMARY KEY,
  project_id uuid NOT NULL UNIQUE REFERENCES lockstep_projects (id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER lockstep_plans_immutable BEFORE UPDATE OR DELETE ON lockstep_plans FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plans_no_truncate BEFORE TRUNCATE ON lockstep_plans FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_drafts (
  id uuid PRIMARY KEY,
  project_id uuid NOT NULL REFERENCES lockstep_projects (id),
  idempotency_key text NOT NULL UNIQUE CHECK (char_length(idempotency_key) BETWEEN 1 AND 200),
  request_digest text NOT NULL CHECK (request_digest ~ '^[0-9a-f]{64}$'),
  prd_text text NOT NULL CHECK (char_length(prd_text) BETWEEN 1 AND 200000),
  prd_digest text NOT NULL CHECK (prd_digest ~ '^[0-9a-f]{64}$'),
  architecture_text text CHECK (architecture_text IS NULL OR char_length(architecture_text) BETWEEN 1 AND 200000),
  architecture_digest text CHECK (architecture_digest IS NULL OR architecture_digest ~ '^[0-9a-f]{64}$'),
  requested_by text NOT NULL CHECK (char_length(requested_by) BETWEEN 1 AND 200),
  requested_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  started_at timestamptz,
  finished_at timestamptz,
  outcome text CHECK (outcome IN ('proposed', 'refused', 'failed', 'no-helper', 'uncertain')),
  code text CHECK (code IS NULL OR char_length(code) BETWEEN 1 AND 4000),
  CHECK ((architecture_text IS NULL) = (architecture_digest IS NULL)),
  CHECK ((finished_at IS NULL) = (outcome IS NULL)),
  CHECK (finished_at IS NULL OR started_at IS NOT NULL)
);
CREATE FUNCTION lockstep_plan_draft_progress() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.finished_at IS NOT NULL
     OR (OLD.started_at IS NOT NULL AND NEW.started_at IS DISTINCT FROM OLD.started_at)
     OR (NEW.id, NEW.project_id, NEW.idempotency_key, NEW.request_digest, NEW.prd_text, NEW.prd_digest, NEW.architecture_text, NEW.architecture_digest, NEW.requested_by, NEW.requested_at)
        IS DISTINCT FROM (OLD.id, OLD.project_id, OLD.idempotency_key, OLD.request_digest, OLD.prd_text, OLD.prd_digest, OLD.architecture_text, OLD.architecture_digest, OLD.requested_by, OLD.requested_at) THEN
    RAISE EXCEPTION 'lockstep: % rows are immutable (a draft starts once and finishes once)', TG_TABLE_NAME;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_plan_drafts_progress BEFORE UPDATE ON lockstep_plan_drafts FOR EACH ROW EXECUTE FUNCTION lockstep_plan_draft_progress();
CREATE TRIGGER lockstep_plan_drafts_no_delete BEFORE DELETE ON lockstep_plan_drafts FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_drafts_no_truncate BEFORE TRUNCATE ON lockstep_plan_drafts FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_revisions (
  id uuid PRIMARY KEY,
  plan_id uuid NOT NULL REFERENCES lockstep_plans (id),
  revision_number integer NOT NULL CHECK (revision_number >= 1),
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  document text NOT NULL,
  proposed_by text NOT NULL CHECK (proposed_by IN ('Human', 'Planner')),
  proposer text NOT NULL CHECK (char_length(proposer) BETWEEN 1 AND 200),
  draft_id uuid REFERENCES lockstep_plan_drafts (id),
  idempotency_key text NOT NULL UNIQUE CHECK (char_length(idempotency_key) BETWEEN 1 AND 200),
  uncertainties integer NOT NULL CHECK (uncertainties >= 0),
  proposed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (plan_id, revision_number),
  UNIQUE (plan_id, digest),
  CHECK ((proposed_by = 'Planner') = (draft_id IS NOT NULL))
);
CREATE TRIGGER lockstep_plan_revisions_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_revisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_revisions_no_truncate BEFORE TRUNCATE ON lockstep_plan_revisions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_decisions (
  revision_id uuid PRIMARY KEY REFERENCES lockstep_plan_revisions (id),
  decision text NOT NULL CHECK (decision IN ('approved', 'rejected')),
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  actor text NOT NULL CHECK (char_length(actor) BETWEEN 1 AND 200),
  decided_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE FUNCTION lockstep_refuse_plan_decision_digest() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF (SELECT digest FROM lockstep_plan_revisions WHERE id = NEW.revision_id) IS DISTINCT FROM NEW.digest THEN
    RAISE EXCEPTION 'lockstep: a plan decision must name its revision''s digest';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER lockstep_plan_decisions_digest BEFORE INSERT ON lockstep_plan_decisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_plan_decision_digest();
CREATE TRIGGER lockstep_plan_decisions_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_decisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_decisions_no_truncate BEFORE TRUNCATE ON lockstep_plan_decisions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_units (
  revision_id uuid NOT NULL REFERENCES lockstep_plan_decisions (revision_id),
  unit_key text NOT NULL CHECK (char_length(unit_key) BETWEEN 1 AND 64),
  task_id uuid NOT NULL REFERENCES lockstep_project_tasks (ticket_id),
  unit_digest text NOT NULL CHECK (unit_digest ~ '^[0-9a-f]{64}$'),
  work_kind text NOT NULL,
  profile_id text NOT NULL,
  provisional boolean NOT NULL,
  priority integer NOT NULL,
  ordinal integer NOT NULL CHECK (ordinal >= 0),
  PRIMARY KEY (revision_id, unit_key),
  UNIQUE (revision_id, task_id)
);
CREATE TRIGGER lockstep_plan_units_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_units FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_units_no_truncate BEFORE TRUNCATE ON lockstep_plan_units FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_edges (
  revision_id uuid NOT NULL,
  dependent_key text NOT NULL,
  prerequisite_key text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('technical', 'human-acceptance', 'external')),
  PRIMARY KEY (revision_id, dependent_key, prerequisite_key),
  FOREIGN KEY (revision_id, dependent_key) REFERENCES lockstep_plan_units (revision_id, unit_key),
  FOREIGN KEY (revision_id, prerequisite_key) REFERENCES lockstep_plan_units (revision_id, unit_key)
);
CREATE TRIGGER lockstep_plan_edges_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_edges FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_edges_no_truncate BEFORE TRUNCATE ON lockstep_plan_edges FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_plan_reconciliations (
  revision_id uuid NOT NULL REFERENCES lockstep_plan_decisions (revision_id),
  unit_key text NOT NULL CHECK (char_length(unit_key) BETWEEN 1 AND 64),
  outcome text NOT NULL CHECK (outcome IN ('added', 'kept', 'changed', 'invalidated', 'withdrawn')),
  previous_revision_id uuid REFERENCES lockstep_plan_revisions (id),
  PRIMARY KEY (revision_id, unit_key)
);
CREATE TRIGGER lockstep_plan_reconciliations_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_reconciliations FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_reconciliations_no_truncate BEFORE TRUNCATE ON lockstep_plan_reconciliations FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|R-P6.4-4: a rejected or superseded plan may be proposed again as a new revision|]
      , [Interpolate.i|
ALTER TABLE lockstep_plan_revisions DROP CONSTRAINT lockstep_plan_revisions_plan_id_digest_key;
CREATE INDEX lockstep_plan_revisions_digest ON lockstep_plan_revisions (plan_id, digest);
|]
      )
    ,
      ( [Interpolate.i|C-P6.5: the scheduler's hand-overs of plan units, and the accepted fixes a fix was built on|]
      , [Interpolate.i|
CREATE TABLE lockstep_plan_dispatches (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  revision_id uuid NOT NULL REFERENCES lockstep_plan_decisions (revision_id),
  unit_key text NOT NULL,
  task_id uuid NOT NULL UNIQUE REFERENCES lockstep_project_tasks (ticket_id),
  work_order_id uuid NOT NULL UNIQUE REFERENCES lockstep_work_orders (id),
  idempotency_key text NOT NULL UNIQUE,
  dispatched_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (revision_id, unit_key) REFERENCES lockstep_plan_units (revision_id, unit_key)
);
CREATE TRIGGER lockstep_plan_dispatches_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_dispatches FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_dispatches_no_truncate BEFORE TRUNCATE ON lockstep_plan_dispatches FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_fix_bases (
  transaction_id uuid NOT NULL REFERENCES lockstep_transactions (id),
  ancestor_transaction_id uuid NOT NULL REFERENCES lockstep_transactions (id),
  accepted_commit text NOT NULL CHECK (accepted_commit ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (transaction_id, ancestor_transaction_id),
  CHECK (transaction_id <> ancestor_transaction_id)
);
CREATE TRIGGER lockstep_fix_bases_immutable BEFORE UPDATE OR DELETE ON lockstep_fix_bases FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_fix_bases_no_truncate BEFORE TRUNCATE ON lockstep_fix_bases FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|R-P6.5-6: the scheduler's refused hand-overs, each recorded when it differs from the last for its unit|]
      , [Interpolate.i|
CREATE TABLE lockstep_plan_dispatch_refusals (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  revision_id uuid NOT NULL REFERENCES lockstep_plan_decisions (revision_id),
  unit_key text NOT NULL,
  code text NOT NULL CHECK (char_length(code) BETWEEN 1 AND 200),
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (revision_id, unit_key) REFERENCES lockstep_plan_units (revision_id, unit_key)
);
CREATE INDEX lockstep_plan_dispatch_refusals_unit ON lockstep_plan_dispatch_refusals (revision_id, unit_key, id);
CREATE TRIGGER lockstep_plan_dispatch_refusals_immutable BEFORE UPDATE OR DELETE ON lockstep_plan_dispatch_refusals FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_plan_dispatch_refusals_no_truncate BEFORE TRUNCATE ON lockstep_plan_dispatch_refusals FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|C-P6.6: the kind of work each hand-over is (every earlier one a bug fix)|]
      , [Interpolate.i|
ALTER TABLE lockstep_bug_admissions ADD COLUMN work_kind text NOT NULL DEFAULT 'bug-fix' CHECK (work_kind IN ('bug-fix', 'feature', 'greenfield', 'refactor', 'documentation'));
|]
      )
    ,
      ( [Interpolate.i|C-P6.7: fixes that stopped counting, and a task handed over again once its fix has stopped|]
      , [Interpolate.i|
CREATE TABLE lockstep_fix_invalidations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  transaction_id uuid NOT NULL REFERENCES lockstep_transactions (id),
  code text NOT NULL CHECK (code IN ('ancestor-rejected', 'plan-changed')),
  cause_transaction_id uuid REFERENCES lockstep_transactions (id),
  cause_revision_id uuid REFERENCES lockstep_plan_decisions (revision_id),
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK ((code = 'ancestor-rejected' AND cause_transaction_id IS NOT NULL AND cause_revision_id IS NULL)
      OR (code = 'plan-changed' AND cause_revision_id IS NOT NULL AND cause_transaction_id IS NULL))
);
CREATE INDEX lockstep_fix_invalidations_transaction ON lockstep_fix_invalidations (transaction_id);
CREATE TRIGGER lockstep_fix_invalidations_immutable BEFORE UPDATE OR DELETE ON lockstep_fix_invalidations FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_fix_invalidations_no_truncate BEFORE TRUNCATE ON lockstep_fix_invalidations FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
ALTER TABLE lockstep_bug_admissions DROP CONSTRAINT lockstep_bug_admissions_task_id_key;
CREATE INDEX lockstep_bug_admissions_task ON lockstep_bug_admissions (task_id, id);
|]
      )
    ,
      ( [Interpolate.i|R-P6.7-7: at most one invalidation per fix|]
      , [Interpolate.i|
CREATE UNIQUE INDEX lockstep_fix_invalidations_one ON lockstep_fix_invalidations (transaction_id);
|]
      )
    ,
      ( [Interpolate.i|C-P6.9: improvement proposals and the owner's decisions on them, never installed|]
      , [Interpolate.i|
CREATE TABLE lockstep_improvement_proposals (
  id text PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE,
  digest text NOT NULL UNIQUE,
  scope text NOT NULL CHECK (scope IN ('engineering-practice', 'profile-rule', 'test-adequacy', 'review-instructions', 'skill')),
  target text NOT NULL CHECK (length(target) BETWEEN 1 AND 200),
  current_version text NOT NULL CHECK (length(current_version) BETWEEN 1 AND 100),
  proposed_version text NOT NULL CHECK (length(proposed_version) BETWEEN 1 AND 100),
  title text NOT NULL CHECK (length(title) BETWEEN 1 AND 200),
  benefit text NOT NULL CHECK (length(benefit) BETWEEN 1 AND 4000),
  risks text NOT NULL CHECK (length(risks) BETWEEN 1 AND 4000),
  evidence text NOT NULL CHECK (length(evidence) > 0),
  support integer NOT NULL CHECK (support > 0),
  private boolean NOT NULL,
  proposed_by text NOT NULL CHECK (proposed_by IN ('person', 'fix')),
  proposer text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (current_version <> proposed_version),
  CHECK (NOT (private AND proposed_by = 'fix'))
);
CREATE TRIGGER lockstep_improvement_proposals_immutable BEFORE UPDATE OR DELETE ON lockstep_improvement_proposals FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_improvement_proposals_no_truncate BEFORE TRUNCATE ON lockstep_improvement_proposals FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_improvement_decisions (
  proposal_id text PRIMARY KEY REFERENCES lockstep_improvement_proposals (id),
  decision text NOT NULL CHECK (decision IN ('approved', 'rejected')),
  version_seen text NOT NULL,
  actor text NOT NULL CHECK (actor = 'person'),
  decided_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER lockstep_improvement_decisions_immutable BEFORE UPDATE OR DELETE ON lockstep_improvement_decisions FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_improvement_decisions_no_truncate BEFORE TRUNCATE ON lockstep_improvement_decisions FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|Update 2 R6.3: a person's cancel of a task whose fix is live, and how it was settled once the fix stopped|]
      , [Interpolate.i|
CREATE TABLE lockstep_task_cancellations (
  work_order_id uuid PRIMARY KEY REFERENCES lockstep_work_orders (id),
  task_id uuid NOT NULL REFERENCES lockstep_project_tasks (ticket_id),
  session text NOT NULL CHECK (char_length(session) BETWEEN 1 AND 200),
  requested_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX lockstep_task_cancellations_task ON lockstep_task_cancellations (task_id, requested_at);
CREATE TRIGGER lockstep_task_cancellations_immutable BEFORE UPDATE OR DELETE ON lockstep_task_cancellations FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_task_cancellations_no_truncate BEFORE TRUNCATE ON lockstep_task_cancellations FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
CREATE TABLE lockstep_task_cancellation_settlements (
  work_order_id uuid PRIMARY KEY REFERENCES lockstep_task_cancellations (work_order_id),
  outcome text NOT NULL CHECK (outcome IN ('canceled', 'not-canceled')),
  reason text NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 200),
  settled_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TRIGGER lockstep_task_cancellation_settlements_immutable BEFORE UPDATE OR DELETE ON lockstep_task_cancellation_settlements FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_task_cancellation_settlements_no_truncate BEFORE TRUNCATE ON lockstep_task_cancellation_settlements FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ,
      ( [Interpolate.i|Update 5 DG08-U4-1: phase-gate signoffs, each bound to the gate prerequisite's approved content digest (no foreign key to the projects or tasks tables, which writers lock EXCLUSIVE: a key check there would order a Done's lock after lockTasks; the unit is pinned by revision and key)|]
      , [Interpolate.i|
CREATE TABLE lockstep_phase_signoffs (
  id uuid PRIMARY KEY,
  idempotency_key text NOT NULL UNIQUE CHECK (char_length(idempotency_key) BETWEEN 1 AND 300),
  request_digest text NOT NULL CHECK (char_length(request_digest) BETWEEN 1 AND 200),
  project_id uuid NOT NULL,
  revision_id uuid NOT NULL REFERENCES lockstep_plan_decisions (revision_id),
  prerequisite_key text NOT NULL CHECK (char_length(prerequisite_key) BETWEEN 1 AND 200),
  prerequisite_task_id uuid NOT NULL,
  gated_phase text NOT NULL CHECK (char_length(gated_phase) BETWEEN 1 AND 200),
  prerequisite_digest text NOT NULL CHECK (char_length(prerequisite_digest) BETWEEN 1 AND 200),
  source text NOT NULL CHECK (source IN ('done', 'signoff')),
  transaction_id uuid REFERENCES lockstep_transactions (id),
  actor text NOT NULL CHECK (char_length(actor) BETWEEN 1 AND 200),
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK ((source = 'done' AND transaction_id IS NOT NULL) OR (source = 'signoff' AND transaction_id IS NULL)),
  FOREIGN KEY (revision_id, prerequisite_key) REFERENCES lockstep_plan_units (revision_id, unit_key)
);
CREATE UNIQUE INDEX lockstep_phase_signoffs_one ON lockstep_phase_signoffs (project_id, prerequisite_key, gated_phase, prerequisite_digest);
CREATE TRIGGER lockstep_phase_signoffs_immutable BEFORE UPDATE OR DELETE ON lockstep_phase_signoffs FOR EACH ROW EXECUTE FUNCTION lockstep_refuse_change();
CREATE TRIGGER lockstep_phase_signoffs_no_truncate BEFORE TRUNCATE ON lockstep_phase_signoffs FOR EACH STATEMENT EXECUTE FUNCTION lockstep_refuse_change();
|]
      )
    ]
