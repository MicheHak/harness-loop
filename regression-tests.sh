#!/usr/bin/env bash
# Sourcé par selftest.sh : utilise ses dépôts jetables et son faux agent.
if [ "$FILTER" = "" ] || case "robustesse-audit" in *"$FILTER"*) true ;; *) false ;; esac; then
  echo "── Régressions de l'audit : verdicts, dette, budgets, intégrité, délais ──"
  if python3 -c 'import json' >/dev/null 2>&1; then test_python=python3; else test_python=python; fi
  "$test_python" - "$HERE/digest.py" <<'PY'
import json
from pathlib import Path
import runpy
import sys
import tempfile

verdict = runpy.run_path(sys.argv[1])["audit_verdict"]
clean = {"type": "result", "subtype": "success", "is_error": False, "result": "AUDIT_VERDICT: CLEAN"}
message = {"type": "item.completed", "item": {"type": "agent_message", "text": "AUDIT_VERDICT: CLEAN"}}
tool = {"type": "item.completed", "item": {"type": "command_execution", "aggregated_output": "AUDIT_VERDICT: CLEAN"}}
cases = [
    ([clean], "AUDIT_VERDICT: CLEAN"),
    ([message, {"type": "turn.completed"}], "AUDIT_VERDICT: CLEAN"),
    ([message, {"type": "turn.failed"}], ""),
    ([message], ""),
    ([tool, {"type": "turn.completed"}], ""),
    ([dict(clean, is_error=True)], ""),
    ([dict(clean, result="AUDIT_VERDICT: CLEAN\nAUDIT_VERDICT: RETOUCHES 1")], ""),
    ([dict(clean, result="AUDIT_VERDICT: RETOUCHES 0")], ""),
]
with tempfile.TemporaryDirectory(prefix="harness-verdict-") as directory:
    path = Path(directory) / "events.jsonl"
    for events, expected in cases:
        path.write_text("\n".join(json.dumps(event) for event in events), encoding="utf-8")
        assert verdict(path) == expected, events
