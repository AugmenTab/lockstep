--
-- PostgreSQL database dump
--

\restrict N4m68IlrvjAh7t8JkKhKTwGGaWYCicPG5wT83wB2UuBRFeYtXVbp2BkT65pyi89

-- Dumped from database version 17.11 (Debian 17.11-1.pgdg12+2)
-- Dumped by pg_dump version 17.11 (Debian 17.11-1.pgdg12+2)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: update_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$BEGIN NEW.updated_at = NOW(); RETURN NEW; END$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: artifact; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.artifact (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    engineering_run_id uuid NOT NULL,
    attempt integer NOT NULL,
    candidate character varying(40) NOT NULL,
    contract_revision integer NOT NULL,
    name character varying(255) NOT NULL,
    sha256 character varying(64) NOT NULL,
    size bigint NOT NULL
);


--
-- Name: check_result; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.check_result (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    engineering_run_id uuid NOT NULL,
    attempt integer NOT NULL,
    candidate character varying(40) NOT NULL,
    name character varying(64) NOT NULL,
    command text NOT NULL,
    outcome character varying(64) NOT NULL,
    exit_status integer,
    stdout text NOT NULL,
    stderr text NOT NULL,
    millis integer NOT NULL
);


--
-- Name: contract; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contract (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    engineering_run_id uuid NOT NULL,
    revision integer NOT NULL,
    body jsonb NOT NULL,
    reason text NOT NULL,
    test_first text DEFAULT ''::text NOT NULL,
    scrutiny text DEFAULT ''::text NOT NULL,
    pending boolean DEFAULT false NOT NULL,
    approved_by_human_id uuid
);


--
-- Name: decision; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.decision (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    title character varying(200) NOT NULL,
    body text NOT NULL,
    state character varying(32) NOT NULL,
    message_id uuid,
    recorded_by_human_id uuid NOT NULL,
    decided_by_human_id uuid,
    decided_at timestamp with time zone,
    supersedes_id uuid
);


--
-- Name: engineer; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.engineer (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    intent character varying(32) DEFAULT 'idle'::text NOT NULL,
    intent_by_human_id uuid,
    priority integer DEFAULT 0 NOT NULL,
    allocation jsonb,
    overrides jsonb,
    refusal text DEFAULT ''::text NOT NULL,
    refused_until timestamp with time zone,
    intent_revision integer DEFAULT 0 NOT NULL,
    held_allocation jsonb
);


--
-- Name: engineering_run; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.engineering_run (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    unit_id uuid NOT NULL,
    started_by_human_id uuid NOT NULL,
    stage character varying(32) NOT NULL,
    stage_since timestamp with time zone NOT NULL,
    basis character varying(40) NOT NULL,
    candidate character varying(40),
    accepted character varying(40),
    attempts integer NOT NULL,
    supersessions integer NOT NULL,
    unreadable integer NOT NULL,
    limit_attempts integer NOT NULL,
    limit_supersessions integer NOT NULL,
    limit_unreadable integer NOT NULL,
    limit_tokens integer NOT NULL,
    tokens integer NOT NULL,
    model character varying(64) NOT NULL,
    effort character varying(16),
    message text NOT NULL,
    stop_requested boolean NOT NULL,
    pause_requested boolean NOT NULL,
    resume_stage character varying(32),
    feedback text NOT NULL,
    artifact character varying(255),
    outputs text NOT NULL,
    finished_at timestamp with time zone,
    binding jsonb,
    pending_revision integer,
    usage_unknown boolean DEFAULT false NOT NULL,
    continues_run_id uuid,
    waiting text DEFAULT ''::text NOT NULL,
    roles jsonb,
    revalidates_run_id uuid,
    allocation jsonb,
    baseline_run_id uuid
);


--
-- Name: human; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.human (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    display_name character varying(80) NOT NULL
);


--
-- Name: installation_limit; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.installation_limit (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    scope character varying(32) NOT NULL,
    engineers integer NOT NULL,
    cpus integer NOT NULL,
    memory_mib integer NOT NULL,
    disk_gib integer NOT NULL,
    verifier_slots integer NOT NULL,
    paused_all boolean NOT NULL,
    paused_by_human_id uuid
);


--
-- Name: invocation; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invocation (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    engineering_run_id uuid,
    role character varying(32) NOT NULL,
    attempt integer NOT NULL,
    contract_revision integer,
    exchange character varying(64) NOT NULL,
    model character varying(64) NOT NULL,
    state character varying(32) NOT NULL,
    outcome character varying(64) NOT NULL,
    detail text NOT NULL,
    input_tokens integer,
    output_tokens integer,
    cache_write_tokens integer,
    cache_read_tokens integer,
    answer text,
    finished_at timestamp with time zone,
    account_id uuid,
    effort character varying(16),
    verifier_slot integer,
    verifier_lease character varying(64),
    usage_report character varying(16),
    reserved_tokens integer DEFAULT 0 NOT NULL,
    place_stopped_at timestamp with time zone,
    message_id uuid
);


--
-- Name: launch_grant; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.launch_grant (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    human_id uuid NOT NULL,
    token_digest character(64) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    consumed_at timestamp with time zone
);


