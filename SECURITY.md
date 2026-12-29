# Security

## Threat model

harness-loop runs a coding agent unattended, so it starts the agent CLI with
its permission prompts disabled:

- **Claude Code** runs with `--dangerously-skip-permissions`: within a turn the
  agent can run any command, with your user's rights;
- **Codex** runs with `approval_policy="never"` inside its own `workspace-write`
  sandbox (`read-only` for the reviewer).

What the harness does:

- passes a **tool denylist** to Claude Code (`DISALLOWED` in `project.sh`: web,
  scheduling and messaging tools by default) — this reduces what the agent can
  reach; **it is not a sandbox**;
- verifies every turn **after the fact**: tests, test count, task list, frozen
  objective, branch, and an independent read-only review;
- stops on cost, token and duration caps.

- stops (exit 2), before verifying or committing, when a turn, a review or the
  test suite modified `project.sh`, the prompt (`prompt.md`, the harness
  `CLAUDE.md`), a test runner script (`CONTROL_FILES`) or the
  loop's own state under `logs/` (seal, test count and names, owed and missing reviews,
  unstable tests); a
  restart is refused until the file is restored or a human accepts it.

That last check compares contents around each call. It is tamper **detection**, not
isolation, and does not stop:

- a process of the same OS user that writes at another moment (left running in the
  background, or a turn killed with `SIGKILL` or by a power cut), edits `.git`,
  the engine itself (`loop.sh`, `digest.py`: reported in an installed copy, not
  blocked), or deletes the `logs/control.block` marker;
- indirection: only scripts named in the test commands are guarded — not what they
  source or call, nor `package.json`, a `Makefile`, a build manifest or the test
  tool's configuration, nor a runner living under `TEST_PATHS_RE` (announced at
  startup). List such files in `CONTROL_FILES`;
- writes to what a human may change while the loop runs (`logs/MAX_COST` and the
  other live settings, `.lock/`), nor to the other logs, which are evidence, not
  gates.

What it does not do: confine the agent. So:

- run campaigns in a **VM, a container or a dedicated machine**, not on a
  workstation holding credentials you care about;
- work on a **dedicated branch**, and review before merging;
- give the agent only the credentials the task needs.

The local monitor binds to `127.0.0.1`, refuses foreign `Host` headers, serves
only files under the harness folder (with `--watch`, also its own page and
badges), and loads no external resource.

Its buttons start, pause and stop the loop, and do nothing else. A request must
carry the page's own `Origin`, so another site open in the browser cannot press
them. There is no password: any program running on the same machine can, the agent
included. On a shared machine, use `--watch`, which has no buttons.

## Reporting a vulnerability

Please report vulnerabilities privately through
[GitHub security advisories](https://github.com/MicheHak/harness-loop/security/advisories/new),
not in a public issue. You will get an answer within a week.
