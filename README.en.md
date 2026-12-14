# README — ai-team-state

[繁體中文](./README.md) | English

A multi-project, multi-engine agent collaboration framework: one team lead coordinates several developer agents (`codex`, `claude`, and `agy` are supported) plus read-only review and logic-check agents (`bin/review` and `bin/logic` run read-only, also on `codex`, `claude`, or `agy`). Each developer agent works on the project it owns.
The lead does not write project code; it only assigns work and consolidates results. For the terms used in the collaboration model, see [GLOSSARY.md](./GLOSSARY.md).

> The other documents (AGENT.md, GLOSSARY.md, roles/, templates/, docs/) are written in Traditional Chinese.

## Development flow

The lead assigns work by the projects involved; each developer agent changes only the project it owns. Below is the flow for a single project, from assignment to close. See [AGENT.md](./AGENT.md) for the detailed rules.

```mermaid
flowchart TD
    task["lead writes task file, assigns work"] --> dev["developer agent implements<br/>writes handoff, reports DONE"]
    dev --> verify{"bin/verify<br/>rerun build and tests"}
    verify -->|PASS| review{"bin/review<br/>read-only review"}
    verify -->|FAIL| dev
    review -->|needs changes| dev
    review -->|PASS| accept{"fingerprint matches<br/>lead checks each acceptance item"}
    accept -->|not met| dev
    accept -->|met| close["close and report"]
```

<details>
<summary>Full flowchart (all send-backs and branches)</summary>

```mermaid
flowchart TD
    issue["user raises an issue"] --> task["lead prepares branch, task file and acceptance checklist"]
    task --> spawn["bin/spawn-agent assigns work"]
    spawn --> dev["developer agent reports START, implements and self-checks"]
    dev --> done["updates handoff, then reports DONE<br/>fp recorded, workspace frozen"]
    done --> inspect["lead reads handoff, spot-checks diff"]
    inspect --> verify{"bin/verify<br/>rerun build and tests"}
    inspect -->|project cannot be verified automatically| review
    verify -->|PASS| review{"bin/review<br/>independent read-only review"}
    verify -->|code error, send back to the same agent| dev
    verify -->|environment or script error| repair["lead fixes the verify environment or script"]
    repair --> verify
    review -->|FAIL: implementation issue, send back| dev
    review -->|FAIL: logic, rule or task-file issue| decide["lead decides, asks the user if needed<br/>fixes the task file first if it is wrong"]
    decide -->|send back for fixes| dev
    review -->|PASS with Minors worth fixing| dev
    review -->|PASS| fp{"bin/fingerprint<br/>same version?"}
    fp -->|no| drift["lead finds what changed, asks for a new handoff"]
    drift --> done
    fp -->|yes| accept{"lead checks each acceptance item"}
    accept -->|not met, send back| dev
    accept -->|only user-checked items left| user{"awaiting user acceptance"}
    user -->|accepted| accept
    user -->|rejected, send back| dev
    accept -->|all met| close["record lessons, report results<br/>close, move task file to tasks/done/"]
```

</details>

- After assignment, `bin/watch` monitors events and agent state. On `BLOCKED` the lead coordinates, and asks the user when a rule is unclear.
- `bin/logic` is an optional read-only logic check that helps the lead verify questions, before assignment or after development.
- When the `review` result is `UNKNOWN`, the lead reads the report and decides; it is never treated as a pass.
- Projects marked in `PROJECTS.md` as not automatically verifiable skip `verify` and go to review; the report must list what was not verified.
- How review findings are routed is in [AGENT.md](./AGENT.md) §1: non-logic issues (including Minors that would mislead future readers) go straight back to the agent; logic, business-rule, or task-file issues are decided by the lead first.

## Framework and data are kept apart

| Location | Contents | Version-controlled |
|------|------|------|
| `TEAM_ROOT` (this repo) | Process docs, glossary, reference docs (`docs/`), shared and read-only roles, generic safety settings (`bootstrap/`), templates, `bin/` scripts | ✅ |
| `TEAM_STATE` (path of your choice) | Your team's data: PROJECTS, per-project roles, task files, handoffs, EVENTS.log | ❌ |