PY
  [ "$?" -eq 0 ] && ok "verdict-terminal (Claude, Codex, flux coupé, outils et ambiguïtés)" || ko "verdict-terminal"
  for scenario in audit-tool-clean audit-failed-clean audit-terminal-error; do
    d="$(setup "$scenario")"
    ENV="AUDIT=1 FAKE_AUDIT_SCENARIOS=$scenario" MT=1 run_loop "$d" commit-test; got=$?
    if [ "$got" -eq 6 ] && grep -q 'verdict=indisponible' "$d/harness/logs/audit.tsv" && \
       ! grep -q 'verdict=clean' "$d/harness/logs/audit.tsv"; then ok "$scenario (aucun faux CLEAN)"
    else ko "$scenario code=$got"; tail -8 "$d.out"; fi
  done

  # Deux appels dans la même session : un rapport puis un examen muet.
  d="$(setup dette-correction-panne)"
  ( cd "$d" && env AUDIT=1 FAKE_AUDIT_SCENARIOS='audit-2 audit-muet' \
      FAKE_SCENARIOS='commit-test commit-test' AGENT_BIN=./harness/fake-agent.sh \
      MAX_TURNS=2 RETRY_WAIT=0 bash harness/loop.sh > "$d.out" 2>&1 ); got=$?
  if [ "$got" -eq 6 ] && grep -q 'cas vide non traité' "$d/harness/BUGS.md" && \
     git -C "$d" show HEAD:harness/BUGS.md | grep -q 'cas vide non traité'; then
    ok "dette-correction-panne (dernier rapport exploitable commité dans BUGS)"
  else ko "dette-correction-panne code=$got"; tail -8 "$d.out"; fi

  for scenario in audit-stage audit-commit; do
    d="$(setup "$scenario")"
    ENV="AUDIT=1 FAKE_AUDIT_SCENARIOS=$scenario" MT=2 run_loop "$d" commit-test; got=$?
    if [ "$got" -eq 17 ] && [ -f "$d/harness/logs/review-integrity.block" ] && \
       [ "$(cat "$d/harness/logs/.fake-turn")" = 1 ]; then ok "$scenario (arrêt avant sauvetage)"
    else ko "$scenario code=$got"; fi
    ( cd "$d" && AGENT_BIN=./harness/fake-agent.sh bash harness/loop.sh --rescue > "$d.restart" 2>&1 ); got=$?
    [ "$got" -eq 17 ] && ok "$scenario-reprise-bloquee" || ko "$scenario-reprise-bloquee code=$got"
  done

  d="$(setup budget-avant-reprise)"
  ENV="MAX_COST=0.50" MT=2 run_loop "$d" 'max-turns commit-test'; got=$?
  [ "$got" -eq 10 ] && [ "$(cat "$d/harness/logs/.fake-turn")" = 1 ] \
    && ok "budget-avant-reprise" || ko "budget-avant-reprise code=$got"
  d="$(setup budget-avant-review)"
  ENV="AUDIT=1 MAX_COST=1" MT=2 run_loop "$d" costly; got=$?
  [ "$got" -eq 10 ] && [ ! -f "$d/harness/logs/.fake-audit" ] \
    && ok "budget-avant-review" || ko "budget-avant-review code=$got"
  d="$(setup budget-entre-reviewers)"
  ENV="AUDIT=1 AGENT_PROVIDER=codex COLLAB_MODE=dual-review CLAUDE_BIN=./harness/fake-agent.sh MAX_COST=0.05" MT=2 run_loop "$d" commit-test; got=$?
  [ "$got" -eq 10 ] && [ "$(cat "$d/harness/logs/.fake-audit")" = 1 ] \
    && ok "budget-entre-reviewers" || ko "budget-entre-reviewers code=$got"
  d="$(setup jetons-partiels)"
  ENV="AUDIT=1 AGENT_PROVIDER=codex COLLAB_MODE=dual-review CLAUDE_BIN=./harness/fake-agent.sh FAKE_AUDIT_SCENARIOS=audit-missing-usage MAX_TOKENS=10000" MT=2 run_loop "$d" commit-test; got=$?
  [ "$got" -eq 13 ] && [ "$(cat "$d/harness/logs/.fake-audit")" = 1 ] \
    && ok "jetons-partiels (mesure absente après une mesure valide)" || ko "jetons-partiels code=$got"

  d="$(setup prompt-long-stdin)"
  printf '%40000s' '' | tr ' ' x >> "$d/harness/prompt.md"
  ( cd "$d" && git add harness/prompt.md && git commit -qm 'banc : longue consigne' ) >/dev/null 2>&1
  ENV="COMMIT_MODE=harness" MT=1 run_loop "$d" parent-ready; got=$?
  [ "$got" -eq 0 ] && grep -qx '<PROMPT_STDIN>' "$d/harness/logs/.fake-argv" && \
    [ "$(wc -c < "$d/harness/logs/.fake-argv")" -lt 2000 ] \
    && ok "prompt-long-stdin (40000 octets, argv court)" || ko "prompt-long-stdin code=$got"

  d="$(setup contexte-final-borne)"
  { printf '\nPROJECT_NOTES="'; printf '%10000s' '' | tr ' ' x; printf '"\n'; } >> "$d/harness/project.sh"
  ( cd "$d" && git add harness/project.sh && git commit -qm 'banc : contexte injecte' ) >/dev/null 2>&1
  ENV="CONTEXT_POLICY=fail CONTEXT_BUDGET=5000" MT=1 run_loop "$d" parent-ready; got=$?
  [ "$got" -eq 16 ] && [ ! -f "$d/harness/logs/.fake-turn" ] \
    && ok "contexte-final-borne (PROJECT_NOTES compté avant appel)" || ko "contexte-final-borne code=$got"
  d="$(setup identite-tache)"
  MT=1 run_loop "$d" replace-task; got=$?
  [ "$got" -eq 4 ] && grep -q 'identifiants de tâches' "$d.out" \
    && ok "identite-tache (remplacement à cardinalité constante refusé)" || ko "identite-tache code=$got"

  sed -n '/^ctx_files()/,/^bom_ok()/p' "$HERE/loop.sh" | sed '$d' > "$ROOT/context.sh"
  (
    cd "$ROOT" || exit 1
    . ./context.sh
    H='context with spaces'; mkdir "$H"
    printf aaa > "$H/prompt.md"
    printf bb > 'extra context.md'
    printf cccc > final-prompt.md
    CONTEXT_FILES=('extra context.md')
    [ "$(ctx_bytes final-prompt.md)" -eq 6 ]
  ) && ok "contexte-chemins-espaces" || ko "contexte-chemins-espaces"

  # Fonctions réelles, sans lancer de modèle ni monter de campagne.
  sed -n '/^bounded_run()/,/^) 3</p' "$HERE/loop.sh" > "$ROOT/bounded.sh"
  sed -n '/^stop_agent_tree()/,/^}/p' "$HERE/loop.sh" >> "$ROOT/bounded.sh"
  for backend in native fallback; do
    (
      . "$ROOT/bounded.sh"
      TIMEOUT_CMD=()
      if [ "$backend" = native ]; then
        if command -v timeout >/dev/null 2>&1; then TIMEOUT_CMD=(timeout)
        elif command -v gtimeout >/dev/null 2>&1; then TIMEOUT_CMD=(gtimeout); fi
      fi
      bounded_run 0.2 bash -c 'sleep 10; echo leaked' > "$ROOT/$backend.out"; rc=$?
      [ "$rc" -eq 124 ] && [ ! -s "$ROOT/$backend.out" ] || exit 1
      printf 'stdin-intact\n' | bounded_run 2 cat > "$ROOT/$backend.stdin"
      grep -qx stdin-intact "$ROOT/$backend.stdin"
    ) && ok "delai-$backend (interruption et stdin conservé)" || ko "delai-$backend"
  done
