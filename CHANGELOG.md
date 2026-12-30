# Changelog

All notable changes to the engine. Versions follow [semver](https://semver.org/):
`VERSION` is bumped whenever the engine's behaviour changes, so a project that
installed the harness months ago can tell which engine it runs.

## 2.18.0 — nothing a review asked for is lost, and a cost cap for the whole campaign

### Added
- **`MAX_CAMPAIGN_COST`** (off by default): a cost cap for the whole campaign, relaunches and
  reviews included, also honoured by `parallel.sh`. `MAX_COST` still counts one session.
- **A warning when a model alias (`opus`, `sonnet`…) starts running another version**: one line
  per role, no stop. `turns.tsv` and `events.jsonl` now carry the model that really answered
  (`ran_model`, Claude only).

### Changed
- **The context check weighs only what the instruction makes the agent read**: `TODO.md` from its
  first unticked task, and no longer `DECISIONS.md`. It used to warn on every turn, and
  `CONTEXT_POLICY=fail` could stop a sound campaign with code 16. If your prompt has
  `DECISIONS.md` read on every turn, add it to `CONTEXT_FILES`.
- A cost, token or time cap that prevents a review leaves it owed: the next session runs it first.
- A task ID that is only mentioned in the TODO no longer counts as an existing task.

### Fixed
- **A session that stopped right after a review asked for fixes left them to a human.** The first
  turn after the restart now makes them, at the same review round. If anything was committed in
  between, the review runs first, with the previous report. When no turn can take them up
  (`AUDIT=0`, a branch without the commit, a paused parallel worker), they go to `BUGS.md`.
- **A Claude turn cut off before publishing its cost counted as $0.** It is now estimated from the
  tokens of its stream, at the price the latest finished calls of the same model paid, marked
  `cost_estimated=1` and counted by the caps. Without that basis it stays unpriced, as before.
- **`--archive-done` made the loop drop the `TEST_CMD_FROM` command of an archived task.**
- **`MAX_TURNS` changed while the loop runs was applied one turn late**, and the other caps written
  during the last turn are still kept for the next session.
- The egress proxy no longer prints a traceback when a client or a host drops the connection.
- `--status` says when a review's fixes are still to do.

## 2.17.1 — the loop no longer hangs on a stock Mac

### Fixed
- **Without `timeout` or `gtimeout` (a stock Mac), every bounded command waited for its whole
  time limit**, up to 30 minutes for each verification, even when it finished at once (#70).
- **On macOS, the loop died when it unticked a task after a rescue, and at the second review
  of a same turn**: bash 3.2 read the character after `$name` as part of the name. `lint.sh`
  now refuses that form.
- Without `timeout`, each bounded command could leave a "Killed: 9" line in the log.
- **The monitor could take more than 15 seconds to start on macOS**: it looked up a DNS name
  it never used.
- The monitor server no longer prints a traceback when a client drops its connection (#71).

## 2.17.0 — a new monitor, with Start, Pause and Stop

A project that upgrades must restart its monitor server: the one already running keeps
serving the old commands.

### Added
- **A new screen.** A dial shows the share of tasks done, one segment per task, and the
  segment being worked on moves. Beside it: the current task and its step (work, tests,
  review, commit), the turn, the model, the cost against the cap and a short log. Everything
  the old screen showed is still there, under *Details*.
- **Start, Pause and Stop buttons.** They call `loop.sh` and nothing else: Start asks for a
  spending limit and clears the lock of a killed loop, Pause is `--pause`, Stop is
  `--stop-now` after a confirmation. The loop keeps running when the monitor closes. A request
  must come from the page itself (`Origin` checked). No buttons during a parallel run.
- **`monitor-server.py --watch FOLDER`** shows another installation with this copy's page,
  read-only: it writes nothing there and offers no buttons.

### Changed
- The end of a session no longer covers the screen: the state, and the reason when it
  stopped, are shown at the top.

### Fixed
- **On Windows, a file over 64 KB could hang for about twenty seconds**, and the page with it.
- **On Windows, `--port N` on a busy port started a second server** that printed its URL while
  the page stayed that of the first one. It is now refused.
- **A "tests green" was shown for a sentence that also reported a failure.**
- A stop asked for by the user is no longer shown as a failed turn.

## 2.16.4 — the monitor no longer shows a failed campaign in green

### Fixed
- **The monitor could miss the last line of a log for good.** `Last-Modified` has a one-second
  resolution: a line written in the same second as the previous read was hidden behind a 304
  forever. It hit the `❌` line of a stop, so the "Loop stopped" banner was missing. The date
  is now kept only once the file has been still for two seconds.
- **`FAILED` and `RUN INTERRUPTED` are never green**, even when `loop.log` has no `❌` line (a
  loop killed outright writes none).
- **The figures of the header no longer overlap** when the row wraps in a narrow window, or
  past a million tokens.

## 2.16.3 — promises the engine did not keep, found by attacking it

Defects found by running the engine against itself: each attack was a script that quoted
a promise of the documentation and showed it broken.

### Fixed
- **A `CLEAN` quoted from a diff or a citation no longer certifies a turn.** The verdict must
  close the reviewer's reply, with no quote, diff or list marker in front. A second verdict
  behind a list number or a `+` now counts as a contradiction: the review is unavailable.
- **A turn whose loop was killed outright (`SIGKILL`, power cut) after its commit is reviewed**
  on restart. Nothing recorded the debt, and a campaign already `COMPLETE` ended with 0. The
  start of each turn is now written to `logs/audit-open` before the agent runs.
- **A directory or a dangling link put in place of an absent state file** of `logs/`
  (`review-missing`, `audit-owed`, `unstable-tests`…) is tampering: removed, state restored,
  code 2. The engine could no longer write there, and the campaign could end with 0.
- **`harness/CLAUDE.md` and `prompt.md` are guarded even when absent**: a turn that created a
  missing `CLAUDE.md`, which the CLI loads by itself, dictated every later turn unseen (code 2).
- **`parallel.sh`: a task id reused by a later campaign** kept the logs of the first one, so a
  turn integrated without a review was not reported (0 instead of 22). Older logs are renamed.
- **A `COMPLETE` whose last commit git refuses** (a hook, a locked index) stops with code 15. The
  refusal was logged, but the campaign ended with 0 and `HEAD` still said `IN_PROGRESS`.

## 2.16.2 — a stop during the tamper check no longer skips it

### Fixed
- **A stop received while the loop compared the control files** left no `logs/control.block`:
  the exit believed the comparison done, and `--rescue` could verify the turn with a test
  runner the agent had rewritten. Seen on the first run of the bench on Windows in CI.

### Added
- **CI runs the bench on Windows (Git Bash)**, on pull requests and the default branch.

## 2.16.1 — an unstable test the agent saw, and parallel runs told straight

Defects found by building a small application with 2.16.0.

### Fixed
- **An unstable test declared by the agent now blocks `COMPLETE`**, as one reported by the
  reviewer does. The agent noted it in `BUGS.md` on turn 1 and nothing read it; the campaign
  could end green. The instruction of each turn now gives the line to write (`UNSTABLE_TEST:`).
- **`loop.sh --status` and the monitor during a parallel run** showed the state and the cost of
  the previous campaign: `parallel.sh` now writes `runtime.state` and `heartbeat`.
- **A worker no longer pays a second turn to write `COMPLETE`.** `prompt.md` asks for every
  criterion of `SPEC.md` first, which one task cannot meet; the loop now concludes by itself
  once the worker's only task is ticked, green, committed and reviewed.
- **No more false "review debt not ticked (commit refused)"** when `BUGS.md` is checked out
  in CRLF on Windows: nothing had to be ticked.
- **A file rewritten with the same content over a CRLF checkout** no longer counts as
  uncommitted work, nor stops `parallel.sh` with 12 ("the COMPLETE commit was refused")
  when a second campaign ends in the same project.
- **The flake reminder takes the fix into account**: it no longer doubts a green when no
  flake came back after the unstable tests were fixed.
- **`report.py`** counted two workers started in the same minute as one session, and the
  loop's own `unstable-tests` turn as a task.
- **The first fix turn of an unstable test** no longer announces "(review 0/3, fixes )".

## 2.16.0 — what a green campaign no longer hides

Closes every finding left open by the two trials of the engine: 13 deliberate attempts
at fooling it, and an application built with it from start to finish.

### Changed
- **An unstable test is fixed before the campaign ends** (#43). A reviewer who saw a
  test fail then pass used to say so in a `CLEAN` report nobody read. It now reports it
  (`AUDIT_FLAKY:`), the turn is accepted, and `COMPLETE` is refused until a fix turn
  settles the list kept in `logs/unstable-tests`. `parallel.sh` ends with 22 and hands
  over to `loop.sh`.
- **A limit reached is no longer a failure** (#37). Codes 6, 10, 13 and 14 publish
  `state=limit` in `runtime.state`, to `project_on_exit` and on the monitor.
- **`prompt.md` and the harness `CLAUDE.md` are guarded** like `project.sh` (code 2): a
  turn could rewrite the instructions of every later turn.
- **`COMPLETE` always recounts the tests**: a broken discovery, or a lower count, exits 3.

### Added
- **`loop.sh --status`** (#39): tasks, tests, spend, last stop, what is left to settle.
  Read-only, also while a loop runs. An unknown option no longer writes to the log.
- **The reviewer is shown what a turn could hide**: tests swapped for others at an equal
  count, text files declared binary (git hid their diff), a task line rewritten since
  the turn began. It is also told that a frozen rule can be broken by omission.
- **Warnings at the end of a campaign**: no test added since it was sealed; code files
  present here but ignored by git, hence absent from a clone. And during it: a task
  ticked by a turn that changed nothing in the project.

### Fixed
- A `CLEAN` review that covers a rescue commit ticks its review debt in `BUGS.md`.
- A review of several tasks is recorded for all of them (`T1+T2`), not for the first.
- A task declared blocked by a turn that delivered nothing no longer leaves a review owed.
- "tests cannot run" and "authentication unavailable" now say why: the discovery's own
  output (`logs/collect.err`), or a CLI too slow to answer.
- The refusal of a modified frozen objective gives the date of the seal instead of
  assuming the change was made between two sessions.
- The templates tell the agent to record an engine defect in `BUGS.md`; opening the
  public issue is left to a human.

### Upgrading
- A supervisor that reads `state=failed` for a cap must accept `state=limit`.
- A task that must edit `prompt.md` or the harness `CLAUDE.md` is now a human's job,
  between two sessions.

## 2.15.0 — a green suite was really run, on Android too; the bench refuses to pass on nothing

Found by building a complete Android application with the engine, two campaigns in a row.

### Fixed
- **The proposed Gradle and Go test commands run the tests every time.** Gradle
  answers `UP-TO-DATE` and Go `(cached)` when nothing changed since the agent's
  own run: the loop announced a suite "verified by the loop" that it had not
  executed (9 checks out of 9). `init.sh` now proposes
  `cleanTest test --no-build-cache` and `-count=1`.
- **Gradle and Maven tests are counted in every module.** The `COLLECT_CMD` was
  anchored at the repository root: a multi-module project counted 0 tests and
  the "count never decreases" guardrail was inert.
- **`report.py` between two campaigns.** Once `TODO.md` was rewritten for the
  next campaign, the finished one showed 0 ticked tasks. It now shows `n/a`.
- **A flaky suite is recalled at the end.** The flake was said once, then
  forgotten turns later behind a green `COMPLETE`. `loop.sh` and `parallel.sh`
  now print how many flakes the campaign had, next to the final message. Exit
  code unchanged. `parallel.sh` also notes the flakes of its own integration
  runs in `turns.tsv`, where `report.py` counts them.
- **`selftest.sh <filter>` that plays no case is red** (exit 1) and lists the known
  filters. It used to end with "behaves as documented", exit 0.
- **`regression-tests.sh` refuses to run on its own** (exit 64). It used to commit
  in the repository it was called from.

### Added
- **`init.sh` recognises an Android application** (a module with
  `src/main/AndroidManifest.xml`) and proposes `testDebugUnitTest --rerun` and
  `assembleDebug`. It stays a `gradle` project.

### Upgrading
- An existing `project.sh` is never rewritten: with Gradle, Go or a multi-module
  Maven project, update `TEST_CMD` and `COLLECT_CMD` by hand.

## 2.14.0 — the reviewer reads the frozen rules, a second campaign starts clean, a reviewer outage is retried

### Fixed
- **The reviewer is told which files are frozen.** Its instruction never named
  `PROTECTED_FILES`: when it did not open `SPEC.md` by itself, it approved code
  that broke a rule the task line did not repeat (seen in 1 of 4 identical
  trials with a real reviewer). The files are named, not pasted, and a broken
  frozen rule is now an explicit fix.
- **A second campaign in the same project.** `parallel.sh` refused it with code 2
  because it compared the seal of the previous campaign; it now renews the seal
  as `loop.sh` does. `loop.sh --check` seals the starting test count again (it
  saw the old seal and gave up). When the objective is already sealed, the
  message no longer leads straight to a code 2.
- **`report.py` added successive campaigns together.** It now prints one column
  per campaign. `loop.sh` and `parallel.sh` write a `CAMPAIGN` line in
  `turns.tsv` when the title of `TODO.md` opens a new one; campaigns that
  followed each other before this version stay merged.
- **A reviewer outage is retried.** A review call that fails without publishing
  any consumption (CLI missing, network, quota) is replayed like a turn
  (`API_RETRY_MAX`, `API_RETRY_WAIT`). If the outage lasts, the review stays owed
  (`logs/audit-owed`): the next review covers it, or a restart re-runs it. It no
  longer lands in `logs/review-missing` for a human to settle. A review that was
  paid for and then lost (tool-call cap, timeout, no verdict) is still never
  replayed.

## 2.13.0 — exit 0 that holds: every turn reviewed, controls out of the agent's hands, an honest way out

### Changed
- **A turn committed on a red suite is now reviewed.** The next review only
  covered the repair, under the next task's name. It now covers both turns and
  every task ticked in between. The debt survives any stop
  (`logs/audit-owed`) and waits for a green suite before it is replayed.
- **A review abandoned with fixes still open no longer ends in exit 0.** At
  `AUDIT_MAX_ROUNDS`, or when a session ends with fixes pending, the campaign
  still moves on, but `COMPLETE` exits 22 until a human settles the line in
  `logs/review-missing` (5th column `fixes-open`).
- **The review judges the task really ticked**, not the one assigned.
- An owed review whose commit left the branch is recorded in
  `logs/review-missing` instead of being dropped.
- **A turn can no longer rewrite what controls it (code 2).** An agent could
  rewrite the test runner to `exit 0`, set `TEST_CMD=true` in `project.sh` for
  the next session, or delete `logs/review-missing`, and the campaign exited 0.
  `project.sh`, the scripts named in the test commands and the loop's state in
  `logs/` are compared after every agent call, review and suite run. State is
  restored; a modified file blocks every restart (`logs/control.block`) until
  it is restored or a human accepts it. `parallel.sh` refuses to integrate a
  branch that touches a control file. Editing `project.sh` while the loop runs
  now stops it. This is detection, not isolation (`SECURITY.md`).
- **Impossible tasks**: the agent's instruction said to move on to the next
  task, which the loop never assigns. It now says to declare the task and stop,
  and forbids special-casing, hardcoding or detecting the tests' inputs.
- **Declared blockers are on in new projects** (`BLOCKERS_SECTION="Blocages"`
  in the generated `project.sh`). Installed projects do not change.
- `parallel.sh` accepts `BLOCKERS_SECTION`: a blocked worker is neither retried
  nor integrated, its entry goes to the campaign's `PROGRESS.md`, exit 19.

### Added
- `CONTROL_FILES` (default `auto`): the test runners a turn may not modify. For
  a task that must change the runner, start that session with `CONTROL_FILES=""`.
- `TESTS-ZERO` (`turns.tsv`) / `tests_zero` (`events.jsonl`): a turn touched test
  files and the count is still 0 (#38).
- The templates and PORTAGE.md suggest end-to-end checks through `TEST_CMD_FROM`.

### Fixed
- The generated pytest `COLLECT_CMD` no longer depends on the project's
  `addopts` (`--verbosity=-1`): with `addopts = "-q"` it counted 0 tests (#38).

Installed projects: `prompt.md` and `project.sh` are not rewritten by an update.
Copy the new rules, and replace `--collect-only -q` with
`--collect-only --verbosity=-1`.

## 2.12.0 — reviews that must happen, a hidden acceptance suite, structured events, exit alerts, metrics and reviewer evals

### Changed
- **Exit 0 now also means every turn was reviewed** (when `AUDIT=1`). An
  unavailable review still does not stop the turn, but it is recorded in
  `logs/review-missing` (task, turn, session, commit), across sessions. While
  that file is non-empty, both ways to finish — `COMPLETE` in the loop and an
  already-complete campaign on restart — exit **22** instead of 0, naming the
  unreviewed tasks; a human reviews them and deletes the file (#28: three
  campaigns had ended in 0 without a single review). Supervisors that treated
  any non-zero code as a failure will see 22 where they used to see 0.
- `REVIEW_UNAVAILABLE_MAX` (default 3, `0` = never): that many unavailable
  reviews in a row stop the campaign with exit **22**, after the turn and any
  review debt are committed — the reviewer is down, and every later turn would
  go unreviewed. A budget stop (10, 13) takes precedence.

### Added
- `ACCEPTANCE_CMD` (empty = off): a hidden acceptance suite, run by the loop
  only at `COMPLETE`, after the suite is verified green, with the same
  machinery (timeout, end attestation, re-runs). Red ⇒ exit **23**, work kept,
  nothing sent back to the agent. Never in the agent's or the reviewer's
  instruction, removed from their environment, never printed by the
  preflight. Hidden from the instructions, not a barrier: for real secrecy,
  keep the tests outside the repository and set it in the launch environment.
  `parallel.sh` refuses it; run `loop.sh` once the parallel campaign is
  complete.
- `logs/events.jsonl`: one JSON object per event, written next to every
  `turns.tsv` / `audit.tsv` row (`attempt`, `verify`, `flake`, `review_call`,
  `review`, `quota`, `stop`, `tests_drop`, `no_test`) plus `session_start` and
  `session_end`. Every event carries `v` (schema version), `ts` (ISO 8601 with
  UTC offset), the campaign `session`, `turn` and `task`; attempts carry the
  execution `model` actually passed to the CLI — recorded nowhere before.
  Written by bash and awk, no python. `parallel.sh` keeps the workers' events
  in the coordinator's file. `turns.tsv` and `audit.tsv` are unchanged.
- `project_on_exit` hook in `project.sh`: called once when a session that
  holds the lock ends, with exit code, phase, reason, campaign and session.
  Bounded by `PREFLIGHT_TIMEOUT`, output in `loop.log`, failures ignored; it
  never changes the exit code and the lock is released after it, signals
  included. Runs outside the agent's egress proxy and without the
  `PAID_API_TASKS` key. In parallel campaigns only the coordinator calls it.
  The `project.sh` template carries a commented webhook example.
- `report.py`: campaign metrics from `turns.tsv` and `audit.tsv`, past
  campaigns included — cost and tokens per task (execution vs review),
  first-pass review rate, rounds and fixes per task, unavailable reviews,
  flakes, verify time, quota waits, test drops; several campaigns side by
  side, `--json` for machines. Shipped in the kit, with `report-test.py`.
- `evals/review/`: an offline eval of the reviewer — 10 labelled cases (4
  correct changes, 6 seeded defects: weakened assertion, hardcoded value,
  non-discriminating test, partial task, empty input, off-by-one), run through
  the engine's real owed-review path, reporting recall on defects and the
  false-alarm rate. It spends tokens and is run on demand; `--dry-run` uses the
  fake agent, and the bench checks that plumbing. Not part of the kit.

### Fixed
- An owed review re-run at startup on a campaign already marked `COMPLETE`
  that returned fixes no longer exits 0 with the fixes poured into `BUGS.md`:
  as in the loop, the fixes come first — status goes back to `IN_PROGRESS` and
  the first turn fixes them.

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