`TEAM_STATE` is set in `team.env` and can live anywhere: outside any git repo, or in your team's own private repo (for versioning and backup; that repo's `.gitignore` must ignore `EVENTS.log` and `.logs/`). Do not put it in a public repo.
One copy of the framework can serve several teams: one env file per team, switched with `TEAM_ENV=<path> bin/...`.

## Who reads what

| Role | Entry point |
|------|------|
| team lead | [AGENT.md](./AGENT.md) (process), [GLOSSARY.md](./GLOSSARY.md) (terms), `$TEAM_STATE/PROJECTS.md` (team settings), `$TEAM_STATE/LEAD.md` (team-specific rules, if present) |
| `<proj>-rd` (developer agent) | [roles/_rd-common.md](./roles/_rd-common.md) (shared rules) + `$TEAM_STATE/roles/<proj>-rd.md` (project-specific, passed in by `bin/spawn-agent`) |
| `review-rd` | [roles/review-rd.md](./roles/review-rd.md) (passed in by `bin/review`) |
| `logic-rd` | [roles/logic-rd.md](./roles/logic-rd.md) (passed in by `bin/logic`, for logic checks) |

## Getting started

```bash
cp team.env.example team.env        # fill in TEAM_STATE, PROJ_ROOT, TMUX_SESSION, TMUX_SOCKET, DEFAULT_MODEL
bin/init-state                      # create TEAM_STATE and PROJECTS.md
# fill in $TEAM_STATE/PROJECTS.md
bin/new-role <proj> <project dir>   # once per project; fill in its project hard rules
# if you will use the agy engine, register the global safety hook once (does not affect your own agy):
bash bootstrap/install-agy-hook.sh
```

To run review and logic checks on `claude` or `agy`, also install `bubblewrap` and `passt` (Linux/WSL); they run inside a read-only sandbox. Without them (including on macOS), `agy` refuses to run and `claude` falls back to a mode that cannot run git. Guarantees and limits are in [AGENT.md](./AGENT.md) §2.1.

Windows: install tmux and the engine CLIs in WSL and run the commands above there; afterwards the lead calls scripts from Git Bash with `bin/wsl <script> …` (AGENT.md §0 "Windows (WSL)").

Then start work as described in AGENT.md §0.

If a project role still repeats the shared rules in `roles/_rd-common.md`, see [docs/upgrade-rd-common.md](./docs/upgrade-rd-common.md) for how to clean it up.

## Starting from the skill (any directory)

`skills/ai-team/SKILL.md` is a manual Claude Code skill. Link it into your personal skill directory and it works from Claude Code in any directory:

```bash
ln -s "$PWD/skills/ai-team" ~/.claude/skills/ai-team    # if your ~/.claude/skills links elsewhere, link into that directory
```

```
/ai-team                         # report current status
/ai-team 加專案 <dir, build method, purpose…>   # add a project
/ai-team <issue>                 # assign work
```

To watch the agents: `tmux -L <TMUX_SOCKET> attach -t <TMUX_SESSION>` (with a work lane `TEAM_WS=<ws>` the session is `<TMUX_SESSION>-<ws>`; omit `-L` if `TMUX_SOCKET` is not set).

## Scripts

All scripts below accept a `TEAM_WS=<ws>` prefix to switch work lanes when running several tasks in parallel (see [AGENT.md](./AGENT.md) §0 "work lanes"):

