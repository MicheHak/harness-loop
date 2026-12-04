#!/usr/bin/env bash
# ╔══════════════════════════════════════════════════════════════════════════╗
# ║  LES DEUX RÈGLES ABSOLUES DU HARNESS — elles priment sur tout le reste.   ║
# ║  1. GÉNÉRICITÉ : rien ici ne nomme un projet hôte, ses outils, ses        ║
# ║     chemins. 2. PORTABILITÉ : Windows (Git Bash), macOS (bash 3.2, BSD),  ║
# ║     Linux (GNU). `./harness/lint.sh` les vérifie, le banc les éprouve.    ║
# ║  Après TOUTE modification de ce fichier : ./harness/selftest.sh           ║
# ╚══════════════════════════════════════════════════════════════════════════╝
#
# parallel.sh — le CHEF DE CHANTIER : il fait avancer une campagne en menant
# plusieurs tâches DE FRONT, sans rien retirer aux garanties de loop.sh.
#
# Le principe (issue #27) : le parallélisme vit dans la topologie git, pas dans
# le moteur. Chaque tâche part dans son propre `git worktree`, sur sa propre
# branche, avec une campagne RÉDUITE À UNE TÂCHE — et c'est un loop.sh normal
# qui y tourne (examen, sauvetage, quota, arrêt propre : tout est réutilisé).
# Une campagne à une tâche se termine d'elle-même : COMPLETE vérifié, code 0.
#
# L'INTÉGRATION, elle, reste STRICTEMENT SÉQUENTIELLE : un merge à la fois,
# la suite complète rejouée avant chaque commit. C'est ce qui préserve la
# garantie centrale du moteur — « un seul acteur a modifié le dépôt entre deux
# mesures » (attribution des tests, 2.5.1) — que trois agents dans le même
# arbre détruiraient.
#
# Jamais de résolution de conflit automatique : un merge en conflit ou une
# suite rouge après merge ⇒ le merge est ABANDONNÉ et la tâche est REFAITE sur
# la base à jour (replay), le diff du premier essai fourni en indice. Les tests
# arbitrent, personne ne devine.
#
# Quelles tâches partent ensemble ? Celles que le TODO déclare : un marqueur
# `[P]` sur la ligne de la case (posé au moment du planning — c'est celui qui
# découpe le travail qui sait ce qui est indépendant). Un groupe CONTIGU de
# cases `[P]` = un lot dont les membres peuvent voler en même temps. Une case
# sans `[P]` attend l'intégration de tout ce qui la précède (lot de 1).
#
# Usage :
#   ./harness/parallel.sh N            # N ouvriers au plus (plafonné PARALLEL_MAX)
#   ./harness/parallel.sh N --check    # préflight seul, aucun agent lancé
#   ./harness/parallel.sh --status | --stop | --clean | --help
#
# Réglages (project.sh ou environnement) :
#   PARALLEL_MAX=4        plafond de sécurité machine sur N
#   WORKER_MAX_TURNS=12   tours au plus par ouvrier (une tâche + son examen)
#   PAR_REPLAY_MAX=1      rejeux d'une tâche avant l'arrêt en échec définitif
#   PAR_POLL=5            secondes entre deux inspections des ouvriers
#
# Codes de sortie :
#   0   campagne finie (COMPLETE vérifié), ou rien à faire
#   1   usage, préflight ou configuration
#   12  la branche d'intégration a changé sous le chef
#   17  marqueur d'examen bloquant hérité (cf. loop.sh)
#   18  arrêt de processus non confirmé hérité (cf. loop.sh)
#   20  une tâche échoue encore après rejeu — chantier conservé pour inspection
#  130  arrêt demandé (--stop, Ctrl-C) : les ouvriers finissent leur tour,
#       rien n'est intégré de plus, l'état reprend au prochain lancement
#
# Le quota est multiplié par le nombre d'ouvriers, et la suite de tests du
# projet doit supporter plusieurs exécutions SIMULTANÉES (une par worktree,
# plus l'intégration) : un port fixe, une base partagée, un STOP_APP qui tue
# large — et les vérifications se marchent dessus. À déclarer dans project.sh.

set -uo pipefail

case "${1:-}" in
  --help|-h)
    sed -n '/^# Usage :/,/^#  130/p' "$0" | sed 's/^# \{0,1\}//'
    exit 0 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
H="$(basename "$HERE")"
cd "$HERE/.." || exit 1

[ -f "$H/loop.sh" ] || { echo "❌ $H/loop.sh absent : copie incomplète du harness" >&2; exit 1; }
if [ ! -f "$H/project.sh" ]; then
  echo "❌ $H/project.sh manquant — lancer d'abord « ./$H/init.sh »" >&2; exit 1
fi
if ! bash -n "$H/project.sh" 2>/dev/null; then
  echo "❌ $H/project.sh a une erreur de syntaxe — la corriger avant tout lancement" >&2
  bash -n "$H/project.sh" 2>&1 | sed 's/^/   /' >&2
  exit 1
fi
# shellcheck disable=SC1090
. "$H/project.sh" || { echo "❌ $H/project.sh a échoué au chargement" >&2; exit 1; }

# Les marqueurs BLOQUANTS de loop.sh valent aussi pour le chef : intégrer ou
# lancer des ouvriers par-dessus serait exactement ce qu'ils interdisent.
if [ -f "$H/logs/review-integrity.block" ]; then
  echo "❌ examen ayant modifié Git : inspecter $H/logs/review-integrity.block (cf. loop.sh)" >&2; exit 17
fi
if [ -f "$H/logs/stop-unconfirmed" ]; then
  echo "❌ arrêt de processus non confirmé : « ./$H/loop.sh --confirm-stopped » d'abord" >&2; exit 18
fi

: "${PROJECT_NAME:=$(basename "$PWD")}"
: "${COMMIT_PREFIX:=harness}"
: "${STOP_APP:=true}"
: "${TEST_CMD:=}"
: "${COLLECT_CMD:=}"
: "${COLLECT_PATTERN:=.}"
: "${PROTECTED_FILES:=}"
PARALLEL_MAX="${PARALLEL_MAX:-4}"
WORKER_MAX_TURNS="${WORKER_MAX_TURNS:-12}"
PAR_REPLAY_MAX="${PAR_REPLAY_MAX:-1}"
PAR_POLL="${PAR_POLL:-5}"
VERIFY_RETRIES="${VERIFY_RETRIES:-1}"
TURN_TIMEOUT="${TURN_TIMEOUT:-1800}"
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-1800}"
PREFLIGHT_TIMEOUT="${PREFLIGHT_TIMEOUT:-30}"
STOP_TIMEOUT="${STOP_TIMEOUT:-10}"

