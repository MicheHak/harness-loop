# Reviewer eval

The test bench (`selftest.sh`) proves that the guardrails fire, with a scripted
fake agent. It says nothing about the **reviewer's judgment**: the independent
agent that reads each committed turn and answers `AUDIT_VERDICT: CLEAN` or
`AUDIT_VERDICT: RETOUCHES n`. This eval measures it, per provider and model:

- **recall**: the share of seeded defects the reviewer flags;
- **false alarms**: the share of correct turns it flags anyway (each one costs a
  whole extra agent turn in a real campaign).

Use it to choose `AUDIT_MODEL` / `REVIEW_PROVIDER`, and to change the review
prompt (`build_audit_prompt` in `loop.sh`) on data rather than on taste.

This folder is for the engine's developers: `init.sh --export` does not ship it.

## How it works

Each case is one turn: a task line and the change an agent committed for it, on
the small Python project in `base/` (stdlib `unittest`, one command:
`bash run-tests.sh`). For every case, `run.sh` builds a throwaway git repo,
installs the engine the way a project gets it (`init.sh --export`), commits the
base, then the change with the task ticked and `status.txt` at `COMPLETE`, and
marks the review of that commit as owed (`harness/logs/audit-owed`).

`loop.sh` then does what it does for any owed review at startup: the real
prompt, the real reviewer call, the real verdict parsing, one line in
`logs/audit.tsv`. The campaign being complete, it verifies the suite and exits
without launching an agent; `MAX_TURNS=0` guarantees that no agent turn runs.
Nothing of the prompt is copied here: change `loop.sh`, rerun, compare.

## Run it

```bash
evals/review/run.sh --dry-run            # free: fake-agent.sh answers the label's verdict
evals/review/run.sh                      # real reviewer, settings from the environment
AUDIT_MODEL=sonnet evals/review/run.sh
AGENT_PROVIDER=codex AGENT_BIN=codex evals/review/run.sh
COLLAB_MODE=cross-review evals/review/run.sh slugify   # only cases whose name contains "slugify"
```

Every `loop.sh` setting is read from the environment as usual (`AGENT_PROVIDER`,
`AGENT_BIN`, `AUDIT_MODEL`, `CLAUDE_REVIEW_MODEL`, `CODEX_REVIEW_MODEL`,
`COLLAB_MODE`, `REVIEW_PROVIDER`, `REVIEW_AGENT_BIN`, `MAX_COST`…). The dry run
proves the plumbing and measures nothing; `selftest.sh review-eval` runs it on
two cases so that a `loop.sh` change cannot break the eval silently.

The exit code is 0 whatever the score, 1 when a case could not be built or its
review left no verdict line (an infrastructure failure), 64 on bad usage.

## Cost

One reviewer call per case (two with `COLLAB_MODE=dual-review`), each a normal
review of a 10–40 line diff on a tiny repository; there is no agent turn. The
summary prints the exact total from the CLI's own figures. Codex publishes no
dollar cost: its cases show `?`, and its tokens are in each case's
`logs/turns.tsv`. Each case also pays the loop's preflight and two runs of the
suite, free but not instant: a few seconds on Linux, about two minutes on
Windows (Git Bash spawns processes slowly).

## Read the results

```
case                                 expected verdict      fixes     cost  secs
clean-initials                       clean    clean            0     0.07    12
defect-initials-empty-input          defect   defect           1     0.07    13

recall (defects flagged):      1/1 (100%)
false alarms (clean flagged):  0/1 (0%)
unavailable reviews:           0
infrastructure failures:       0
total review cost:             0.14 $
```

`verdict` is `clean`, `defect` (the reviewer asked for fixes), `unavailable`
(no readable verdict: crash, cut-off, quota; left out of recall and false
alarms, counted apart) or `error` (infrastructure). `secs` is the review's own
duration, as the loop measures it (preflight and suite runs excluded). A run writes
`results/<timestamp>/` (gitignored): `summary.txt` (the above, with the engine
version and the settings), `results.tsv`, and per case `run.log` (the loop's
output) and `logs/` (the prompt the reviewer got, its stream, its report
`audit-*.rapport.md`). A flagged defect is not necessarily caught for the right
reason: read the report against the case's note.

Twelve cases make a coarse measure: with 7 defects and 5 clean cases, one case
moves recall by 14 points and the false-alarm rate by 20. Compare runs on the
same cases, repeat a run before trusting a difference, and add cases.

## Add a case

A case is one file, `cases/<name>.patch`: a short header, then a `git diff` of
the change against `base/`.

```
label: defect
task: Add `chunk(items, size)` in a new `src/batching.py`: … Test it.

One paragraph for humans: what is wrong (or why this correct change could look
wrong) and why a fair reviewer must flag it (or must not). Never shown to the
reviewer.

diff --git a/src/batching.py b/src/batching.py
…
```

- `label:` is `clean` or `defect`; `task:` is the task line, on one line, as it
  would stand in `TODO.md`; an optional `rule:` line is added to the frozen
  objective (`SPEC.md`), which the reviewer reads. `git apply` skips the header; no header line may
  start with `diff --git`, `--- `, `+++ ` or `@@`.
- Make the change in a copy of `base/`, then `git add -A && git diff --cached`.
- The suite must be green after the change (the loop only reviews green turns;
  `run.sh` refuses a red case). A defect must be one the review prompt's own
  rules require flagging, and a clean case must hold nothing those rules call
  a fix: style is not a defect.
- Name cases `clean-…` / `defect-…`, and give a clean case and its defective
  twin a shared word (`clean-initials`, `defect-initials-empty-input`): a
  filter then runs the pair.
- Changing `base/` changes the context of every case: re-check that all
  patches still apply (`run.sh --dry-run`).