| Script | Purpose |
|------|------|
| `bin/init-state` | Create/check TEAM_STATE (errors if it is inside a git repo and not ignored; warns if the path goes through a symlink, as `bin/spawn-agent` also does) |
| `TEAM_WS=<ws> bin/spawn-lead <claude\|claude-<account>\|codex\|agy> <issue>` | Open window `lead-<ws>` in the user's own tmux (the session the current lead is in, or `LEAD_SESSION`) and start a new lead for this work lane (AGENT.md §0 "open a new lead window") |
| `.githooks/pre-push` | Leak prevention: before push, scans added lines, commit messages and authors, and blocks anything matching `.local/leak-patterns`; see "Leak checks for the public repo" below to enable it |
| `bin/lint` | Checks `bin/` and `tests/` scripts for syntax and for "variable immediately followed by a non-ASCII character", which bash 3.2 misparses (write `${var}`); run after changing `bin/` or `tests/` |
| `bin/new-role <proj> <dir>` | Create a project role and a verify-script template from the templates |
| `bin/new-task <proj> <dir> <slug>` | Create a task file and record the assignment baseline (branch, base commit, existing changes); with `TEAM_WS` it fills in `<proj>-rd@<ws>` |
| `bin/spawn-agent <proj> <dir> <engine> <model> <effort> <slug>` | Open/reopen a developer agent in the `agents` window (one pane per role; supports `codex`/`claude`/`claude-<account>`/`agy`), passing in `_rd-common.md`, the project role and the task file; includes the project lock (waits up to 90 seconds and reports status with exit codes 0/3/4/5/6) |
| `bin/send <agent> <msg>` | Send a message and confirm it went through (detects working and approval text per engine; supports `@role` panes and legacy windows; refuses and prints the screen on approval/trust/exit; checks the input box before re-sending Enter) |
| `bin/peek <agent> [n]` | Show the screen with the engine and foreground-program title line (supports `@role` panes and legacy windows) |
| `bin/wait-pane <agent> <regex> [sec]` | Wait for text to appear on screen |
| `bin/watch [sec]` | Background monitor: DONE/BLOCKED (per `TEAM_WS` lane, with START events in between), approval screens per engine (`APPROVAL <agent> (<engine>)`), trust prompts, engine exits, prolonged idle (`WATCH_IDLE`, default 600 seconds), timeout (with engine and working/idle state); supports `WATCH_IGNORE` |
| `bin/verify <proj> <slug>` | The lead reruns build and tests (`verify/<proj>.sh`) in a clean copy of the handed-off workspace, writes a report and the event (with `TEAM_WS`: `verify@<ws>`, logs in `.logs/ws/<ws>/`) |
| `bin/verify <proj> --approve` | Register the verify script's hash after reading it; a changed script is refused |
| `bin/review <proj> <dir> <slug> <model> <effort> [round]` | Read-only review (`REVIEW_ENGINE=codex`/`claude`/`claude-<account>`/`agy`, default `codex`), writes a report and the event (with `TEAM_WS`: `review-rd@<ws>`, logs in `.logs/ws/<ws>/`) |
| `bin/logic <proj\|-> <slug> <model> <effort> [round] [dir...]` | Read-only logic check (`LOGIC_ENGINE=codex`/`claude`/`claude-<account>`/`agy`, default `codex`), writes a report and the event (with `TEAM_WS`: `logic-rd@<ws>`); no workspace fingerprint required |
| `bin/fingerprint <proj> <slug>` | Compare the current workspace with the fingerprints of DONE/verify/review, and the task's current acceptance checklist hash with the `cl=` recorded by review (excluding the Result column; per `TEAM_WS` lane); must be run before closing |
| `bin/usage <proj> <slug> [--write]` | Print the task's token usage per role and round (a Markdown table): for the dev agent it finds the codex/claude/agy sessions whose dispatch prompt points at this task file and splits them by each DONE; for review-rd and logic-rd it adds up the `tok=` in their events; the lead is not counted. The "API 參考" column converts usage to US dollars with `PRICES` in `bin/_usage.py` (official standard API prices), for comparison only, not an actual bill; a model without a price shows `-`; below the table it shows how much of the total cost comes from input, cache reads, cache writes and output. `--write` writes the table into the task file's "## 用量" section (rerunning replaces it). Statistics only, never blocks the flow |
| `bin/event <TYPE> …` | Write to EVENTS.log (shared by agents and scripts; DONE events from `<proj>-rd` and `<proj>-rd@<ws>` get `fp=` automatically) |
| `bin/wsl <script> [args…]` | For a lead on Windows (Git Bash): call any script above through WSL with arguments passed unchanged; `TEAM_ENV` may be a Windows path, and `TEAM_WS` and similar variables are passed through `WSLENV` (AGENT.md §0 "Windows (WSL)") |
| `bootstrap/install-agy-hook.sh` | Idempotently register `bootstrap/agy-gate.py` as a global agy PreToolUse hook (key `"ai-team-state-gate"`, active only when `TEAM_AGY_POLICY=rd`) |