# ── Les primitives durcies viennent de loop.sh, JAMAIS recopiées ────────────
# Même technique que le banc (regression-tests.sh) : la tranche est découpée à
# ses marqueurs. Une copie divergerait en silence ; une tranche qui ne se
# découpe plus casse ici BRUYAMMENT, et le banc le voit.
TIMEOUT_CMD=()
if command -v timeout >/dev/null 2>&1; then TIMEOUT_CMD=(timeout "$TURN_TIMEOUT")
elif command -v gtimeout >/dev/null 2>&1; then TIMEOUT_CMD=(gtimeout "$TURN_TIMEOUT")
fi
eval "$(sed -n '/^stop_bounded()/,/^agent_run()/p' "$H/loop.sh" | sed '$d')"
eval "$(sed -n '/^bounded_run()/,/^) 3</p' "$H/loop.sh")"
eval "$(sed -n '/^verify_script()/,/^}/p' "$H/loop.sh")"
eval "$(sed -n '/^test_count()/,/^}/p' "$H/loop.sh")"
eval "$(sed -n '/^dirty()/,/^}/p' "$H/loop.sh")"
eval "$(sed -n '/^tests_declarations()/,/^}/p' "$H/loop.sh")"
for fn in stop_agent_tree bounded_run verify_script test_count dirty tests_declarations; do
  [ "$(type -t "$fn")" = function ] || {
    echo "❌ extraction de « $fn » depuis $H/loop.sh impossible (moteur modifié ?) — rejouer ./$H/lint.sh" >&2
    exit 1
  }
done

PDIR="$PWD/$H/logs/parallel"
say() {
  printf '%s\n' "$*"
  [ -d "$PDIR" ] && printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$PDIR/parallel.log" 2>/dev/null
  return 0
}
die() { say "❌ $1"; exit "${2:-1}"; }
head_sha()   { git rev-parse HEAD 2>/dev/null || echo none; }
cur_branch() { git symbolic-ref -q --short HEAD 2>/dev/null || echo "(détaché)"; }
stop_wanted() { [ -f "$PDIR/stop" ] || [ -f "$H/.lock/stop" ]; }

# ── Le TODO : cases, marqueur [P], groupe éligible ──────────────────────────
# Même regex d'identifiant que todo_ids (loop.sh), écrite EN DUR dans chaque
# programme awk : passée par -v, awk interprète les antislashs de la valeur
# (comportement non défini — gawk avertit, d'autres divergent, et le motif
# change de sens en silence). Pas d'intervalle {n,m} : awk BSD < 2019 et
# mawk < 2020 le prennent à la lettre.

# Les identifiants ÉLIGIBLES à l'envoi, dans l'ordre du TODO : la première case
# non cochée toujours ; et si elle porte [P], toutes les non cochées du groupe
# CONTIGU de cases [P] qui la contient (une case sans [P] ferme le groupe —
# l'ordre du TODO est contractuel, il encode les dépendances).
eligible_ids() {
  awk '
    /^[[:space:]]*-[[:space:]]*\[[ xX]\]/ {
      if (!match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/)) next
      n++; ids[n] = substr($0, RSTART+1, RLENGTH-2)
      dn[n] = ($0 ~ /^[[:space:]]*-[[:space:]]*\[[xX]\]/) ? 1 : 0
      pf[n] = ($0 ~ /\[P\]/) ? 1 : 0
    }
    END {
      f = 0; for (i = 1; i <= n; i++) if (!dn[i]) { f = i; break }
      if (!f) exit
      print ids[f]
      if (!pf[f]) exit
      s = f; while (s > 1 && pf[s-1]) s--
      for (i = s; i <= n && pf[i]; i++) if (!dn[i] && i != f) print ids[i]
    }' "$H/TODO.md"
}
todo_line_for() {   # $1 = id → la ligne complète de sa case non cochée
  awk -v id="$1" '
    /^[[:space:]]*-[[:space:]]*\[ \]/ {
      if (match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/) && substr($0, RSTART+1, RLENGTH-2) == id) { print; exit }
    }' "$H/TODO.md"
}
tick_task() {   # $1 = id — coche SA case, telle quelle, dans NOTRE TODO.md
  awk -v id="$1" 'BEGIN{d=0}
    { if (!d && $0 ~ /^[[:space:]]*-[[:space:]]*\[ \]/ &&
          match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/) && substr($0, RSTART+1, RLENGTH-2) == id) { sub(/\[ \]/, "[x]"); d=1 }
      print }' "$H/TODO.md" > "$H/TODO.md.par" && mv "$H/TODO.md.par" "$H/TODO.md"
}
todo_count() { grep -cE '^[[:space:]]*-[[:space:]]*\[[ xX]\]' "$H/TODO.md" || true; }
todo_done()  { grep -cE '^[[:space:]]*-[[:space:]]*\[[xX]\]' "$H/TODO.md" || true; }

