# R5 — AI providers, accounts and authentication: implementation note

What Lockstep runs, how each account is kept apart, and what was verified how. "Offline" means
checked against the pinned binaries without a model call; "live" means through a real signed-in
account. Nothing in this note was verified live yet (see the PR for the live demonstration, if it
ran).

## Pinned CLIs (`runtime/provider/Dockerfile`)

| CLI | Version | Distribution | Check |
|---|---|---|---|
| Claude Code | 2.1.312 | the standalone native build (`@anthropic-ai/claude-code-linux-{arm64,x64}` tarball), fetched with curl; no package manager runs | the registry's published SHA-512 integrity |
| Codex | 0.177.4 (`rust-v0.177.4`) | OpenAI's official musl release binary | SHA-256 recorded in the Dockerfile |

The image is built locally by `scripts/provider-image` and never published. Licenses: Codex is
OpenAI's, under Apache-2.0. Claude Code is Anthropic's, under Anthropic's commercial terms. Neither
is redistributed: each person's build downloads both from their publishers. The R5 review added
two Haskell libraries, `tar` and `zlib`, so the source archive is written from the commit's own
tree rather than by `git archive`. Their licenses and the inventory on the reviewed head are in
`review-1.md`.

## One runtime per account

Each provider account is its own container (its *runtime*), with:

- its own sign-in volume mounted at `/auth`, used as `CLAUDE_CONFIG_DIR` or `CODEX_HOME`, which no
  other container mounts;
- its own folder of the exchange volume (`accounts/<runtime>`), seen inside as `/exchange`; the
  service writes each invocation under that account's folder only;
- the account's provider fixed by the launcher (`LOCKSTEP_PROVIDER`); a request for the other
  provider is refused by the invoker;
- an egress boundary allowing only that provider's hosts (CONNECT to an allowlisted `host:port`,
  nothing else), and no other network.

The existing main account keeps its names (`lockstep-<instance>-provider`, volume
`lockstep-provider-auth-main`). The launcher moves the R4 exchange (`/exchange/invocations`) to
`/exchange/accounts/main/invocations` when it starts, so the existing sign-in and its ledger stay
with the same account id.

Every invocation records its account, runtime, provider, effective options, budget and cost.
Seen live: Claude Code reports a `total_cost_usd` on a subscription too, a notional figure (the
first R5 Conversation reply said about $0.08). Lockstep records it with the invocation as the CLI
said it. It shows and enforces cost only for a metered account, so nothing on a subscription
account is presented as spending.
Settlement, cancellation and recovery use the recorded account's runtime, never a current default.

## Authentication

| Provider | Subscription | Metered (opt-in) |
|---|---|---|
| Claude Code | `claude auth login --claudeai`: the owner opens the address shown and pastes the code into Settings, which writes it to the invocation's `code` file; `claude auth status --json`; `claude auth logout` | `claude auth login --console` (Anthropic Console). Each invocation is bounded with `--max-budget-usd` and its cost is read from the result's `total_cost_usd`; the account's daily limit is reserved before dispatch |
| Codex | `codex login --device-auth` with `forced_login_method="chatgpt"` and file credential storage; status from `codex login status`, said without address or key; `codex logout` | **Refused.** Codex's metered sign-in is an API key (Lockstep never takes one), it reports tokens but no cost, and it cannot bound one invocation's spending, so a limit could not be kept |

No credential leaves its runtime: the service sees sign-in state only, and nothing is copied into a
prompt, Work Unit, page, log, Git or a VM.

## What each CLI may do

- Claude Code runs with `--restricted` (no settings file), `--tools ""` (no built-in tool), with
  CLAUDE.md files, auto memory, background tasks, tool search, non-essential traffic, the
  autoupdater and the experimental advisor turned off.
- Codex runs with `--ignore-user-config` and `--ignore-rules`, every native feature in
  `CODEX_DISABLED` turned off, and a model catalog rewritten from its bundled one so that no model is
  offered its shell, patch, agent, JavaScript or tool-search tools. The invoker stops and refuses a
  run whose event stream shows any item outside `CODEX_ALLOWED` (messages, reasoning, plan,
  compaction, error, and calls to Lockstep's tool bridge).
- Both CLIs reach Lockstep's tools only through the tool bridge, as MCP tools that the service
  answers.

Verified offline (Codex, prompt input with the invoker's exact argv): the model sees only the
bridge's tools, MCP resource listing (the bridge has no resources), and `request_user_input` (which
Codex offers only in Plan mode). Not yet verified: that
`mcp_servers.lockstep.default_tools_approval_mode="approve"` lets the bridge's calls run without a
prompt. That needs a live call.

## Models, effort and advanced options (`Kernel/Provider.hs`)

- Claude Code takes an alias or a full model name, and the CLI says whether the account may use it.
  A Codex name is refused for a Claude account.
- Codex takes only a model from its pinned catalog (12 models in 0.177.4).
- Effort: Claude Code takes every level. Codex takes low to max; its `ultra` and `persistent`
  levels start other agents or keep working, so they are not offered.
- Context window: Claude Code `CLAUDE_CODE_MAX_CONTEXT_TOKENS` (50,000 to 1,000,000); Codex
  `model_context_window` (50,000 up to the model's largest).
- Auto-compaction: Claude Code `--autocompact` (100,000 to 1,000,000); Codex
  `model_auto_compact_token_limit` (20,000 up to the window).
- Output limit: Claude Code `CLAUDE_CODE_MAX_OUTPUT_TOKENS` (4,000 to 128,000). Codex has none, so
  the option is unavailable.
- Verbosity: Codex `model_verbosity`. Claude Code has none, so the option is unavailable.
- Advisor: never offered. Claude Code's is experimental and Codex has none; it is not imitated with
  other agents.

An unsupported or out-of-range value is refused when saved and again when the work is claimed.

## Fallback and limits

Fallback is per activity, off by default, and offered only among other non-metered accounts. It
goes through the same admission as a new invocation once the earlier attempt has settled. Each
account keeps its own concurrency, cooldown, sign-in state, hold and allowance. The installation's
Pause all, the hold for an unconfirmed end, and the folder drain stay global.