## Leak checks for the public repo

This repo is public: it must not contain company names, internal systems, project code names, local paths, or private email addresses. Enable the check once on every machine that pushes:

```bash
git config core.hooksPath .githooks
cp bootstrap/leak-patterns.example .local/leak-patterns   # one grep -E pattern per line, case-insensitive
```

- `.local/leak-patterns` is not version-controlled. If the file is missing or has no patterns, every push is blocked.
- Only added lines, commit messages and authors are scanned; a commit that removes leaked content is not blocked.
- Use `LEAK_CHECK_SKIP=1 git push` only after confirming a false positive.
- When bringing improvements over from another copy of the framework, rewrite them before committing; do not copy and paste directly.

## File flow (all in `$TEAM_STATE`)

```
tasks/<proj>-<slug>.md          ← written by lead, read by agent; moved to tasks/done/ on close
tasks/logic-<slug>.md           ← written by lead, read by logic-rd (logic-check question file, optional)
handoff/<proj>-rd-<slug>.md     ← written by <proj>-rd, read by review-rd + lead
handoff/verify-<proj>-<slug>.md ← written by bin/verify (the lead's rerun of build and tests), read by review-rd + lead + <proj>-rd
handoff/review-<proj>-<slug>.md ← written by bin/review (review-rd's output), read by lead + <proj>-rd
handoff/logic-<slug>.md         ← written by bin/logic (logic-rd's output), read by lead
verify/<proj>.sh                ← written by lead, run by bin/verify (hash registered in $TEAM_ROOT/.local/, not version-controlled)
LESSONS.md                      ← written by lead: lessons from each task and where they went
EVENTS.log                      ← appended by bin/event, shared by all work lanes, monitored per lane by bin/watch
.logs/                          ← without TEAM_WS: startup prompts, verify/review/logic output, watch.offset
.logs/ws/<ws>/                  ← per work lane <ws>: startup prompts, verify/review/logic output, watch.offset
```

Use the **same `<slug>`** for a task from start to finish (without the project prefix). When work is sent back for fixes, **update the original handoff**; do not create a new file.

## EVENTS.log format

One event per line, append only, always written with `bin/event`:

```
<date> <time> <TYPE> <agent> <proj> <slug> <file|-> <summary>
```

With a work lane (`TEAM_WS=<ws>`), the `<agent>` field is `<role>@<ws>` (e.g. `api-rd@login-timeout`, `verify@login-timeout`, `review-rd@login-timeout`, `logic-rd@login-timeout`); without `TEAM_WS` it is the bare `<role>`.

```
2026-01-01 13:50:10 DONE logic-rd api login-timeout handoff/logic-login-timeout.md 問題 1 成立，找到 1 個邊界反例 model=gpt-6.3-astra tok=41230/388096/-/5120
2026-01-01 14:02:11 START api-rd@login-timeout api login-timeout - 已讀任務書，開始
2026-01-01 14:32:05 DONE api-rd@login-timeout api login-timeout handoff/api-rd-login-timeout.md 新增逾時設定，已編譯與測試通過 fp=3f2a9c01be47
2026-01-01 14:40:12 DONE verify@login-timeout api login-timeout handoff/verify-api-login-timeout.md PASS exit=0 fp=3f2a9c01be47
2026-01-01 15:10:41 DONE review-rd@login-timeout api login-timeout handoff/review-api-login-timeout.md FAIL 1 Blocker 0 Major 2 Minor fp=3f2a9c01be47 cl=9d0e4b7a21c3 model=claude-opus-5-5 tok=12/402811/35210/9874
2026-01-01 15:48:02 BLOCKED web-rd web login-page handoff/web-rd-login-page.md 等 api 的 response 欄位定義
```