# ── L'état d'une tâche : un fichier clé=valeur par tâche ────────────────────
# Des FICHIERS et non des tableaux : bash 3.2 n'a pas d'associatif, et surtout
# l'état survit à un arrêt — c'est lui qui rend le chantier REPRENABLE.
trec_path() { printf '%s/tasks/%s\n' "$PDIR" "$1"; }
trec_get()  { sed -n "s/^$2=//p" "$(trec_path "$1")" 2>/dev/null | head -1; }
trec_set()  {   # $1 = id, $2 = clé, $3 = valeur — remplace ou ajoute
  local p tmp; p="$(trec_path "$1")"; tmp="$p.tmp"
  { [ -f "$p" ] && grep -v "^$2=" "$p"; printf '%s=%s\n' "$2" "$3"; } > "$tmp" && mv "$tmp" "$p"
}
running_ids() { local p id; for p in "$PDIR"/tasks/*; do
                  [ -f "$p" ] || continue; id="$(basename "$p")"
                  [ "$(trec_get "$id" status)" = running ] && printf '%s\n' "$id"
                done; return 0; }
running_count() { running_ids | grep -c . || true; }

# ── Vérification d'intégration : le miroir de tests_pass (loop.sh) ──────────
# Même contrat : crochets du projet d'abord (STOP_APP, project_preverify), le
# shell de la suite ATTESTE lui-même sa fin (issue #25, via verify_script
# extrait), journal conservé, un rouge se rejoue une fois avant de compter.
par_verify() {   # $1 = étiquette
  bounded_run "$PREFLIGHT_TIMEOUT" bash -c "${STOP_APP:-true}" >/dev/null 2>&1
  if [ "$(type -t project_preverify)" = function ]; then
    bounded_run "$VERIFY_TIMEOUT" project_preverify >/dev/null 2>&1
  fi
  local attest rc got
  attest="$PDIR/verify-attest.$$"
  rm -f "$attest"
  {
    printf '\n═══ %s · %s ═══\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${1:-intégration}"
    export HARNESS_VERIFY_ATTEST="$attest"
    bounded_run "$VERIFY_TIMEOUT" bash -c "$(verify_script "$TEST_CMD")"
  } >> "$PDIR/verify.log" 2>&1
  rc=$?
  got="$(head -1 "$attest" 2>/dev/null | tr -d '\r\n ')"
  rm -f "$attest"
  # Un arrêt NON CONFIRMÉ pendant la vérification (chien de garde refusé) :
  # des processus écrivent peut-être encore — on gèle tout, comme loop.sh.
  if [ -f "$H/logs/stop-unconfirmed" ]; then
    say "❌ arrêt de processus non confirmé pendant « $1 » — inspecter $H/logs/stop-unconfirmed ; si un merge est en cours : git merge --abort après inspection, puis ./$H/loop.sh --confirm-stopped"
    exit 18
  fi
  [ "$rc" -eq 0 ] || return "$rc"
  if [ "$got" != 0 ]; then
    say "⚠ vérification rendue 0 SANS attestation de fin ($1) — vert refusé (cf. loop.sh)"
    return 1
  fi
  return 0
}
# Même validation et même annonce du coût que verify_suite (loop.sh, #30) : sans
# elles, `1+1` faisait 0 rejeu sans le dire et `08` était refusé (issue #34). Pas
# de note VERIFY : le chef n'écrit pas dans turns.tsv, son journal est parallel.log.
par_suite() {   # $1 = contexte — rejeu d'un rouge, comme verify_suite
  local n="$VERIFY_RETRIES" i=1 t0
  case "$n" in ''|*[!0-9]*|????*) say "⚠ VERIFY_RETRIES=« $n » n'est pas un entier de 0 à 999 : aucun rejeu"; n=0 ;; esac
  n=$((10#$n))
  say "… vérification ($1) — rejeu(x) intégral(aux) si rouge : $n"
  while :; do
    t0="$(date +%s)"
    if par_verify "$1 · run $i"; then
      [ "$i" -gt 1 ] && say "⚠ FLAKE : suite rouge au run $((i-1)), verte au run $i ($1) — santé de la suite à surveiller"
      return 0
    fi
    [ "$i" -gt "$n" ] && break
    say "⚠ suite rouge (run $i, $(( $(date +%s) - t0 )) s) — rejeux restants : $((n - i + 1)), rejeu $i/$n lancé : un flake ne survit pas à deux runs"
    [ "$i" -eq 1 ] && say "   suite longue ou échec reproductible ? VERIFY_RETRIES=0 (project.sh) évite ce rejeu intégral — journal : $PDIR/verify.log"
    i=$((i + 1))
  done
  say "   sortie de la suite (run $i rouge en $(( $(date +%s) - t0 )) s, aucun rejeu restant) : $PDIR/verify.log"
  return 1
}

# ── Sous-commandes sans verrou ──────────────────────────────────────────────
case "${1:-}" in
  --status)
    echo "chantier parallèle — $PROJECT_NAME ($(cur_branch))"
    if [ -d "$PDIR/tasks" ]; then
      for p in "$PDIR"/tasks/*; do
        [ -f "$p" ] || continue
        id="$(basename "$p")"
        printf '  [%s] %s' "$id" "$(trec_get "$id" status)"
        [ -n "$(trec_get "$id" replays)" ] && [ "$(trec_get "$id" replays)" != 0 ] \
          && printf ' (rejoué %s fois)' "$(trec_get "$id" replays)"
        printf '\n'
      done
    else
      echo "  aucun chantier en cours"
    fi
    echo "  cases : $(todo_done)/$(todo_count) cochée(s) · éligibles maintenant : $(eligible_ids | tr '\n' ' ')"
    exit 0 ;;
  --stop)
    [ -d "$H/.lock" ] || die "aucun chef en cours (pas de $H/.lock)"
    mkdir -p "$PDIR" 2>/dev/null; touch "$PDIR/stop"
    touch "$H/.lock/stop" 2>/dev/null
    echo "✔ arrêt demandé : les ouvriers finissent leur tour, rien de plus ne sera intégré"
    exit 0 ;;
  --clean)
    [ -d "$H/.lock" ] && die "un chef ou une boucle tourne ($H/.lock présent) — l'arrêter d'abord"
    if [ -d "$PDIR/tasks" ]; then
      for p in "$PDIR"/tasks/*; do
        [ -f "$p" ] || continue
        id="$(basename "$p")"; wt="$(trec_get "$id" wt)"; br="$(trec_get "$id" branch)"
        pid="$(trec_get "$id" pid)"
        [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && die "l'ouvrier de [$id] (pid $pid) vit encore — l'arrêter avant --clean"
        [ -n "$wt" ] && [ -f "$wt/$H/logs/stop-unconfirmed" ] \
          && die "le chantier de [$id] porte un arrêt NON CONFIRMÉ ($wt/$H/logs/stop-unconfirmed) : vérifier que ses PID sont éteints, retirer le marqueur, puis --clean"
        [ -n "$wt" ] && [ -d "$wt" ] && git worktree remove --force "$wt" >/dev/null 2>&1
        [ -n "$br" ] && git branch -D "$br" >/dev/null 2>&1
        rm -f "$p"
      done
    fi
    git worktree prune >/dev/null 2>&1
    rm -f "$PDIR"/replay-*.diff "$PDIR/stop" 2>/dev/null
    echo "✔ chantiers parallèles nettoyés (worktrees, branches, état)"
    exit 0 ;;
esac

# ── Lancement : N obligatoire, préflight, verrou ────────────────────────────
N="${1:-}"
CHECK_ONLY=0; [ "${2:-}" = --check ] && CHECK_ONLY=1
case "$N" in
  ''|*[!0-9]*) die "usage : ./$H/parallel.sh N [--check] | --status | --stop | --clean (N = nombre d'ouvriers)" ;;
esac
[ "$N" -ge 1 ] || die "N doit valoir au moins 1"
if [ "$N" -gt "$PARALLEL_MAX" ]; then
  say "⚠ N=$N plafonné à PARALLEL_MAX=$PARALLEL_MAX (relevable dans project.sh)"
  N="$PARALLEL_MAX"
fi

[ -n "$TEST_CMD" ] || die "TEST_CMD vide dans $H/project.sh : sans suite, rien ne peut être vérifié"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "pas un dépôt git"
git worktree list >/dev/null 2>&1 || die "« git worktree » indisponible (git trop ancien ?)"
BRANCH0="$(cur_branch)"
[ "$BRANCH0" != "(détaché)" ] || die "HEAD détaché : l'intégration exige une branche"
git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && die "un merge est en cours (MERGE_HEAD) — le finir ou l'abandonner d'abord"
dirty && die "l'arbre de travail est sale — commiter ou remiser avant de lancer le chantier"
ROOT_BASE="$(basename "$PWD")"
PARENT_DIR="$(cd .. && pwd)"

# Une case sans identifiant serait INVISIBLE pour l'ordonnanceur : la barrière
# qu'elle pose dans l'ordre contractuel disparaîtrait en silence. On refuse le
# TODO, on ne le raccourcit pas.
no_id="$(awk '/^[[:space:]]*-[[:space:]]*\[ \]/ { if (!match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/)) c++ } END { print c+0 }' "$H/TODO.md")"
[ "$no_id" -eq 0 ] || die "$no_id case(s) non cochée(s) SANS identifiant [Tn] dans $H/TODO.md — le chef ordonnance par identifiant, chaque case doit en porter un"

# Le sceau de l'objectif gelé (posé par loop.sh) vaut aussi pour le chef : un
# fichier gelé modifié ENTRE deux sessions ne doit pas passer parce que c'est
# parallel.sh qui a ouvert la porte.
if command -v sha256sum >/dev/null 2>&1; then sha256() { sha256sum "$@"; }
elif command -v shasum >/dev/null 2>&1; then sha256() { shasum -a 256 "$@"; }
else sha256() { echo "sha256-indisponible"; }
fi
if [ -n "$PROTECTED_FILES" ] && [ -s "$H/logs/gel.sha" ]; then
  # shellcheck disable=SC2086 — découpage sur les espaces voulu (cf. loop.sh)
  PROT_NOW="$(sha256 $PROTECTED_FILES 2>/dev/null | sha256 | cut -d' ' -f1)"
  PROT_OLD="$(sed -n 's/^sha=//p' "$H/logs/gel.sha" | head -1 | tr -d '\r')"
  if [ -n "$PROT_OLD" ] && [ "$PROT_NOW" != "$PROT_OLD" ]; then
    die "objectif GELÉ modifié entre deux sessions ($PROTECTED_FILES) — restaurer, ou re-sceller en conscience : rm $H/logs/gel.sha (cf. loop.sh)" 2
  fi
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  echo "✔ préflight parallel : branche « $BRANCH0 », arbre propre, git worktree ok"
  echo "  éligibles maintenant : $(eligible_ids | tr '\n' ' ')"
  echo "  (le préflight COMPLET de chaque ouvrier est joué par son loop.sh)"
  exit 0
fi

# Le MÊME verrou que la boucle : un seul acteur par dossier de travail, que ce
# soit un loop.sh ou un chef. Les ouvriers, eux, verrouillent leur worktree.
mkdir "$H/.lock" 2>/dev/null || die "boucle ou chef déjà en cours ($H/.lock présent) — « ./$H/loop.sh --stop », ou lever un verrou orphelin : rm -r $H/.lock"
printf '*\n' > "$H/.lock/.gitignore"
{
  printf 'pid=%s\nmode=parallel\n' "$$"
  printf 'depuis=%s\nbranche=%s\nrepertoire=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$BRANCH0" "$PWD"
} > "$H/.lock/info"
mkdir -p "$PDIR/tasks"
printf '*\n' > "$H/logs/.gitignore" 2>/dev/null
rm -f "$PDIR/stop"

STOPPING=0
on_exit() { rm -rf "$H/.lock" 2>/dev/null; }
on_signal() {
  # Premier signal : arrêt PROPRE (les ouvriers finissent leur tour, l'état
  # reste reprenable). Second signal : on n'insiste pas, mais on ne laisse pas
  # d'ouvriers orphelins non plus.
  if [ "$STOPPING" -eq 0 ]; then STOPPING=1; touch "$PDIR/stop" 2>/dev/null
  else
    local id pid
    for id in $(running_ids); do
      pid="$(trec_get "$id" pid)"
      [ -n "$pid" ] && { stop_agent_tree "$pid" TERM \
        || printf '⚠ arrêt NON CONFIRMÉ de l ouvrier %s (pid %s) — vérifier ses processus à la main\n' "$id" "$pid" >&2; }
    done
    exit 130
  fi
}
trap on_exit EXIT
trap on_signal INT TERM

printf '\n═══ chantier parallèle · %s · %s ═══\n' "$PROJECT_NAME" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$PDIR/parallel.log"
say "▶ chef de chantier — $N ouvrier(s) au plus, branche « $BRANCH0 », $(todo_done)/$(todo_count) case(s) cochée(s)"

TODO_DECL="$(tests_declarations < "$H/TODO.md")"
tests_allowance_for() { [ -n "$1" ] && printf '%s\n' "$TODO_DECL" | awk -v id="$1" '$1 == id {print $2; exit}'; return 0; }

# ── Un ouvrier part : worktree + branche + campagne réduite + loop.sh ───────
launch_worker() {   # $1 = id, $2 = worktree, $3 = slug — lance loop.sh et enregistre
  # `launching` AVANT le fork : un chef tué entre les deux ne doit pas faire
  # croire à la reprise que « rien n'a tourné » (revue croisée, tour 2).
  trec_set "$1" status launching
  # L'ouvrier hérite de l'environnement (MODEL, AGENT_BIN, AUDIT…) ; seul le
  # plafond de tours est le sien. Sa sortie vit HORS de son dépôt : dedans,
  # elle salirait l'arbre à chaque tour (piège documenté au banc).
  (
    cd "$2" && env MAX_TURNS="$WORKER_MAX_TURNS" bash "./$H/loop.sh" \
      > "$PDIR/worker-$3.out" 2>&1
    printf '%s\n' "$?" > "$PDIR/worker-$3.rc"
  ) &
  trec_set "$1" pid "$!"
  trec_set "$1" status running
}
spawn_task() {   # $1 = id — chantier neuf, ou RELANCE d'un worktree interrompu
  local id="$1" slug wt br line replays note wl wlpid
  slug="$(printf '%s' "$id" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9.-')"
  [ -n "$slug" ] || { say "⚠ [$id] : identifiant intraduisible en nom de branche — ignoré"; return 1; }
  wt="$PARENT_DIR/$ROOT_BASE-par-$slug"
  br="par/$slug"

  # Un worktree encore debout avec sa branche : un arrêt (--stop, pause, Ctrl-C)
  # l'a laissé en plein chantier. On RELANCE loop.sh dedans — il sait reprendre
  # un chantier ouvert (sauvetage, case décochée), c'est son métier. Le budget
  # de rejeu n'est pas touché : s'arrêter n'est pas échouer.
  if [ "$(trec_get "$id" status)" = interrupted ] && [ -d "$wt" ] \
     && git rev-parse -q --verify "refs/heads/$br" >/dev/null 2>&1; then
    wl="$wt/$H/.lock"
    if [ -d "$wl" ]; then
      # Le PID du chef de boucle ET celui de son agent (.lock/agent) : un
      # propriétaire de verrou mort ne prouve pas la mort de ses descendants
      # (revue croisée, tour 2). Un des deux vit ⇒ on ne touche à rien.
      for wlpid in "$(sed -n 's/^pid=//p' "$wl/info" 2>/dev/null | head -1 | tr -d '\r')" \
                   "$(sed -n 's/^pid=//p' "$wl/agent" 2>/dev/null | head -1 | tr -d '\r')"; do
        if [ -n "$wlpid" ] && kill -0 "$wlpid" 2>/dev/null; then
          say "⚠ [$id] : un processus de l'ancien tour (pid $wlpid) vit encore — relance différée"
          return 1
        fi
      done
      rm -rf "$wl"   # verrou orphelin (et son éventuel .lock/stop) : levé par le chef
    fi
    launch_worker "$id" "$wt" "$slug"
    say "⇢ [$id] repart dans son worktree existant ($(basename "$wt"))"
    return 0
  fi

  [ -e "$wt" ] && die "le worktree $wt existe déjà — chantier interrompu ? « ./$H/parallel.sh --status », puis --clean s'il est mort" 1
  git rev-parse -q --verify "refs/heads/$br" >/dev/null 2>&1 \
    && die "la branche $br existe déjà — reste d'un chantier interrompu ? « ./$H/parallel.sh --clean »" 1
  line="$(todo_line_for "$id")"
  [ -n "$line" ] || { say "⚠ [$id] : case introuvable dans $H/TODO.md — ignorée"; return 1; }

  # L'enregistrement AVANT la création : si le chef meurt entre les deux, le
  # worktree n'est jamais orphelin — --clean le connaît déjà.
  replays="$(trec_get "$id" replays)"; : "${replays:=0}"
  trec_set "$id" status preparing
  trec_set "$id" wt "$wt"
  trec_set "$id" branch "$br"
  trec_set "$id" slug "$slug"
  trec_set "$id" replays "$replays"
  git worktree add -q -b "$br" "$wt" HEAD >/dev/null 2>&1 || die "git worktree add a échoué pour [$id] ($wt)" 1
  trec_set "$id" base "$(head_sha)"

  note=""
  mkdir -p "$wt/$H/logs"; printf '*\n' > "$wt/$H/logs/.gitignore"
  if [ "$replays" -gt 0 ] && [ -f "$PDIR/replay-$id.diff" ]; then
    cp "$PDIR/replay-$id.diff" "$wt/$H/logs/replay.diff"
    note=" (REPRISE : un premier essai, fait sur une base plus ancienne, a échoué à l'intégration — son diff est dans $H/logs/replay.diff, à titre d'INDICE ; la base a changé, adapte au lieu de rejouer aveuglément)"
  fi
  # La campagne réduite : UNE case, sans le marqueur [P] (l'ouvrier n'a pas de
  # lot), et la consigne de son périmètre. Commitée : un arbre sale au départ
  # déclencherait le sauvetage de loop.sh à tort.
  {
    printf '# TODO — chantier parallèle « %s » (campagne « %s », dispatch par parallel.sh)\n\n' "$id" "$PROJECT_NAME"
    printf '> Ce worktree ne porte QU'"'"'UNE tâche de la campagne. Fais-la, coche-la, écris\n'
    printf '> COMPLETE dans status.txt : l'"'"'intégration et le reste de la campagne\n'
    printf '> appartiennent au chef de chantier. Ne prends aucune autre initiative.\n\n'
    printf '%s%s\n' "$(printf '%s' "$line" | sed 's/\[P\]//')" "$note"
  } > "$wt/$H/TODO.md"
  echo IN_PROGRESS > "$wt/$H/status.txt"
  ( cd "$wt" && git add "$H/TODO.md" "$H/status.txt" >/dev/null 2>&1 \
      && git commit -q -m "$COMMIT_PREFIX: chantier [$id] — campagne réduite à une tâche" >/dev/null 2>&1 ) \
    || die "impossible de commiter la campagne réduite de [$id] dans $wt (hook ?)" 1

  launch_worker "$id" "$wt" "$slug"
  say "⇢ [$id] parti : worktree $(basename "$wt"), branche $br, base $(git rev-parse --short HEAD)"
  return 0
}

# ── Échec d'une tâche : rejouer une fois, puis s'arrêter en criant ──────────
task_failed() {   # $1 = id, $2 = motif ; le worktree/branche existent encore
  local id="$1" why="$2" wt br base replays
  wt="$(trec_get "$id" wt)"; br="$(trec_get "$id" branch)"; base="$(trec_get "$id" base)"
  replays="$(trec_get "$id" replays)"; : "${replays:=0}"
  if [ "$replays" -ge "$PAR_REPLAY_MAX" ]; then
    trec_set "$id" status failed
    say "✘ [$id] échoue encore après $replays rejeu(x) : $why"
    say "   chantier CONSERVÉ pour inspection : $wt (branche $br)"
    say "   après résolution : « ./$H/parallel.sh --clean », puis relancer"
    FATAL_TASK="$id"
    return 0
  fi
  # L'indice pour le rejeu : ce que l'ouvrier avait produit, campagne exclue.
  git diff "$base".."$br" -- . ":(exclude)$H" > "$PDIR/replay-$id.diff" 2>/dev/null
  git worktree remove --force "$wt" >/dev/null 2>&1
  git branch -D "$br" >/dev/null 2>&1
  trec_set "$id" status pending
  trec_set "$id" replays "$((replays + 1))"
  trec_set "$id" pid ""
  say "↻ [$id] retourne en file (rejeu $((replays + 1))/$PAR_REPLAY_MAX) : $why"
  return 0
}

# ── L'intégration : un merge, la suite complète, un commit — ou rien ────────
CAMPAIGN_FILES="TODO.md PROGRESS.md status.txt BUGS.md DECISIONS.md"
LAST_VERIFIED_SHA=""
# La suite jouée pendant un essai d'intégration peut CRÉER des fichiers non
# suivis (artefacts de build) ; merge --abort ne les connaît pas, et ils
# feraient mourir l'intégration suivante sur « arbre sale ». Purge CIBLÉE par
# différence de photographies — jamais un git clean large.
# core.quotepath=false : sans lui, git CITE les noms non-ASCII
# ("rapport-\303\251.txt") et le rm recevrait la citation littérale.
untracked_snap() { git -c core.quotepath=false ls-files --others --exclude-standard 2>/dev/null > "$PDIR/untracked.before"; }
untracked_purge() {
  git -c core.quotepath=false ls-files --others --exclude-standard 2>/dev/null | while IFS= read -r nf; do
    [ -n "$nf" ] || continue
    grep -qxF "$nf" "$PDIR/untracked.before" 2>/dev/null || rm -f "$nf"
  done
  rm -f "$PDIR/untracked.before"
}
rollback_merge() {
  # Un arrêt NON CONFIRMÉ (chien de garde refusé pendant la suite ou la
  # découverte) : on ne défait RIEN pendant que des processus écrivent
  # peut-être — tout gèle, merge compris, pour inspection (cf. loop.sh).
  if [ -f "$H/logs/stop-unconfirmed" ]; then
    say "❌ arrêt de processus non confirmé — merge CONSERVÉ pour inspection ($H/logs/stop-unconfirmed) ; après résolution : git merge --abort, puis ./$H/loop.sh --confirm-stopped"
    exit 18
  fi
  git merge --abort >/dev/null 2>&1 || git reset --hard -q HEAD >/dev/null 2>&1
  untracked_purge
}
integrate_task() {   # $1 = id — 0 intégré, 1 renvoyé en file/échec
  local id="$1" wt br base n allow conflicts c camp_only f add subject
  wt="$(trec_get "$id" wt)"; br="$(trec_get "$id" branch)"; base="$(trec_get "$id" base)"
  [ "$(cur_branch)" = "$BRANCH0" ] || die "la branche a changé sous le chef (« $BRANCH0 » → « $(cur_branch) ») — une autre session dans ce répertoire ?" 12
  dirty && die "l'arbre d'intégration est sale au moment de merger [$id] — quelqu'un d'autre écrit ici ?" 12
  say "⇣ intégration [$id] (branche $br)"
  untracked_snap

  if ! git merge --no-ff --no-commit "$br" >> "$PDIR/parallel.log" 2>&1; then
    conflicts="$(git diff --name-only --diff-filter=U 2>/dev/null)"
    # Des conflits SEULEMENT sur les fichiers de campagne ne condamnent pas la
    # tâche : c'est le chef qui tient la campagne, sa version l'emporte.
    camp_only=1
    for c in $conflicts; do
      case "$c" in
        "$H"/TODO.md|"$H"/PROGRESS.md|"$H"/status.txt|"$H"/BUGS.md|"$H"/DECISIONS.md) ;;
        *) camp_only=0 ;;
      esac
    done
    if [ "$camp_only" -eq 1 ] && [ -n "$conflicts" ]; then
      for c in $conflicts; do
        git checkout --ours -- "$c" 2>/dev/null && git add -- "$c" && continue
        rollback_merge
        task_failed "$id" "résolution du conflit de campagne impossible ($c)"
        return 1
      done
    else
      rollback_merge
      task_failed "$id" "conflit de merge hors campagne : $(printf '%s' "$conflicts" | tr '\n' ' ')"
      return 1
    fi
  fi

  # La campagne de l'ouvrier (TODO réduit, status COMPLETE…) ne voyage pas :
  # NOS fichiers, toujours — le chef coche et journalise lui-même plus bas.
  for f in $CAMPAIGN_FILES; do
    if git cat-file -e "HEAD:$H/$f" 2>/dev/null; then
      git checkout -q HEAD -- "$H/$f" 2>/dev/null || {
        rollback_merge; task_failed "$id" "restauration de $H/$f impossible"; return 1; }
    else
      git rm -q --cached -- "$H/$f" >/dev/null 2>&1; rm -f "$H/$f"
    fi
  done
  # Les fichiers GELÉS ne bougent pas, même par merge.
  for f in $PROTECTED_FILES; do
    if ! git diff --cached --quiet HEAD -- "$f" 2>/dev/null; then
      rollback_merge
      task_failed "$id" "l'ouvrier a modifié un fichier gelé ($f)"
      return 1
    fi
  done

  if ! par_suite "intégration [$id]"; then
    rollback_merge
    task_failed "$id" "suite ROUGE après merge sur la base à jour"
    return 1
  fi
  if [ -n "$COLLECT_CMD" ]; then
    n="$(test_count)" || {
      rollback_merge
      task_failed "$id" "découverte des tests cassée après merge"
      return 1
    }
    allow="$(tests_allowance_for "$id")"; : "${allow:=0}"
    if [ "$n" -lt "$((TESTS_CUR - allow))" ]; then
      rollback_merge
      task_failed "$id" "le compte de tests baisse ($TESTS_CUR → $n) sans déclaration [tests:-N] suffisante"
      return 1
    fi
  fi

  # La purge des artefacts de la suite AVANT le `git add -A` : après, ils
  # partiraient DANS le commit de merge (relevé par la revue croisée).
  untracked_purge
  # La récolte : ce que l'ouvrier a AJOUTÉ aux journaux de campagne rejoint les
  # nôtres (lignes ajoutées seulement — les journaux sont append-only).
  for f in PROGRESS.md BUGS.md DECISIONS.md; do
    add="$(git diff "$base".."$br" -- "$H/$f" 2>/dev/null | sed -n '/^+++/d; s/^+//p')"
    [ -n "$add" ] && printf '%s\n' "$add" >> "$H/$f"
  done
  tick_task "$id"
  # Pas d'apostrophe dans un ${var:-…} entre guillemets : piège documenté en
  # tête de loop.sh (le parseur y ouvre une citation), payé ici aussi.
  subject="$(git log -1 --format=%s "$br" -- 2>/dev/null | head -1)"
  [ -n "$subject" ] || subject="travail de la branche"
  git add -A >/dev/null 2>&1
  if ! git commit -q -m "$COMMIT_PREFIX: intègre [$id] — suite verte$( [ -n "$COLLECT_CMD" ] && printf ', %s test(s)' "$n" ) ($subject)" >/dev/null 2>&1; then
    die "le commit d'intégration de [$id] a été refusé (hook ? config git ?) — chantier conservé : $wt" 12
  fi
  # Le commit d'abord, le ménage ensuite : interrompu ICI, l'état se reconnaît
  # à la reprise (la branche est déjà un ancêtre de HEAD).
  if [ -n "$COLLECT_CMD" ]; then
    TESTS_CUR="$n"; printf '%s\n' "$n" > "$H/logs/tests.count"
  fi
  LAST_VERIFIED_SHA="$(head_sha)"
  trec_set "$id" status integrated
  trec_set "$id" pid ""
  git worktree remove --force "$wt" >/dev/null 2>&1 || say "⚠ worktree $wt non supprimé (fichier verrouillé ?) — « ./$H/parallel.sh --clean » plus tard"
  git branch -D "$br" >/dev/null 2>&1
  rm -f "$PDIR/replay-$id.diff"
  say "✔ [$id] intégré : $(git log -1 --oneline)"
  return 0
}
# La branche d'un ouvrier DÉJÀ ancêtre de HEAD : le merge a été commité, seul
# le ménage manquait (chef interrompu entre les deux). On finit le ménage, on
# ne rejoue rien.
finalize_merged() {   # $1 = id
  local wt br
  wt="$(trec_get "$1" wt)"; br="$(trec_get "$1" branch)"
  say "✔ [$1] était déjà intégré (merge commité avant l'interruption) — ménage"
  trec_set "$1" status integrated
  trec_set "$1" pid ""
  [ -n "$wt" ] && [ -d "$wt" ] && git worktree remove --force "$wt" >/dev/null 2>&1
  [ -n "$br" ] && git branch -D "$br" >/dev/null 2>&1
  rm -f "$PDIR/replay-$1.diff" "$PDIR/worker-$(trec_get "$1" slug).rc"
}

# ── Reprise d'un chantier interrompu : l'état est sur disque ────────────────
FATAL_TASK=""
for p in "$PDIR"/tasks/*; do
  [ -f "$p" ] || continue
  id="$(basename "$p")"
  st="$(trec_get "$id" status)"
  case "$st" in
    running|stopped|interrupted)
      pid="$(trec_get "$id" pid)"
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        die "un ouvrier de [$id] (pid $pid) tourne encore — chef précédent mal arrêté ? attendre ou l'arrêter" 1
      fi
      # Merge déjà commité avant l'interruption ? Sa branche est un ancêtre de
      # HEAD — on finit le ménage, on ne rejoue surtout pas la tâche.
      br="$(trec_get "$id" branch)"
      if [ -n "$br" ] && git rev-parse -q --verify "refs/heads/$br" >/dev/null 2>&1 \
         && git merge-base --is-ancestor "$br" HEAD 2>/dev/null; then
        finalize_merged "$id"
        continue
      fi
      # Chef parti, ouvrier fini : son rc dira son sort au premier tour de
      # boucle. Sans rc (arrêt brutal), le worktree est RELANCÉ tel quel —
      # loop.sh sait reprendre un chantier ouvert, c'est son métier.
      if [ -f "$PDIR/worker-$(trec_get "$id" slug).rc" ]; then
        trec_set "$id" status running
      else
        say "↻ [$id] : ouvrier disparu sans code de sortie (arrêt brutal ?) — son worktree sera relancé"
        [ -d "$(trec_get "$id" wt)/$H/.lock" ] \
          && say "  ⚠ son verrou est resté : vérifier qu'aucun processus du tour coupé n'écrit encore ($(trec_get "$id" wt))"
        trec_set "$id" status interrupted
        trec_set "$id" pid ""
      fi ;;
    preparing|launching)
      # Chef mort pendant la préparation ou le lancement. « Rien n'a tourné »
      # ne se DÉCRÈTE pas : un loop.sh a pu partir sans que le chef ait noté
      # son PID. Preuve d'activité = son verrou ou un rc ; dans le doute, un
      # délai de grâce, puis on retraite comme un arrêt brutal — jamais une
      # suppression sous un ouvrier vivant (revue croisée, tour 2).
      wt="$(trec_get "$id" wt)"; br="$(trec_get "$id" branch)"
      if [ -f "$PDIR/worker-$(trec_get "$id" slug).rc" ]; then
        trec_set "$id" status running
      elif [ -n "$wt" ] && [ -d "$wt/$H/.lock" ]; then
        say "↻ [$id] : lancement interrompu, un loop.sh avait démarré — worktree conservé, relance"
        trec_set "$id" status interrupted; trec_set "$id" pid ""
      elif [ "$st" = launching ] && [ -n "$wt" ] && [ -d "$wt" ]; then
        sleep 5   # le loop.sh a peut-être à peine démarré : son verrou apparaît vite
        if [ -d "$wt/$H/.lock" ] || [ -f "$PDIR/worker-$(trec_get "$id" slug).rc" ]; then
          trec_set "$id" status interrupted; trec_set "$id" pid ""
        else
          git worktree remove --force "$wt" >/dev/null 2>&1 || say "⚠ worktree $wt non supprimé — --clean plus tard"
          [ -n "$br" ] && git branch -D "$br" >/dev/null 2>&1
          trec_set "$id" status pending
          say "↻ [$id] : lancement interrompu avant tout tour — la tâche repart de zéro"
        fi
      else
        [ -n "$wt" ] && [ -d "$wt" ] && { git worktree remove --force "$wt" >/dev/null 2>&1 || say "⚠ worktree $wt non supprimé — --clean plus tard"; }
        [ -n "$br" ] && git branch -D "$br" >/dev/null 2>&1
        trec_set "$id" status pending
        say "↻ [$id] : préparation interrompue — la tâche repart de zéro"
      fi ;;
    failed)
      die "la tâche [$id] est en ÉCHEC d'un chantier précédent — inspecter, puis « ./$H/parallel.sh --clean »" 1 ;;
  esac
done
[ -n "$FATAL_TASK" ] && die "tâche [$FATAL_TASK] en échec après rejeu — voir $PDIR/parallel.log" 20

# Le plancher du compte de tests : MESURÉ maintenant, jamais seulement relu —
# un fichier ancien attribuerait à la première tâche intégrée une baisse
# antérieure à son travail. Mesuré APRÈS la reprise : un merge reconnu par
# finalize_merged a pu porter une baisse déclarée [tests:-N] dont le
# tests.count n'avait pas encore été écrit (revue croisée, tour 2).
TESTS_CUR=0
if [ -n "$COLLECT_CMD" ]; then
  TESTS_CUR="$(test_count)" || die "COLLECT_CMD échoue : la découverte des tests est cassée"
  case "$TESTS_CUR" in ''|*[!0-9]*) TESTS_CUR=0 ;; esac
  if [ -s "$H/logs/tests.count" ]; then
    tests_prev="$(head -1 "$H/logs/tests.count" | tr -d '\r\n\t ')"
    case "$tests_prev" in
      ''|*[!0-9]*) ;;
      *) [ "$TESTS_CUR" -lt "$tests_prev" ] && die "le compte de tests a BAISSÉ depuis la dernière session vérifiée ($tests_prev → $TESTS_CUR). Voulu ? l'accepter : « echo $TESTS_CUR > $H/logs/tests.count », puis relancer" 3 ;;
    esac
  fi
fi

# Le sceau de l'objectif gelé : s'il n'existe pas encore (campagne menée
# uniquement par parallel.sh, sans « loop.sh --check »), le chef le POSE —
# sinon les fichiers gelés ne seraient jamais gardés entre deux sessions.
if [ -n "$PROTECTED_FILES" ] && [ ! -s "$H/logs/gel.sha" ]; then
  # shellcheck disable=SC2086 — découpage sur les espaces voulu
  PROT_NOW="$(sha256 $PROTECTED_FILES 2>/dev/null | sha256 | cut -d' ' -f1)"
  printf 'sha=%s\ncampagne=%s\nfichiers=%s\ndepuis=%s\n' "$PROT_NOW" "$PROJECT_NAME" "$PROTECTED_FILES" "$(date '+%Y-%m-%d %H:%M:%S')" > "$H/logs/gel.sha"
  say "ℹ objectif gelé scellé par le chef ($PROTECTED_FILES)"
fi

# ── La boucle du chef : arrêt, moisson, intégration, dispatch ───────────────
while :; do
  # 0. L'arrêt d'abord : demandé, il prime sur tout — même sur une intégration
  #    prête. Ce qui est fini garde son rc et se jouera à la reprise.
  if [ -f "$PDIR/stop" ] || [ -f "$H/.lock/stop" ]; then
    say "⏸ arrêt demandé — les ouvriers finissent leur tour, rien n'est intégré"
    for id in $(running_ids); do
      wt="$(trec_get "$id" wt)"; pid="$(trec_get "$id" pid)"
      while [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; do
        # Le stop se redépose : au tout début d'un tour, le verrou de
        # l'ouvrier peut ne pas encore exister.
        [ -d "$wt/$H/.lock" ] && touch "$wt/$H/.lock/stop" 2>/dev/null
        sleep 2
      done
      trec_set "$id" status stopped
    done
    say "⏹ chantier arrêté proprement — état conservé, reprendre : ./$H/parallel.sh $N"
    exit 130
  fi

  # 1. Les ouvriers finis, dans l'ordre d'achèvement — un lot [P] n'a pas
  #    d'ordre interne, c'est sa définition. Un rc=0 ne suffit PAS : la seule
  #    fin heureuse d'une campagne à une tâche est un COMPLETE vérifié ET un
  #    TODO d'ouvrier ENTIÈREMENT coché — loop.sh sort aussi en 0 sur une
  #    pause, AVANT d'avoir validé la revendication : un COMPLETE troué (une
  #    sous-tâche ajoutée non faite) passerait sinon chez le chef, qui
  #    effacerait la sous-tâche en restaurant son TODO (revue croisée, tour 2).
  for id in $(running_ids); do
    stop_wanted && break
    pid="$(trec_get "$id" pid)"; slug="$(trec_get "$id" slug)"
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && continue
    rc="$(head -1 "$PDIR/worker-$slug.rc" 2>/dev/null | tr -d '\r\n ')"
    wt="$(trec_get "$id" wt)"
    case "$rc" in
      0)
        wt_open="$(grep -cE '^[[:space:]]*-[[:space:]]*\[ \]' "$wt/$H/TODO.md" 2>/dev/null || true)"
        if [ "$(tr -d '[:space:]' < "$wt/$H/status.txt" 2>/dev/null)" = COMPLETE ] \
           && [ "${wt_open:-1}" -eq 0 ]; then
          integrate_task "$id" || true
        else
          say "↻ [$id] : sorti en 0 sans COMPLETE plein (pause ? ${wt_open:-?} case(s) ouverte(s)) — son worktree sera relancé tel quel"
          trec_set "$id" status interrupted; trec_set "$id" pid ""
        fi ;;
      130)
        # S'arrêter n'est pas échouer : le chantier reste, le budget de rejeu
        # n'est pas touché, loop.sh reprendra son propre chantier ouvert.
        say "↻ [$id] : ouvrier arrêté (130) — son worktree sera relancé tel quel"
        trec_set "$id" status interrupted; trec_set "$id" pid "" ;;
      17|18)
        # Marqueurs BLOQUANTS de loop.sh : un examen qui a touché Git, un arrêt
        # non confirmé. Des processus peuvent encore écrire LÀ-BAS : on ne
        # supprime pas ce worktree, on ne le recrée pas au même chemin — un
        # humain inspecte.
        trec_set "$id" status failed; trec_set "$id" pid ""
        say "✘ [$id] : l'ouvrier sort en code $rc (marqueur bloquant de loop.sh) — chantier CONSERVÉ : $wt"
        FATAL_TASK="$id" ;;
      *)
        task_failed "$id" "l'ouvrier sort en code ${rc:-inconnu} (sa sortie : $PDIR/worker-$slug.out)" ;;
    esac
    rm -f "$PDIR/worker-$slug.rc"
    [ -n "$FATAL_TASK" ] && break
  done
  if [ -n "$FATAL_TASK" ]; then
    say "✘ arrêt du chantier sur l'échec définitif de [$FATAL_TASK] — les autres ouvriers finissent leur tour"
    for id in $(running_ids); do
      wt="$(trec_get "$id" wt)"; pid="$(trec_get "$id" pid)"
      [ -d "$wt/$H/.lock" ] && touch "$wt/$H/.lock/stop" 2>/dev/null
      while [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; do
        [ -d "$wt/$H/.lock" ] && touch "$wt/$H/.lock/stop" 2>/dev/null
        sleep 2
      done
      trec_set "$id" status stopped
    done
    die "tâche [$FATAL_TASK] en échec après rejeu — voir $PDIR/parallel.log" 20
  fi

  # 2. Dispatcher ce qui est éligible, dans la limite de N — sauf si un arrêt
  #    vient d'être demandé : rien ne part après la demande.
  dispatched=0
  for id in $(eligible_ids); do
    stop_wanted && break
    [ "$(running_count)" -lt "$N" ] || break
    st="$(trec_get "$id" status)"
    case "$st" in preparing|launching|running|integrated|failed) continue ;; esac
    spawn_task "$id" && dispatched=1
  done
  stop_wanted && continue

  # 3. Fini ? Plus de case ouverte et plus d'ouvrier en vol.
  if [ -z "$(eligible_ids)" ] && [ "$(running_count)" -eq 0 ]; then
    break
  fi
  if [ "$(running_count)" -eq 0 ] && [ "$dispatched" -eq 0 ]; then
    die "des cases restent ouvertes ($(eligible_ids | tr '\n' ' ')) mais aucune n'est dispatchable — voir $PDIR/parallel.log" 1
  fi
  # Un lot en vol : on attend un battement avant de re-moissonner.
  [ "$(running_count)" -gt 0 ] && sleep "$PAR_POLL"
done

# ── La fin de campagne : le chef certifie comme la boucle l'aurait fait ─────
if [ "$(todo_done)" -eq "$(todo_count)" ] && [ "$(todo_count)" -gt 0 ]; then
  # Une revendication ne se signe jamais sur parole : si le HEAD courant n'est
  # pas EXACTEMENT celui de la dernière intégration vérifiée (chantier repris,
  # cases déjà toutes cochées au départ…), la suite se rejoue ici.
  if [ "$(head_sha)" != "$LAST_VERIFIED_SHA" ]; then
    par_suite "certification finale" || die "toutes les cases sont cochées mais la suite est ROUGE — COMPLETE refusé (sortie : $PDIR/verify.log)" 1
  fi
  echo COMPLETE > "$H/status.txt"
  # Relancer une campagne DÉJÀ complète ne doit pas mourir sur un commit vide
  # (revue croisée, tour 2) : on ne commite que si status.txt a changé.
  if [ -n "$(git status --porcelain -- "$H/status.txt" 2>/dev/null)" ]; then
    git add "$H/status.txt" >/dev/null 2>&1
    git commit -q -m "$COMMIT_PREFIX: campagne COMPLETE — toutes les tâches intégrées et vérifiées" >/dev/null 2>&1 \
      || die "le commit du COMPLETE a été refusé (hook ? config git ?)" 12
  fi
  say "✔ campagne COMPLETE : $(todo_count) case(s) cochée(s), suite verte certifiée"
  [ -n "${FINISH_HINT:-}" ] && say "ℹ $FINISH_HINT"
else
  say "ℹ chantier terminé : $(todo_done)/$(todo_count) case(s) cochée(s) — le reste attend un prochain lancement"
fi
exit 0
