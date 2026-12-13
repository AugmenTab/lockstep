--
-- PostgreSQL database dump
--

\restrict GP5Th3en1XWScvjfxEJPJrqbRWx6TYoKiJtiGSDsmaTKogOSgbE8TGuZaaFWdnG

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
    engineering_run_id uuid NOT NULL,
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
    place_stopped_at timestamp with time zone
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
-- Name: mount_request; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.mount_request
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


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
    inspection jsonb,
    awaits_request bigint DEFAULT 0 NOT NULL,
    folder_grant integer DEFAULT 0 NOT NULL,
    git_identity text,
    staged_directory text,
    write_granted_by_human_id uuid,
    development_head character varying(40),
    physical_key text,
    common_dir text,
    remote_key text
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
    requested_by_human_id uuid NOT NULL,
    source_kind character varying(32) NOT NULL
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

INSERT INTO public.check_result VALUES ('02beadba-114e-4b36-acdc-367fb01f4eb9', '2026-12-13 23:10:42.142973+00', '2026-12-13 23:10:42.142973+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 0, '587f45e6a2c73ec4369b5fa2b5155ae9902c5dd6', 'greeting', '( test "$(cat hello.txt)" = hello && test -f tests/greeting.sh ) || { echo ''not done: greeting''; exit 1; }', 'failed-first', 1, 'not done: greeting
', 'cat: hello.txt: No such file or directory
', 6);
INSERT INTO public.check_result VALUES ('ee867a3c-0adc-4162-8976-2113712dea9c', '2026-12-13 23:10:42.94366+00', '2026-12-13 23:10:42.94366+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 1, '1d1af2a56b0a79d1ac955758850f568de7484418', 'greeting', '( test "$(cat hello.txt)" = hello && test -f tests/greeting.sh ) || { echo ''not done: greeting''; exit 1; }', 'passed', 0, '', '', 6);
INSERT INTO public.check_result VALUES ('a52b08f3-e6b4-4409-be3e-cd46edffa8a9', '2026-12-13 23:10:45.245729+00', '2026-12-13 23:10:45.245729+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 0, '1d1af2a56b0a79d1ac955758850f568de7484418', 'farewell', '( test -f hello.txt && test "$(cat bye.txt)" = bye ) || { echo ''not done: farewell''; exit 1; }', 'failed-first', 1, 'not done: farewell
', 'cat: bye.txt: No such file or directory
', 10);
INSERT INTO public.check_result VALUES ('cfb6ccac-b565-4cb5-8a9c-680850aea0a0', '2026-12-13 23:10:46.062351+00', '2026-12-13 23:10:46.062351+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 1, '0838faa59e53433079056dac06e0470a8b1a3cef', 'farewell', '( test -f hello.txt && test "$(cat bye.txt)" = bye ) || { echo ''not done: farewell''; exit 1; }', 'passed', 0, '', '', 5);


--
-- Data for Name: contract; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.contract VALUES ('192b692b-d5a1-4d70-8f50-c2e3d075afe8', '2026-12-13 23:10:42.172581+00', '2026-12-13 23:10:42.172581+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 1, '{"cases": [{"id": "A1", "text": "the checks pass", "polarity": "positive", "requirement": "R1"}, {"id": "A2", "text": "bad input is refused", "polarity": "negative", "requirement": "R1"}], "notes": "", "scope": ["hello.txt"], "tests": [{"path": "tests/greeting.sh", "covers": ["A1", "A2"], "content": "# protected test of greeting\n"}], "checks": [{"name": "greeting", "covers": ["A1", "A2"], "command": "( test \"$(cat hello.txt)\" = hello && test -f tests/greeting.sh ) || { echo ''not done: greeting''; exit 1; }", "fails_with": "not done: greeting"}], "summary": "Do the work.", "requirements": [{"id": "R1", "text": "it works", "fulfils": ["W1"], "behavior": true}], "supersessions": []}', 'The first Contract.', 'Check greeting (( test "$(cat hello.txt)" = hello && test -f tests/greeting.sh ) || { echo ''not done: greeting''; exit 1; }): failed-first, exit status 1
Output (last part):
not done: greeting

cat: hello.txt: No such file or directory


', '', false, NULL);
INSERT INTO public.contract VALUES ('b6618993-7ff6-439f-8693-0e7756bec373', '2026-12-13 23:10:45.277853+00', '2026-12-13 23:10:45.277853+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 1, '{"cases": [{"id": "A1", "text": "the checks pass", "polarity": "positive", "requirement": "R1"}, {"id": "A2", "text": "bad input is refused", "polarity": "negative", "requirement": "R1"}], "notes": "", "scope": ["bye.txt"], "tests": [{"path": "tests/farewell.sh", "covers": ["A1", "A2"], "content": "# protected test of farewell\n"}], "checks": [{"name": "farewell", "covers": ["A1", "A2"], "command": "( test -f hello.txt && test \"$(cat bye.txt)\" = bye ) || { echo ''not done: farewell''; exit 1; }", "fails_with": "not done: farewell"}], "summary": "Do the work.", "requirements": [{"id": "R1", "text": "it works", "fulfils": ["W1"], "behavior": true}], "supersessions": []}', 'The first Contract.', 'Check farewell (( test -f hello.txt && test "$(cat bye.txt)" = bye ) || { echo ''not done: farewell''; exit 1; }): failed-first, exit status 1
Output (last part):
not done: farewell

cat: bye.txt: No such file or directory


', '', false, NULL);


--
-- Data for Name: engineer; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.engineer VALUES ('ba1b7410-3c2d-4c15-a762-26ca5b6e57c4', '2026-12-13 23:10:34.953777+00', '2026-12-13 23:10:45.282713+00', '637c7c0f-ef03-496a-bab9-8f58e07b8b33', 'idle', NULL, 0, NULL, NULL, '', NULL, 0, '{"cpus": 2, "disk_gib": 16, "memory_mib": 2048}');


--
-- Data for Name: engineering_run; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.engineering_run VALUES ('c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', '2026-12-13 23:10:41.585631+00', '2026-12-13 23:10:43.586797+00', '637c7c0f-ef03-496a-bab9-8f58e07b8b33', 'a499b8ac-826d-44c9-a403-821ef60650f1', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', 'accepted', '2026-12-13 23:10:43.671048+00', '587f45e6a2c73ec4369b5fa2b5155ae9902c5dd6', '1d1af2a56b0a79d1ac955758850f568de7484418', '1d1af2a56b0a79d1ac955758850f568de7484418', 1, 0, 0, 3, 2, 2, 600000, 3600, 'opus', NULL, 'Reviewed.', false, false, NULL, '', NULL, '', '2026-12-13 23:10:43.671048+00', '{"grant": "9c17eda1-bff3-4ac1-8f40-9d58df416c21.0", "title": "Greeting", "folder": "/tmp/lockstep-it-521b0d4741fc7642/home/Cumulative", "acceptance": "", "repository": "9c17eda1-bff3-4ac1-8f40-9d58df416c21", "description": "", "git_identity": "177:65268536", "configuration": {"kind": "new", "sources": ["direct"], "delivery": "local", "provider": "default", "repository": "create", "constraints": "", "environment": "auto", "test_command": "", "build_command": ""}, "prerequisites": []}', NULL, false, NULL, '', '[{"role": "planner", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}, {"role": "implementer", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}, {"role": "reviewer", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}]', NULL, '{"cpus": 2, "disk_gib": 16, "memory_mib": 2048}', NULL);
INSERT INTO public.engineering_run VALUES ('29c6c8a9-701a-441e-bbf1-7405c50e38cf', '2026-12-13 23:10:44.265921+00', '2026-12-13 23:10:46.707143+00', '637c7c0f-ef03-496a-bab9-8f58e07b8b33', 'aae581c5-4e59-4f05-8d54-b700ee6df899', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', 'accepted', '2026-12-13 23:10:46.79475+00', '1d1af2a56b0a79d1ac955758850f568de7484418', '0838faa59e53433079056dac06e0470a8b1a3cef', '0838faa59e53433079056dac06e0470a8b1a3cef', 1, 0, 0, 3, 2, 2, 600000, 3600, 'opus', NULL, 'Reviewed.', false, false, NULL, '', NULL, '', '2026-12-13 23:10:46.79475+00', '{"grant": "9c17eda1-bff3-4ac1-8f40-9d58df416c21.0", "title": "Farewell", "folder": "/tmp/lockstep-it-521b0d4741fc7642/home/Cumulative", "acceptance": "", "repository": "9c17eda1-bff3-4ac1-8f40-9d58df416c21", "description": "", "git_identity": "177:65268536", "configuration": {"kind": "new", "sources": ["direct"], "delivery": "local", "provider": "default", "repository": "create", "constraints": "", "environment": "auto", "test_command": "", "build_command": ""}, "prerequisites": []}', NULL, false, NULL, '', '[{"role": "planner", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}, {"role": "implementer", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}, {"role": "reviewer", "model": "opus", "account": "fb5f1b82-8272-455a-9997-ba71adafd907"}]', NULL, '{"cpus": 2, "disk_gib": 16, "memory_mib": 2048}', NULL);


--
-- Data for Name: human; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.human VALUES ('b2add232-1c5e-412c-8d5b-e4b726d797ec', '2026-12-13 23:10:34.889868+00', '2026-12-13 23:10:34.889868+00', 'Owner');


--
-- Data for Name: installation_limit; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.installation_limit VALUES ('780e1c81-9675-4d6e-a8fd-9a055ebaa775', '2026-12-13 23:10:34.893026+00', '2026-12-13 23:10:34.893026+00', 'installation', 2, 6, 6144, 96, 1, false, NULL);


--
-- Data for Name: invocation; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.invocation VALUES ('613f791a-5e30-40ac-ab0b-4be20a767bd0', '2026-12-13 23:10:42.068315+00', '2026-12-13 23:10:42.07207+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 'planner', 0, NULL, 'ae183e5477bac2d0be56bd9c0f178d59', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"cases":[{"id":"A1","polarity":"positive","requirement":"R1","text":"the checks pass"},{"id":"A2","polarity":"negative","requirement":"R1","text":"bad input is refused"}],"checks":[{"command":"( test \"$(cat hello.txt)\" = hello && test -f tests/greeting.sh ) || { echo ''not done: greeting''; exit 1; }","covers":["A1","A2"],"fails_with":"not done: greeting","name":"greeting"}],"notes":"","requirements":[{"behavior":true,"fulfils":["W1"],"id":"R1","text":"it works"}],"scope":["hello.txt"],"summary":"Do the work.","supersessions":[],"tests":[{"content":"# protected test of greeting\n","covers":["A1","A2"],"path":"tests/greeting.sh"}]}', '2026-12-13 23:10:42.072054+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, NULL, NULL, 'final', 0, NULL);
INSERT INTO public.invocation VALUES ('70730751-594c-41b9-b02f-cfc88c21c7ab', '2026-12-13 23:10:42.214652+00', '2026-12-13 23:10:42.218655+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 'implementer', 1, 1, 'a1ef92ae36a1c90f22400f081f0a88e4', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"detail":"","outcome":"candidate","summary":"I did it."}', '2026-12-13 23:10:42.218631+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, NULL, NULL, 'final', 0, NULL);
INSERT INTO public.invocation VALUES ('3e4dfc79-16af-4dee-a441-dfb7f8ca8dc8', '2026-12-13 23:10:43.012771+00', '2026-12-13 23:10:43.049848+00', 'c94e6121-7e55-4fd9-ad9a-73c0bd925ba5', 'reviewer', 1, 1, 'ece2c73da6686c885d069da83a9de574', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"findings":[],"summary":"Reviewed.","verdict":"accept"}', '2026-12-13 23:10:43.018021+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, 1, '19abea35f6b13d5879186320f1a2248b', 'final', 0, '2026-12-13 23:10:43.050106+00');
INSERT INTO public.invocation VALUES ('02d78404-78fc-4f27-8468-9c9690e64d49', '2026-12-13 23:10:45.151477+00', '2026-12-13 23:10:45.155704+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 'planner', 0, NULL, '13dad2dcfb485f5155bb9ccb5e72bb30', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"cases":[{"id":"A1","polarity":"positive","requirement":"R1","text":"the checks pass"},{"id":"A2","polarity":"negative","requirement":"R1","text":"bad input is refused"}],"checks":[{"command":"( test -f hello.txt && test \"$(cat bye.txt)\" = bye ) || { echo ''not done: farewell''; exit 1; }","covers":["A1","A2"],"fails_with":"not done: farewell","name":"farewell"}],"notes":"","requirements":[{"behavior":true,"fulfils":["W1"],"id":"R1","text":"it works"}],"scope":["bye.txt"],"summary":"Do the work.","supersessions":[],"tests":[{"content":"# protected test of farewell\n","covers":["A1","A2"],"path":"tests/farewell.sh"}]}', '2026-12-13 23:10:45.155688+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, NULL, NULL, 'final', 0, NULL);
INSERT INTO public.invocation VALUES ('880ceed6-4f61-47e0-aa72-f9e065a7311d', '2026-12-13 23:10:45.329894+00', '2026-12-13 23:10:45.334611+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 'implementer', 1, 1, 'b70b58fb1d590b01cc082966cbcde098', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"detail":"","outcome":"candidate","summary":"I did it."}', '2026-12-13 23:10:45.334595+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, NULL, NULL, 'final', 0, NULL);
INSERT INTO public.invocation VALUES ('ead31c12-7060-4c00-b8ed-e6bde1dc6969', '2026-12-13 23:10:46.132696+00', '2026-12-13 23:10:46.169964+00', '29c6c8a9-701a-441e-bbf1-7405c50e38cf', 'reviewer', 1, 1, 'f6236f9c8fa1ae320b2c3f70cbcdb8e1', 'opus', 'settled', 'answered', '

Activity:
answered
', 1000, 200, 0, 0, '{"findings":[],"summary":"Reviewed.","verdict":"accept"}', '2026-12-13 23:10:46.137126+00', 'fb5f1b82-8272-455a-9997-ba71adafd907', NULL, 1, '88c4c744781cee97fc774baea55dcc56', 'final', 0, '2026-12-13 23:10:46.170247+00');


--
-- Data for Name: launch_grant; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.launch_grant VALUES ('ef0ebb17-a547-4b61-9301-287358f59ba0', '2026-12-13 23:10:34.946629+00', '2026-12-13 23:10:34.949682+00', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', '5552d60a8894087a5b79e21bde14f3345b8ae0053ebe5b1b8f04db0b63e4ad4a', '2026-12-13 23:12:34.946378+00', '2026-12-13 23:10:34.9496+00');


--
-- Data for Name: project; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.project VALUES ('637c7c0f-ef03-496a-bab9-8f58e07b8b33', '2026-12-13 23:10:34.953777+00', '2026-12-13 23:10:46.905564+00', '5f1ec11c-f8a8-4533-ade1-e3ce64776c47', 'Cumulative', '', '{"kind": "new", "sources": ["direct"], "delivery": "local", "provider": "default", "repository": "create", "constraints": "", "environment": "auto", "test_command": "", "build_command": ""}', 7);


--
-- Data for Name: provider_account; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.provider_account VALUES ('fb5f1b82-8272-455a-9997-ba71adafd907', '2026-12-13 23:10:34.893026+00', '2026-12-13 23:10:34.893026+00', 'main', 'Claude subscription', 2, NULL, 0, '', NULL, '2026-12-13 23:10:34.893628+00', NULL, NULL);


--
-- Data for Name: provider_setting; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: repository; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.repository VALUES ('9c17eda1-bff3-4ac1-8f40-9d58df416c21', '2026-12-13 23:10:34.953777+00', '2026-12-13 23:10:46.707143+00', 'ba1b7410-3c2d-4c15-a762-26ca5b6e57c4', '/tmp/lockstep-it-521b0d4741fc7642/home/Cumulative', 'created', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', 'ready', NULL, '{"head": "587f45e6a2c73ec4369b5fa2b5155ae9902c5dd6", "dirty": false, "branch": "main", "observation": {"physical": {"inode": 65268536, "device": 177}, "common_dir": "/tmp/lockstep-it-521b0d4741fc7642/home/Cumulative/.git", "other_remotes": []}}', 11, 0, '177:65268536', NULL, NULL, '0838faa59e53433079056dac06e0470a8b1a3cef', '177:65268536', '/tmp/lockstep-it-521b0d4741fc7642/home/Cumulative/.git', NULL);


--
-- Data for Name: session; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.session VALUES ('1b0e6cc5-2f36-4c4c-8b99-9093893d721b', '2026-12-13 23:10:34.949682+00', '2026-12-13 23:10:34.949682+00', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', '51d2144a128e878f894ffa668c3d65040bd422460d0882dac9586822c72acab3', '2027-01-12 23:10:34.9496+00', NULL);


--
-- Data for Name: verifier_lease; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.verifier_lease VALUES ('d8c0cb58-6c26-4fe8-b168-887ffb4e4678', '2026-12-13 23:10:34.893026+00', '2026-12-13 23:10:34.893026+00', 2, NULL, NULL, 'free', '2026-12-13 23:10:34.893628+00', '');
INSERT INTO public.verifier_lease VALUES ('ecc95705-17e6-4efd-b5d3-7ea1062feec2', '2026-12-13 23:10:34.893026+00', '2026-12-13 23:10:46.169964+00', 1, NULL, NULL, 'free', '2026-12-13 23:10:46.170247+00', '');


--
-- Data for Name: work_unit; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.work_unit VALUES ('aae581c5-4e59-4f05-8d54-b700ee6df899', '2026-12-13 23:10:41.063928+00', '2026-12-13 23:10:46.905564+00', '637c7c0f-ef03-496a-bab9-8f58e07b8b33', 'Farewell', '', '', 'in-review', 0, 3, 'b2add232-1c5e-412c-8d5b-e4b726d797ec', 'direct');
INSERT INTO public.work_unit VALUES ('a499b8ac-826d-44c9-a403-821ef60650f1', '2026-12-13 23:10:41.056452+00', '2026-12-13 23:10:46.905564+00', '637c7c0f-ef03-496a-bab9-8f58e07b8b33', 'Greeting', '', '', 'done', 0, 4, 'b2add232-1c5e-412c-8d5b-e4b726d797ec', 'direct');


--
-- Data for Name: work_unit_dependency; Type: TABLE DATA; Schema: public; Owner: -
--



--
-- Data for Name: workspace; Type: TABLE DATA; Schema: public; Owner: -
--

INSERT INTO public.workspace VALUES ('5f1ec11c-f8a8-4533-ade1-e3ce64776c47', '2026-12-13 23:10:34.889868+00', '2026-12-13 23:10:34.889868+00', 'Personal workspace', 'b2add232-1c5e-412c-8d5b-e4b726d797ec', '/tmp/lockstep-it-521b0d4741fc7642/home/Projects', 'ask');


--
-- Name: mount_request; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.mount_request', 11, true);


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
-- Name: launch_grant launch_grant_human_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.launch_grant
    ADD CONSTRAINT launch_grant_human_id_fkey FOREIGN KEY (human_id) REFERENCES public.human(id);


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

\unrestrict GP5Th3en1XWScvjfxEJPJrqbRWx6TYoKiJtiGSDsmaTKogOSgbE8TGuZaaFWdnG