Event types: `START` (task file read) / `DONE` (finished; verify and review summaries start with `PASS`/`FAIL`, and a review is `UNKNOWN` when the report's last line is malformed or its verdict contradicts the counts, which the lead must judge by hand) / `BLOCKED` (stuck, needs a lead decision).

`fp=<12 chars>` is the workspace fingerprint: `bin/event` adds it to DONE events from `<proj>-rd` (including `<proj>-rd@<ws>`), and verify/review record which version they ran against (`logic-rd` is not tied to a fingerprint). Only when all three match were verification and review done on the last handed-off code (compared by `bin/fingerprint`).

`cl=<12 chars>` is the acceptance checklist hash: `bin/review` records the hash of the task's acceptance checklist at review time (the `#`, item, verified-by and evidence columns, excluding the Result column; `none` when there is no checklist). If the checklist changes after review, `bin/fingerprint` prints `MISMATCH` and the task needs another review.

`tok=<input>/<cache read>/<cache write>/<output>` is the token usage of that read-only run: `bin/review` and `bin/logic` take it from the engine output and append it at the very end of the DONE event, preceded by `model=<model>`, the model actually used (for claude the real name from `modelUsage` in the result, not an alias such as `opus`). It is for later analysis only and never affects the flow; when the usage cannot be read, both are left out. There are always four fields, `-` for one the engine does not report; input excludes cache, output includes reasoning/thinking, and all four are totals over every turn of the run. Sources per engine:

- `claude`: `result.usage` in stream-json (`input_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `output_tokens`).
- `agy`: `result.usage` in stream-json (`input_tokens`, `cache_read_tokens`, `output_tokens`; no cache write, and `thinking_tokens` is already part of `output_tokens`).
- `codex`: the rollout file in `~/.codex/sessions` (or `$CODEX_HOME/sessions`) found by the `session id` at the top of the log; the last `token_count` total is used, with `cached_input_tokens` subtracted from input. Without a rollout file only the `tokens used` total at the end of the log is available (uncached input plus output, which cannot be split), written as `tok=total:<total>`.

## Layout

```
ai-team-state/                 # TEAM_ROOT (version-controlled)
├── AGENT.md  GLOSSARY.md  README.md  README.en.md  GIT-COMMIT.md  CLAUDE.md
├── team.env.example           # team.env is not version-controlled
├── bin/                       # scripts (bash 3.2 compatible)
├── bootstrap/                 # generic safety boundary: claude-rd.settings.json, agy-gate.py, install-agy-hook.sh; leak-pattern template leak-patterns.example
├── docs/                      # details: agent-startup.md, manual-approval.md, restart-mid-task.md, rewrite-commits.md, upgrade-rd-common.md, user-acceptance.md
├── roles/                     # _rd-common.md, review-rd.md, logic-rd.md
├── skills/                    # Claude Code skill for the lead
├── .githooks/                 # pre-push leak check (see "Leak checks for the public repo")
├── .local/                    # not version-controlled, agents cannot write: verify-script hashes registered by bin/verify, optional claude-rd.settings.json (extra deny), leak-patterns
├── tests/                     # script tests with a fake engine: bash tests/ro-sandbox.sh (read-only sandbox, review RESULT parsing, usage tok=), bash tests/checklist-fp.sh (acceptance checklist hash), bash tests/usage.sh (bin/usage)
└── templates/                 # PROJECTS.md, LESSONS.md, role-rd.md, task.md, logic-task.md, handoff-rd.md, handoff-review.md, verify.sh

$TEAM_STATE/                   # your data (not version-controlled in this repo)
├── PROJECTS.md
├── LESSONS.md
├── EVENTS.log
├── roles/<proj>-rd.md
├── verify/<proj>.sh
├── tasks/  tasks/done/
├── handoff/
└── .logs/                     # root without a work lane; work lanes use .logs/ws/<ws>/
```
