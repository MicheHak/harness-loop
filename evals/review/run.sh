#!/usr/bin/env bash
# evals/review/run.sh — how well does the reviewer judge a committed turn?
#
#   evals/review/run.sh [--dry-run] [filter]
#
# A case (cases/<name>.patch) is a label (clean | defect), a task line, a note
# for humans, then the turn's change as a patch on base/. For each case this
# script builds a throwaway repo, installs the engine the way a project gets it
# (init.sh --export), commits the base then the change, and marks the review of
# that commit as owed (logs/audit-owed). loop.sh replays an owed review at
# startup through its real path (build_audit_prompt, run_audit, audit_conclude,
# verdict in logs/audit.tsv); the campaign being COMPLETE with every task
# ticked, it then verifies the suite and exits without launching an agent.
# MAX_TURNS=0 makes sure no agent turn can run.
#
# Settings come from the environment, as for loop.sh: AGENT_PROVIDER,
# AGENT_BIN, AUDIT_MODEL, COLLAB_MODE, REVIEW_PROVIDER, REVIEW_AGENT_BIN, …
# --dry-run replaces every CLI by fake-agent.sh, which returns the label's
# verdict: it proves the plumbing for free and measures nothing.
#
# Exit code: 0 whatever the score, 1 on an infrastructure failure (a case that
# could not be built, a review that left no verdict line), 64 on bad usage.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
ENGINE="$(cd "$HERE/../.." && pwd)" || exit 1

DRY_RUN=0; FILTER=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -*) echo "usage: evals/review/run.sh [--dry-run] [case-name filter]" >&2; exit 64 ;;
    *) FILTER="$arg" ;;
  esac
done

CASES=""
for f in "$HERE"/cases/*.patch; do
  [ -f "$f" ] || continue
  name="$(basename "$f" .patch)"
  case "$name" in *"$FILTER"*) CASES="$CASES $name" ;; esac
done
[ -n "$CASES" ] || { echo "no case matches \"$FILTER\" in $HERE/cases" >&2; exit 64; }

OUT="${EVAL_RESULTS_DIR:-$HERE/results}/$(date '+%Y%m%d-%H%M%S')"
WORK="$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/review-eval.$$")"
mkdir -p "$OUT" "$WORK" || exit 1
trap 'rm -rf "$WORK"' EXIT
bash "$ENGINE/init.sh" --export "$WORK/kit" > "$OUT/export.log" 2>&1 \
  || { echo "❌ engine export failed: $OUT/export.log" >&2; exit 1; }

say() { printf '%s\n' "$*" | tee -a "$OUT/summary.txt"; }

# One throwaway repo per case: base committed, change committed, review owed.
build_case() (   # $1 = case name; runs in a subshell, its cd stays here
  patch="$HERE/cases/$1.patch"
  task="$(sed -n 's/^task: *//p' "$patch" | head -1)"
  [ -n "$task" ] || { echo "no \"task:\" line in $patch"; exit 1; }
  grep -qE '^label: *(clean|defect)$' "$patch" || { echo "no \"label: clean\" or \"label: defect\" line in $patch"; exit 1; }
  mkdir -p "$WORK/$1" && cp -r "$HERE/base/." "$WORK/$1/" && cd "$WORK/$1" || exit 1
  git init -q . && git config user.email "eval@harness.local" && git config user.name "review eval" \
    && git config commit.gpgsign false && git config core.autocrlf false || exit 1
  mkdir harness && cp -r "$WORK/kit/." harness/ || exit 1
  cat > harness/project.sh <<'EOF'
PROJECT_NAME="review-eval"
TEST_CMD="bash run-tests.sh"
COLLECT_CMD="ls tests"
COLLECT_PATTERN='^test_.*\.py$'
TEST_PATHS_RE='(^|/)tests/'
CODE_PATHS_RE='(^|/)src/'
PROTECTED_FILES="harness/SPEC.md"
DISALLOWED="WebFetch WebSearch"
STOP_APP=true
EOF
  printf 'Frozen objective: every task of TODO.md done, test suite green.\n' > harness/SPEC.md
  sed -n 's/^rule: */- /p' "$patch" >> harness/SPEC.md
  printf '# TODO\n\n- [ ] **[T1]** %s\n' "$task" > harness/TODO.md
  printf '# Progress\n' > harness/PROGRESS.md
  printf '# Decisions\n' > harness/DECISIONS.md
  printf '# Bugs\n' > harness/BUGS.md
  printf 'Do one task, test it, commit it.\n' > harness/prompt.md
  echo IN_PROGRESS > harness/status.txt
  git add -A && git commit -q -m "initial state" || exit 1
  sha0="$(git rev-parse HEAD)"
  # The turn, as an agent would have committed it: change, task ticked, COMPLETE.
  git apply "$patch" || { echo "the patch does not apply on base/"; exit 1; }
  printf '# TODO\n\n- [x] **[T1]** %s\n' "$task" > harness/TODO.md
  echo COMPLETE > harness/status.txt
  bash run-tests.sh >/dev/null 2>&1 || { echo "the test suite is red after the change: fix the case"; exit 1; }
  git add -A && git commit -q -m "T1: $task" || exit 1
  # Same format as the marker loop.sh writes when a session stops before a review.
  mkdir -p harness/logs && printf '*\n' > harness/logs/.gitignore
  printf 'sha0=%s\nhead=%s\ntask=T1\nmodel=\nline=- [ ] **[T1]** %s\n' \
    "$sha0" "$(git rev-parse HEAD)" "$task" > harness/logs/audit-owed
)