--
-- Name: message; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.message (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    thread_kind character varying(32) NOT NULL,
    unit_id uuid,
    thread_run_id uuid,
    author_kind character varying(32) NOT NULL,
    author_human_id uuid,
    asked character varying(32) NOT NULL,
    body text NOT NULL,
    reply_to_id uuid,
    state character varying(32),
    detail text NOT NULL,
    basis jsonb,
    proposals jsonb NOT NULL,
    submission character varying(64),
    cancel_requested boolean NOT NULL,
    finished_at timestamp with time zone,
    plan_id uuid
);


--
-- Name: mount_request; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.mount_request
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notice; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notice (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    kind character varying(32) NOT NULL,
    unit_id uuid,
    run_id uuid,
    episode timestamp with time zone,
    contract_revision integer,
    plan_id uuid,
    title text NOT NULL,
    body text NOT NULL,
    resolution text NOT NULL,
    resolved_by_human_id uuid,
    resolved_at timestamp with time zone
);


--
-- Name: notice_read; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notice_read (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    notice_id uuid NOT NULL,
    human_id uuid NOT NULL
);


--
-- Name: plan_revision; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plan_revision (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    number integer,
    state character varying(32) NOT NULL,
    document jsonb NOT NULL,
    requirements integer,
    extends integer,
    decisions jsonb,
    source text NOT NULL,
    message_id uuid,
    author_human_id uuid NOT NULL,
    approved_by_human_id uuid,
    approved_at timestamp with time zone,
    edits integer NOT NULL,
    mode character varying(32)
);


--
-- Name: project; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.project (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    workspace_id uuid NOT NULL,
    name character varying(80) NOT NULL,
    description text NOT NULL,
    configuration jsonb NOT NULL,
    queue_revision integer DEFAULT 0 NOT NULL
);


--
-- Name: provider_account; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.provider_account (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    name character varying(32) NOT NULL,
    label character varying(120) NOT NULL,
    concurrency integer NOT NULL,
    cooldown_until timestamp with time zone,
    strikes integer NOT NULL,
    last_limit text NOT NULL,
    allowance bigint,
    allowance_since timestamp with time zone NOT NULL,
    sign_in_needed_at timestamp with time zone,
    held_since timestamp with time zone
);


--
-- Name: provider_setting; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.provider_setting (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    workspace_id uuid NOT NULL,
    model character varying(64) NOT NULL,
    effort character varying(16),
    limit_attempts integer NOT NULL,
    limit_supersessions integer NOT NULL,
    limit_unreadable integer NOT NULL,
    limit_tokens integer NOT NULL,
    roles jsonb
);


--
-- Name: repository; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.repository (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    engineer_id uuid NOT NULL,
    path character varying(1024) NOT NULL,
    origin character varying(32) NOT NULL,
    authorized_by_human_id uuid NOT NULL,
    setup_status character varying(32) NOT NULL,
    setup_failure text,
    setup_inventory jsonb,
    inspection jsonb,
    awaits_request bigint DEFAULT 0 NOT NULL,
    folder_grant integer DEFAULT 0 NOT NULL,
    git_identity text,
    staged_directory text,
    write_granted_by_human_id uuid,
    development_head character varying(40),
    git_directory_seen text,
    git_directory_candidate text,
    physical_key text,
    common_dir text,
    remote_key text
);


--
-- Name: requirements_revision; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.requirements_revision (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    number integer,
    state character varying(32) NOT NULL,
    body text NOT NULL,
    source text NOT NULL,
    message_id uuid,
    based_on integer,
    author_human_id uuid NOT NULL,
    approved_by_human_id uuid,
    approved_at timestamp with time zone,
    edits integer NOT NULL
);


--
-- Name: session; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.session (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    human_id uuid NOT NULL,
    token_digest character(64) NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone
);


--
-- Name: verifier_lease; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.verifier_lease (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    slot integer NOT NULL,
    run_id uuid,
    token character varying(64),
    state character varying(32) NOT NULL,
    since timestamp with time zone NOT NULL,
    detail text NOT NULL
);


--
-- Name: work_unit; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.work_unit (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    title character varying(200) NOT NULL,
    description text NOT NULL,
    acceptance text NOT NULL,
    queue_column character varying(32) NOT NULL,
    "position" integer NOT NULL,
    revision integer NOT NULL,
    source_kind character varying(32) NOT NULL,
    requested_by_human_id uuid NOT NULL,
    source_plan_id uuid,
    plan_entry character varying(64),
    source_message_id uuid,
    amended_by_plan_id uuid
);


--
-- Name: work_unit_dependency; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.work_unit_dependency (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    project_id uuid NOT NULL,
    unit_id uuid NOT NULL,
    prerequisite_id uuid NOT NULL,
    kind character varying(32) NOT NULL
);


--
-- Name: workspace; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.workspace (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    inserted_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    name character varying(80) NOT NULL,
    owner_id uuid NOT NULL,
    projects_directory character varying(1024) NOT NULL,
    setup_preference character varying(32) NOT NULL
);


