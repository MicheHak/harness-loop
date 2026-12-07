# Changelog

All notable changes to the engine. Versions follow [semver](https://semver.org/):
`VERSION` is bumped whenever the engine's behaviour changes, so a project that
installed the harness months ago can tell which engine it runs.

## 2.11.0 — project capabilities, the operator's setup set aside, campaign-wide parallel caps

### Added
- `OPERATOR_CONFIG=isolate` (default) | `inherit` (#31). The operator's own CLI
  setup no longer enters turns and reviews: Claude gets `--setting-sources
  project,local --strict-mcp-config` (the host project's settings stay); Codex
  gets what its CLI supports, probed at preflight on `exec resume --help` and
  `features list` (`--ignore-user-config`, `--disable plugins|apps|hooks`). An
  older codex is reported. Under isolation Codex uses its own default model:
  set `MODEL` and `AUDIT_MODEL`.
- Parallel campaigns (#29): `MAX_COST`, `MAX_TOKENS` and `MAX_WALL_MINUTES`
  bound the whole campaign — no worker starts once one is reached (exit
  10/13/14) and each new worker gets what is left. Each worker's logs are kept
  in `logs/parallel/logs/<id>-r<replay>/` and its turns and reviews are added to
  the coordinator's `turns.tsv` / `audit.tsv`, so the monitor shows them once a
  task is integrated. A campaign total is printed at the end.
- Project capabilities, set in `project.sh` and all off by default: a project
  that sets none of them gets the same instruction as before, byte for byte.
  When one is set, the loop injects a "Capacités de ce projet" section after
  `prompt.md` on every turn; `prompt.md` is not edited.
  - `ALLOWED_HOSTS`: a local egress proxy (`egress-proxy.py`, new engine file)
    that lets the agent's commands reach only the listed hosts, answers 403 to
    the others, logs every attempt to `logs/egress.log`, and reports refused
    hosts after the turn. A guard rail, not a barrier: MANUAL.md says what
    bypasses it and what a VM egress firewall takes.
  - `DOCKER_MODE` (`off` · `harness` · `agent`), `DOCKER_IMAGES`,
    `DOCKER_ALLOW_NON_VM`: Docker requires a machine detected as a virtual
    machine unless a human sets `DOCKER_ALLOW_NON_VM=1`; `harness` refuses the
    agent's `docker` commands, `agent` refuses `docker push`, `docker login`
    and `docker system prune`, and lists the commands the agent may run,
    `docker compose version` and `config` included.
  - `PAID_API_TASKS`, `PAID_API_SCRIPTS`, `PAID_API_MAX_TOKENS`: the loop
    re-executes itself without `ANTHROPIC_API_KEY` and hands it, as
    `HARNESS_ANTHROPIC_API_KEY`, only to the agent of the listed tasks. A key
    printed by an agent is redacted from the logs; a key written into the
    repository stops the campaign (new exit code 21). A campaign-wide token cap,
    measured by `project_paid_api_tokens`, stops it with exit code 13.
  - `BLOCKERS_SECTION`: an agent that declares its task blocked in
    `PROGRESS.md` stops the campaign (new exit code 19), and a restart is
    refused until the entry is removed.
  - `TEST_CMD_FROM`: commands added to `TEST_CMD` from a given task on.
- `parallel.sh` refuses these settings.

### Fixed
- The reviewer's cost and tokens are counted: in `MAX_COST`, `MAX_TOKENS`, the
  status line and the monitor, which folds `REVIEW` notes of `turns.tsv` into
  their turn. Calls that publish no dollar cost (Codex) are counted apart, and
  the preflight says `MAX_COST` does not bound them (#34).
- Misleading messages and checks from the first real campaigns (#30):
  - the monitor no longer reads "1384 warnings" out of a duration followed by a
    git warning, shows the real error instead of MCP noise, says when turns went
    unreviewed, stops polling a finished call, and its server frees its port
    when stopped;
  - the cost total keeps its decimals (0.42 $ in the monitor, 0.41 $ in the
    loop before);
  - a turn that only committed harness files says so instead of "no commit";
  - the dirty-tree listing reaches `loop.log`;
  - `TEST_PATHS_RE` sees `.test.mjs` / `.test.cjs`; a Python project without
    `pyproject.toml` is detected; the fallback stack is `other`;
  - workers name the campaign, not the folder; `parallel.sh --check N` works;
    an integration is named after the worker's work, not its status commit;
  - `loop.sh --check` runs the between-sessions test-count guard (exit 3, as
    the launch would); the preflight says `REVIEW_PROVIDER` is unused in solo;
    `/harness-parallel` launches in cross-review like `/start-harness-loop`;
  - token totals include the CLI's secondary model (`modelUsage`).
- `CODEX_DISABLED_MCP_SERVERS` is checked at preflight with `codex mcp list`:
  a name codex does not declare (a plugin's server) is refused there instead of
  breaking every review. New `project.sh` files deny `gh issue create` and
  `gh api` (#31).
- Kit documentation (#32): PORTAGE steps 0-1 work on a fresh repository and
  list the whole kit; the kit ships `CHANGELOG.md` and `SECURITY.md`; README
  links to the repository for `docs/` and `CONTRIBUTING.md`; MANUAL's history
  points here; `templates/CLAUDE.md` is back under 4 KB; the `project_preverify`
  warning says how to silence it.

## 2.10.0 — first real campaigns

Three real campaigns on throwaway projects (a Python CLI, an ES-module Node
library, a parallel campaign in a folder whose name has a space; Claude doing the
work, Codex reviewing) found what the fake-agent bench could not.

### Fixed
- After a campaign started with `parallel.sh`, an edited objective went through
  the next `loop.sh` launch instead of stopping with exit code 2: the
  coordinator sealed it under the project name, which `loop.sh` took for another
  campaign's seal (#24).
- An agent that follows the prompt commits, then writes `COMPLETE`. The loop
  took the lone `status.txt` change for a cut-off turn: a "rescued work" commit,
  a review debt in `BUGS.md`, and a monitor warning on every finished campaign.
  It is now committed as a status commit (#25).
- `monitor-test.cjs` is now `monitor-selftest.cjs`: in a Node host whose suite is
  `node --test`, the old name ran the engine's monitor bench inside the host's
  suite. An update removes the old file (#26).

### Changed
- `MAX_TOKENS` counts Claude's cache tokens, which `digest.py` ignored: a Claude
  turn reported about 1 % of its tokens. Token totals of Claude campaigns grow
  accordingly, and a cap sized on the old figures stops much sooner (#27).
- An unavailable review now prints the reviewer's own error in `loop.log`, and a
  completed campaign says how many of its turns were not reviewed. The review
  still never blocks a campaign (#28).

## 2.9.4 — host files in the engine's folders

### Fixed
- `init.sh --export` built the list of files under `templates/`, `ci/` and
  `assets/` from the installation instead of the source. A file the host had
  added there was recorded in `ENGINE.manifest` as part of the engine, and
  editing it made `lint.sh` and the loop report a modified engine. The manifest
  now lists only the files the source ships, and the next update drops the
  host's files from it (#21). A file name with a space is no longer split in two.

## 2.9.3 — hosts whose package.json is an ES module

### Fixed
- In a host project whose `package.json` declares `"type": "module"`, node read
  `monitor-test.js` as an ES module: `require` failed, the monitor check went
  red without a single `KO` line, and every `SEES` check blamed the log. The
  file is now `monitor-test.cjs`, which node always reads as CommonJS, and the
  bench runs it under such a `package.json`. When node dies before its first
  check, the bench prints node's own output (#2).
- `init.sh --export` on an existing installation removes the files the previous
  export installed at its root and the engine no longer ships, such as the old
  `monitor-test.js`. Only a file still identical to that export is removed; an
  edited one is left in place, with a warning. Files under `templates/`, `ci/`
  and `assets/` are never removed: the manifest may list the host's own files
  there (#21).

## 2.9.2 — reused PIDs on Windows

### Fixed
- On Windows, the stop checked native processes by their PID alone, and under
  load Windows hands a freed PID to a new process within seconds. A completed
  stop could then read as unconfirmed, and the per-PID `taskkill //T` could hit
  the unrelated process that had received the PID, with its whole tree.
  `stop_agent_tree` now checks, through `ps -W`, that the PID still holds the
  captured process: by its MSYS PID for an MSYS process, by its birth time
  (before the capture) for a native one. A PID held by another process counts
  as gone, and a PID is killed only on proof that it still holds the captured
  process (#17).
- The bench's native-stop case judges survival by a heartbeat the process
  writes, not by its PID.

## 2.9.1 — export next steps

### Fixed
- `init.sh --export` printed its next-step commands with the name of the
  **source** folder (`./harness-loop/lint.sh …`). An update now names the
  installation it just updated, and a new kit names `harness/`, as the docs do (#15).

## 2.9.0 — English messages

### Changed
- Everything the engine prints is in English: `loop.sh`, `parallel.sh`, `init.sh`,
  `lint.sh`, `digest.py`, the commit messages the loop writes, the rescue entries
  it adds to `BUGS.md`, and the whole monitor interface (#11). Anything that
  greps the old French messages must be updated; exit codes are unchanged.
- Still in French: the prompts given to the agent, `MANUAL.md`, `PORTAGE.md`, the
  templates (including the `project.sh` that `init.sh` generates) and the code
  comments. On-disk keys (`turns.tsv`, `audit.tsv`,
  `.lock/info`, `gel.sha`) keep their names, so existing logs stay readable.

### Added
- The bench checks what the monitor reads in the real `loop.log` of its runs
  (`monitor-test.js --sees`), not only in hand-written fixtures: a reworded
  message can no longer blind the monitor silently.

## 2.8.0 — first public release

The engine moves to its own public repository.

### Security
- Monitor: the duration ribbon inserted `task` and `subtype` from `logs/turns.tsv`
  unescaped, so the agent could run script in the monitor's origin (#3).
- Monitor server: requests must name `127.0.0.1` or `localhost` on the server's
  port (DNS rebinding), paths are resolved and must stay under the served folder
  (no more following symlinks out of it), responses carry `nosniff` (#4).

### Fixed
- bash 3.2: a `case` pattern inside `$(…)` cut the substitution short on the
  rc=124 message; `lint.sh` now rejects the bare form (#5).
- Rule 4 sends engine issues to this repository, and says that an engine issue is
  public: it never describes the host project (#6).
- `templates/prompt.md` follows the host repository's language instead of
  imposing French (#7).
- A `Killed … heartbeat` line no longer ends every session (#10).
- The verification message no longer claims a build: the loop runs `TEST_CMD`
  only (#12).

### Changed
- The French operating manual is now `MANUAL.md`; `README.md` is an English
  overview. Both, and `LICENSE`, ship in the exported kit.
- The provider badges in `assets/` are neutral monograms, not the vendors' logos (#8).

### Added
- `demo.sh`: watch the loop run, or catch a cheating agent, with no API key.
- CI runs the bench a second time under a real bash 3.2.

## Earlier versions

1.0.0 to 2.7.1 are described, in French, in
[MANUAL.md — Historique des versions](MANUAL.md#historique-des-versions).
