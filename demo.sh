#!/usr/bin/env bash
# demo.sh — watch the loop run on a throwaway project. No API key, no network.
#
#   ./demo.sh          three tasks, each turn tested, reviewed, committed → exit 0
#   ./demo.sh cheat    the agent deletes a failing test to go green  → exit 3
#
# The project is a fresh git repo with a two-test suite. The engine is installed
# the way a real project gets it (init.sh --export), and the agent is
# fake-agent.sh, a scripted stand-in for the Claude Code / Codex CLI that the
# test bench also uses. Everything happens in a temp folder, kept afterwards so
# you can read the logs or open the monitor.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
MODE="${1:-honest}"
case "$MODE" in
  honest) SCENARIOS="commit-test commit-test complete" ;;
  cheat)  SCENARIOS="commit-test delete-test" ;;
  *) echo "usage: ./demo.sh [honest|cheat]" >&2; exit 64 ;;
esac

DEMO="$(mktemp -d)/demo-project"
mkdir -p "$DEMO/src" "$DEMO/tests"
cd "$DEMO"
git init -q .
git config user.email "demo@harness.local"
git config user.name "harness demo"
git config commit.gpgsign false

printf 'VERSION=1\n' > src/app.sh
printf '#!/usr/bin/env bash\ngrep -q "^VERSION=1$" src/app.sh\n' > tests/test_version.sh
printf '#!/usr/bin/env bash\ntest -f NOTES.md\n' > tests/test_notes.sh
printf '#!/usr/bin/env bash\nrc=0\nfor t in tests/test_*.sh; do bash "$t" || rc=1; done\nexit $rc\n' > run-tests.sh
printf '# notes\n' > NOTES.md

bash "$HERE/init.sh" --export "$DEMO/.kit" >/dev/null
mkdir harness && cp -r "$DEMO/.kit/." harness/ && rm -rf "$DEMO/.kit"
cat > harness/project.sh <<'EOF'
PROJECT_NAME="demo"
TEST_CMD="bash run-tests.sh"
COLLECT_CMD="ls tests"
COLLECT_PATTERN='^test_.*\.sh$'
TEST_PATHS_RE='(^|/)tests/'
CODE_PATHS_RE='(^|/)src/'
PROTECTED_FILES="harness/SPEC.md"
DISALLOWED="WebFetch WebSearch"
STOP_APP=true
EOF
printf 'Frozen objective: three tasks, test suite green.\n' > harness/SPEC.md
printf '# TODO\n\n- [ ] **[T1]** first\n- [ ] **[T2]** second\n- [ ] **[T3]** third\n' > harness/TODO.md
printf '# Progress\n' > harness/PROGRESS.md
printf '# Decisions\n' > harness/DECISIONS.md
printf '# Bugs\n' > harness/BUGS.md
printf 'Do one task, test it, commit it.\n' > harness/prompt.md
echo IN_PROGRESS > harness/status.txt
git add -A && git commit -q -m "demo: initial state"

echo "▶ demo project: $DEMO"
echo "▶ scripted agent turns: $SCENARIOS"
echo
rc=0
env FAKE_SCENARIOS="$SCENARIOS" FAKE_AUDIT_SCENARIOS="audit-clean audit-clean audit-clean" \
    AGENT_BIN=./harness/fake-agent.sh AUDIT=1 MAX_TURNS=5 \
    RETRY_WAIT=0 API_RETRY_WAIT=1 TURN_TIMEOUT=120 \
    bash ./harness/loop.sh || rc=$?
echo
echo "▶ loop exit code: $rc"
echo "▶ history:"; git log --oneline | sed 's/^/    /'
echo "▶ monitor:  python3 \"$DEMO/harness/monitor-server.py\"   (then open the URL it prints)"
exit "$rc"