--
-- Data for Name: artifact; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: check_result; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.check_result VALUES ('af121d41-8eaa-4bf4-9076-da0d9e9c72e4', '2026-12-14 16:58:09.064577+00', '2026-12-14 16:58:09.064577+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 0, 'df82a454383fe48fd7a9ddfb5ea66199a0d7f09e', 'parse', '( test -f parse.txt ) || { echo ''not done: parse''; exit 1; }', 'failed-first', 1, 'not done: parse
', '', 5);
INSERT INTO public.check_result VALUES ('ee3fa5fd-ad06-4483-9793-3b25cf4ca68b', '2026-12-14 16:58:09.873871+00', '2026-12-14 16:58:09.873871+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 1, 'a79860843ccb650183b984c17b484dd76fc80d91', 'parse', '( test -f parse.txt ) || { echo ''not done: parse''; exit 1; }', 'passed', 0, '', '', 5);


--
-- Data for Name: contract; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.contract VALUES ('6fd7af17-d1cf-4240-8989-db8d5bae9377', '2026-12-14 16:58:09.098851+00', '2026-12-14 16:58:09.098851+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 1, '{"cases": [{"id": "A1", "text": "the checks pass", "polarity": "positive", "requirement": "R1"}, {"id": "A2", "text": "bad input is refused", "polarity": "negative", "requirement": "R1"}], "notes": "", "scope": ["parse.txt"], "tests": [{"path": "tests/parse.sh", "covers": ["A1", "A2"], "content": "# protected test of parse\n"}], "checks": [{"name": "parse", "covers": ["A1", "A2"], "command": "( test -f parse.txt ) || { echo ''not done: parse''; exit 1; }", "fails_with": "not done: parse"}], "summary": "Do the work.", "requirements": [{"id": "R1", "text": "it works", "fulfils": ["W1"], "behavior": true}], "supersessions": []}', 'The first Contract.', 'Check parse (( test -f parse.txt ) || { echo ''not done: parse''; exit 1; }): failed-first, exit status 1
Output (last part):
not done: parse



', '', false, NULL);


--
-- Data for Name: decision; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: engineer; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.engineer VALUES ('54b23c68-1813-4aae-a4f4-b207e999a39a', '2026-12-14 16:57:57.866004+00', '2026-12-14 16:58:09.105012+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'running', 'e6b07796-ce26-4be1-8d62-957c12276b17', 0, NULL, NULL, '', NULL, 1, '{"cpus": 2, "disk_gib": 16, "memory_mib": 2048}');


--
-- Data for Name: engineering_run; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.engineering_run VALUES ('43e3b59f-eace-460c-8ad6-617298ae7443', '2026-12-14 16:58:08.383121+00', '2026-12-14 16:58:10.516609+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'f25d844c-d4de-4291-b973-08f429507e42', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'accepted', '2026-12-14 16:58:10.629489+00', 'df82a454383fe48fd7a9ddfb5ea66199a0d7f09e', 'a79860843ccb650183b984c17b484dd76fc80d91', 'a79860843ccb650183b984c17b484dd76fc80d91', 1, 0, 0, 3, 2, 2, 600000, 3600, 'opus', NULL, 'Reviewed.', false, false, NULL, '', NULL, '', '2026-12-14 16:58:10.629489+00', '{"plan": "49fcf9ca-3487-445f-9ffd-066531d73aca", "grant": "6a5bee0e-25d4-4653-b58c-0befc4a1c384.0", "title": "Parse input", "folder": "/tmp/lockstep-it-085c5d53e7bfa95e/home/Started", "acceptance": "make test", "repository": "6a5bee0e-25d4-4653-b58c-0befc4a1c384", "description": "Builds Parse input", "git_identity": "177:66119996", "requirements": 1, "configuration": {"kind": "new", "sources": ["direct"], "delivery": "local", "provider": "default", "repository": "create", "constraints": "", "environment": "auto", "test_command": "", "build_command": ""}, "prerequisites": []}', NULL, false, NULL, '', '[{"role": "planner", "model": "opus", "account": "6d0f9306-5320-49d7-b501-7f117a0901a8"}, {"role": "implementer", "model": "opus", "account": "6d0f9306-5320-49d7-b501-7f117a0901a8"}, {"role": "reviewer", "model": "opus", "account": "6d0f9306-5320-49d7-b501-7f117a0901a8"}, {"role": "conversation", "model": "opus", "account": "6d0f9306-5320-49d7-b501-7f117a0901a8"}]', NULL, '{"cpus": 2, "disk_gib": 16, "memory_mib": 2048}', NULL);


--
-- Data for Name: human; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.human VALUES ('e6b07796-ce26-4be1-8d62-957c12276b17', '2026-12-14 16:57:57.813569+00', '2026-12-14 16:57:57.813569+00', 'Owner');


--
-- Data for Name: installation_limit; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.installation_limit VALUES ('dbdc48a7-6e81-4b6e-b808-2d258892823d', '2026-12-14 16:57:57.816522+00', '2026-12-14 16:57:57.816522+00', 'installation', 2, 6, 6144, 96, 1, false, NULL);


--
-- Data for Name: invocation; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.invocation VALUES ('15199647-8db9-46de-bca5-d960cbeefa09', '2026-12-14 16:58:06.871681+00', '2026-12-14 16:58:06.898555+00', NULL, 'conversation', 0, NULL, '166d93f11f8884b3d270a6e0a8170aa3', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"summary":"Parse, then add.","units":[{"acceptance":"make test","dependencies":[],"description":"Builds Parse input","id":"parse","phase":"1","subphase":"1","title":"Parse input"},{"acceptance":"make test","dependencies":[{"id":"parse","kind":"technical"}],"description":"Builds Add numbers","id":"add","phase":"1","subphase":"2","title":"Add numbers"}]}', '2026-12-14 16:58:06.898477+00', '6d0f9306-5320-49d7-b501-7f117a0901a8', NULL, NULL, NULL, 'final', 0, NULL, '50feb323-a789-417e-bde9-5b958f308c8a');
INSERT INTO public.invocation VALUES ('ad79a707-5b4f-4024-a158-1f3e2088e35c', '2026-12-14 16:58:08.976496+00', '2026-12-14 16:58:08.988466+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 'planner', 0, NULL, 'cefee695224b8333202e5a85a5ed2e2e', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"cases":[{"id":"A1","polarity":"positive","requirement":"R1","text":"the checks pass"},{"id":"A2","polarity":"negative","requirement":"R1","text":"bad input is refused"}],"checks":[{"command":"( test -f parse.txt ) || { echo ''not done: parse''; exit 1; }","covers":["A1","A2"],"fails_with":"not done: parse","name":"parse"}],"notes":"","requirements":[{"behavior":true,"fulfils":["W1"],"id":"R1","text":"it works"}],"scope":["parse.txt"],"summary":"Do the work.","supersessions":[],"tests":[{"content":"# protected test of parse\n","covers":["A1","A2"],"path":"tests/parse.sh"}]}', '2026-12-14 16:58:08.988442+00', '6d0f9306-5320-49d7-b501-7f117a0901a8', NULL, NULL, NULL, 'final', 0, NULL, NULL);
INSERT INTO public.invocation VALUES ('092aef8f-5303-4f19-9b6a-622c50d5dc55', '2026-12-14 16:58:09.145517+00', '2026-12-14 16:58:09.149865+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 'implementer', 1, 1, 'f259cb961324b7e5855046f1497c7ffd', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"detail":"","outcome":"candidate","summary":"I did it."}', '2026-12-14 16:58:09.149849+00', '6d0f9306-5320-49d7-b501-7f117a0901a8', NULL, NULL, NULL, 'final', 0, NULL, NULL);
INSERT INTO public.invocation VALUES ('442b14bf-c5d4-4277-b0d1-b2494e546d16', '2026-12-14 16:58:09.938074+00', '2026-12-14 16:58:09.973096+00', '43e3b59f-eace-460c-8ad6-617298ae7443', 'reviewer', 1, 1, '580ea5af3fe76ccf0879f7107da9e779', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"findings":[],"summary":"Reviewed.","verdict":"accept"}', '2026-12-14 16:58:09.9421+00', '6d0f9306-5320-49d7-b501-7f117a0901a8', NULL, 1, 'a6ebf5d79dd4b1eb444153ac317d2976', 'final', 0, '2026-12-14 16:58:09.973559+00', NULL);


--
-- Data for Name: launch_grant; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.launch_grant VALUES ('fc9c982f-aebc-47d2-b6bc-101db8d4509a', '2026-12-14 16:57:57.858156+00', '2026-12-14 16:57:57.861096+00', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'e07814ae846e675383bb9cb12aefe8bc5d0edab049c58edfbf620c2e69cd7fcf', '2026-12-14 16:59:57.857907+00', '2026-12-14 16:57:57.86106+00');


--
-- Data for Name: message; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.message VALUES ('dc78c6ea-4585-4969-8a8e-7fec4cd186eb', '2026-12-14 16:58:04.013002+00', '2026-12-14 16:58:04.013002+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'project', NULL, NULL, 'human', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'plan', 'Propose an implementation plan from the approved requirements.', NULL, NULL, '', NULL, '[]', 'plan-1', false, NULL, NULL);
INSERT INTO public.message VALUES ('50feb323-a789-417e-bde9-5b958f308c8a', '2026-12-14 16:58:04.013002+00', '2026-12-14 16:58:06.902864+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'project', NULL, NULL, 'engineer', NULL, 'plan', 'Parse, then add.

I proposed an implementation plan of 2 Work Units in 1 phase. It is a draft: review and edit it under Requirements & plan, then approve it to put its work in the queue.', 'dc78c6ea-4585-4969-8a8e-7fec4cd186eb', 'answered', '', '{"draft": {"edits": 0}, "commit": "df82a454383fe48fd7a9ddfb5ea66199a0d7f09e", "requirements": 1}', '[]', NULL, false, '2026-12-14 16:58:06.902824+00', '49fcf9ca-3487-445f-9ffd-066531d73aca');


--
-- Data for Name: notice; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.notice VALUES ('03ef0c7b-e525-433a-bb2f-8761e57a900b', '2026-12-14 16:58:06.902864+00', '2026-12-14 16:58:07.0007+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'plan', NULL, NULL, NULL, NULL, '49fcf9ca-3487-445f-9ffd-066531d73aca', 'Implementation plan proposed', 'Parse, then add.', 'Approved, and the Engineer started', 'e6b07796-ce26-4be1-8d62-957c12276b17', '2026-12-14 16:58:07.004329+00');
INSERT INTO public.notice VALUES ('8d8ebc52-ef34-44bb-a383-ebe3934846ba', '2026-12-14 16:58:10.516609+00', '2026-12-14 16:58:10.516609+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'review', 'f25d844c-d4de-4291-b973-08f429507e42', '43e3b59f-eace-460c-8ad6-617298ae7443', '2026-12-14 16:58:10.629489+00', NULL, NULL, 'Parse input', 'The result passed its checks and review. Try it, then accept it or ask for a correction.', '', NULL, NULL);


--
-- Data for Name: notice_read; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: plan_revision; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.plan_revision VALUES ('49fcf9ca-3487-445f-9ffd-066531d73aca', '2026-12-14 16:58:06.902864+00', '2026-12-14 16:58:07.0007+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 1, 'approved', '{"units": [{"id": "parse", "phase": "1", "title": "Parse input", "subphase": "1", "acceptance": "make test", "description": "Builds Parse input", "dependencies": []}, {"id": "add", "phase": "1", "title": "Add numbers", "subphase": "2", "acceptance": "make test", "description": "Builds Add numbers", "dependencies": [{"id": "parse", "kind": "technical"}]}], "summary": "Parse, then add."}', 1, NULL, '[]', 'Proposed by the Engineer', '50feb323-a789-417e-bde9-5b958f308c8a', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'e6b07796-ce26-4be1-8d62-957c12276b17', '2026-12-14 16:58:07.001712+00', 0, 'start');


--
-- Data for Name: project; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.project VALUES ('df37b6e9-dc09-4b2a-91a9-18bb13458b69', '2026-12-14 16:57:57.866004+00', '2026-12-14 16:58:10.516609+00', 'c5ccb91b-78ca-40ce-b941-0d1eff975056', 'Started', '', '{"kind": "new", "sources": ["direct"], "delivery": "local", "provider": "default", "repository": "create", "constraints": "", "environment": "auto", "test_command": "", "build_command": ""}', 3);


--
-- Data for Name: provider_account; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.provider_account VALUES ('6d0f9306-5320-49d7-b501-7f117a0901a8', '2026-12-14 16:57:57.816522+00', '2026-12-14 16:57:57.816522+00', 'main', 'Claude subscription', 2, NULL, 0, '', NULL, '2026-12-14 16:57:57.817106+00', NULL, NULL);


--
-- Data for Name: provider_setting; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: repository; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.repository VALUES ('6a5bee0e-25d4-4653-b58c-0befc4a1c384', '2026-12-14 16:57:57.866004+00', '2026-12-14 16:58:10.516609+00', '54b23c68-1813-4aae-a4f4-b207e999a39a', '/tmp/lockstep-it-085c5d53e7bfa95e/home/Started', 'created', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'ready', NULL, NULL, '{"head": "df82a454383fe48fd7a9ddfb5ea66199a0d7f09e", "dirty": false, "branch": "main", "observation": {"physical": {"inode": 66119996, "device": 177}, "common_dir": "/tmp/lockstep-it-085c5d53e7bfa95e/home/Started/.git", "other_remotes": []}}', 9, 0, '177:66119996', NULL, NULL, 'a79860843ccb650183b984c17b484dd76fc80d91', '177:66119996', NULL, '177:66119996', '/tmp/lockstep-it-085c5d53e7bfa95e/home/Started/.git', NULL);


--
-- Data for Name: requirements_revision; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.requirements_revision VALUES ('b71c2c26-45c1-43b9-96da-bfe9e1e8277e', '2026-12-14 16:58:03.999736+00', '2026-12-14 16:58:04.007693+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 1, 'approved', '# Calculator

It adds two numbers given on the command line.', 'Written in Lockstep', NULL, NULL, 'e6b07796-ce26-4be1-8d62-957c12276b17', 'e6b07796-ce26-4be1-8d62-957c12276b17', '2026-12-14 16:58:04.00859+00', 1);


--
-- Data for Name: session; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.session VALUES ('fa14f7c4-ea5e-4cd3-9f48-30dea1272b58', '2026-12-14 16:57:57.861096+00', '2026-12-14 16:57:57.861096+00', 'e6b07796-ce26-4be1-8d62-957c12276b17', 'fc5d9fbe670fc6316a63cd37d823507235487485af75a43fad11ba8385d03940', '2027-01-13 16:57:57.86106+00', NULL);


--
-- Data for Name: verifier_lease; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.verifier_lease VALUES ('aa654edf-d662-49c2-8c53-59e4037188b8', '2026-12-14 16:57:57.816522+00', '2026-12-14 16:57:57.816522+00', 2, NULL, NULL, 'free', '2026-12-14 16:57:57.817106+00', '');
INSERT INTO public.verifier_lease VALUES ('d36535ea-e45d-4069-b382-a39f13915296', '2026-12-14 16:57:57.816522+00', '2026-12-14 16:58:09.973096+00', 1, NULL, NULL, 'free', '2026-12-14 16:58:09.973559+00', '');


--
-- Data for Name: work_unit; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.work_unit VALUES ('d8088f47-0136-41ae-b3b9-49a1c58b20d0', '2026-12-14 16:58:07.0007+00', '2026-12-14 16:58:08.383121+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'Add numbers', 'Builds Add numbers', 'make test', 'ready', 0, 1, 'plan', 'e6b07796-ce26-4be1-8d62-957c12276b17', '49fcf9ca-3487-445f-9ffd-066531d73aca', 'add', NULL, NULL);
INSERT INTO public.work_unit VALUES ('f25d844c-d4de-4291-b973-08f429507e42', '2026-12-14 16:58:07.0007+00', '2026-12-14 16:58:10.516609+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'Parse input', 'Builds Parse input', 'make test', 'in-review', 0, 3, 'plan', 'e6b07796-ce26-4be1-8d62-957c12276b17', '49fcf9ca-3487-445f-9ffd-066531d73aca', 'parse', NULL, NULL);


--
-- Data for Name: work_unit_dependency; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.work_unit_dependency VALUES ('9723010a-48b1-42b6-9757-25e4d8ea589f', '2026-12-14 16:58:07.0007+00', '2026-12-14 16:58:07.0007+00', 'df37b6e9-dc09-4b2a-91a9-18bb13458b69', 'd8088f47-0136-41ae-b3b9-49a1c58b20d0', 'f25d844c-d4de-4291-b973-08f429507e42', 'technical');


--
-- Data for Name: workspace; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.workspace VALUES ('c5ccb91b-78ca-40ce-b941-0d1eff975056', '2026-12-14 16:57:57.813569+00', '2026-12-14 16:57:57.813569+00', 'Personal workspace', 'e6b07796-ce26-4be1-8d62-957c12276b17', '/tmp/lockstep-it-085c5d53e7bfa95e/home/Projects', 'ask');


--
-- Name: mount_request; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.mount_request', 9, true);


--
-- Name: artifact artifact_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.artifact
    ADD CONSTRAINT artifact_pkey PRIMARY KEY (id);


--
-- Name: check_result check_result_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.check_result
    ADD CONSTRAINT check_result_pkey PRIMARY KEY (id);


--
-- Name: contract contract_engineering_run_id_revision_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract
    ADD CONSTRAINT contract_engineering_run_id_revision_key UNIQUE (engineering_run_id, revision);


--
-- Name: contract contract_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract
    ADD CONSTRAINT contract_pkey PRIMARY KEY (id);


--
-- Name: decision decision_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.decision
    ADD CONSTRAINT decision_pkey PRIMARY KEY (id);


--
-- Name: engineer engineer_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineer
    ADD CONSTRAINT engineer_pkey PRIMARY KEY (id);


--
-- Name: engineer engineer_project_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineer
    ADD CONSTRAINT engineer_project_id_key UNIQUE (project_id);


--
-- Name: engineering_run engineering_run_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineering_run
    ADD CONSTRAINT engineering_run_pkey PRIMARY KEY (id);


--
-- Name: human human_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.human
    ADD CONSTRAINT human_pkey PRIMARY KEY (id);


--
-- Name: installation_limit installation_limit_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.installation_limit
    ADD CONSTRAINT installation_limit_pkey PRIMARY KEY (id);


--
-- Name: installation_limit installation_limit_scope_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.installation_limit
    ADD CONSTRAINT installation_limit_scope_key UNIQUE (scope);


--
-- Name: invocation invocation_exchange_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invocation
    ADD CONSTRAINT invocation_exchange_key UNIQUE (exchange);


--
-- Name: invocation invocation_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invocation
    ADD CONSTRAINT invocation_pkey PRIMARY KEY (id);


--
-- Name: launch_grant launch_grant_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.launch_grant
    ADD CONSTRAINT launch_grant_pkey PRIMARY KEY (id);


--
-- Name: launch_grant launch_grant_token_digest_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.launch_grant
    ADD CONSTRAINT launch_grant_token_digest_key UNIQUE (token_digest);


--
-- Name: message message_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.message
    ADD CONSTRAINT message_pkey PRIMARY KEY (id);


--
-- Name: message message_submission_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.message
    ADD CONSTRAINT message_submission_key UNIQUE (submission);


--
-- Name: notice notice_kind_run_id_episode_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice
    ADD CONSTRAINT notice_kind_run_id_episode_key UNIQUE (kind, run_id, episode);


--
-- Name: notice notice_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice
    ADD CONSTRAINT notice_pkey PRIMARY KEY (id);


--
-- Name: notice_read notice_read_notice_id_human_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice_read
    ADD CONSTRAINT notice_read_notice_id_human_id_key UNIQUE (notice_id, human_id);


--
-- Name: notice_read notice_read_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice_read
    ADD CONSTRAINT notice_read_pkey PRIMARY KEY (id);


--
-- Name: plan_revision plan_revision_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_revision
    ADD CONSTRAINT plan_revision_pkey PRIMARY KEY (id);


--
-- Name: plan_revision plan_revision_project_id_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_revision
    ADD CONSTRAINT plan_revision_project_id_number_key UNIQUE (project_id, number);


--
-- Name: project project_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project
    ADD CONSTRAINT project_pkey PRIMARY KEY (id);


--
-- Name: provider_account provider_account_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_account
    ADD CONSTRAINT provider_account_name_key UNIQUE (name);


--
-- Name: provider_account provider_account_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_account
    ADD CONSTRAINT provider_account_pkey PRIMARY KEY (id);


--
-- Name: provider_setting provider_setting_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_setting
    ADD CONSTRAINT provider_setting_pkey PRIMARY KEY (id);


--
-- Name: provider_setting provider_setting_workspace_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_setting
    ADD CONSTRAINT provider_setting_workspace_id_key UNIQUE (workspace_id);


--
-- Name: repository repository_common_dir_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_common_dir_key UNIQUE (common_dir);


--
-- Name: repository repository_engineer_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_engineer_id_key UNIQUE (engineer_id);


--
-- Name: repository repository_path_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_path_key UNIQUE (path);


--
-- Name: repository repository_physical_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_physical_key_key UNIQUE (physical_key);


--
-- Name: repository repository_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_pkey PRIMARY KEY (id);


--
-- Name: repository repository_remote_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_remote_key_key UNIQUE (remote_key);


--
-- Name: requirements_revision requirements_revision_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.requirements_revision
    ADD CONSTRAINT requirements_revision_pkey PRIMARY KEY (id);


--
-- Name: requirements_revision requirements_revision_project_id_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.requirements_revision
    ADD CONSTRAINT requirements_revision_project_id_number_key UNIQUE (project_id, number);


--
-- Name: session session_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.session
    ADD CONSTRAINT session_pkey PRIMARY KEY (id);


--
-- Name: session session_token_digest_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.session
    ADD CONSTRAINT session_token_digest_key UNIQUE (token_digest);


--
-- Name: verifier_lease verifier_lease_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.verifier_lease
    ADD CONSTRAINT verifier_lease_pkey PRIMARY KEY (id);


--
-- Name: verifier_lease verifier_lease_slot_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.verifier_lease
    ADD CONSTRAINT verifier_lease_slot_key UNIQUE (slot);


--
-- Name: work_unit_dependency work_unit_dependency_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit_dependency
    ADD CONSTRAINT work_unit_dependency_pkey PRIMARY KEY (id);


--
-- Name: work_unit_dependency work_unit_dependency_unit_id_prerequisite_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit_dependency
    ADD CONSTRAINT work_unit_dependency_unit_id_prerequisite_id_key UNIQUE (unit_id, prerequisite_id);


--
-- Name: work_unit work_unit_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit
    ADD CONSTRAINT work_unit_pkey PRIMARY KEY (id);


--
-- Name: work_unit work_unit_project_id_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit
    ADD CONSTRAINT work_unit_project_id_id_key UNIQUE (project_id, id);


--
-- Name: work_unit work_unit_project_id_plan_entry_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit
    ADD CONSTRAINT work_unit_project_id_plan_entry_key UNIQUE (project_id, plan_entry);


--
-- Name: workspace workspace_owner_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workspace
    ADD CONSTRAINT workspace_owner_id_key UNIQUE (owner_id);


--
-- Name: workspace workspace_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workspace
    ADD CONSTRAINT workspace_pkey PRIMARY KEY (id);


--
-- Name: artifact_engineering_run_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX artifact_engineering_run_id_idx ON public.artifact USING btree (engineering_run_id);


--
-- Name: check_result_engineering_run_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX check_result_engineering_run_id_idx ON public.check_result USING btree (engineering_run_id);


--
-- Name: engineering_run_project_id_stage_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX engineering_run_project_id_stage_idx ON public.engineering_run USING btree (project_id, stage);


--
-- Name: invocation_engineering_run_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX invocation_engineering_run_id_idx ON public.invocation USING btree (engineering_run_id);


--
-- Name: message_project_id_thread_kind_unit_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX message_project_id_thread_kind_unit_id_idx ON public.message USING btree (project_id, thread_kind, unit_id);


--
-- Name: notice_project_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX notice_project_id_idx ON public.notice USING btree (project_id);


--
-- Name: work_unit_dependency_project_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX work_unit_dependency_project_id_idx ON public.work_unit_dependency USING btree (project_id);


--
-- Name: work_unit_project_id_queue_column_position_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX work_unit_project_id_queue_column_position_idx ON public.work_unit USING btree (project_id, queue_column, "position");


--
-- Name: artifact trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.artifact FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: check_result trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.check_result FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: contract trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.contract FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: decision trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.decision FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: engineer trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.engineer FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: engineering_run trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.engineering_run FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: human trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.human FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: installation_limit trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.installation_limit FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: invocation trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.invocation FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: launch_grant trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.launch_grant FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: message trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.message FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: notice trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.notice FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: notice_read trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.notice_read FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: plan_revision trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.plan_revision FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: project trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.project FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: provider_account trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.provider_account FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: provider_setting trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.provider_setting FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: repository trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.repository FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: requirements_revision trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.requirements_revision FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: session trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.session FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: verifier_lease trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.verifier_lease FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: work_unit trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.work_unit FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: work_unit_dependency trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.work_unit_dependency FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: workspace trigger_update_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trigger_update_updated_at BEFORE UPDATE ON public.workspace FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();


--
-- Name: artifact artifact_engineering_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.artifact
    ADD CONSTRAINT artifact_engineering_run_id_fkey FOREIGN KEY (engineering_run_id) REFERENCES public.engineering_run(id);


--
-- Name: check_result check_result_engineering_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.check_result
    ADD CONSTRAINT check_result_engineering_run_id_fkey FOREIGN KEY (engineering_run_id) REFERENCES public.engineering_run(id);


--
-- Name: contract contract_approved_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract
    ADD CONSTRAINT contract_approved_by_human_id_fkey FOREIGN KEY (approved_by_human_id) REFERENCES public.human(id);


--
-- Name: contract contract_engineering_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contract
    ADD CONSTRAINT contract_engineering_run_id_fkey FOREIGN KEY (engineering_run_id) REFERENCES public.engineering_run(id);


--
-- Name: decision decision_decided_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.decision
    ADD CONSTRAINT decision_decided_by_human_id_fkey FOREIGN KEY (decided_by_human_id) REFERENCES public.human(id);


--
-- Name: decision decision_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.decision
    ADD CONSTRAINT decision_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: decision decision_recorded_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.decision
    ADD CONSTRAINT decision_recorded_by_human_id_fkey FOREIGN KEY (recorded_by_human_id) REFERENCES public.human(id);


--
-- Name: engineer engineer_intent_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineer
    ADD CONSTRAINT engineer_intent_by_human_id_fkey FOREIGN KEY (intent_by_human_id) REFERENCES public.human(id);


--
-- Name: engineer engineer_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineer
    ADD CONSTRAINT engineer_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: engineering_run engineering_run_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineering_run
    ADD CONSTRAINT engineering_run_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: engineering_run engineering_run_started_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.engineering_run
    ADD CONSTRAINT engineering_run_started_by_human_id_fkey FOREIGN KEY (started_by_human_id) REFERENCES public.human(id);


--
-- Name: installation_limit installation_limit_paused_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.installation_limit
    ADD CONSTRAINT installation_limit_paused_by_human_id_fkey FOREIGN KEY (paused_by_human_id) REFERENCES public.human(id);


--
-- Name: invocation invocation_account_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invocation
    ADD CONSTRAINT invocation_account_id_fkey FOREIGN KEY (account_id) REFERENCES public.provider_account(id);


--
-- Name: invocation invocation_engineering_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invocation
    ADD CONSTRAINT invocation_engineering_run_id_fkey FOREIGN KEY (engineering_run_id) REFERENCES public.engineering_run(id);


--
-- Name: invocation invocation_message_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invocation
    ADD CONSTRAINT invocation_message_id_fkey FOREIGN KEY (message_id) REFERENCES public.message(id);


--
-- Name: launch_grant launch_grant_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.launch_grant
    ADD CONSTRAINT launch_grant_human_id_fkey FOREIGN KEY (human_id) REFERENCES public.human(id);


--
-- Name: message message_author_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.message
    ADD CONSTRAINT message_author_human_id_fkey FOREIGN KEY (author_human_id) REFERENCES public.human(id);


--
-- Name: message message_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.message
    ADD CONSTRAINT message_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: notice notice_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice
    ADD CONSTRAINT notice_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: notice_read notice_read_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice_read
    ADD CONSTRAINT notice_read_human_id_fkey FOREIGN KEY (human_id) REFERENCES public.human(id);


--
-- Name: notice_read notice_read_notice_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice_read
    ADD CONSTRAINT notice_read_notice_id_fkey FOREIGN KEY (notice_id) REFERENCES public.notice(id);


--
-- Name: notice notice_resolved_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notice
    ADD CONSTRAINT notice_resolved_by_human_id_fkey FOREIGN KEY (resolved_by_human_id) REFERENCES public.human(id);


--
-- Name: plan_revision plan_revision_approved_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_revision
    ADD CONSTRAINT plan_revision_approved_by_human_id_fkey FOREIGN KEY (approved_by_human_id) REFERENCES public.human(id);


--
-- Name: plan_revision plan_revision_author_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_revision
    ADD CONSTRAINT plan_revision_author_human_id_fkey FOREIGN KEY (author_human_id) REFERENCES public.human(id);


--
-- Name: plan_revision plan_revision_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plan_revision
    ADD CONSTRAINT plan_revision_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: project project_workspace_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.project
    ADD CONSTRAINT project_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES public.workspace(id);


--
-- Name: provider_setting provider_setting_workspace_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_setting
    ADD CONSTRAINT provider_setting_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES public.workspace(id);


--
-- Name: repository repository_authorized_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_authorized_by_human_id_fkey FOREIGN KEY (authorized_by_human_id) REFERENCES public.human(id);


--
-- Name: repository repository_engineer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_engineer_id_fkey FOREIGN KEY (engineer_id) REFERENCES public.engineer(id);


--
-- Name: repository repository_write_granted_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.repository
    ADD CONSTRAINT repository_write_granted_by_human_id_fkey FOREIGN KEY (write_granted_by_human_id) REFERENCES public.human(id);


--
-- Name: requirements_revision requirements_revision_approved_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.requirements_revision
    ADD CONSTRAINT requirements_revision_approved_by_human_id_fkey FOREIGN KEY (approved_by_human_id) REFERENCES public.human(id);


--
-- Name: requirements_revision requirements_revision_author_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.requirements_revision
    ADD CONSTRAINT requirements_revision_author_human_id_fkey FOREIGN KEY (author_human_id) REFERENCES public.human(id);


--
-- Name: requirements_revision requirements_revision_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.requirements_revision
    ADD CONSTRAINT requirements_revision_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: session session_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.session
    ADD CONSTRAINT session_human_id_fkey FOREIGN KEY (human_id) REFERENCES public.human(id);


--
-- Name: work_unit_dependency work_unit_dependency_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit_dependency
    ADD CONSTRAINT work_unit_dependency_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: work_unit_dependency work_unit_dependency_project_id_prerequisite_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit_dependency
    ADD CONSTRAINT work_unit_dependency_project_id_prerequisite_id_fkey FOREIGN KEY (project_id, prerequisite_id) REFERENCES public.work_unit(project_id, id);


--
-- Name: work_unit_dependency work_unit_dependency_project_id_unit_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit_dependency
    ADD CONSTRAINT work_unit_dependency_project_id_unit_id_fkey FOREIGN KEY (project_id, unit_id) REFERENCES public.work_unit(project_id, id);


--
-- Name: work_unit work_unit_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit
    ADD CONSTRAINT work_unit_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.project(id);


--
-- Name: work_unit work_unit_requested_by_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.work_unit
    ADD CONSTRAINT work_unit_requested_by_human_id_fkey FOREIGN KEY (requested_by_human_id) REFERENCES public.human(id);


--
-- Name: workspace workspace_owner_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.workspace
    ADD CONSTRAINT workspace_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.human(id);


--
-- PostgreSQL database dump complete
--

\unrestrict N4m68IlrvjAh7t8JkKhKTwGGaWYCicPG5wT83wB2UuBRFeYtXVbp2BkT65pyi89