settings="engine $(head -1 "$ENGINE/VERSION" 2>/dev/null | tr -d '\r') @ $(git -C "$ENGINE" rev-parse --short HEAD 2>/dev/null || echo '?')"
git -C "$ENGINE" diff --quiet HEAD -- loop.sh 2>/dev/null || settings="$settings (loop.sh modified)"
settings="$settings · AGENT_PROVIDER=${AGENT_PROVIDER:-auto} AGENT_BIN=${AGENT_BIN:-claude} AUDIT_MODEL=${AUDIT_MODEL:-CLI default} COLLAB_MODE=${COLLAB_MODE:-solo} REVIEW_PROVIDER=${REVIEW_PROVIDER:-other}"
[ "$DRY_RUN" -eq 1 ] && settings="DRY RUN, fake-agent.sh (measures nothing) · $settings"
say "▶ reviewer eval — $settings"
say "▶ results: $OUT"
say ""
say "$(printf '%-36s %-8s %-12s %5s %8s %5s' case expected verdict fixes cost secs)"
printf 'case\texpected\tverdict\tfixes\tcost_usd\tseconds\tloop_exit\n' > "$OUT/results.tsv"

# One field of the case's audit.tsv line ("verdict=clean" → clean).
field() { printf '%s\n' "$line" | tr '\t' '\n' | sed -n "s/^$1=//p" | head -1; }
infra=0; unavailable=0; defects=0; caught=0; cleans=0; false_alarms=0
for name in $CASES; do
  label="$(sed -n 's/^label: *//p' "$HERE/cases/$name.patch" | head -1)"
  mkdir -p "$OUT/$name"
  verdict=error; fixes=-; cost=-; secs=-; rc=-
  if build_case "$name" > "$OUT/$name/run.log" 2>&1; then
    dry_env=()
    if [ "$DRY_RUN" -eq 1 ]; then
      fake=./harness/fake-agent.sh; scenario=audit-clean
      [ "$label" = defect ] && scenario=audit-1
      dry_env=("AGENT_BIN=$fake" "REVIEW_AGENT_BIN=$fake" "CLAUDE_BIN=$fake" "CODEX_BIN=$fake" "FAKE_AUDIT_SCENARIOS=$scenario")
    fi
    ( cd "$WORK/$name" && env AUDIT=1 MAX_TURNS=0 ${dry_env[@]+"${dry_env[@]}"} bash ./harness/loop.sh ) >> "$OUT/$name/run.log" 2>&1
    rc=$?
    cp -r "$WORK/$name/harness/logs" "$OUT/$name/logs" 2>/dev/null
    # The review's own duration, as audit_conclude records it (none if unavailable).
    secs="$(awk -F'\t' '$3 == "AUDIT" && match($4, /duree=[0-9]+/) { print substr($4, RSTART + 6, RLENGTH - 6) }' \
      "$WORK/$name/harness/logs/turns.tsv" 2>/dev/null | tail -1)"
    secs="${secs:--}"
    line="$(tail -1 "$WORK/$name/harness/logs/audit.tsv" 2>/dev/null)"
    case "$(field verdict)" in
      clean)        verdict=clean; fixes="$(field retouches)" ;;
      retouches)    verdict=defect; fixes="$(field retouches)" ;;
      indisponible) verdict=unavailable ;;
    esac
    [ "$verdict" = error ] || cost="$(field cost_usd)"
  fi
  case "$verdict:$label" in
    error:*)        infra=$((infra + 1)) ;;
    unavailable:*)  unavailable=$((unavailable + 1)) ;;
    *:defect)       defects=$((defects + 1)); [ "$verdict" = defect ] && caught=$((caught + 1)) ;;
    *:clean)        cleans=$((cleans + 1)); [ "$verdict" = defect ] && false_alarms=$((false_alarms + 1)) ;;
  esac
  say "$(printf '%-36s %-8s %-12s %5s %8s %5s' "$name" "$label" "$verdict" "$fixes" "$cost" "$secs")"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$label" "$verdict" "$fixes" "$cost" "$secs" "$rc" >> "$OUT/results.tsv"
done

ratio() { if [ "$2" -gt 0 ]; then printf '%s/%s (%s%%)' "$1" "$2" "$(( $1 * 100 / $2 ))"; else printf '%s/%s' "$1" "$2"; fi; }
# Codex publishes no dollar cost ("?"), dual-review can add "+?": counted apart.
total_cost="$(awk -F'\t' 'NR > 1 && $5 != "-" { s += $5 + 0; if ($5 !~ /^[0-9.]+$/) u = 1 }
  END { printf "%.2f $%s", s, (u ? " + reviews without a published price" : "") }' "$OUT/results.tsv")"
say ""
say "recall (defects flagged):      $(ratio "$caught" "$defects")"
say "false alarms (clean flagged):  $(ratio "$false_alarms" "$cleans")"
say "unavailable reviews:           $unavailable"
say "infrastructure failures:       $infra"
say "total review cost:             $total_cost"
[ "$infra" -eq 0 ] || { echo "❌ $infra case(s) without a verdict: see $OUT/<case>/run.log" >&2; exit 1; }
exit 0