fi

if [ "$FILTER" = "" ] || case "regressions-exploitation" in *"$FILTER"*) true ;; *) false ;; esac; then
  echo "── Régressions d'exploitation : Windows, pause, arguments et préflight ──"
  for provider in claude codex; do
    d="$(setup "parent-commit-$provider")"
    ENV="AGENT_PROVIDER=$provider FAKE_STREAM_PROVIDER=$provider COMMIT_MODE=harness" MT=1 run_loop "$d" parent-ready; got=$?
    if [ "$got" -eq 0 ] && grep -q 'commit parent vérifié' "$d.out" \
       && [ "$(git -C "$d" rev-list --count HEAD)" = 2 ] \
       && grep -q 'Ne lance aucun git add/commit' "$d"/harness/logs/turn-*.prompt.md; then
      ok "parent-commit-$provider (une livraison, cases conservées, pas de dette)"
    else ko "parent-commit-$provider code=$got"; tail -5 "$d.out"; fi
  done

  d="$(setup parent-worktree)"
  wt="$d-worktree"
  git -C "$d" worktree add -qb banc-parent "$wt" >/dev/null 2>&1
  ENV="AGENT_PROVIDER=codex FAKE_STREAM_PROVIDER=codex" MT=1 run_loop "$wt" parent-ready; got=$?
  if [ "$got" -eq 0 ] && [ -f "$wt/.git" ] && grep -q 'commit parent vérifié' "$wt.out"; then
    ok "parent-worktree (git-dir déporté, commit par le parent)"
  else ko "parent-worktree code=$got"; tail -5 "$wt.out"; fi
  case "$wt" in "$ROOT"/*) git -C "$d" worktree remove "$wt" >/dev/null 2>&1 ;; esac

  d="$(setup parent-refuse-test-supprime)"
  ENV="COMMIT_MODE=harness COLLECT_CMD=" MT=1 run_loop "$d" parent-delete; got=$?
  [ "$got" -eq 3 ] && ok "parent-refuse-test-supprime (même sans comptage)" || ko "parent-refuse-test-supprime code=$got"

  d="$(setup rescue-borne)"
  ENV="COMMIT_MODE=agent RESCUE_MAX=2 STALL_MAX=4" MT=5 run_loop "$d" 'rescue-repeat rescue-repeat rescue-repeat'; got=$?
  [ "$got" -eq 5 ] && grep -q 'rescue_without_progress' "$d.out" \
    && ok "rescue-borne (commits techniques sans progression)" || ko "rescue-borne code=$got"

  d="$(setup journal-sans-progression)"
  ENV="COMMIT_MODE=harness STALL_MAX=2" MT=5 run_loop "$d" 'metadata-only metadata-only metadata-only'; got=$?
  [ "$got" -eq 5 ] && grep -q 'tours sans commit' "$d.out" \
    && ok "journal-sans-progression (commits parent techniques ignorés)" || ko "journal-sans-progression code=$got"

  for provider in claude codex; do
    d="$(setup "infra-repetee-$provider")"
    ENV="AGENT_PROVIDER=$provider FAKE_STREAM_PROVIDER=$provider COMMIT_MODE=agent INFRA_FAILURE_MAX=2 RESCUE_MAX=4 STALL_MAX=4" MT=5 run_loop "$d" 'infra-denied infra-denied infra-denied'; got=$?
    [ "$got" -eq 15 ] && grep -q 'infrastructure_failure_repeated' "$d.out" \
      && ok "infra-repetee-$provider (arrêt après sauvegarde)" || ko "infra-repetee-$provider code=$got"
  done

  d="$(setup rescue-commit-unique)"
  ENV="RESCUE_LOG_MODE=single" MT=1 run_loop "$d" rescue-repeat; got=$?
  if [ "$got" -eq 6 ] && [ "$(git -C "$d" rev-list --count HEAD)" = 2 ] \
     && grep -q 'Retrouver le commit' "$d/harness/BUGS.md"; then
    ok "rescue-commit-unique (dette dans le même commit)"
  else ko "rescue-commit-unique code=$got"; fi

  d="$(setup aide-sans-effet)"
  rm -f "$d/harness/project.sh"
  ( cd "$d" && bash harness/loop.sh --help > "$d.help" ); got=$?
  if [ "$got" -eq 0 ] && [ ! -d "$d/harness/logs" ] && [ ! -d "$d/harness/.lock" ]; then
    ok "aide-sans-effet (sans projet, logs ou verrou)"
  else ko "aide-sans-effet code=$got"; fi

  d="$(setup nom-campagne-special)"
  cp "$HERE/init.sh" "$d/harness/"
  cp -r "$HERE/templates" "$d/harness/"
  campaign='Recherche & QA | C:\preuve été'
  ( cd "$d" && bash harness/init.sh --force --stack autre --name "$campaign" > "$d.init" 2>&1 ); got=$?
  if [ "$got" -eq 0 ] && grep -qF "$campaign" "$d/harness/TODO.md" \
     && ! grep -q '@@CAMPAIGN@@' "$d/harness/TODO.md"; then
    ok "nom-campagne-special (&, délimiteur, antislash, espaces, Unicode)"
  else ko "nom-campagne-special code=$got"; tail -4 "$d.init"; fi

  for failure in gitdir auth reviewer unlimited context; do
    d="$(setup "preflight-$failure")"
    case "$failure" in
      gitdir) printf '\nmktemp() { return 1; }\n' >> "$d/harness/project.sh"; ENV=""; want=15; pattern='Git non inscriptible' ;;
      auth) ENV="FAKE_AUTH_STATUS=1"; want=1; pattern='authentification.*indisponible' ;;
      reviewer) ENV="AUDIT=1 REVIEW_PREFLIGHT_CMD=false"; want=1; pattern='préflight audit.*indisponible' ;;
      unlimited) ENV="MAX_COST=0 MAX_TOKENS=0 MAX_WALL_MINUTES=0 ALLOW_UNLIMITED=0"; want=1; pattern='aucun plafond de coût, jetons ou durée' ;;
      context) ENV="CONTEXT_BUDGET=1 CONTEXT_POLICY=fail"; want=16; pattern='contexte obligatoire hors budget' ;;
    esac
    MT=1 run_loop "$d" parent-ready; got=$?
    if [ "$got" -eq "$want" ] && grep -q "$pattern" "$d.out" && [ ! -f "$d/harness/logs/.fake-turn" ]; then ok "preflight-$failure (aucun appel modèle)"
    else ko "preflight-$failure code=$got"; fi
  done

  d="$(setup executable-espaces)"
  cp "$d/harness/fake-agent.sh" "$d/harness/agent & espaces.sh"
  ( cd "$d" && git add -A && git commit -qm 'banc : exécutable à espaces' ) >/dev/null 2>&1
  ( cd "$d" && env AGENT_BIN='./harness/agent & espaces.sh' COMMIT_MODE=harness \
      FAKE_SCENARIOS=parent-ready MAX_TURNS=1 bash harness/loop.sh > "$d.out" 2>&1 ); got=$?
  [ "$got" -eq 0 ] && ok "executable-espaces (chemin indivisible)" || ko "executable-espaces code=$got"

  d="$(setup budget-chaud-protege)"
  mkdir -p "$d/harness/logs"
  sed -n '/^hot_settings()/,/^}/p' "$HERE/loop.sh" > "$d/harness/hot.sh"
  ( cd "$d" && . harness/hot.sh
    H=harness; ALLOW_UNLIMITED=0; MAX_COST=0; MAX_TOKENS=0; MAX_WALL_MINUTES=120; MAX_TURNS=40
    say() { :; }; runtime_write() { :; }
    printf '0\n' > harness/logs/MAX_WALL_MINUTES
    hot_settings
    [ "$MAX_WALL_MINUTES" = 120 ] || exit 1
    ALLOW_UNLIMITED=1
    printf '0\n' > harness/logs/MAX_WALL_MINUTES
    hot_settings
    [ "$MAX_WALL_MINUTES" = 0 ]
  ); got=$?
  [ "$got" -eq 0 ] && ok "budget-chaud-protege (illimité seulement explicite)" || ko "budget-chaud-protege"

  d="$(setup arguments-natifs)"
  cat >> "$d/harness/project.sh" <<'ARGS'
CODEX_EXTRA_ARGS=(-c 'label="un chemin & des espaces"')
CODEX_REVIEW_EXTRA_ARGS=(-c 'label="review séparée"')
CODEX_WRITABLE_DIRS=('un dossier avec espaces')
CODEX_DISABLED_MCP_SERVERS=(test_server)
ARGS
  ( cd "$d" && git add harness/project.sh && git commit -qm 'banc : arguments natifs' ) >/dev/null 2>&1
  ENV="AGENT_PROVIDER=codex FAKE_STREAM_PROVIDER=codex AUDIT=1" MT=1 run_loop "$d" parent-ready; got=$?
  x=""
  grep -qx 'label="un chemin & des espaces"' "$d/harness/logs/.fake-argv" || x="$x execution"
  grep -q 'sandbox_workspace_write.writable_roots=\["un dossier avec espaces"\]' "$d/harness/logs/.fake-argv" || x="$x racines"
  grep -q 'mcp_servers."test_server".enabled=false' "$d/harness/logs/.fake-argv" || x="$x mcp"
  grep -qx 'label="review séparée"' "$d/harness/logs/.fake-argv-audit" || x="$x review"
  grep -q writable_roots "$d/harness/logs/.fake-argv-audit" && x="$x reviewer-inscriptible"
  [ -z "$x" ] && ok "arguments-natifs (valeurs indivisibles, rôles distincts)" || ko "arguments-natifs :$x (code=$got)"

  # Éprouver le point d'entrée de reprise sans génération réelle : le faux CLI
  # enregistre exactement argv, y compris le SID et les configurations.
  sed -n '/^provider_args()/,/^stop_agent_tree()/p' "$HERE/loop.sh" | sed '$d' > "$d/harness/adapter.sh"
  sed -n '/^bounded_run()/,/^) 3</p' "$HERE/loop.sh" >> "$d/harness/adapter.sh"
  sed -n '/^stop_agent_tree()/,/^}/p' "$HERE/loop.sh" >> "$d/harness/adapter.sh"
  ( cd "$d" && . harness/project.sh && . harness/adapter.sh
    PROVIDER=codex; AGENT_BIN=./harness/fake-agent.sh; TIMEOUT_CMD=(); TURN_TIMEOUT=120
    if python3 -c 'import json' >/dev/null 2>&1; then PYTHON=python3; else PYTHON=python; fi
    export FAKE_SCENARIOS=nothing
    agent_run_raw execution harness/prompt.md harness/logs/resume.jsonl harness/logs/resume.err \
      harness/logs/resume.debug '' preserved-session
  )
  x=""
  for arg in resume preserved-session 'label="un chemin & des espaces"'; do
    grep -qxF -- "$arg" "$d/harness/logs/.fake-argv" || x="$x argument-perdu"
  done
  grep -q 'writable_roots' "$d/harness/logs/.fake-argv" || x="$x racines-perdues"
  grep -q 'test_server' "$d/harness/logs/.fake-argv" || x="$x mcp-perdu"
  [ -z "$x" ] && ok "arguments-reprise-codex (SID et configurations conservés)" || ko "arguments-reprise-codex :$x"

  for action in pause stop-now; do
    d="$(setup "controle-$action")"
    printf '#!/usr/bin/env bash\ncase "$1" in auth|login|exec) if [ "${2:-}" = --help ] || [ "${2:-}" = status ]; then exec ./harness/fake-agent.sh "$@"; fi ;; esac\nprintf started > harness/logs/agent-started\nsleep 4\nexec ./harness/fake-agent.sh "$@"\n' > "$d/harness/slow.sh"
    chmod +x "$d/harness/slow.sh"
    ( cd "$d" && git add -A && git commit -qm 'banc : agent lent' ) >/dev/null 2>&1
    ( cd "$d" && exec env AGENT_BIN=./harness/slow.sh PROVIDER_PREFLIGHT=off COMMIT_MODE=harness \
        FAKE_SCENARIOS=parent-ready MAX_TURNS=3 bash harness/loop.sh > "$d.out" 2>&1 ) &
    controller=$!
    i=0; while [ ! -f "$d/harness/logs/agent-started" ] && kill -0 "$controller" 2>/dev/null && [ "$i" -lt 60 ]; do sleep 1; i=$((i+1)); done
    ( cd "$d" && bash harness/loop.sh "--$action" > "$d.control" 2>&1 )
    wait "$controller"; got=$?
    if [ "$action" = pause ]; then
      if [ "$got" -eq 0 ] && grep -q 'commit parent vérifié' "$d.out" && grep -q 'pause :' "$d.out" \
         && [ ! -d "$d/harness/.lock" ]; then ok "pause-transactionnelle (travail vérifié et commité)"
      else ko "pause-transactionnelle code=$got"; tail -5 "$d.out"; fi
    else
      [ "$got" -eq 130 ] && [ ! -d "$d/harness/.lock" ] \
        && ok "stop-now (enfant interrompu, verrou rendu)" || ko "stop-now code=$got"
    fi
  done
fi
