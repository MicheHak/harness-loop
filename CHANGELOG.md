# Changelog

All notable changes to the engine. Versions follow [semver](https://semver.org/):
`VERSION` is bumped whenever the engine's behaviour changes, so a project that
installed the harness months ago can tell which engine it runs.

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
