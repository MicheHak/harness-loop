#!/usr/bin/env bash
# ╔══════════════════════════════════════════════════════════════════════════╗
# ║  LES DEUX RÈGLES ABSOLUES DU HARNESS — elles priment sur tout le reste.   ║
# ║                                                                          ║
# ║  1. GÉNÉRICITÉ. Aucune modification ne doit rendre le harness dépendant   ║
# ║     du projet hôte. Le moteur ne nomme jamais le projet, ses outils, ses  ║
# ║     chemins. Tout ce qui est spécifique vit dans `project.sh` et dans la  ║
# ║     campagne. Un besoin qui semble exiger de toucher au moteur est, neuf  ║
# ║     fois sur dix, un réglage manquant dans `project.sh`.                  ║
# ║                                                                          ║
# ║  2. PORTABILITÉ. Toute modification doit rester valable sous Windows      ║
# ║     (Git Bash), macOS (bash 3.2, outils BSD) et Linux (GNU). Pas de       ║
# ║     construction bash 4, pas de drapeau GNU sans repli.                   ║
# ║                                                                          ║
# ║  Elles ne tiennent pas par la bonne volonté : `./harness/lint.sh` les     ║
# ║  vérifie, le banc échoue si elles sont violées, et le préflight prévient. ║
# ║  Après TOUTE modification de ce fichier : ./harness/selftest.sh           ║
# ╚══════════════════════════════════════════════════════════════════════════╝
#
# loop.sh — le moteur du harness : un agent traite UNE tâche par tour, la boucle
# vérifie. Ce fichier ne connaît AUCUN projet — tout ce qui est spécifique vit
# dans `<dossier du harness>/project.sh` (commandes de test, fichiers gelés,
# denylist…) et dans la campagne (`prompt.md`, `SPEC.md`, `TODO.md`).
#
# Porter le harness ailleurs : `./harness/init.sh --export <dossier>` depuis un
# harness existant (il n'exporte QUE le moteur), copier ce kit dans le nouveau
# dépôt, puis `./harness/init.sh` — il détecte la pile, écrit `project.sh` et
# une campagne vierge. Voir `MANUAL.md`, et `PORTAGE.md` pour le pas-à-pas.
# Surtout PAS par copie du dossier entier : il embarquerait la campagne du
# projet précédent, et le préflight refuserait de démarrer sur un fichier
# protégé qui n'existe pas ici. Rien à modifier dans ce fichier.
#
# Portabilité : bash 3.2 (macOS) et Git Bash compris — d'où les expansions de
# tableau `${a[@]+"${a[@]}"}` (un tableau VIDE sous `set -u` fait échouer
# bash 3.2) et les replis `sha256sum`/`shasum`, `timeout`/`gtimeout`.
#
# Elle s'arrête avec un code parlant :
#   2 fichier protégé réécrit (l'objectif gelé — cf. PROTECTED_FILES), fichier de contrôle (project.sh,
#     prompt.md, lanceur de tests — cf. CONTROL_FILES) ou état de logs/ modifié pendant un tour
#   3 tests supprimés, ou impossibles à recompter au COMPLETE · 4 tâches effacées · 5 plus aucun commit
#   6 limite de tours · 7 l'agent plante en boucle, ou deux tours coupés par TURN_TIMEOUT
#   8 BOM UTF-8 perdu sur un fichier fragile (cf. BOM_REQUIRED_FILES)
#   9 deux tours de suite laissent un chantier rouge non commité
#  10 plafond de coût atteint (MAX_COST, ou MAX_CAMPAIGN_COST) — arrêt propre, rien de perdu
#  11 deux tours de suite laissent la suite de tests rouge (régression commitée)
#  12 la branche a changé sous la boucle (une autre session dans le même répertoire ?)
#  13 plafond de jetons atteint, ou appel abouti sans mesure de jetons (plafond inerte)
#  14 durée maximale de session atteinte
#  15 infrastructure Git ou commit refusés, ou panne d'infrastructure répétée
#  16 contexte obligatoire hors budget (CONTEXT_POLICY=fail)
#  17 examen ayant modifié Git ou créé des fichiers (marqueur logs/review-integrity.block)
#  18 arrêt de processus non confirmé (marqueur logs/stop-unconfirmed, cf. --confirm-stopped)
#  19 tâche déclarée bloquée par l'agent (BLOCKERS_SECTION de PROGRESS.md)
#  21 clé d'API écrite dans le dépôt (PAID_API_TASKS) — rien n'est commité par-dessus
#  22 examens manquants : REVIEW_UNAVAILABLE_MAX indisponibles d'affilée, ou COMPLETE avec un examen jamais fait, dû, ou laissé avec des retouches (logs/review-missing)
#  23 COMPLETE vérifié, mais la suite d'acceptation cachée (ACCEPTANCE_CMD) est rouge — travail gardé
#  24 ouvrier de parallel.sh dont project.sh n'accorde pas à l'agent les droits lus par le chef — rien n'a tourné
# 130 arrêt : signal (Ctrl-C, TERM, --stop-now — agent interrompu) ou --stop (l'agent finit, rien n'est vérifié)
# Usage (depuis la racine ou n'importe où) :
#   ./harness/loop.sh [--check | --status | --reset | --rescue | --pause | --stop | --stop-now
#                      | --confirm-stopped | --archive-done | --init | --help]
# Exemples : MODEL=opus ./harness/loop.sh    MAX_TURNS=10 ./harness/loop.sh
#
# L'agent tourne en --dangerously-skip-permissions : la seule barrière réelle
# est le REFUS explicite (une allowlist ne fait que pré-approuver) → outils
# réseau et serveurs MCP refusés nommément dans `DISALLOWED`.
#
# Ce que les campagnes ont appris — chaque point a coûté des tours perdus, ne
# pas le défaire sans lire `harness/CLAUDE.md` :
#   1. Une erreur transitoire de l'API (429/5xx, réseau) ne consomme PAS un
#      tour : le même tour est rejoué avec backoff. Le motif de détection est
#      volontairement ÉTROIT (un motif large matche les traces normales).
#   2. Un agent coupé par son plafond d'outils est REPRIS (`--resume`, contexte
#      intact), pas relancé de zéro : les 3/4 des appels d'un tour neuf partent
#      en redécouverte du terrain.
#   3. Sauvetage : un arbre sale, en fin de tour ou au démarrage, n'est jamais
#      un simple avertissement — tests joués, verts ⇒ la boucle commite
#      elle-même. Rouge ⇒ le tour suivant a le droit de reprendre le chantier
#      (un tour coupé en pleine preuve de test laisse la suite rouge) ; seul un
#      deuxième échec d'affilée arrête la campagne.
#   4. Traces : `stream-json` (chaque appel d'outil, le motif d'arrêt, le coût)
#      + `--debug-file`. En mode texte, le log d'un tour coupé faisait
#      29 octets et ne disait pas que le travail était fait.
#   5. `logs/loop.log` : ce que la BOUCLE décide (sauvetages, verdict de la
#      suite, rejeux, motif d'arrêt) — les `.jsonl` ne montrent que l'agent, et
#      la sortie standard d'un lancement détaché n'est lue par personne.
#   6. L'EXAMEN. La boucle savait refuser un tour ROUGE ; elle ne savait pas
#      refuser un tour VERT et creux (moitié de tâche annoncée finie, test qui
#      passerait aussi sans le code, valeur codée en dur). Un SECOND agent relit
#      donc le diff de chaque tour, à contexte minimal et en lecture seule, et
#      rend un verdict ; ses retouches deviennent la tâche du tour suivant
#      jusqu'à ce que ce soit propre — cf. les réglages `AUDIT_*`.

set -uo pipefail   # pas de `set -e` : `[ faux ] && cmd` ferait sortir en silence

# L'aide ne source pas project.sh et ne crée aucun journal ni verrou.
case "${1:-}" in
  --help|-h)
    cat <<'HELP'
Usage: loop.sh [--check | --status | --reset | --rescue | --pause | --stop | --stop-now | --confirm-stopped | --archive-done | --init | --help]
  --check         check the prerequisites without launching a model
  --status        show where the campaign stands: read-only, also while a loop runs
  --pause         finish the turn, verify and save, then exit (code 0)
  --stop          let the agent finish, then exit WITHOUT verifying (code 130); --rescue saves the work
  --stop-now      interrupt the agent immediately (code 130); --rescue saves the work
  --confirm-stopped  clear the unconfirmed-stop marker (code 18) once the PIDs are gone
  --rescue        verify and save orphaned work without a model
  --reset         set status.txt back to IN_PROGRESS, then run the campaign
  --archive-done  archive finished batches between two sessions
  --init          create the campaign (arguments passed to init.sh)
Settings in project.sh: AGENT_PROVIDER, AGENT_BIN, COMMIT_MODE,
MAX_TURNS, MAX_TOKENS, MAX_COST, MAX_CAMPAIGN_COST, MAX_WALL_MINUTES, COLLAB_MODE,
CODEX_GIT_SAFE_DIRECTORY, TEST_CMD_LANES.
Project capabilities, all off by default (MANUAL.md): ALLOWED_HOSTS,
DOCKER_MODE, PAID_API_TASKS, PAID_API_MAX_TOKENS, BLOCKERS_SECTION, TEST_CMD_FROM.
HELP
    exit 0 ;;
esac

# Le nom du dossier n'est pas figé : il est DÉDUIT de l'emplacement du script,
# et la racine du dépôt est son parent. Un projet qui préfère `.harness/` ou
# `tools/agent-loop/` fonctionne sans toucher une ligne d'ici.
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
H="$(basename "$HERE")"
cd "$HERE/.." || exit 1

# `--init` doit marcher AVANT que `project.sh` existe : c'est lui qui l'écrit.
# D'où ce branchement en tête, hors de la logique d'options plus bas.
if [ "${1:-}" = "--init" ]; then
  shift
  [ -f "$HERE/init.sh" ] || { echo "❌ $H/init.sh missing (incomplete copy of the harness?)" >&2; exit 1; }
  exec bash "$HERE/init.sh" "$@"
fi

# Avant même de lire project.sh : un tour qui a modifié un fichier de contrôle a
# laissé logs/control.block (« empreinte chemin », l'état d'AVANT lui). Une
# relance automatique ne doit pas l'avaler : refus tant que le fichier diffère,
# levée d'elle-même dès qu'il est restauré. `\r` écarté : un checkout sous
# Windows peut changer les fins de ligne sans changer le script.
control_sum() { [ -f "$1" ] && tr -d '\r' < "$1" | git hash-object --stdin || echo absent; }
control_gate() {
  local sum f bad=""
  [ -f "$H/logs/control.block" ] || return 0
  while read -r sum f; do
    [ -z "$f" ] || [ "$(control_sum "$f")" = "$sum" ] || bad="$bad $f"
  done < "$H/logs/control.block"
  [ -n "$bad" ] || { rm -f "$H/logs/control.block"; return 0; }
  echo "❌ control file(s) modified during a turn and still not restored:$bad — restore them (git log -- <file>), or accept the new content: rm $H/logs/control.block" >&2
  exit 2
}
case "${1:-}" in --check|--status|--stop|--stop-now|--pause|--confirm-stopped) ;; *) control_gate ;; esac

# Le poste : 0 pour la boucle seule, 1 à N chez les ouvriers de parallel.sh, qui le
# donne par l'environnement. Posé AVANT project.sh, qui en tire ses ports et ses noms ;
# décimal sans zéro de tête, sinon son arithmétique casserait (`08`) ou mentirait (`010`).
case "${HARNESS_SLOT:-0}" in
  *[!0-9]*|????*) echo "⚠ HARNESS_SLOT=\"$HARNESS_SLOT\" is not an integer from 0 to 999: 0 used" >&2; HARNESS_SLOT=0 ;;
esac
export HARNESS_SLOT=$((10#${HARNESS_SLOT:-0}))

# ── LE PROJET ── tout ce qui n'est pas générique vit dans project.sh : commandes
# de test, fichiers gelés, application à arrêter, denylist. Ce fichier-ci ne
# nomme aucun projet — c'est ce qui rend le harness copiable tel quel.
# shellcheck source=harness/project.sh
if [ ! -f "$H/project.sh" ]; then
  echo "❌ $H/project.sh missing: it is the file that describes the host project." >&2
  echo "   New repository? run \"./$H/init.sh\": it generates it with a blank campaign." >&2
  exit 1
fi
# Un project.sh mal formé ne DOIT pas passer inaperçu : `.` sur un fichier à la
# syntaxe cassée s'arrête à l'erreur sans faire sortir le script, et tout ce qui
# suit la ligne fautive disparaît en silence. Les valeurs par défaut prendraient
# alors le relais — dont un `DISALLOWED` VIDE, c'est-à-dire un agent sans
# barrière. Mesuré le 30/07 : une apostrophe dans un `${var:-…}` multiligne
# suffisait, et rien ne le disait.
if ! bash -n "$H/project.sh" 2>/dev/null; then
  echo "❌ $H/project.sh has a syntax error — fix it before any run:" >&2
  bash -n "$H/project.sh" 2>&1 | sed 's/^/   /' >&2
  # Le message de bash désigne la FIN du fichier, jamais la ligne fautive : sur
  # un guillemet resté ouvert, il n'a plus rien à quoi se raccrocher. La cause
  # de loin la plus fréquente ici est une apostrophe SEULE dans un texte libre
  # écrit à l'intérieur d'un « ${VAR:-…} », où bash la prend pour une ouverture
  # de citation. Un nombre PAIR d'apostrophes passe, d'où un piège qui ne se
  # déclenche qu'en réécrivant le texte — après une campagne entière sans rien.
  if bash -n "$H/project.sh" 2>&1 | grep >/dev/null -e "EOF\|matching"; then
    echo "   hint: a SINGLE apostrophe inside a \"\${VAR:-…}\" is enough to cause this error." >&2
    echo "   write free text (PROJECT_NOTES, FINISH_HINT) in a plain assignment:" >&2
    echo "     if [ -z \"\${FINISH_HINT:-}\" ]; then" >&2
    echo "       FINISH_HINT=\"… an apostrophe is safe here …\"" >&2
    echo "     fi" >&2
  fi
  exit 1
fi
# shellcheck disable=SC1090
. "$H/project.sh" || { echo "❌ $H/project.sh failed to load" >&2; exit 1; }

# Ce que project.sh vient d'accorder à l'agent, une ligne « RÉGLAGE=valeur » chacun. parallel.sh
# découpe cette fonction : chef et ouvrier jugent leur PROPRE lecture avec la même règle.
agent_rights() (   # $@ = racines du dépôt, écrites @root@ : `$PWD/secret` dit la même chose des deux côtés
  set +u -f; IFS=$' \t\n'; forms=()
  for root in "$@"; do
    forms=(${forms[@]+"${forms[@]}"} "$root" "$(cd "$root" && pwd -P)" "$(cd "$root" && pwd -W 2>/dev/null)")
  done
  for name in ALLOWED_HOSTS DOCKER_MODE DOCKER_IMAGES DOCKER_ALLOW_NON_VM DISALLOWED DISALLOWED_PATTERNS; do
    ref="$name[@]"; set -- "${!ref}"; count=$#; value="$*"
    case "$name" in DOCKER_MODE) : "${value:=off}" ;; DOCKER_ALLOW_NON_VM) : "${value:=0}" ;; esac
    for form in ${forms[@]+"${forms[@]}"}; do [ -z "$form" ] || value=${value//"$form"/@root@}; done
    value=${value//$'\n'/ }
    # Un motif garde ses espaces : `Bash(git  push:*)` ne refuse pas ce que refuse `Bash(git push:*)`.
    # shellcheck disable=SC2086 # découpage voulu
    [ "$name" = DISALLOWED_PATTERNS ] || { set -- $value; value="$*"; }
    # La boucle ne lit que le premier élément d'un tableau : il ne vaut pas la chaîne de même texte.
    [ "$count" -lt 2 ] || value="$value [$count]"
    printf '%s=%s\n' "$name" "$value"
  done
)
# Chez un ouvrier seulement. HARNESS_PARENT_RIGHTS : la racine du chef, puis ses agent_rights.
# Retirée de l'environnement : une suite qui lance elle-même un loop.sh n'est pas un ouvrier.
rights_gate() {
  local parent="${HARNESS_PARENT_RIGHTS:-}" own changed
  unset HARNESS_PARENT_RIGHTS
  [ -n "$parent" ] || return 0
  own="$(agent_rights "$PWD" "${parent%%$'\n'*}")"; parent="${parent#*$'\n'}"
  [ "$own" != "$parent" ] || return 0
  changed="$(printf '%s\n' "$own" "$parent" | sort | uniq -u | sed 's/=.*//' | sort -u | tr '\n' ' ')"
  echo "❌ agent rights differ from the coordinator: ${changed% }" >&2
  exit 24
}
rights_gate

# Les marqueurs BLOQUANTS : un examen qui a touché Git (17), un arrêt de
# processus non confirmé (18). Ils interdisent tout ce qui relancerait,
# vérifierait ou commiterait — pas le diagnostic, pas l'arrêt, pas la levée.
case "${1:-}" in
  --check|--status|--stop|--stop-now|--pause|--confirm-stopped) ;;
  *)
    if [ -f "$H/logs/review-integrity.block" ]; then
      echo "❌ a review modified Git or created files: inspect git status and $H/logs/review-integrity.block; remove this marker once resolved by hand" >&2
      exit 17
    fi
    if [ -f "$H/logs/stop-unconfirmed" ]; then
      echo "❌ process stop NOT CONFIRMED: processes from a cut-off turn may still be writing — inspect $H/logs/stop-unconfirmed (PIDs), stop them, then \"./$H/loop.sh --confirm-stopped\" (or remove the marker by hand) before --rescue or any restart" >&2
      exit 18
    fi ;;
esac

# Valeurs par défaut des réglages FACULTATIFS de project.sh : un project.sh
# minimal (ou écrit pour une version antérieure) reste valable.
: "${PROJECT_NAME:=$(basename "$PWD")}"
: "${COMMIT_PREFIX:=harness}"   # préfixe des commits faits par la BOUCLE (sauvetages)
: "${BUILD_CMD:=}"              # facultatif : compilation seule, citée dans la consigne
: "${PROJECT_NOTES:=}"          # texte libre injecté dans la consigne de chaque tour
: "${COLLECT_CMD:=}"            # vide ⇒ garde-fou « tests supprimés » désactivé
: "${COLLECT_PATTERN:=.}"
: "${TEST_PATHS_RE:=(^|/)([Tt]ests?|spec|__tests__)/}"
: "${CODE_PATHS_RE:=}"
: "${PROTECTED_FILES:=}"
: "${CONTROL_FILES=auto}"       # lanceurs de tests gardés : auto | liste | vide (project.sh l'est toujours)
: "${BOM_REQUIRED_FILES:=}"
: "${FINISH_HINT:=}"
: "${STOP_APP:=true}"
: "${TEST_CMD:=}"               # obligatoire en pratique — le préflight refuse si vide
# Refus nominal des outils. Avec `--dangerously-skip-permissions`, c'est la
# SEULE barrière : une allowlist ne fait que pré-approuver, elle n'interdit
# rien. Vide ⇒ l'agent a tout, y compris le réseau : le préflight le crie.
: "${DISALLOWED:=}"
# ── LES CAPACITÉS DU PROJET ── ce que l'agent peut faire AU-DELÀ du défaut
# (« aucun appel réseau, aucune commande qui facture »). Toutes coupées par
# défaut : un projet qui n'en déclare aucune garde le comportement d'avant. La
# consigne de chaque tour en reçoit une section générée (capabilities_block) —
# jamais une retouche de prompt.md, que init.sh n'écrit qu'une fois.
: "${ALLOWED_HOSTS:=}"          # hôtes joignables par les commandes de l'agent (proxy de sortie)
: "${DOCKER_MODE:=off}"         # off | harness | agent
: "${DOCKER_IMAGES:=}"          # images permises à `docker run --rm` (mode agent)
: "${DOCKER_ALLOW_NON_VM:=0}"   # 1 = Docker accepté hors d'une VM détectée — décision HUMAINE
: "${PAID_API_TASKS:=}"         # identifiants de tâche qui reçoivent la clé d'API
: "${PAID_API_SCRIPTS:=}"       # les seules commandes qui peuvent facturer pendant ces tâches
: "${PAID_API_MAX_TOKENS:=0}"   # plafond cumulé, compté par project_paid_api_tokens ; 0 = aucun
: "${BLOCKERS_SECTION:=}"       # titre de PROGRESS.md où l'agent déclare un blocage ; vide = coupé
# La clé ne vit PAS dans l'environnement de la boucle quand des tâches facturées
# sont déclarées : ni la suite de tests, ni l'examinateur, ni l'agent d'une tâche
# ordinaire ne la voient. `unset` ne suffirait pas : l'environnement INITIAL d'un
# processus reste lisible par le même compte (/proc/<pid>/environ), et un agent
# qui cherche « sa » clé l'y trouverait chez son parent. La boucle se relance donc
# sans elle ; la valeur passe par un descripteur — ni argv, ni fichier, ni env.
if [ -n "$PAID_API_TASKS" ] && [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  exec 9< <(printf '%s\n' "$ANTHROPIC_API_KEY")
  exec env -u ANTHROPIC_API_KEY HARNESS_PAID_KEY_FD=9 "$BASH" "$HERE/$(basename "$0")" "$@"
fi
PAID_API_KEY_VALUE=""
if [ "${HARNESS_PAID_KEY_FD:-}" = 9 ]; then
  IFS= read -r PAID_API_KEY_VALUE <&9; exec 9<&-; unset HARNESS_PAID_KEY_FD
fi
PAID_KEY_FOR_CLI=0   # 1 = Claude Code s'authentifie avec cette clé (cf. capabilities_preflight)

# ── CONFIG DU MOTEUR ── surchargeable :  MAX_TURNS=5 ./harness/loop.sh
MAX_TURNS="${MAX_TURNS:-40}"
STALL_MAX="${STALL_MAX:-3}"          # tours SANS ÉCHEC et sans commit avant abandon
RESCUE_MAX="${RESCUE_MAX:-3}"
INFRA_FAILURE_MAX="${INFRA_FAILURE_MAX:-3}"
COMMIT_MODE="${COMMIT_MODE:-auto}" # auto : Codex=parent, Claude=agent
# Le bac à sable de Codex peut exécuter l'agent sous un AUTRE compte que le
# propriétaire des fichiers (c'est le cas sous Windows). Git refuse alors TOUTE
# commande dans le dépôt — « detected dubious ownership » — et l'agent devient
# aveugle à son propre statut et à son propre diff, SANS que rien ne le dise.
# Mesuré : un examinateur dans cet état a rendu « propre, 0 retouche » trois
# fois de suite ; le même, une fois la parade posée, a trouvé des retouches
# réelles à chaque tour — dont un composant livré qu'aucun appelant n'utilisait.
# Un examen aveugle qui approuve tout est PIRE qu'un examen absent : il donne
# une garantie fausse. La parade n'expose que trois variables au shell de
# l'agent, à la différence d'un héritage complet de l'environnement.
# on | off.
CODEX_GIT_SAFE_DIRECTORY="${CODEX_GIT_SAFE_DIRECTORY:-on}"
RESCUE_LOG_MODE="${RESCUE_LOG_MODE:-commits}" # commits | single
ALLOW_UNLIMITED="${ALLOW_UNLIMITED:-0}"
CONTEXT_POLICY="${CONTEXT_POLICY:-warn}"
PROVIDER_PREFLIGHT="${PROVIDER_PREFLIGHT:-auto}" # auto | strict | off
# Charger un serveur MCP coûte, même si son usage est refusé (cf. provider_args).
# auto : refuser de les charger dès que DISALLOWED refuse un outil `mcp__*`.
CLAUDE_STRICT_MCP="${CLAUDE_STRICT_MCP:-auto}" # auto | on | off
# La configuration PERSONNELLE de l'opérateur (hooks, plugins, skills, serveurs
# MCP de son poste) n'a rien à faire dans un tour ni dans un examen : mesuré,
# une centaine de skills, dix hooks et vingt serveurs MCP chargés à chaque appel,
# et un examinateur « en lecture seule » qui lisait le SKILL.md d'un plugin
# (#31). isolate les tient à l'écart ; inherit les laisse entrer.
OPERATOR_CONFIG="${OPERATOR_CONFIG:-isolate}" # isolate | inherit
CODEX_ISOLATION_ARGS=()
FAIL_MAX="${FAIL_MAX:-2}"            # plantages non transitoires d'affilée avant abandon
RETRY_WAIT="${RETRY_WAIT:-10}"       # pause après un plantage non transitoire
API_RETRY_MAX="${API_RETRY_MAX:-3}"  # tentatives SUPPLÉMENTAIRES d'un même tour (erreur transitoire)
API_RETRY_WAIT="${API_RETRY_WAIT:-30}"   # base du backoff : 30 s, 60 s, 120 s
# Coupé par son plafond d'outils ? On REPREND la session (`--resume`) au lieu de
# relancer un agent amnésique. Mesuré le 30/07 : sur les 50 appels du tour
# coupé, 37 étaient de la relecture/recherche — un agent neuf les repaie tous.
AGENT_CONTINUE_MAX="${AGENT_CONTINUE_MAX:-2}"
# Garde-fou de facture : 0 = aucun plafond. A3 a coûté 7,85 $ à elle seule, les
# 36 tâches restantes se chiffrent donc en centaines de dollars — de quoi
# vouloir borner une session lancée avant d'aller dormir.
MAX_COST="${MAX_COST:-0}"
# MAX_COST repart de zéro à chaque session. Celui-ci vaut pour la campagne entière,
# relances comprises (cf. campaign_spent) : 0 = coupé.
MAX_CAMPAIGN_COST="${MAX_CAMPAIGN_COST:-0}"
# Un abonnement ne publie pas nécessairement de dollars par tour. Les jetons et
# le temps sont des mesures locales, communes aux fournisseurs : 0 = non borné.
MAX_TOKENS="${MAX_TOKENS:-0}"
MAX_WALL_MINUTES="${MAX_WALL_MINUTES:-120}"
# …et modifiable À CHAUD, sans arrêter la boucle : `echo 80 > harness/logs/MAX_COST`
# (idem MAX_TURNS) — lu en tête du tour suivant, appliqué, consommé (cf. hot_settings).
# Rejeux d'une vérification ROUGE avant de la compter (cf. verify_suite).
VERIFY_RETRIES="${VERIFY_RETRIES:-1}"
# Alerte quand une vérification dépasse N fois la durée médiane de la campagne. 0 = jamais.
VERIFY_SLOW_FACTOR="${VERIFY_SLOW_FACTOR:-2}"
# Signalements d'un même test instable avant que sa réparation passe devant la tâche suivante.
# 0 = jamais : elle attend que tout soit coché (cf. unstable_gate).
UNSTABLE_FIX_AFTER="${UNSTABLE_FIX_AFTER:-0}"
# La suite d'acceptation CACHÉE : jouée au seul COMPLETE, jamais citée à l'agent
# ni à l'examinateur ; vide = coupée. Hors de l'environnement des enfants, sinon
# l'agent la lirait dans le sien.
ACCEPTANCE_CMD="${ACCEPTANCE_CMD:-}"; export -n ACCEPTANCE_CMD
# ── L'EXAMEN ── un second agent relit le tour et rend un verdict (cf. run_audit).
# Actif par défaut : une suite verte prouve qu'on n'a rien cassé, jamais que la
# tâche est faite. 0 = coupé.
AUDIT="${AUDIT:-1}"
# Le modèle de l'examinateur. Le prendre DIFFÉRENT de MODEL est le fond de
# l'affaire : un examinateur qui raisonne comme le rédacteur partage ses angles
# morts et signe tout. Vide = défaut du CLI.
AUDIT_MODEL="${AUDIT_MODEL:-}"
CLAUDE_REVIEW_MODEL="${CLAUDE_REVIEW_MODEL:-$AUDIT_MODEL}"
CODEX_REVIEW_MODEL="${CODEX_REVIEW_MODEL:-$AUDIT_MODEL}"
COLLAB_MODE="${COLLAB_MODE:-solo}" # solo | cross-review | dual-review
REVIEW_PROVIDER="${REVIEW_PROVIDER:-other}"
REVIEW_AGENT_BIN="${REVIEW_AGENT_BIN:-}"
CLAUDE_BIN="${CLAUDE_BIN:-claude}"
CODEX_BIN="${CODEX_BIN:-codex}"
# Tours d'assèchement par tâche. Au-delà, les retouches restantes partent dans
# BUGS.md et la campagne avance : un examen sans fin ne rend rien, et un
# examinateur zélé trouvera toujours une virgule à redire.
AUDIT_MAX_ROUNDS="${AUDIT_MAX_ROUNDS:-3}"
# Examens indisponibles D'AFFILÉE avant l'arrêt (code 22) : l'examinateur est en
# panne, chaque tour suivant passerait sans relecture. 0 = jamais.
REVIEW_UNAVAILABLE_MAX="${REVIEW_UNAVAILABLE_MAX:-3}"
# Plafond d'appels d'outils de l'examinateur : il lit et rejoue la suite, il
# n'écrit pas — c'est une fraction du travail d'un tour.
AUDIT_MAX_TURNS="${AUDIT_MAX_TURNS:-30}"
# Octets de diff injectés dans sa consigne ; au-delà elle est tronquée et il lui
# est dit d'aller lire les fichiers lui-même. Mieux vaut un examen qui lit qu'une
# consigne de 400 Ko repayée à chaque examen.
# Le transport passe par stdin pour les deux fournisseurs : la taille des
# arguments Windows ne borne plus la consigne. L'extrait borne son coût de lecture.
AUDIT_DIFF_MAX="${AUDIT_DIFF_MAX:-16000}"
# Il CONSTATE, il ne corrige pas. Les outils d'écriture lui sont refusés
# NOMINALEMENT (seule barrière réelle sous --dangerously-skip-permissions), et
# la boucle vérifie l'arbre après coup. Ces refus s'AJOUTENT à ceux du projet.
AUDIT_DISALLOWED="${AUDIT_DISALLOWED:-Edit Write MultiEdit NotebookEdit}"
AUDIT_DISALLOWED_PATTERNS="${AUDIT_DISALLOWED_PATTERNS:-Bash(git commit:*)|Bash(git add:*)|Bash(git checkout:*)|Bash(git restore:*)|Bash(git reset:*)}"
# Capteur de contexte : poids (octets) du chemin de lecture OBLIGATOIRE d'un
# tour — consigne, campagne relue (SPEC/PROGRESS/TODO), CLAUDE.md auto-chargés.
# Chaque tour le repaie intégralement : quand les journaux enflent, les tours
# coûtent plus cher ET l'agent raisonne moins bien (mesuré sur une campagne
# réelle : 2 $ le tour au début, 6-10 $ à la fin, un journal monté à 51 Ko).
# Les règles « journaux maigres » de la consigne sont déclaratives — ce capteur
# est leur vérification. Signal en console + loop.log, bloquant si fail. 0 = coupé.
CONTEXT_BUDGET="${CONTEXT_BUDGET:-60000}"
TURN_TIMEOUT="${TURN_TIMEOUT:-1800}"
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-1800}"
PREFLIGHT_TIMEOUT="${PREFLIGHT_TIMEOUT:-30}"
# Secondes accordées à l'ARRÊT d'un arbre de processus (taskkill, kill) et à sa
# confirmation. Mesuré : un taskkill lent faisait attendre 14 s puis 26 s une
# borne de 2 s, payée deux fois (chien de garde, puis nettoyage), et rendait 124
# comme si l'arrêt avait eu lieu.
STOP_TIMEOUT="${STOP_TIMEOUT:-10}"
AGENT_BIN="${AGENT_BIN:-claude}"
AGENT_PROVIDER="${AGENT_PROVIDER:-auto}" # auto | claude | codex
HEARTBEAT_INTERVAL="${HEARTBEAT_INTERVAL:-5}"
# Mesures réelles (turns.tsv) : A2 coupée à 30, A3 coupée à 51 ; un tour qui
# REPREND un chantier déjà défriché tient en 24. Une tâche de code neuve lit
# beaucoup avant d'écrire — 80 laisse la marge que 30 puis 50 n'avaient pas.
AGENT_MAX_TURNS="${AGENT_MAX_TURNS:-80}"
# Sert au digest des traces (repli brut si absent). `python3` d'abord : c'est le
# nom sous macOS et sur la plupart des Linux, où `python` n'existe souvent pas.
if [ -z "${PYTHON:-}" ]; then
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    PYTHON=python3
  elif command -v python >/dev/null 2>&1 && python -c 'import json' >/dev/null 2>&1; then
    PYTHON=python
  else
    PYTHON=python3
  fi
fi
MODEL="${MODEL:-}"                   # vide = modèle par défaut du CLI ; ex. MODEL=opus
# Erreurs qui ne sont PAS la faute de l'agent : le tour est rejoué, pas compté.
# Motif VOLONTAIREMENT étroit. Mesuré le 30/07 : avec `rate.?limit` dedans, la
# détection matchait à TOUS les coups — chaque session émet un événement
# `rate_limit_event` (et sa clé `rateLimitType`) dans le flux, même quand tout
# va bien. Un `error_max_turns` a ainsi été pris pour un incident réseau et
# rejoué : 5 $ d'essai perdu. Ne JAMAIS élargir ce motif sans le confronter à
# la trace d'un tour RÉUSSI : grep -iE "$TRANSIENT_RE" harness/logs/*.jsonl
# ne doit rien rendre.
TRANSIENT_RE="${TRANSIENT_RE:-API Error: (429|5[0-9][0-9])|Overloaded|overloaded_error|ECONNRESET|ETIMEDOUT|EAI_AGAIN|socket hang up|fetch failed}"
# Quota ÉPUISÉ (fenêtre d'abonnement, 429) ≠ erreur passagère : la fenêtre se
# rouvre TOUTE SEULE — dormir vaut mieux que mourir en code 7 au milieu d'une
# session de nuit. Motif appliqué au SEUL stderr du tour (.err), jamais au
# .jsonl où les `rate_limit_event` de routine matcheraient à tous les coups
# (même leçon que TRANSIENT_RE). 12 × 30 min = 6 h de patience par tour.
QUOTA_RE="${QUOTA_RE:-429|usage limit|quota}"
QUOTA_RETRY_WAIT="${QUOTA_RETRY_WAIT:-1800}"
QUOTA_RETRY_MAX="${QUOTA_RETRY_MAX:-12}"

# Les listes de project.sh sont des chaînes (surchargeables par l'environnement)
# converties ici en tableaux — un chemin à espaces reste donc à éviter.
# shellcheck disable=SC2206 # découpage sur les espaces voulu
PROTECTED=(${PROTECTED_FILES})
# shellcheck disable=SC2206
BOM_FILES=(${BOM_REQUIRED_FILES})

# ── OUTILS SYSTÈME ── les trois seuls points où GNU, BSD et Git Bash divergent.
# Résolus une fois ici plutôt que d'imposer coreutils partout : le harness doit
# tourner sur un Mac sans Homebrew comme sur un Windows sans WSL.

# `sha256sum` (GNU/Git Bash) ou `shasum -a 256` (macOS). Sans argument, les deux
# lisent stdin — c'est ce dont `prot_sha` a besoin pour condenser sa liste.
if command -v sha256sum >/dev/null 2>&1; then
  sha256() { sha256sum "$@"; }
elif command -v shasum >/dev/null 2>&1; then
  sha256() { shasum -a 256 "$@"; }
else
  sha256() { echo "sha256-indisponible"; }   # le préflight aura déjà refusé
fi

# GNU timeout quand disponible ; sinon un watchdog Bash borne aussi les appels.
TIMEOUT_CMD=()
if command -v timeout >/dev/null 2>&1; then TIMEOUT_CMD=(timeout "$TURN_TIMEOUT")
elif command -v gtimeout >/dev/null 2>&1; then TIMEOUT_CMD=(gtimeout "$TURN_TIMEOUT")
fi

# Sous-shell : les traps locaux ne remplacent jamais ceux de la campagne.
# Le fd 3 conserve stdin, que Bash déconnecterait sur une commande asynchrone.
# Pas de `local` : bash 3.2 les a déjà détruits quand le trap EXIT s'exécute (#70).
bounded_run() (
  seconds="$1" child="" timer="" marker="" rc=0
  shift
  if [ "${#TIMEOUT_CMD[@]}" -gt 0 ] && [ "$(type -t "$1")" != function ]; then
    "${TIMEOUT_CMD[0]}" -k 2 "$seconds" "$@"
    rc=$?; [ "$rc" -eq 137 ] && rc=124
    exit "$rc"
  fi
  marker="$(mktemp)" || exit 1
  bounded_cleanup() {
    trap - EXIT INT TERM
    # Attendu ici, sans quoi bash annonce sa mort (« Killed: 9 ») dans le journal.
    [ -z "$timer" ] || { stop_agent_tree "$timer" KILL && wait "$timer"; } 2>/dev/null || true
    [ -z "$child" ] || stop_agent_tree "$child" KILL || stop_unconfirmed_mark "$child" "bounded_run interrupted: $*"
    rm -f "$marker"
  }
  trap bounded_cleanup EXIT
  trap 'exit 130' INT TERM
  "$@" <&3 & child=$!
  (
    sleep "$seconds"
    printf timeout > "$marker"
    stop_agent_tree "$child" KILL || { printf ' non-confirme' >> "$marker"; stop_unconfirmed_mark "$child" "${seconds}s timeout exceeded: $*"; }
  ) & timer=$!
  # On n'attend pas un enfant qu'on n'a pas su arrêter : la borne annoncée se
  # tient (STOP_TIMEOUT près), le marqueur dit le reste, et l'appelant refuse
  # de vérifier ou de commiter par-dessus (code 18).
  while kill -0 "$child" 2>/dev/null; do
    if [ -s "$marker" ] && grep -q non-confirme "$marker" 2>/dev/null; then break; fi
    sleep 1
  done
  # Le chien de garde a mordu : on le laisse FINIR son arrêt au lieu de le
  # tuer au nettoyage. C'est lui qui consigne un arrêt non confirmé ; l'enfant
  # tombe désormais dès le premier signal, et le nettoyage coupait le chien de
  # garde avant qu'il ait écrit le marqueur (vu au banc : taskkill refusé, et
  # aucun `stop-unconfirmed`). Son attente est bornée : chaque étape de
  # `stop_agent_tree` l'est.
  if [ -s "$marker" ] && [ -n "$timer" ]; then wait "$timer" 2>/dev/null; timer=""; fi
  if kill -0 "$child" 2>/dev/null; then rc=124
  else wait "$child"; rc=$?; fi
  [ ! -s "$marker" ] || rc=124
  child=""
  exit "$rc"
) 3<&0

# ── ADAPTATEUR D'AGENT ─────────────────────────────────────────────────────
# Le reste du moteur ne connaît qu'un flux JSONL et un identifiant de session.
# Les CLI, eux, n'ont ni les mêmes options ni le même sens pour `-p` : chez
# Claude c'est le prompt ; chez Codex c'est un profil. Cette frontière empêche
# qu'un simple changement de binaire produise un arrêt immédiat et opaque.
detect_provider() {
  local requested="${1:-$AGENT_PROVIDER}" bin="${2:-$AGENT_BIN}" p b
  p="$(printf '%s' "$requested" | tr '[:upper:]' '[:lower:]')"
  case "$p" in
    claude|anthropic) printf 'claude\n' ;;
    codex|openai|chatgpt) printf 'codex\n' ;;
    auto|'')
      b="$(basename "$bin" | tr '[:upper:]' '[:lower:]')"
      case "$b" in codex*) printf 'codex\n' ;; *) printf 'claude\n' ;; esac ;;
    *) return 1 ;;
  esac
}
PROVIDER="$(detect_provider)" || {
  echo "❌ AGENT_PROVIDER=$AGENT_PROVIDER unknown (auto | claude | codex)" >&2
  exit 1
}

case "$COLLAB_MODE" in
  solo)
    REVIEW_PROVIDER_RESOLVED="$PROVIDER"
    REVIEW_AGENT_BIN_RESOLVED="${REVIEW_AGENT_BIN:-$AGENT_BIN}" ;;
  cross-review|dual-review)
    case "$(printf '%s' "$REVIEW_PROVIDER" | tr '[:upper:]' '[:lower:]')" in
      other|auto|'') [ "$PROVIDER" = codex ] && REVIEW_PROVIDER_RESOLVED=claude || REVIEW_PROVIDER_RESOLVED=codex ;;
      *) REVIEW_PROVIDER_RESOLVED="$(detect_provider "$REVIEW_PROVIDER" "$REVIEW_AGENT_BIN")" || {
           echo "❌ REVIEW_PROVIDER=$REVIEW_PROVIDER unknown (other | claude | codex)" >&2; exit 1; } ;;
    esac
    if [ -n "$REVIEW_AGENT_BIN" ]; then
      REVIEW_AGENT_BIN_RESOLVED="$REVIEW_AGENT_BIN"
    elif [ "$REVIEW_PROVIDER_RESOLVED" = codex ]; then
      REVIEW_AGENT_BIN_RESOLVED="$CODEX_BIN"
    else
      REVIEW_AGENT_BIN_RESOLVED="$CLAUDE_BIN"
    fi ;;
  *) echo "❌ COLLAB_MODE=$COLLAB_MODE unknown (solo | cross-review | dual-review)" >&2; exit 1 ;;
esac
if [ "$COLLAB_MODE" != solo ] && [ "$REVIEW_PROVIDER_RESOLVED" = "$PROVIDER" ]; then
  echo "❌ COLLAB_MODE=$COLLAB_MODE requires two different providers (main=$PROVIDER, reviewer=$REVIEW_PROVIDER_RESOLVED)" >&2
  exit 1
fi

case "$COMMIT_MODE" in
  auto) [ "$PROVIDER" = codex ] && COMMIT_MODE=harness || COMMIT_MODE=agent ;;
  agent|harness) ;;
  *) echo "invalid COMMIT_MODE (auto | agent | harness)" >&2; exit 1 ;;
esac
case "$DOCKER_MODE" in
  off|harness|agent) ;;
  *) echo "invalid DOCKER_MODE (off | harness | agent)" >&2; exit 1 ;;
esac

# Les valeurs sont des tableaux Bash dans project.sh : aucun eval de valeur,
# aucune séparation implicite des chemins ou des arguments sur les espaces.
for args_name in CODEX_EXTRA_ARGS CODEX_REVIEW_EXTRA_ARGS CODEX_WRITABLE_DIRS CODEX_DISABLED_MCP_SERVERS CLAUDE_EXTRA_ARGS CLAUDE_REVIEW_EXTRA_ARGS TEST_CMD_FROM; do
  if ! declare -p "$args_name" >/dev/null 2>&1; then eval "$args_name=()"; fi
  case "$(declare -p "$args_name")" in
    'declare -a '*) ;;
    *) echo "$args_name must be a Bash array in project.sh, not a shell string" >&2; exit 1 ;;
  esac
done
[ -n "${TEST_CMD_LANES[*]+x}" ] || TEST_CMD_LANES=()   # contrôlé par lanes_preflight

provider_args() { # fournisseur rôle ; résultat dans PROVIDER_ARGS
  local server root roots own
  PROVIDER_ARGS=()
  if [ "$1" = codex ]; then
    if [ "$2" = audit ]; then PROVIDER_ARGS=(${CODEX_REVIEW_EXTRA_ARGS[@]+"${CODEX_REVIEW_EXTRA_ARGS[@]}"})
    else PROVIDER_ARGS=(${CODEX_EXTRA_ARGS[@]+"${CODEX_EXTRA_ARGS[@]}"}); fi
    # Rendre git VISIBLE à l'agent (cf. CODEX_GIT_SAFE_DIRECTORY). Passé par
    # l'environnement du shell plutôt qu'en écrivant dans une configuration
    # git : rien n'est modifié hors du processus de l'agent, et le réglage
    # disparaît avec lui. On s'efface devant un réglage explicite du projet —
    # le nôtre viendrait APRÈS dans argv, et écraserait le sien en silence.
    # `:-on` et non la variable nue : le banc EXTRAIT cette fonction et la
    # source seule, sans le reste du fichier — un réglage nu la rendrait
    # inutilisable hors de son contexte, et le cas tomberait sur `set -u`.
    if [ "${CODEX_GIT_SAFE_DIRECTORY:-on}" = on ]; then
      own=0
      for server in ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"}; do
        case "$server" in *shell_environment_policy*) own=1 ;; esac
      done
      [ "$own" -eq 1 ] || PROVIDER_ARGS+=( -c 'shell_environment_policy.set={GIT_CONFIG_COUNT="1",GIT_CONFIG_KEY_0="safe.directory",GIT_CONFIG_VALUE_0="*"}' )
    fi
    # `inherit` ou une exclusion (projet, opérateur) peut retirer HARNESS_SLOT : on l'ajoute à
    # `set` par sa clé, sans remplacer la table. Une liste d'INCLUSION passe après `set` : c'est
    # à elle de le nommer (MANUAL.md). Chez un ouvrier seulement : la boucle seule garde sa
    # ligne de commande.
    [ "${HARNESS_SLOT:-0}" = 0 ] || PROVIDER_ARGS+=( -c "shell_environment_policy.set.HARNESS_SLOT=\"$HARNESS_SLOT\"" )
    if codex_isolated; then
      PROVIDER_ARGS+=( ${CODEX_ISOLATION_ARGS[@]+"${CODEX_ISOLATION_ARGS[@]}"} )
    fi
    for server in ${CODEX_DISABLED_MCP_SERVERS[@]+"${CODEX_DISABLED_MCP_SERVERS[@]}"}; do
      case "$server" in ''|*[!A-Za-z0-9_-]*) echo "invalid MCP server name: $server" >&2; return 1 ;; esac
      # Config de l'opérateur écartée : ses serveurs ne sont pas chargés, et
      # un `-c` qui nomme un serveur absent fait échouer CHAQUE appel.
      codex_ignores_user_config && continue
      # ⚠ Clé TOML NUE, jamais entre guillemets. La ligne ci-dessus garantit
      # déjà un nom qui est une clé nue valide, donc les guillemets n'ajoutent
      # aucune sécurité — et ils CASSENT tout : le CLI les prend à la lettre,
      # fabrique une table `mcp_servers."<nom>"` NEUVE au lieu de fusionner avec
      # le serveur déjà déclaré, et refuse de charger sa configuration («
      # invalid transport »). Le processus meurt AVANT le premier événement :
      # flux vide, code 1, et la boucle ne voit qu'un tour sans résultat.
      PROVIDER_ARGS+=( -c "mcp_servers.$server.enabled=false" )
    done
    # Contrat relevé hors ligne (codex-cli 0.153.4, `exec resume --help`) : la
    # reprise accepte -c, -m, --json, refuse les options de premier lancement.
    # Les arguments d'exécution sont rejoués tels quels à la reprise : ceux-là
    # la feraient échouer en plein tour, on les refuse au préflight.
    if [ "$2" != audit ]; then
      for server in ${CODEX_EXTRA_ARGS[@]+"${CODEX_EXTRA_ARGS[@]}"}; do
        case "$server" in
          -s|--sandbox|-C|--cd|--add-dir|-o|--output-last-message|--output-schema|--color|-p|--profile|--oss|--local-provider|--ignore-user-config|--ignore-rules|--approve-for-me)
            echo "CODEX_EXTRA_ARGS: \"$server\" is rejected by \"codex exec resume\" (contract 0.153.4) — the sandbox and the directory are set by the engine; pass configuration through -c" >&2
            return 1 ;;
        esac
      done
    fi
    # Le paramètre de configuration est accepté aussi par exec resume.
    # Les reviewers restent read-only et ne reçoivent aucune racine d'écriture.
    if [ "$2" != audit ] && [ "${#CODEX_WRITABLE_DIRS[@]}" -gt 0 ]; then
      roots="$("$PYTHON" -c 'import json,sys; print(json.dumps(sys.argv[1:]))' ${CODEX_WRITABLE_DIRS[@]+"${CODEX_WRITABLE_DIRS[@]}"})" || return 1
      PROVIDER_ARGS+=( -c "sandbox_workspace_write.writable_roots=$roots" )
    fi
  elif [ "$2" = audit ]; then PROVIDER_ARGS=(${CLAUDE_REVIEW_EXTRA_ARGS[@]+"${CLAUDE_REVIEW_EXTRA_ARGS[@]}"})
  else PROVIDER_ARGS=(${CLAUDE_EXTRA_ARGS[@]+"${CLAUDE_EXTRA_ARGS[@]}"}); fi
  # Refuser l'USAGE d'un serveur MCP n'empêche pas de le CHARGER. Mesuré sur un
  # tour de 780 s : dix serveurs montés et maintenus d'un bout à l'autre, tous
  # refusés nommément dans DISALLOWED, dont un qui expose près de 90 outils —
  # payés en contexte à chaque tour ET à chaque examen. Le moteur appliquait la
  # moitié de sa propre règle : il bloquait l'usage, il payait le chargement.
  # `--strict-mcp-config` est la seule prise côté Claude ; le CLI n'a pas
  # d'équivalent par serveur du `-c mcp_servers.X.enabled=false` de Codex.
  # Hooks, plugins et skills de l'opérateur viennent de SES réglages
  # (~/.claude) : `project,local` garde ceux du projet hôte, et rien d'autre.
  if [ "$1" != codex ] && [ "${OPERATOR_CONFIG:-isolate}" = isolate ]; then
    own=0
    for server in ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"}; do
      case "$server" in --setting-sources*) own=1 ;; esac
    done
    [ "$own" -eq 1 ] || PROVIDER_ARGS+=( --setting-sources project,local )
  fi
  if [ "$1" != codex ] && claude_strict_mcp; then
    own=0
    for server in ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"}; do
      case "$server" in --strict-mcp-config) own=1 ;; esac
    done
    [ "$own" -eq 1 ] || PROVIDER_ARGS+=( --strict-mcp-config )
  fi
}
# Vrai si l'invocation Claude doit refuser de charger les serveurs MCP.
# `auto` (le défaut) suit ce que le projet a déjà déclaré : s'il refuse le
# moindre outil `mcp__*`, il ne veut pas de MCP — les charger quand même ne
# fait que payer. `on` / `off` tranchent à la main. Définie ICI, entre
# `provider_args` et `stop_bounded`, parce que le banc extrait cette tranche du
# fichier et la source seule : hors de sa tranche, elle serait introuvable.
# Formes `${VAR:-...}` pour la même raison — `set -u` sinon.
claude_strict_mcp() {
  case "${CLAUDE_STRICT_MCP:-auto}" in
    on)  return 0 ;;
    off) return 1 ;;
    # Les connecteurs du COMPTE de l'opérateur se chargent sans aucun réglage :
    # seul --strict-mcp-config les écarte, isolation comprise.
    auto) [ "${OPERATOR_CONFIG:-isolate}" = isolate ] && return 0
          case "${DISALLOWED:-} ${DISALLOWED_PATTERNS:-}" in *mcp__*) return 0 ;; *) return 1 ;; esac ;;
    *) return 1 ;;
  esac
}
# Ce que CE codex sait tenir à l'écart, sondé au préflight sur `exec resume
# --help` — la reprise est la plus stricte (0.153.4 y refusait
# --ignore-user-config) et rejoue les mêmes arguments — puis sur `features
# list` : un --disable inconnu fait échouer CHAQUE appel. Mesuré sur 0.162.1 :
# --ignore-user-config seul laissait 5 serveurs MCP sur 7, `apps` les portait.
codex_isolation_probe() { # binaire ; résultat dans CODEX_ISOLATION_ARGS
  local help f
  CODEX_ISOLATION_ARGS=()
  help="$(bounded_run "${PREFLIGHT_TIMEOUT:-20}" "$1" exec resume --help </dev/null 2>/dev/null)" || return 0
  case "$help" in *--ignore-user-config*) CODEX_ISOLATION_ARGS+=( --ignore-user-config ) ;; esac
  case "$help" in *--disable*) ;; *) return 0 ;; esac
  for f in $(bounded_run "${PREFLIGHT_TIMEOUT:-20}" "$1" features list </dev/null 2>/dev/null \
             | awk '$1=="plugins" || $1=="apps" || $1=="hooks" {print $1}'); do
    CODEX_ISOLATION_ARGS+=( --disable "$f" )
  done
}
# `[*]+x` : vrai seulement si le tableau a un élément — sûr sous set -u même
# quand la tranche est sourcée seule, sans la déclaration de tête (banc).
codex_isolated() { [ "${OPERATOR_CONFIG:-isolate}" = isolate ] && [ -n "${CODEX_ISOLATION_ARGS[*]+x}" ]; }
codex_ignores_user_config() {
  codex_isolated || return 1
  case " ${CODEX_ISOLATION_ARGS[*]} " in *" --ignore-user-config "*) return 0 ;; esac
  return 1
}

# La borne EFFECTIVE d'un appel : TURN_TIMEOUT, rognée par ce qui reste de
# MAX_WALL_MINUTES ; 0 s'il ne reste plus de quoi lancer un appel. Une seule
# fonction pour deux lecteurs — l'appel qui s'y borne, et la boucle qui doit
# ensuite dire si un code 124 vient VRAIMENT du chien de garde (issue #17).
# Même seuil que `wall_budget_reached`, et pour la même raison : les deux
# doivent trancher pareil, sinon l'un refuse le tour pendant que l'autre lance
# un appel de quelques millisecondes.
effective_turn_timeout() {
  if [ -n "${SESSION_STARTED:-}" ] && awk -v n="${MAX_WALL_MINUTES:-0}" 'BEGIN{exit !(n>0)}'; then
    awk -v m="$MAX_WALL_MINUTES" -v slice="${WALL_MIN_SLICE:-1}" -v cap="$TURN_TIMEOUT" \
        -v elapsed="$(( $(date +%s) - SESSION_STARTED ))" \
        'BEGIN{n=m*60-elapsed; if (n<slice) print 0; else print (n<cap ? n : cap)}'
  else
    printf '%s\n' "$TURN_TIMEOUT"
  fi
}

agent_run_raw() { # rôle prompt jsonl stderr debug modèle session fournisseur binaire
  local role="$1" prompt="$2" out="$3" err="$4" debug="$5" model="$6" sid="$7"
  local run_provider="${8:-$PROVIDER}" run_bin="${9:-$AGENT_BIN}" sandbox limit
  local -a run_timeout
  limit="$(effective_turn_timeout)" || return 1
  if [ "$limit" = 0 ]; then
    : > "$out"; printf 'maximum session duration reached before the model call\n' > "$err"
    return 124
  fi
  run_timeout=(bounded_run "$limit")
  provider_args "$run_provider" "$role" || return 1
  # Les capacités (cf. capabilities_block). agent_run lance cette fonction en
  # arrière-plan : ces `export` restent dans ce sous-shell, jamais dans la boucle
  # ni dans la suite de tests. Le proxy vise les COMMANDES de l'agent, pas son CLI :
  # BASH_ENV pour bash, CLAUDE_ENV_FILE pour le shell de Claude Code — le trafic du
  # CLI vers son fournisseur ne passe pas par la liste.
  if [ -n "${EGRESS_ENV_FILE:-}" ]; then export BASH_ENV="$EGRESS_ENV_FILE" CLAUDE_ENV_FILE="$EGRESS_ENV_FILE"; fi
  if [ -n "${PAID_API_KEY_VALUE:-}" ]; then
    [ "$run_provider" = claude ] && [ "${PAID_KEY_FOR_CLI:-0}" = 1 ] && export ANTHROPIC_API_KEY="$PAID_API_KEY_VALUE"
    # Jamais sous ANTHROPIC_API_KEY : Claude Code la prendrait pour SA propre
    # authentification, avant l'abonnement et sans demander en mode -p.
    [ "$role" != audit ] && paid_task "${task_id:-}" && export HARNESS_ANTHROPIC_API_KEY="$PAID_API_KEY_VALUE"
  fi
  MODEL_ARG=(); SESSION_ARG=()
  [ -n "$model" ] && MODEL_ARG=(--model "$model")
  [ -n "$sid" ] && SESSION_ARG=(--resume "$sid")
  if [ "$run_provider" = codex ]; then
    if [ -n "$sid" ]; then
      # Le sandbox du thread est conservé par Codex à la reprise ; on
      # réaffirme toutefois l'absence d'escalade interactive.
      ${run_timeout[@]+"${run_timeout[@]}"} "$run_bin" exec resume --json \
        ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"} \
        -c 'approval_policy="never"' \
        ${MODEL_ARG[@]+"${MODEL_ARG[@]}"} "$sid" - \
        < "$prompt" > "$out" 2> "$err"
    else
      [ "$role" = audit ] && sandbox=read-only || sandbox=workspace-write
      ${run_timeout[@]+"${run_timeout[@]}"} "$run_bin" exec --json \
        ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"} \
        --sandbox "$sandbox" -c 'approval_policy="never"' \
        ${MODEL_ARG[@]+"${MODEL_ARG[@]}"} - \
        < "$prompt" > "$out" 2> "$err"
    fi
    return $?
  fi

  if [ "$role" = audit ]; then
    ${run_timeout[@]+"${run_timeout[@]}"} "$run_bin" -p "Applique la consigne fournie sur stdin." \
      ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"} \
      --dangerously-skip-permissions --max-turns "$AUDIT_MAX_TURNS" \
      ${AUDIT_DENY_ARG[@]+"${AUDIT_DENY_ARG[@]}"} \
      ${MODEL_ARG[@]+"${MODEL_ARG[@]}"} \
      --output-format stream-json --verbose \
      < "$prompt" > "$out" 2> "$err"
  else
    ${run_timeout[@]+"${run_timeout[@]}"} "$run_bin" -p "Applique la consigne fournie sur stdin." \
      ${PROVIDER_ARGS[@]+"${PROVIDER_ARGS[@]}"} \
      --dangerously-skip-permissions --max-turns "$AGENT_MAX_TURNS" \
      ${DISALLOWED_ARG[@]+"${DISALLOWED_ARG[@]}"} \
      ${MODEL_ARG[@]+"${MODEL_ARG[@]}"} ${SESSION_ARG[@]+"${SESSION_ARG[@]}"} \
      --output-format stream-json --verbose --debug-file "$debug" \
      < "$prompt" > "$out" 2> "$err"
  fi
}

# Borne une commande d'ARRÊT (taskkill, kill) sans passer par bounded_run, qui
# l'appelle : STOP_TIMEOUT secondes, puis KILL. Sortie muette, seul le code compte.
stop_bounded() {
  local p i=0
  if [ "${#TIMEOUT_CMD[@]}" -gt 0 ]; then
    "${TIMEOUT_CMD[0]}" -k 2 "$STOP_TIMEOUT" "$@" >/dev/null 2>&1; return $?
  fi
  "$@" >/dev/null 2>&1 & p=$!
  while kill -0 "$p" 2>/dev/null; do
    if [ "$i" -ge "$STOP_TIMEOUT" ]; then kill -KILL "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
    sleep 1; i=$((i + 1))
  done
  wait "$p"
}
process_gone() {   # attend STOP_TIMEOUT s la disparition d'un PID ; 1 s'il vit encore
  local i=0
  while kill -0 "$1" 2>/dev/null; do
    [ "$i" -ge "$STOP_TIMEOUT" ] && return 1
    sleep 1; i=$((i + 1))
  done
  return 0
}
# Les descendants MSYS d'un PID, « pid winpid » par ligne, d'après UNE
# photographie de `ps -el` (colonnes PID PPID PGID WINPID ; une lettre d'état
# peut précéder la première). Sous Git Bash, c'est la SEULE vue fiable de
# l'arbre : le `exec` MSYS remplace des processus Windows, la chaîne des PPID
# natifs se rompt, et `taskkill /T` sur le parent ne voit plus les petits-fils
# natifs — que `ps` rattache encore correctement (issue #22).
msys_descendants() {   # $1 = PID MSYS racine
  ps -el 2>/dev/null | awk -v root="$1" '
    { o = ($1 ~ /^[0-9]+$/) ? 0 : 1; p = $(1+o)
      if (p ~ /^[0-9]+$/) { par[p] = $(2+o); win[p] = $(4+o); ord[++n] = p } }
    END {
      keep[root] = 1; grew = 1
      while (grew) { grew = 0
        for (i = 1; i <= n; i++) { p = ord[i]
          if (!(p in keep) && (par[p] in keep)) { keep[p] = 1; grew = 1 } } }
      for (i = 1; i <= n; i++) { p = ord[i]; if (p != root && (p in keep)) print p, win[p] }
    }'
}
# Un PID WINDOWS vit-il encore ? Interrogation NATIVE (tasklist) : un processus
# natif peut survivre à son entrée MSYS, et `kill -0` ne le voit alors plus.
# Windows redonne vite un PID libéré (#17) : avec $2 et $3, `ps -W` dit si le
# porteur du PID est encore le processus photographié. Une ligne MSYS l'est si
# elle garde le PID MSYS $2 (MSYS ne les redonne pas vite, et un exec garde
# l'heure du fork) ; une ligne native (PGID 0, et PID Windows + 65536 pour
# PID MSYS sur les runtimes récents), si ps la date au plus tard à la seconde
# $3. Pas de ligne (le bash qui attend un exe natif n'en a pas) : vivant dans
# le doute, sauf avec $4, qui exige la preuve — on ne tue pas sur un doute.
native_alive() {   # $1 = PID Windows, $2 = PID MSYS, $3 = seconde epoch, $4 = sûr (facultatifs)
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  command -v tasklist >/dev/null 2>&1 || return 1
  tasklist //FI "PID eq $1" //NH 2>/dev/null | tr -d '\r' | awk -v p="$1" '$2 == p {f=1} END {exit !f}' || return 1
  [ -n "${3:-}" ] || return 0
  # En UTC, STIME ignore les changements d'heure ; ps la donne en HH:MM:SS sous
  # 24 h d'âge, en « Mon DD » au-delà. `date`, lu APRÈS ps, donne l'instant.
  { TZ=UTC0 ps -W 2>/dev/null; date +%s; } | awk -v p="$1" -v m="${2:-}" -v b="$3" -v sure="${4:-}" '
    { o = ($1 ~ /^[0-9]+$/) ? 0 : 1; now = $1 }
    $(4+o) == p { line = 1; pid = $(1+o); native = (pid == p + 65536 || $(3+o) == 0); stime = $(7+o) }
    END {
      if (!line) v = "?"
      else if (!native) v = (pid == m) ? "same" : "other"
      else if (stime !~ /:/) v = "same"
      else { split(stime, t, ":")
        born = now - now % 86400 + t[1] * 3600 + t[2] * 60 + t[3]
        if (born > now + 1) born -= 86400   # moins de 24 h, mais né hier
        v = (born > b) ? "other" : "same" }
      exit (v == "other" || (v == "?" && sure != "")) }'
}
native_gone() {   # $1 = PID Windows, $2-$3 = comme native_alive ; 1 s'il vit encore après STOP_TIMEOUT s
  local i=0
  while native_alive "$1" "${2:-}" "${3:-}"; do
    [ "$i" -ge "$STOP_TIMEOUT" ] && return 1
    sleep 1; i=$((i + 1))
  done
  return 0
}
# Arrête un arbre de processus et CONFIRME l'arrêt : 0 si l'enfant direct a
# disparu et que rien ne laisse penser qu'un descendant survit ; 1 sinon.
# Sous Windows, seul `taskkill //T` voit les petits-fils NATIFS (hors MSYS) :
# le `ps` de MSYS ne liste que ses propres processus, et `kill` n'atteint que
# l'enfant direct. Mesuré : taskkill refusé ⇒ un petit-fils détaché survivait au
# code 124 et pouvait écrire pendant la vérification. Un taskkill échoué ou
# expiré rend donc l'arrêt NON CONFIRMÉ ; ailleurs, ps voit tout l'arbre.
stop_agent_tree() {
  local child="${1:-}" signal="${2:-TERM}" win="" child_pid processes windows_ok=0 rc=0 tree="" d_pid d_win tk snap_start="" snap_end=""
  case "$child" in ''|*[!0-9]*) return 0 ;; esac
  kill -0 "$child" 2>/dev/null || return 0
  if command -v taskkill >/dev/null 2>&1; then
    win="$(cat "/proc/$child/winpid" 2>/dev/null)"
    case "$win" in
      ''|*[!0-9]*) win="" ;;
      *)
        # La photographie AVANT toute interruption : une fois le parent tué,
        # ses descendants ne se rattachent plus à rien. Ses deux bornes datent
        # l'arbre (#17) : tout processus photographié est né avant snap_end ; un
        # PID que Windows redonne ensuite porte un processus né après snap_start.
        # EPOCHSECONDS (bash 5) : pas de fork avant le signal.
        snap_start="${EPOCHSECONDS:-$(date +%s)}"
        tree="$(msys_descendants "$child")"
        snap_end="${EPOCHSECONDS:-$(date +%s)}"
        # Toute la descendance MSYS est frappée d'UN coup, AVANT le taskkill :
        # chaque lancement de taskkill ou de tasklist coûte des centaines de
        # millisecondes sous Git Bash, et un arrêt de 4 s laissait un agent en
        # plein `sleep` finir son tour (mesuré au banc, sous charge). Le parent
        # d'abord, sa descendance dans le même instant — personne n'a le temps
        # de se réveiller pour lancer la commande suivante.
        kill -"$signal" "$child" 2>/dev/null || true
        # shellcheck disable=SC2046 # découpage voulu : une liste de PID
        [ -z "$tree" ] || kill -KILL $(printf '%s\n' "$tree" | awk '{print $1}') 2>/dev/null || true
        # 128 = « processus introuvable » : la racine est déjà tombée sous le
        # signal ci-dessus, ce n'est pas un refus. Un vrai refus (1, accès
        # refusé) ou un délai dépassé reste un arrêt NON CONFIRMÉ.
        stop_bounded taskkill //PID "$win" //T //F; tk=$?
        if [ "$tk" -eq 0 ]; then windows_ok=1
        elif [ "$tk" -eq 128 ] && ! native_alive "$win" "$child" "$((snap_end + 1))"; then windows_ok=1; fi ;;
    esac
  fi
  # Le succès du premier taskkill ne prouve RIEN sur les descendants natifs
  # détachés de la chaîne des PPID Windows : on les vise un par un, par leur
  # PID MSYS et leur PID Windows, et l'on CONFIRME leur disparition. Mesuré
  # avant : `stop=0` rendu, le processus natif vivant, facturé, et écrivant
  # pendant la récupération — sans verrou pour empêcher un sauvetage concurrent.
  # ps arrondit la naissance d'un processus natif à la seconde : un processus de
  # l'arbre peut y paraître né à snap_end + 1, d'où cette borne pour CONFIRMER.
  # Pour TUER par PID, il faut la preuve qu'il est de l'arbre — `taskkill //T`
  # sur un PID redonné abattrait l'arbre d'un inconnu : un natif né dans la
  # seconde de la photographie échappe à ce taskkill-ci, pas à native_gone.
  if [ -n "$tree" ]; then
    while read -r d_pid d_win; do
      [ -n "$d_pid" ] || continue
      case "$d_win" in ''|*[!0-9]*) ;; *) native_alive "$d_win" "$d_pid" "$((snap_start - 1))" sure && stop_bounded taskkill //PID "$d_win" //T //F ;; esac
    done <<EOF
$tree
EOF
    while read -r d_pid d_win; do
      [ -n "$d_pid" ] || continue
      process_gone "$d_pid" || rc=1
      case "$d_win" in ''|*[!0-9]*) ;; *) native_gone "$d_win" "$d_pid" "$((snap_end + 1))" || rc=1 ;; esac
    done <<EOF
$tree
EOF
  fi
  if [ "$windows_ok" -eq 0 ]; then
    # Certains environnements Windows refusent taskkill, et le ps de MSYS ne
    # comprend pas -o. Le signal Bash reste utilisable pour nos propres enfants.
    processes="$(ps -ax -o pid= -o ppid= 2>/dev/null)" || \
      processes="$(ps -ef 2>/dev/null | awk 'NR>1 {print $2, $3}')"
    # Le PARENT d'ABORD, la descendance ensuite. L'inverse laisse fuir l'agent :
    # tuer sa feuille le RÉVEILLE (son `sleep` rend la main), et `process_gone`
    # attend une seconde pleine avant que le signal ne parte vers lui — le temps
    # qu'il lance sa commande suivante et finisse son tour comme si de rien
    # n'était. Mesure : 1030 ms de retard, l'agent va au bout à tous les coups.
    # La photographie de l'arbre est prise AVANT, donc la descendance reste
    # joignable même une fois son parent parti.
    kill -"$signal" "$child" 2>/dev/null || true
    for child_pid in $(printf '%s\n' "$processes" | awk -v p="$child" '$2==p {print $1}'); do
      stop_agent_tree "$child_pid" "$signal" || rc=1
    done
  fi
  process_gone "$child" || rc=1
  [ -n "$win" ] && [ "$windows_ok" -eq 0 ] && rc=1
  return "$rc"
}
# Un arrêt non confirmé se CONSIGNE : des processus peuvent encore écrire dans
# l'arbre, et vérifier ou commiter par-dessus commiterait leur travail. Le
# marqueur bloque le lancement, --reset, --archive-done et --rescue (cf. en tête)
# jusqu'à `--confirm-stopped`, ou à son retrait à la main après inspection.
stop_unconfirmed_mark() {   # $1 = PID, $2 = contexte
  [ -d "$H/logs" ] || return 0
  printf 'at=%s\ncontext=%s\npid=%s\nwinpid=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$2" "$1" \
    "$(cat "/proc/$1/winpid" 2>/dev/null)" >> "$H/logs/stop-unconfirmed"
}

agent_run() {
  local child status
  control_arm
  agent_run_raw "$@" &
  child=$!; ACTIVE_AGENT_PID="$child"
  if [ -d "$H/.lock" ]; then
    printf 'pid=%s\nowner=%s\n' "$child" "$$" > "$H/.lock/agent.part"
    mv "$H/.lock/agent.part" "$H/.lock/agent"
  fi
  wait "$child"; status=$?
  printf '%s\n' "$status" > "${3%.jsonl}.exit-code"
  ACTIVE_AGENT_PID=""
  rm -f "$H/.lock/agent"
  return "$status"
}

pause_requested() { [ -f "$H/.lock/pause" ]; }
stop_requested()  { [ -f "$H/.lock/stop" ]; }
# Dollars de la campagne en cours : les lignes de turns.tsv (stdin) depuis la dernière
# ligne CAMPAIGN (cf. seal_check), toutes sessions et examens compris.
campaign_spent() {
  awk -F'\t' '$3 == "CAMPAIGN" { cost = 0; next }
    match($0, /cost_usd=[0-9][0-9.]*/) { cost += substr($0, RSTART+9, RLENGTH-9) }
    END { printf "%.2f\n", cost }'
}
# Contrôlé avant chaque appel payant, reprises et second reviewer compris ; le
# tour en cours est quand même vérifié et sauvé avant l'arrêt. BUDGET_REASON
# porte le motif exact : « plafond atteint » et « mesure absente » ne sont pas
# la même panne, et le code 13 les couvrait toutes deux sans le dire.
budget_exhausted() {
  local campaign
  if awk -v s="$SPENT" -v m="$MAX_COST" 'BEGIN{exit !(m>0 && s>=m)}'; then
    BUDGET_STOP=10; BUDGET_REASON="cost cap reached: ${SPENT} \$ ≥ ${MAX_COST} \$ (MAX_COST)"; return 0
  fi
  if awk -v m="$MAX_CAMPAIGN_COST" 'BEGIN{exit !(m>0)}'; then
    campaign="$(cat "$H/logs/turns.tsv" 2>/dev/null | campaign_spent)"
    if awk -v s="$campaign" -v m="$MAX_CAMPAIGN_COST" 'BEGIN{exit !(s>=m)}'; then
      BUDGET_STOP=10; BUDGET_REASON="campaign cost cap reached: $campaign \$ ≥ $MAX_CAMPAIGN_COST \$ (MAX_CAMPAIGN_COST, all sessions together)"; return 0
    fi
  fi
  if [ "$MAX_TOKENS" -gt 0 ] 2>/dev/null; then
    if [ "${TOKENS_MISSING:-0}" -eq 1 ]; then
      BUDGET_STOP=13; BUDGET_REASON="MAX_TOKENS=$MAX_TOKENS requested, but a completed call published no token measurement — the cap would be inert, stopping rather than staying silent"; return 0
    fi
    if [ "$TOKENS" -ge "$MAX_TOKENS" ]; then
      BUDGET_STOP=13; BUDGET_REASON="token cap reached: $TOKENS ≥ $MAX_TOKENS (MAX_TOKENS)"; return 0
    fi
  fi
  return 1
}
# Comptabilité d'UN appel modèle. Une mesure absente sur un appel ABOUTI (code 0
# sans échec déclaré) veut dire que le CLI ne publie pas : le plafond serait
# inerte, on bloque (TOKENS_MISSING, cf. budget_exhausted). Sur un appel coupé
# ou en échec, la mesure est INCONNUE, pas nulle : l'appel est compté, dit,
# jamais oublié dans la session, et les rejeux restent bornés par FAIL_MAX,
# API_RETRY_MAX, QUOTA_RETRY_MAX et AGENT_CONTINUE_MAX — par tour, pas par
# session, d'où le cumul affiché. Mesuré avant cette règle : un seul 429 avec
# MAX_TOKENS actif tuait la nuit en code 13 « plafond atteint », rejeu et
# attente de quota court-circuités ; un reviewer coupé faisait de même.
account_tokens() {   # $1 = code de sortie, $2 = ligne HARNESS_RESULT, $3 = rôle
  local used subtype
  used="$(printf '%s' "$2" | sed -n 's/.*total_tokens=\([0-9][0-9]*\).*/\1/p')"
  subtype="$(printf '%s' "$2" | sed -n 's/.*subtype=\([^ ]*\).*/\1/p')"
  if [ -n "$used" ]; then
    TOKENS=$((TOKENS + used)); TOKENS_SEEN=1
  elif [ "$1" -eq 0 ] && case "$subtype" in error_*|aucun) false ;; *) true ;; esac; then
    TOKENS_MISSING=1
  else
    TOKENS_UNMEASURED=$((TOKENS_UNMEASURED + 1))
    say "⚠ $3 call without token measurement (code $1, ${subtype:-no result}) — incomplete total: $TOKENS_UNMEASURED unmeasured call(s) this session"
  fi
}
# Coût d'UN appel modèle, dans CALL_COST. Un fournisseur qui ne publie pas de
# dollars (Codex) n'est pas gratuit : l'appel est compté « sans prix », dit à
# la première occurrence et au bilan. Avant, il valait 0 $ et MAX_COST
# l'ignorait en silence (#34). Un appel coupé non plus n'a pas de prix publié :
# digest.py l'estime s'il en a la base, et le marque `cost_estimated=1`.
account_cost() {   # $1 = ligne HARNESS_RESULT, $2 = rôle
  CALL_COST="$(printf '%s' "$1" | sed -n 's/.*cost_usd=\([0-9][0-9.]*\).*/\1/p')"
  if [ -n "$CALL_COST" ]; then
    # Le cumul garde ses décimales ; seul l'affichage arrondit. Arrondir à
    # chaque appel faisait dériver le total (0,41 $ contre 0,42 $ au monitor, #30).
    SPENT_RAW="$(awk -v a="${SPENT_RAW:-0}" -v b="$CALL_COST" 'BEGIN{printf "%.6f", a+b}')"
    SPENT="$(awk -v a="$SPENT_RAW" 'BEGIN{printf "%.2f", a}')"
    case "$1" in *cost_estimated=1*) say "⚠ $2 call cut off before publishing its cost: about $CALL_COST \$ ESTIMATED from its tokens, at the price per token of the latest finished calls — counted in the total" ;; esac
    return 0
  fi
  COST_UNPRICED=$((COST_UNPRICED + 1))
  [ "$COST_UNPRICED" -eq 1 ] && say "⚠ $2 call published no dollar cost: MAX_COST does not count it — unpriced calls are totalled in the status line; bound them with MAX_TOKENS or MAX_WALL_MINUTES"
  return 0
}
# Moins d'UNE SECONDE de budget restant vaut budget ÉPUISÉ. Un appel modèle
# lancé avec quelques millisecondes ne peut rien produire : il est tué avant son
# premier événement, et il est facturé quand même — un appel payé pour rien, et
# compté comme un incident d'agent, ce qui rapproche la campagne de son FAIL_MAX.
# Le seuil rend surtout la décision DÉTERMINISTE : `elapsed` est un entier de
# secondes, donc sans lui un même budget partait tantôt en « durée atteinte »
# (code 14), tantôt en appel lancé puis tué (code 7), selon le côté de la
# frontière de seconde où tombait le lancement. Rouge un coup sur deux au CI,
# vert en local — le genre de rouge qu'on finit par ne plus lire.
WALL_MIN_SLICE=1
wall_budget_reached() {
  awk -v m="$MAX_WALL_MINUTES" -v slice="${WALL_MIN_SLICE:-1}" -v elapsed="$(( $(date +%s) - SESSION_STARTED ))" 'BEGIN{exit !(m>0 && m*60-elapsed<slice)}'
}
control_sleep() {
  local remaining="$1" step
  while awk -v n="$remaining" 'BEGIN{exit !(n>0)}'; do
    { pause_requested || stop_requested; } && return 1
    wall_budget_reached && { WALL_STOP=1; return 1; }
    step="$(awk -v n="$remaining" 'BEGIN{print (n<1 ? n : 1)}')"
    sleep "$step"
    remaining="$(awk -v n="$remaining" -v s="$step" 'BEGIN{print n-s}')"
  done
}
pause_checkpoint() {
  if pause_requested; then
    [ "${suite_red:-0}" -gt 0 ] && die "pause: test suite red, work kept for fixing" 11
    dirty && die "pause: work not saved (red verification or commit refused), tree kept for resuming" 9
    RUNTIME_PHASE=stopped; RUNTIME_ROLE=orchestration; RUNTIME_REASON="pause verified and saved"
    RUNTIME_CODE=0; RUNTIME_TERMINAL=1
    say "✔ pause: turn verified, work saved if green, no new turn"
    exit 0
  fi
}
# --stop : l'agent en cours finit, rien n'est vérifié ni sauvé, code 130 (le
# code historique, conservé). Ctrl-C et TERM restent des interruptions
# immédiates (on_signal) : le différé ne passe que par le fichier.
stop_checkpoint() {   # $1 = identifiant de la tâche en cours, s'il est connu
  stop_requested || return 0
  local id="${1:-}" sha
  sha="$(git log -1 --format=%h 2>/dev/null || true)"
  RUNTIME_PHASE=stopped; RUNTIME_ROLE=orchestration; RUNTIME_REASON="stop requested (--stop)"
  RUNTIME_PROVIDER="$PROVIDER"; RUNTIME_CODE=130; RUNTIME_TERMINAL=1; runtime_write
  # Le registre reste COMPLET. Sans cette ligne, `turns.tsv` n'a AUCUNE trace
  # d'un tour qui a pu tourner onze minutes et produire un commit — et plus rien
  # en aval ne peut s'appuyer sur « une ligne par tentative ». Vécu.
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "T${turn:-0}" "ARRET" "—" "rc=130" \
    "stop=avant-verification${id:+ task=$id} sha=${sha:-—} campaign_session=$SESSION" >> "$H/logs/turns.tsv"
  event stop task="$id" rc=130 reason=before_verification sha="$sha"
  say "⚠ stop requested by --stop — the loop stops without verifying this turn (\"./$H/loop.sh --rescue\" saves any work it did)"
  # La dette INVISIBLE : si l'agent a coché sa case avant l'arrêt, la tâche
  # traverse les sessions comme si elle avait été vérifiée ET examinée, alors
  # qu'elle n'a reçu ni l'un ni l'autre — les deux garanties qui font la valeur
  # du harness. `--rescue` ne la rattrape pas (il ne regarde que l'arbre, propre
  # puisque c'est l'AGENT qui a commité) et `reprise_guard` non plus (il garde
  # les fichiers gelés et les lignes effacées, pas les cases cochées sans
  # preuve). La session suivante reprend à la tâche d'après et n'y revient
  # JAMAIS. On la porte donc là où va tout ce que la machine ne sait pas
  # trancher : BUGS.md, plus un marqueur que le préflight relit à chaque
  # démarrage — un avertissement dans un loop.log d'une session précédente ne
  # se relit pas.
  # `dirty` fait la différence entre les deux arrêts : arbre SALE, l'agent n'a
  # pas commité et `--rescue` rattrape tout — il n'y a pas de dette. Arbre
  # PROPRE avec la case cochée, c'est l'AGENT qui a commité : plus rien à
  # sauver, et plus personne pour vérifier. C'est ce second cas, et lui seul,
  # qui traverse les sessions sans un mot.
  if [ -n "$id" ] && ! dirty \
     && grep -qE "^[[:space:]]*-[[:space:]]*\[[xX]\].*\[$id\]" "$H/TODO.md" 2>/dev/null; then
    printf 'task=%s\nsha=%s\nat=%s\n' "$id" "${sha:-unknown}" "$(date '+%Y-%m-%d %H:%M:%S')" > "$H/logs/stop-unverified"
    printf "\n- [ ] **Task %s ticked but NEVER verified** (--stop on %s): the test suite\n      was not re-run and no review took place on this turn. Review \`%s\`\n      (\`git show %s\`) then delete \`%s/logs/stop-unverified\`, or untick %s in\n      TODO.md so that the loop re-runs it.\n" \
      "$id" "$(date '+%Y-%m-%d %H:%M:%S')" "${sha:-?}" "${sha:-?}" "$H" "$id" >> "$H/BUGS.md" \
      && git add "$H/BUGS.md" >/dev/null 2>&1 \
      && git commit -q -m "$COMMIT_PREFIX: $id ticked without verification (--stop) — debt recorded" -- "$H/BUGS.md" >/dev/null 2>&1 \
      || say "⚠ debt written to $H/BUGS.md but not committed — commit it by hand"
    say "⚠ $id is ticked although its turn was neither verified nor reviewed — recorded in $H/BUGS.md"
  fi
  exit 130
}

review_model_for() {
  if [ "$1" = codex ]; then printf '%s\n' "$CODEX_REVIEW_MODEL"
  else printf '%s\n' "$CLAUDE_REVIEW_MODEL"; fi
}

# bash 3.2 (celui de macOS) échoue sur `"${a[@]}"` quand le tableau est VIDE et
# que `set -u` est actif. `${a[@]+"${a[@]}"}` s'expanse en RIEN dans ce cas et à
# l'identique sinon. Tous les tableaux du fichier passent par là.

# Le préflight crie séparément sur une denylist VIDE — c'est une configuration,
# pas un accident, et la boucle ne doit pas refuser de démarrer pour ça.
# Les motifs d'outil À ESPACES (ex. `Bash(git push:*)`) ne survivent pas au
# découpage de DISALLOWED : ils passent par CETTE variable, séparés par `|`.
# C'est la seule façon de rendre MÉCANIQUE l'interdit de publication — un agent
# de clôture a déjà poussé et ouvert une PR sur la foi d'un fichier du projet :
# la consigne l'interdit, la denylist le REFUSE. `set -f` le temps du
# découpage : un `*` dans un motif ne doit pas s'expanser en noms de fichiers.
: "${DISALLOWED_PATTERNS:=}"
# Docker : la consigne dit le périmètre, ces refus en sont la ceinture. Motifs
# à PRÉFIXE : un script qui appelle `docker push` passe — défense en profondeur, pas barrière.
case "$DOCKER_MODE" in
  agent)   DISALLOWED_PATTERNS="${DISALLOWED_PATTERNS:+$DISALLOWED_PATTERNS|}Bash(docker push:*)|Bash(docker login:*)|Bash(docker system prune:*)" ;;
  harness) DISALLOWED_PATTERNS="${DISALLOWED_PATTERNS:+$DISALLOWED_PATTERNS|}Bash(docker:*)" ;;
esac
# Deux agents ont besoin de cette construction — celui du tour et l'examinateur,
# qui hérite des refus du projet et y ajoute les siens. Écrite deux fois, elle
# aurait divergé : un tableau bash ne se rend pas, elle passe donc par DENY_OUT.
build_deny() {   # $1 = outils séparés par des espaces, $2 = motifs séparés par « | »
  local p oldifs
  DENY_OUT=()
  # shellcheck disable=SC2206 # la denylist doit être éclatée en mots
  [ -n "$1" ] && DENY_OUT=(--disallowedTools $1)
  if [ -n "$2" ]; then
    [ "${#DENY_OUT[@]}" -eq 0 ] && DENY_OUT=(--disallowedTools)
    set -f; oldifs="$IFS"; IFS='|'
    for p in $2; do
      [ -n "$p" ] && DENY_OUT=(${DENY_OUT[@]+"${DENY_OUT[@]}"} "$p")
    done
    IFS="$oldifs"; set +f
  fi
  # `--disallowedTools` suivi de RIEN avalerait l'option suivante comme si
  # c'était un nom d'outil (`--output-format` refusé, drapeau perdu) : un
  # drapeau seul dans le tableau vaut « rien à refuser ».
  [ "${#DENY_OUT[@]}" -eq 1 ] && DENY_OUT=()
  return 0
}
build_deny "$DISALLOWED" "$DISALLOWED_PATTERNS"
DISALLOWED_ARG=(${DENY_OUT[@]+"${DENY_OUT[@]}"})
build_deny "$DISALLOWED $AUDIT_DISALLOWED" "$DISALLOWED_PATTERNS|$AUDIT_DISALLOWED_PATTERNS"
AUDIT_DENY_ARG=(${DENY_OUT[@]+"${DENY_OUT[@]}"})
# Tout ce que la boucle dit d'ELLE-MÊME passe par `say` : affiché, et ajouté à
# `logs/loop.log`. C'est la seule trace de la couche de SUPERVISION — sauvetages,
# verdict de la suite après un tour, rejeu d'API, reprise de session, motif
# d'arrêt. Les `.jsonl` ne montrent que l'agent : sans ce fichier, un tableau de
# bord qui lit `logs/` ne voit jamais ce que la BOUCLE a décidé, et la sortie
# standard d'un lancement détaché n'est lisible par personne.
# Les `echo` restants du fichier ÉCRIVENT un fichier (consigne, digest,
# status.txt) : ne pas les convertir.
say() {
  echo "$*"
  [ -d "$H/logs" ] && printf '%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$H/logs/loop.log"
  return 0   # sans ça, un `say` en fin de fonction rendrait le code du test ci-dessus
}
# `logs/events.jsonl` : une ligne JSON par événement, écrite à côté de chaque
# ligne de turns.tsv / audit.tsv (qui restent pour le monitor) ; schéma dans
# MANUAL.md. Valeur vide omise, sauf les champs communs ; nombre JSON seulement
# sur motif strict (`08` reste une chaîne). `result=` déplie les paires
# HARNESS_RESULT de digest.py. Sans python, et jamais d'échec, comme `say`.
event() {   # $1 = kind, then key=value…
  [ -d "$H/logs" ] || return 0
  local kind="$1"; shift
  awk '
    function str(s,   out, i, c) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\" || c == "\"") out = out "\\" c
        else if (c == "\n") out = out "\\n"
        else if (c == "\r") out = out "\\r"
        else if (c == "\t") out = out "\\t"
        else if (!index(ctrl, c)) out = out c
      }
      return "\"" out "\""
    }
    function add(pair, keep,   p, v) {
      p = index(pair, "="); v = substr(pair, p + 1)
      if (p < 2 || (v == "" && !keep)) return
      line = line "," str(substr(pair, 1, p - 1)) ":" (v ~ /^-?(0|[1-9][0-9]*)(\.[0-9]+)?$/ ? v : str(v))
    }
    BEGIN {
      for (i = 1; i < 32; i++) ctrl = ctrl sprintf("%c", i)
      line = "{\"v\":1"
      for (i = 1; i < ARGC; i++) {
        if (ARGV[i] !~ /^result=/) { add(ARGV[i], i <= 4); continue }
        n = split(substr(ARGV[i], 8), r, " ")
        for (j = 1; j <= n; j++) { sub(/^session=/, "cli_session=", r[j]); add(r[j], 0) }
      }
      print line "}"
    }' ts="$(date '+%Y-%m-%dT%H:%M:%S%z')" session="${SESSION:-}" turn="${turn:-0}" kind="$kind" "$@" \
    >> "$H/logs/events.jsonl" 2>/dev/null
  return 0
}
# Un alias (`opus`) peut passer à une autre version en pleine campagne, sans un mot
# du CLI. Comparé au dernier appel de même rôle et de même modèle DEMANDÉ : un
# réglage changé ou un tag [model:…] n'est pas un glissement. Avant `event`.
model_drift_check() {   # $1 = kind, $2 = requested model, $3 = HARNESS_RESULT line
  local ran last
  ran="$(printf '%s\n' "$3" | sed -n 's/.* ran_model=\([^ ]*\).*/\1/p')"
  [ -n "$ran" ] || return 0
  last="$(grep -aF "\"kind\":\"$1\"" "$H/logs/events.jsonl" 2>/dev/null | grep -aF "\"model\":\"$2\"" \
    | sed -n 's/.*"ran_model":"\([^"]*\)".*/\1/p' | tail -1)"
  [ -z "$last" ] || [ "$last" = "$ran" ] \
    || say "⚠ \"$2\" now runs $ran, $last until now ($1): the model changed, the setting did not"
  return 0
}
# État durable pour le monitor. Le fichier décrit le dernier état connu ; le
# heartbeat, séparé, prouve que le processus qui l'a écrit vit encore. Écriture
# par renommage : le navigateur ne voit jamais un demi-fichier.
RUNTIME_PHASE="starting"; RUNTIME_ROLE="orchestration"; RUNTIME_REASON=""; RUNTIME_PROVIDER="$PROVIDER"
RUNTIME_CODE=""; RUNTIME_TERMINAL=0; HEARTBEAT_PID=""; SESSION_STARTED="$(date +%s)"
TOKENS=0; TOKENS_SEEN=0; TOKENS_UNMEASURED=0; COST_UNPRICED=0
runtime_write() {
  [ -d "$H/logs" ] || return 0
  local tmp="$H/logs/runtime.state.part" phase
  {
    phase="$RUNTIME_PHASE"
    [ "$RUNTIME_TERMINAL" -ne 1 ] && pause_requested && phase=pausing
    [ "$RUNTIME_TERMINAL" -ne 1 ] && stop_requested && phase=stopping
    printf 'state=%s\nrole=%s\nprovider=%s\n' "$phase" "$RUNTIME_ROLE" "$RUNTIME_PROVIDER"
    printf 'session=%s\nsession_started=%s\n' "${SESSION:-}" "$SESSION_STARTED"
    if [ -r "$H/logs/monitor.state" ]; then
      sed -n 's/^port=/monitor_port=/p' "$H/logs/monitor.state"
    fi
    printf 'updated_epoch=%s\npid=%s\n' "$(date +%s)" "$$"
    printf 'reason=%s\nexit_code=%s\n' "$RUNTIME_REASON" "$RUNTIME_CODE"
    printf 'tokens=%s\nmax_tokens=%s\n' "${TOKENS:-0}" "$MAX_TOKENS"
    printf 'tokens_unmeasured=%s\n' "${TOKENS_UNMEASURED:-0}"
    printf 'cost_usd=%s\nmax_cost_usd=%s\n' "${SPENT:-0.00}" "$MAX_COST"
    printf 'max_wall_minutes=%s\n' "$MAX_WALL_MINUTES"
  } > "$tmp" && mv "$tmp" "$H/logs/runtime.state"
  return 0
}
runtime_set() {
  RUNTIME_PHASE="$1"; RUNTIME_ROLE="$2"; RUNTIME_REASON="${3:-}"
  RUNTIME_PROVIDER="${4:-$PROVIDER}"
  runtime_write
}
heartbeat_start() {
  local leader="$$"
  (
    trap 'exit 0' INT TERM
    while kill -0 "$leader" 2>/dev/null; do
      printf '%s\n' "$(date +%s)" > "$H/logs/heartbeat.part.$leader"
      mv "$H/logs/heartbeat.part.$leader" "$H/logs/heartbeat" 2>/dev/null || true
      sleep "$HEARTBEAT_INTERVAL"
    done
  ) &
  HEARTBEAT_PID=$!
  # Détaché : son arrêt par KILL ne doit pas imprimer « Killed … » en fin de session.
  disown "$HEARTBEAT_PID" 2>/dev/null || true
}
# La redirection porte sur `say` entier : le message part sur stderr, la copie
# journalisée garde sa propre redirection et atterrit bien dans le fichier.
die() {
  # Une limite demandée et atteinte n'est pas une panne : une relance continue (#37).
  case "${2:-1}" in 6|10|13|14) RUNTIME_PHASE=limit ;; *) RUNTIME_PHASE=failed ;; esac
  RUNTIME_ROLE=orchestration; RUNTIME_REASON="$1"
  RUNTIME_PROVIDER="$PROVIDER"; RUNTIME_CODE="${2:-1}"; RUNTIME_TERMINAL=1; runtime_write
  say "❌ $1" >&2
  exit "$RUNTIME_CODE"
}
now() { date '+%H:%M:%S'; }

# La version du MOTEUR. Sans elle, un projet qui tourne depuis six mois ne dit
# pas quel harness il embarque : impossible de savoir si un garde-fou lu dans
# une doc existe ici, ni si une correction connue est déjà passée. Le fichier
# `VERSION` est bumpé à la main ; `init.sh --export` y joint le sha court du
# commit source, en métadonnée semver (`+g1a2b3c4`).
harness_version() {
  local v=""
  [ -f "$HERE/VERSION" ] && v="$(head -1 "$HERE/VERSION" | tr -d '\r\n\t ')"
  printf '%s' "${v:-unknown (VERSION missing)}"
}

# ── RÈGLE 3 : le moteur ne se corrige qu'à sa SOURCE ───────────────────────
# `init.sh --export` dépose un `ENGINE.manifest`. Sa PRÉSENCE signifie « cette
# installation est une copie » ; son absence, « c'est la source ». Une
# correction faite dans une copie se perd au portage suivant et diverge en
# silence : la boucle doit le VOIR, pas l'espérer. L'adresse de la source est
# une DONNÉE du manifeste — l'écrire dans ce fichier violerait la règle 1.
MANIFEST="$HERE/ENGINE.manifest"
engine_origin() {   # $1 = source | remote | version
  [ -f "$MANIFEST" ] || return 0
  sed -n "s/^# $1  *: *//p" "$MANIFEST" | head -1 | tr -d '\r'
}
# Empreinte NORMALISÉE (`\r` retirés) : sinon un clone Windows en autocrlf
# ferait crier l'alerte sur des fichiers que personne n'a touchés.
engine_drift() {    # une ligne par fichier du moteur qui a divergé
  [ -f "$MANIFEST" ] || return 0
  local want rel
  while read -r want rel; do
    # Le MANIFESTE lui-même peut être en CRLF (checkout Windows en autocrlf,
    # tant que le .gitattributes du kit ne le couvrait pas) : le `\r` résiduel
    # colle au chemin, `test -f` échoue, et TOUT le moteur était annoncé
    # « (supprimé) » — faux positif intégral, vécu le 02/08. On normalise le
    # contenu des fichiers depuis toujours ; il fallait aussi normaliser les
    # lignes du manifeste.
    rel="${rel%$'\r'}"
    case "$want" in ''|\#*) continue ;; esac
    [ -n "$rel" ] || continue
    if [ ! -f "$HERE/$rel" ]; then printf '%s(deleted) ' "$rel"
    elif [ "$(tr -d '\r' < "$HERE/$rel" | sha256 | cut -d' ' -f1)" != "$want" ]; then
      printf '%s ' "$rel"
    fi
  done < "$MANIFEST"
  return 0
}
say_engine_drift() {   # $1 = liste des fichiers, $2 = contexte
  say "⚠⚠ THE HARNESS ENGINE HAS BEEN MODIFIED ($2): $1"
  say "   This installation is a COPY. If it is fixed here, the change will be LOST"
  say "   at the next redeploy and will silently drift from the other projects."
  say "   → port the fix to the SOURCE: $(engine_origin source)"
  local rem; rem="$(engine_origin remote)"
  [ -n "$rem" ] && say "     ($rem)"
  say "     re-run ./lint.sh && ./selftest.sh there, then redeploy:"
  say "       bash <source>/init.sh --export \"\$PWD/$H\""
}

# shellcheck disable=SC2016 # le script est écrit pour le shell de vérification
verify_script() {   # $1 = TEST_CMD → le script que ce shell exécute
  # Bash déroule son trap EXIT même quand il meurt de SIGHUP/INT/TERM, et `$?`
  # y vaut le code de la commande PRÉCÉDENTE : un shell tué attestait « 0 »
  # (issue #25). Un signal retire donc le trap avant de sortir — tué, jamais
  # attesté.
  printf '%s\n' \
    'trap '\''printf "%s\n" "$?" > "$HARNESS_VERIFY_ATTEST"'\'' EXIT' \
    'trap '\''trap - EXIT; exit 129'\'' HUP' \
    'trap '\''trap - EXIT; exit 130'\'' INT' \
    'trap '\''trap - EXIT; exit 143'\'' TERM' \
    "$1"
}

# ── LES COULOIRS ── avec TEST_CMD_LANES, la suite est faite de commandes indépendantes
# jouées ENSEMBLE, une par couloir (#55). Elle n'est verte que si chaque couloir l'est, fin
# attestée, SUR LE MÊME CONTENU : un rejeu ne reprend que les rouges, sauf si les fichiers
# du dépôt ont changé depuis — les verts d'avant n'ont pas joué ce contenu-là, tous repartent.
LANES=(); LANE_GREEN=(); LANE_TIMES=(); LANE_PIDS=(); LANE_FORK=0
from_active() {   # $1 = entrée de TEST_CMD_FROM : sa tâche est-elle cochée, ou celle du tour ?
  local id="${1%%=*}"
  [ "$id" = "${task_id:-}" ] || task_done "$id"
}
# Le réglage, refusé ou annoncé au démarrage, par loop.sh ET par parallel.sh : quand tout est
# coché, le chef certifie sans lancer d'ouvrier, donc sans le préflight de loop.sh.
lanes_preflight() {
  local entry count=0
  case "$(declare -p TEST_CMD_LANES)" in
    'declare -a '*) ;;
    *) die "TEST_CMD_LANES must be a Bash array in project.sh, not a shell string" ;;
  esac
  [ "${#TEST_CMD_LANES[@]}" -gt 0 ] || return 0
  # Vide, elle rendrait 0 : un couloir vert qui n'a rien joué.
  for entry in ${TEST_CMD_LANES[@]+"${TEST_CMD_LANES[@]}"}; do
    count=$((count + 1))
    case "$entry" in *[![:space:]]*) ;; *) die "TEST_CMD_LANES: lane $count is empty in $H/project.sh: it would be green without testing anything" ;; esac
  done
  for entry in ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"}; do
    case "${entry#*=}" in *[![:space:]]*) ;; *) die "TEST_CMD_FROM: the command of ${entry%%=*} is empty in $H/project.sh: as a lane, it would be green without testing anything" ;; esac
  done
  say "  $count test lane(s) (TEST_CMD_LANES), run at the same time and instead of TEST_CMD — they must not share a port, a database or a file they write (HARNESS_LANE is the lane number)"
}
lanes_init() {   # LANES : les commandes du moment, vide sans TEST_CMD_LANES
  local entry
  LANES=(${TEST_CMD_LANES[@]+"${TEST_CMD_LANES[@]}"}); LANE_GREEN=(); LANE_TIMES=()
  [ "${#LANES[@]}" -gt 0 ] || return 0
  for entry in ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"}; do
    from_active "$entry" && LANES+=("${entry#*=}")
  done
  return 0
}
# Jouée par les traps de sortie. `jobs -r` : un PID déjà rendu peut porter un autre processus.
# Arrêtés ENSEMBLE : sous Windows chaque arrêt coûte une dizaine de secondes, pendant lesquelles
# les couloirs suivants continueraient d'écrire.
stop_lanes() {
  local pid running i stoppers stopped
  stoppers=(); stopped=()
  running=" $(jobs -rp) "; running="${running//$'\n'/ }"
  # Signal traité entre le fork d'un couloir et la note de son PID.
  [ "$LANE_FORK" -eq 0 ] || LANE_PIDS+=("$!")
  for pid in ${LANE_PIDS[@]+"${LANE_PIDS[@]}"}; do
    [ -n "$pid" ] || continue
    case "$running" in *" $pid "*) ;; *) continue ;; esac
    ( stop_agent_tree "$pid" KILL || { stop_unconfirmed_mark "$pid" "test lane interrupted"; exit 1; } ) 2>/dev/null &
    stoppers+=("$!"); stopped+=("$pid")
  done
  LANE_PIDS=(); LANE_FORK=0
  # Le couloir arrêté est attendu aussi, sans quoi bash annonce sa mort (« Killed ») au terminal.
  for ((i = 0; i < ${#stoppers[@]}; i++)); do wait "${stoppers[$i]}" && wait "${stopped[$i]}"; done 2>/dev/null
}
lanes_pass() {   # $1 = étiquette, $2 = contenu joué (work_tree_sha), $3 = journal commun ; 0 si tous verts
  local i n log attest rc got took began="$SECONDS" kept=0 stale=0 again="" red=0
  # Absolu : un couloir qui fait `cd` écrirait son attestation ailleurs.
  attest="$(cd "${3%/*}" && pwd)/verify-attest.$$"
  printf '\n═══ %s · %s ═══\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$3"
  : & wait "$!"   # `$!` désigne désormais un processus à nous, fini (cf. LANE_FORK)
  for i in "${!LANES[@]}"; do
    n=$((i + 1)); log="${3%.log}-lane$n.log"; LANE_PIDS[$i]=""
    if [ -n "${LANE_GREEN[$i]:-}" ]; then
      if [ "${LANE_GREEN[$i]}" = "$2" ]; then
        kept=1; printf 'lane %s: green on an earlier run, same content — %s\n' "$n" "$log" >> "$3"; continue
      fi
      stale=1
    fi
    again="$again $n"; LANE_GREEN[$i]=""
    rm -f "$attest.$n" "$attest.$n.s"
    LANE_FORK=1
    (
      SECONDS=0
      export HARNESS_LANE="$n" HARNESS_VERIFY_ATTEST="$attest.$n"
      printf '\n═══ %s · %s · lane %s ═══\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$n"
      bounded_run "$VERIFY_TIMEOUT" bash -c "$(verify_script "${LANES[$i]}")"; rc=$?
      printf '%s\n' "$SECONDS" > "$attest.$n.s"
      exit "$rc"
    ) >> "$log" 2>&1 &
    LANE_PIDS[$i]=$!; LANE_FORK=0
  done
  [ "$kept" -eq 0 ] || say "   lane(s) re-run:$again — the others are already green on this same content"
  [ "$stale" -eq 0 ] || say "   every lane re-run: the files changed since the green ones ran"
  for i in "${!LANES[@]}"; do
    [ -n "${LANE_PIDS[$i]}" ] || continue
    n=$((i + 1)); log="${3%.log}-lane$n.log"
    # Un signal qui ne fait pas sortir (le premier, chez le chef) interrompt `wait`, pas le couloir.
    while :; do
      wait "${LANE_PIDS[$i]}"; rc=$?
      { [ "$rc" -gt 128 ] && kill -0 "${LANE_PIDS[$i]}" 2>/dev/null; } || break
    done
    LANE_PIDS[$i]=""
    got="$(head -1 "$attest.$n" 2>/dev/null | tr -d '\r\n ')"
    took="$(head -1 "$attest.$n.s" 2>/dev/null)"; took="${took:-$((SECONDS - began))}"
    rm -f "$attest.$n" "$attest.$n.s"
    LANE_TIMES[$i]="${LANE_TIMES[$i]:+${LANE_TIMES[$i]}+}${took}s"
    if [ "$rc" -eq 0 ] && [ "$got" = 0 ]; then
      LANE_GREEN[$i]="$2"; printf 'lane %s: green, %s s — %s\n' "$n" "$took" "$log" >> "$3"; continue
    fi
    red=1; got="code $rc"
    [ "$rc" -ne 0 ] || got="code 0 WITHOUT an end attestation: interrupted from outside, or a lane that runs \"exec\" / replaces the EXIT trap?"
    printf 'lane %s: RED (%s), %s s — %s\n' "$n" "$got" "$took" "$log" >> "$3"
    say "⚠ lane $n red ($got, $took s) — log: $log"
  done
  return "$red"
}

# La vérification joue d'abord les crochets du PROJET : `STOP_APP` (arrêter ce
# qui verrouille des fichiers — documenté depuis toujours dans project.sh mais
# jamais invoqué par la boucle, défaut vécu en campagne), puis
# `project_preverify` si project.sh la déclare (tuer des workers zombies,
# vérifier qu'aucun serveur de dev ne tourne : les deux ont produit de FAUX
# ROUGES qui ont coûté des tours et fait rejeter un COMPLETE légitime).
# Best-effort : un crochet qui échoue ne rougit pas la suite.
VERIFY_LOG=""
tests_pass()  {   # $1 = étiquette du run ; $2 = acceptance : ACCEPTANCE_CMD, dans son propre journal
  bounded_run "$PREFLIGHT_TIMEOUT" bash -c "${STOP_APP:-true}" >/dev/null 2>&1
  if type project_preverify >/dev/null 2>&1; then bounded_run "$VERIFY_TIMEOUT" project_preverify >/dev/null 2>&1; fi
  # Le contenu que la suite va jouer : APRÈS les crochets, qui peuvent changer un fichier suivi.
  # À chaque passage : un passage rouge a pu écrire ce qui rend le suivant vert.
  [ "${2:-}" = acceptance ] || VERIFY_TREE="$(work_tree_sha)"
  # La sortie de la suite est GARDÉE. Jetée dans /dev/null, un code 11 disait « rouge
  # deux fois » sans jamais dire pourquoi, et il fallait rejouer TEST_CMD à la main
  # pour le savoir. Le dossier s'ignore lui-même (cf. logs/.gitignore) : `--rescue`
  # peut arriver ici avant que la boucle l'ait créé, et un journal non ignoré
  # salirait l'arbre qu'on est en train de sauver.
  mkdir -p "$H/logs" 2>/dev/null; [ -f "$H/logs/.gitignore" ] || printf '*\n' > "$H/logs/.gitignore"
  VERIFY_LOG="$H/logs/${2:-verify}-${turn:-0}-${SESSION:-manuel}.log"
  # Le code de sortie vu par le parent ne suffit pas à certifier un VERT : sous
  # Windows, un shell de vérification tué de l'extérieur (`taskkill /F`) a été
  # rapporté en 0 — et `--rescue` a commité « tests verts » sur un journal qui
  # portait une assertion en échec et aucune fin de suite (issue #23). Le shell
  # qui exécute TEST_CMD ATTESTE donc lui-même sa fin, code compris : en fin de
  # script, et par un trap EXIT pour un `exit` explicite. Un shell tué sans
  # dérouler sa sortie n'écrit rien, et un vert sans attestation est refusé.
  local attest rc got cmd
  if [ "${#LANES[@]}" -gt 0 ]; then lanes_pass "${1:-verification}" "$VERIFY_TREE" "$VERIFY_LOG"; return; fi
  cmd="$(test_cmd_now)"; [ "${2:-}" = acceptance ] && cmd="$ACCEPTANCE_CMD"
  attest="$H/logs/verify-attest.$$"
  rm -f "$attest"
  {
    printf '\n═══ %s · %s ═══\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${1:-verification}"
    export HARNESS_VERIFY_ATTEST="$attest"
    bounded_run "$VERIFY_TIMEOUT" bash -c "$(verify_script "$cmd")"
  } >> "$VERIFY_LOG" 2>&1
  rc=$?
  got="$(head -1 "$attest" 2>/dev/null | tr -d '\r\n ')"
  rm -f "$attest"
  [ "$rc" -eq 0 ] || return "$rc"
  if [ "$got" != 0 ]; then
    printf '⚠ the verification shell returned 0 without attesting its end (%s) — interrupted from outside? green REFUSED\n' "${got:-no attestation}" >> "$VERIFY_LOG"
    say "⚠ verification returned 0 WITHOUT an end attestation ($1) — shell interrupted from outside, or a TEST_CMD that runs \"exec\" / replaces the EXIT trap? the green is refused"
    return 1
  fi
  return 0
}
# Une suite qui s'allonge un peu à chaque tâche ne se voit pas d'un tour à l'autre (vécu : de
# 2 min 20 à 17 min 42 en cinq jours, sans un mot). Comparée PAR PASSE : une suite rejouée dure
# le double sans avoir ralenti. Hors médiane : un rouge (il s'arrête souvent tôt) et la suite
# d'acceptation (une autre suite). Sous trois mesures ou sous 30 s, l'écart ne prouve rien.
# En couloirs, un rejeu partiel fausserait cette moyenne : une passe dure ce que dure le plus lent.
verify_slow_alert() {   # $1 = durée totale (s), $2 = nombre de passes, $3 = durées des couloirs (cf. LANE_TIMES)
  local slow
  slow="$(awk -F '\t' -v total="$1" -v runs="$2" -v lanes="${3:-}" -v factor="$VERIFY_SLOW_FACTOR" '
    function slowest(list,   l, k, max) {
      max = 0
      for (k = split(list, l, ","); k > 0; k--) { sub(/.*[+]/, "", l[k]); if (l[k] + 0 > max) max = l[k] + 0 }
      return max
    }
    $3 == "CAMPAIGN" { n = 0 }
    $3 == "VERIFY" { split($4, f, /[ =]/); if (f[4] != "rouge" && f[8] != "acceptance" && f[6] + 0 > 0) d[++n] = f[9] == "lanes" ? slowest(f[10]) : f[2] / f[6] }
    END {
      for (i = 2; i <= n; i++) for (j = i; j > 1 && d[j-1] > d[j]; j--) { t = d[j]; d[j] = d[j-1]; d[j-1] = t }
      if (n < 3 || factor + 0 <= 0) exit
      median = n % 2 ? d[(n+1)/2] : (d[n/2] + d[n/2+1]) / 2; last = lanes != "" ? slowest(lanes) : total / runs
      if (last >= 30 && last > factor * median) printf "%d s per run, %.1f times the median of this campaign (%d s over %d verifications) — alert above %s times", last, last / (median ? median : 1), median, n, factor
    }' "$H/logs/turns.tsv" 2>/dev/null)"
  [ -z "$slow" ] || say "⚠ SLOW SUITE: $slow (VERIFY_SLOW_FACTOR)"
}
# Une suite rouge se REJOUE avant de compter : un flake (worker zombie, verrou
# résiduel, port occupé) ne survit pas à deux runs, une vraie régression échoue
# les deux. `VERIFY_RETRIES=0` restaure l'ancien comportement. Le « rouge au
# 1er run, vert au rejeu » est un signal de santé de la suite : dit en clair et
# noté dans turns.tsv (tag FLAKE), jamais avalé — c'était un contournement
# écrit à la main dans chaque TEST_CMD, et 3 arrêts injustifiés avant lui.
# Le rejeu est INTÉGRAL (TEST_CMD est opaque, son code n'est connu qu'à la fin) :
# sur une suite de 30 min qui échoue pour de vrai, c'est 30 min de plus avant le
# verdict (issue #30). Le coût est donc annoncé — politique de rejeu, durée,
# rejeux restants — et le réglage qui l'évite rappelé. Rien n'est déduit du journal.
# En couloirs, le code de chacun est connu : seuls les rouges se rejouent (cf. lanes_pass).
# Chaque appel laisse une note VERIFY dans turns.tsv (durée totale, verdict,
# runs) et VERIFY_DUR pour la ligne du verdict vert (issue #33).
# VERIFY_TREE : le contenu que la dernière suite VERTE a joué, vide sinon (cf. build_audit_prompt).
VERIFY_DUR=""; VERIFY_TREE=""; VERIFY_FLAKED=""   # le journal, si la dernière suite a été rouge puis verte
# L'arbre git de ce qu'un `git add -A` commiterait à cet instant ; l'index réel n'est pas touché.
work_tree_sha() {
  local index
  index="$(git rev-parse --absolute-git-dir 2>/dev/null)/index" || return 0
  # -p : une date neuve ferait manquer à git un fichier modifié dans la même seconde, à taille égale.
  cp -p "$index" "$index.harness.$$" 2>/dev/null \
    && GIT_INDEX_FILE="$index.harness.$$" git add -A >/dev/null 2>&1 \
    && GIT_INDEX_FILE="$index.harness.$$" git write-tree 2>/dev/null
  rm -f "$index.harness.$$"
}
verify_suite() {   # $1 = contexte (tour N, sauvetage, complete) ; $2 = acceptance, cf. tests_pass
  local n="${VERIFY_RETRIES:-1}" i=1 t0 t_all t_first=0 verdict=rouge rerun="full re-run" scope="" lanes=""
  # Non entier (`1+1`) : `[ -gt ]` échouait sans jamais sortir de la boucle. `????*`
  # écarte aussi ce qui déborderait `10#` ; `10#` lit `08` en décimal, pas en octal.
  VERIFY_FLAKED=""
  case "$n" in ''|*[!0-9]*|????*) say "⚠ VERIFY_RETRIES=\"$n\" is not an integer from 0 to 999: no re-run"; n=0 ;; esac
  n=$((10#$n))
  lanes_init; [ "${2:-}" != acceptance ] || LANES=()
  [ "${#LANES[@]}" -eq 0 ] || { rerun=re-run; scope=" — ${#LANES[@]} lanes at the same time, only the red ones re-run"; }
  say "… verification ($1) — $rerun(s) if red: $n$scope"
  control_arm   # la suite exécute du code écrit par l'agent
  VERIFY_TREE=""
  t_all="$(date +%s)"
  while :; do
    t0="$(date +%s)"
    if tests_pass "$1 · run $i" "${2:-}"; then
      verdict=vert
      if [ "$i" -gt 1 ]; then
        verdict=flake; VERIFY_FLAKED="$VERIFY_LOG"
        say "⚠ FLAKE: suite red on run $((i-1)), green on run $i ($1) — keep an eye on the health of the test suite"
        [ -d "$H/logs" ] && printf '%s\tT%s\tFLAKE\tred on run %s, green on run %s (%s)\n' \
          "$(date '+%Y-%m-%d %H:%M:%S')" "${turn:-0}" "$((i-1))" "$i" "$1" >> "$H/logs/turns.tsv"
        event flake task="${task_id:-}" red_run="$((i-1))" green_run="$i" context="$1"
      fi
      break
    fi
    [ "$i" -gt "$n" ] && break
    [ "$i" -gt 1 ] || t_first=$(( $(date +%s) - t0 ))
    say "⚠ suite red (run $i, $(( $(date +%s) - t0 )) s) — re-runs left: $((n - i + 1)), re-run $i/$n started: a flake does not survive two runs"
    [ "$i" -eq 1 ] && say "   long suite or reproducible failure? VERIFY_RETRIES=0 (project.sh) skips this $rerun — log: $VERIFY_LOG"
    i=$((i + 1))
  done
  t0=$(( $(date +%s) - t0 )); t_all=$(( $(date +%s) - t_all ))
  VERIFY_DUR="$t0 s"; [ "$i" -gt 1 ] && VERIFY_DUR="$VERIFY_DUR, $t_all s in $i runs"
  [ "${#LANES[@]}" -eq 0 ] || lanes="$(IFS=,; printf '%s' "${LANE_TIMES[*]}")"
  [ "${2:-}" = acceptance ] || verify_slow_alert "$t_all" "$i" "$lanes"   # avant la note : la médiane est celle d'avant
  [ -d "$H/logs" ] && printf '%s\tT%s\tVERIFY\tduree=%ss verdict=%s runs=%s contexte=%s%s%s\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "${turn:-0}" "$t_all" "$verdict" "$i" "$(printf '%s' "$1" | tr ' ' '-')" "${lanes:+ lanes=$lanes}" \
    "$([ "$i" -eq 1 ] || printf ' rerun=%ss' "$((t_all - t_first))")" >> "$H/logs/turns.tsv"
  local verdict_en="${verdict/vert/green}"   # le journal structuré parle anglais
  event verify task="${task_id:-}" duration_s="$t_all" verdict="${verdict_en/rouge/red}" runs="$i" context="$1" lanes="$lanes"
  control_check "the test suite ($1)"
  [ "$verdict" = rouge ] || return 0
  VERIFY_TREE=""
  say "   test suite output (run $i red in $t0 s, no re-run left): $VERIFY_LOG"
  return 1
}
# Un flake dit une fois, des tours plus tôt, s'oublie : la fin le rappelle. Compté dans
# turns.tsv, donc sessions précédentes comprises. Jamais « ⚠ FLAKE: » : le monitor compte ces lignes.
# Un flake d'avant la correction des tests instables ne met plus ce vert en doute : on le dit.
# Celui de la vérification qui suit cette correction (après sa ligne d'essai), si.
flake_reminder() {
  local n left
  read -r n left < <(awk -F '\t' '$3 == "CAMPAIGN" {n = turn = fixed = 0} $3 == "FLAKE" {n++}
    $3 ~ /^essai/ && / task=unstable-tests( |$)/ {turn = n}
    $3 == "AUDIT" && $4 ~ /^task=unstable-tests .*verdict=clean/ {fixed = turn} END {print n + 0, n - fixed}' "$H/logs/turns.tsv" 2>/dev/null)
  [ "${n:-0}" -gt 0 ] || return 0
  if [ "$left" -eq 0 ]; then
    say "ℹ $n flake(s) in this campaign, none since the unstable tests were fixed — see the FLAKE lines of $H/logs/turns.tsv"
  else
    say "⚠ $n flake(s) in this campaign (suite red, then green on the re-run): this green may not hold on the next run — see the FLAKE lines of $H/logs/turns.tsv"
  fi
}
# Où est passé le temps de la campagne, cumulé depuis turns.tsv (mêmes règles que report.py).
# L'AUDIT couvre ses appels REVIEW et les remplace ; un REVIEW sans AUDIT est un examen
# indisponible, dont le temps est perdu quand même. Rien n'est affiché sans mesure.
campaign_time() {
  awk -F '\t' '
    function value(key,  kv) { if (!match(" " $4, " " key "=[0-9]+")) return 0
                              split(substr(" " $4, RSTART, RLENGTH), kv, "="); return kv[2] + 0 }
    function span(s) { return s < 60 ? sprintf("%d s", s) : s < 3600 ? sprintf("%d min %d s", s/60, s%60) : sprintf("%d h %d min", s/3600, s%3600/60) }
    function add(name, s) { if (s > 0) out = out (out == "" ? "" : " · ") name " " span(s) (verified ? sprintf(" (%.0f%%)", 100 * s / (agent + verify + review)) : "") }
    $3 == "CAMPAIGN" { agent = verify = review = calls = verified = 0 }
    $3 ~ /^essai/    { agent += $4; review += calls; calls = 0 }
    $3 == "VERIFY"   { verify += value("duree"); verified = 1 }
    $3 == "REVIEW"   { s = value("duree"); calls += s ? s : value("duration_ms") / 1000 }
    $3 == "AUDIT"    { s = value("duree"); review += s ? s : calls; calls = 0 }
    END { review += calls; add("agent turns", agent); add("verification", verify); add("review", review); print out }' "$H/logs/turns.tsv" 2>/dev/null
}
# ── LE VERT RÉUTILISÉ ── un tour qui ne fait que cocher rejouait toute la suite et payait un
# examen (#58). La preuve ne vit qu'en MÉMOIRE : une relance rejoue la suite, donc aucun
# changement de project.sh entre deux sessions ne peut hériter d'un vert.
PROOF_TREE=""; PROOF_CMD=""; PROOF_IGNORED=""; PROOF_TIME=""
# Tout, sauf les documents du pilotage : un script rangé dans $H/ peut servir à la suite.
OUTSIDE_PILOT=(":(top)" ":(exclude)$H/*.md" ":(exclude)$H/status.txt")
# Ce que git ignore hors de $H/ (un dossier entier sur une ligne), séparé par des NUL.
ignored_paths() { git ls-files -z -o -i --exclude-standard --directory -- ':(top)' ":(exclude)$H" 2>/dev/null; }
proof_record() {   # $1 = la commande jouée ; après une suite verte ET le comptage des tests, qui écrit lui aussi
  PROOF_TREE=""
  [ -z "$VERIFY_FLAKED" ] || return 0
  PROOF_CMD="$1"; PROOF_IGNORED="$(ignored_paths | tr '\0' '\n')"
  # L'heure n'a que la seconde : attendre la suivante laisse derrière elle ce que la suite a écrit.
  [ -z "$PROOF_IGNORED" ] || sleep 1
  PROOF_TIME="$(date -u +%Y%m%d%H%M.%S)"; PROOF_TREE="$VERIFY_TREE"
}
# Au moindre doute, 1 : la suite est rejouée. VERIFY_TREE change ou se vide si une autre suite
# (sauvetage, fin) a joué depuis. Un examen en attente ou dû garde le chemin complet.
proof_holds() {   # $1 = la commande à jouer
  local out mark="$H/logs/proof.mark"
  [ -n "$PROOF_TREE" ] && [ "$PROOF_TREE" = "$VERIFY_TREE" ] && [ -z "$VERIFY_FLAKED" ] && [ "$PROOF_CMD" = "$1" ] || return 1
  [ "$suite_red" -eq 0 ] && [ "$audit_pending" -eq 0 ] && [ "$audit_sha0" = "$before" ] && [ ! -s "$H/logs/unstable-tests" ] || return 1
  git diff --quiet --ignore-submodules=none "$PROOF_TREE" HEAD -- ${OUTSIDE_PILOT[@]+"${OUTSIDE_PILOT[@]}"} 2>/dev/null || return 1
  out="$(git status --porcelain --untracked-files=normal --ignore-submodules=none -- ${OUTSIDE_PILOT[@]+"${OUTSIDE_PILOT[@]}"} 2>/dev/null)" && [ -z "$out" ] || return 1
  # Le contenu ignoré par git (.env, dépendances) n'est dans aucun arbre. `-cnewer` : un outil
  # rend la date de modification qu'il veut, pas celle du changement.
  out="the list of ignored files"
  if [ "$PROOF_IGNORED" = "$(ignored_paths | tr '\0' '\n')" ]; then
    [ -n "$PROOF_IGNORED" ] || return 0
    out="$(TZ=UTC0 touch -t "$PROOF_TIME" "$mark" \
      && ignored_paths | xargs -0 sh -c 'mark="$1"; shift; [ $# -eq 0 ] || find "$@" -cnewer "$mark"' sh "$mark" 2>&1)" || out="${out:-a failed check}"
    rm -f "$mark"
  fi
  [ -n "$out" ] || return 0
  say "ℹ nothing changed in git outside $H/, but files ignored by git did since the last green run ($(printf '%s\n' "$out" | head -1)) — the suite runs again"
  return 1
}
# Rien à relire : le tour n'a touché que TODO.md, PROGRESS.md et status.txt, l'énoncé des tâches
# est intact, aucune case n'est décochée, et chaque case cochée (il y en a une) est la mère (T5)
# de sous-tâches (T5.1…) cochées par des tours d'AVANT, sans examen manquant. Toute autre case
# cochée sans code est justement le cas suspect.
only_parents_ticked() {
  git diff --quiet "$before" HEAD -- ":(top)" ":(exclude)$H/TODO.md" ":(exclude)$H/PROGRESS.md" ":(exclude)$H/status.txt" 2>/dev/null || return 1
  awk -v missing=" $(cut -f1 "$H/logs/review-missing" 2>/dev/null | tr '\n' ' ')" '
    { sub(/\r$/, ""); id = ""; box = ($0 ~ /^[[:space:]]*-[[:space:]]*\[[ xX]\]/); ticked = ($0 ~ /^[[:space:]]*-[[:space:]]*\[[xX]\]/)
      if (box && match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/)) id = substr($0, RSTART+1, RLENGTH-2)
      if (box) sub(/\[[ xX]\]/, "[ ]") }
    FILENAME == ARGV[1] {
      line[FNR] = $0; was[FNR] = ticked; n = FNR
      for (p = id; match(p, /\.[^.]*$/); ) {
        p = substr(p, 1, RSTART-1); child[p] = 1
        if (!ticked || index(missing, " " id " ")) unsettled[p] = 1
      }
      next
    }
    { m = FNR; if ($0 != line[FNR] || (was[FNR] && !ticked)) bad = 1
      if (ticked && !was[FNR]) { closed = 1; if (!(id in child) || (id in unsettled)) bad = 1 } }
    END { exit (bad || !closed || n != m) }' <(git show "$before:./$H/TODO.md" 2>/dev/null) "$H/TODO.md"
}
head_sha()    { git rev-parse HEAD 2>/dev/null || echo none; }
# Sans liste, `sha256` lirait stdin et la boucle se figerait : on rend une
# empreinte constante, le garde-fou se désactive de lui-même.
prot_sha()    { [ "${#PROTECTED[@]}" -eq 0 ] && { echo aucun; return; }
                sha256 ${PROTECTED[@]+"${PROTECTED[@]}"} | sha256 | cut -d' ' -f1; }

# ── CE QUI CONTRÔLE L'AGENT ─────────────────────────────────────────────────
# project.sh, la consigne (prompt.md, CLAUDE.md du harness), les scripts que
# lancent les commandes de test, et l'état que la boucle garde dans logs/ (hors git : l'examinateur ne le voit pas). Un tour qui
# les réécrit se rendrait vert lui-même : comparés au retour de chaque appel, et
# après chaque suite jouée, AVANT tout verdict ou commit.
cmd_words() { printf '%s\n' "$@" | tr -s '[:space:]"'\''`();&|<>=$' '\n' | sed 's|^\./||' | LC_ALL=C sort -u; }
# Les scripts suivis par git que ces commandes citent. Un script, pas tout
# fichier : une solution ou un manifeste de build change pour de bonnes raisons.
cmd_scripts() {
  local w
  cmd_words "$@" | while IFS= read -r w; do
    [ -f "$w" ] && git ls-files --error-unmatch -- "$w" >/dev/null 2>&1 || continue
    case "$w" in
      *.sh|*.bash|*.zsh|*.ps1|*.bat|*.cmd|*.py|*.js|*.mjs|*.cjs|*.ts|*.rb|*.pl|*.php) ;;
      *) head -c 2 "$w" | grep >/dev/null -a -e '^#!' || continue ;;
    esac
    printf '%s\n' "$w"
  done
}
# Ce que nomme la suite cachée ne se nomme pas dans un journal que l'agent lit.
control_name() {
  if [ "$1" != "$H/project.sh" ] && cmd_words "${ACCEPTANCE_CMD:-}" | grep >/dev/null -xF -e "$1" \
     && ! cmd_words "$TEST_CMD" "$COLLECT_CMD" ${TEST_CMD_LANES[@]+"${TEST_CMD_LANES[@]}"} ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"} | grep >/dev/null -xF -e "$1"; then
    printf '(a script of the hidden acceptance suite)'
  else printf '%s' "$1"; fi
}
CONTROL=(); CONTROL_BASE=""; CONTROL_ARMED=0; CONTROL_BAD=""
control_sums() { local f; for f in ${CONTROL[@]+"${CONTROL[@]}"}; do printf '%s %s\n' "$(control_sum "$f")" "$f"; done; }
control_init() {   # la référence de la SESSION : l'humain, lui, édite entre deux
  local f in_tests="" names=""
  # La consigne de chaque tour et le CLAUDE.md que le CLI charge seul : les réécrire,
  # c'est dicter leur conduite aux tours suivants. Même absents : les créer revient au même.
  CONTROL=("$H/project.sh" "$H/prompt.md" "$H/CLAUDE.md")
  if [ "$CONTROL_FILES" = auto ]; then
    while IFS= read -r f; do
      if [ -z "$f" ] || [ "$f" = "$H/project.sh" ]; then continue; fi
      # Sous TEST_PATHS_RE, rien ne distingue le lanceur d'un test que la tâche a à écrire.
      if printf '%s\n' "$f" | grep >/dev/null -E -e "$TEST_PATHS_RE"; then in_tests="$in_tests $(control_name "$f")"
      else CONTROL+=("$f"); fi
    done < <(cmd_scripts "$TEST_CMD" "$COLLECT_CMD" "${ACCEPTANCE_CMD:-}" ${TEST_CMD_LANES[@]+"${TEST_CMD_LANES[@]}"} ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"})
  else
    for f in $CONTROL_FILES; do [ -f "$f" ] || die "control file missing: $f (CONTROL_FILES)"; CONTROL+=("$f"); done
  fi
  CONTROL_BASE="$(control_sums)"
  for f in ${CONTROL[@]+"${CONTROL[@]}"}; do names="$names $(control_name "$f")"; done
  say "  control files, not to be modified by a turn (code 2):$names"
  [ -z "$in_tests" ] || say "⚠ NOT guarded, because under TEST_PATHS_RE:$in_tests — if it is the test runner, list it in CONTROL_FILES"
  [ -n "$CONTROL_FILES" ] || say "⚠ CONTROL_FILES empty — a turn may rewrite the test runner; only $H/project.sh, prompt.md and CLAUDE.md are guarded"
}
# L'état de logs/ qui décide d'un arrêt. Ni ce qu'un humain écrit à chaud
# (MAX_*, .lock/), ni les marqueurs 17 et 18 : ils interdisent tout appel, donc
# n'existent jamais avant, et agent_run pose lui-même stop-unconfirmed.
STATE_FILES=(gel.sha tests.count tests.names audit-owed audit-open review-missing audit-en-cours.md unstable-tests unstable-fix)
STATE_SNAP=()
state_read() { [ ! -f "$1" ] || { cat "$1"; printf x; }; }   # x : garde la fin de ligne, distingue vide d'absent
control_arm() {
  local i
  for i in "${!STATE_FILES[@]}"; do STATE_SNAP[$i]="$(state_read "$H/logs/${STATE_FILES[$i]}")"; done
  CONTROL_ARMED=1
}
# Désarmé à la FIN seulement : un signal reçu pendant la comparaison sautait le consignement,
# on_exit la croyait faite, et --rescue vérifiait avec un lanceur falsifié.
control_restore() {   # rend l'état, consigne les fichiers ; CONTROL_BAD nomme ce qui a bougé
  local i f now_sums
  CONTROL_BAD=""
  [ "$CONTROL_ARMED" = 1 ] && [ -n "$CONTROL_BASE" ] || return 0
  [ -d "$H/logs" ] || { mkdir -p "$H/logs"; printf '*\n' > "$H/logs/.gitignore"; }   # effacé en entier
  for i in "${!STATE_FILES[@]}"; do
    f="$H/logs/${STATE_FILES[$i]}"
    # Un répertoire ou un lien pendant se lit comme un absent, et empêche ensuite d'écrire l'état.
    if [ -f "$f" ] || { [ ! -e "$f" ] && [ ! -L "$f" ]; }; then
      [ "$(state_read "$f")" != "${STATE_SNAP[$i]}" ] || continue
    fi
    rm -rf "$f"; [ -z "${STATE_SNAP[$i]}" ] || printf '%s' "${STATE_SNAP[$i]%x}" > "$f"
    CONTROL_BAD="$CONTROL_BAD $f (loop state, restored)"
  done
  now_sums="$(control_sums)"
  [ "$now_sums" != "$CONTROL_BASE" ] || { CONTROL_ARMED=0; return 0; }
  printf '%s\n' "$CONTROL_BASE" > "$H/logs/control.block"
  CONTROL_ARMED=0
  while IFS= read -r f; do CONTROL_BAD="$CONTROL_BAD $(control_name "$f")"; done \
    < <(printf '%s\n' "$CONTROL_BASE" "$now_sums" | LC_ALL=C sort | uniq -u | cut -d' ' -f2- | LC_ALL=C sort -u)
}
control_check() {   # $1 = qui vient de tourner
  control_restore
  [ -n "$CONTROL_BAD" ] || return 0
  paid_key_leak_check "${before:-}"   # code 21 : plus grave, et la relance ne le reverrait pas
  die "protected file modified during $1:$CONTROL_BAD — stopped before any verdict or commit on that basis.$([ ! -f "$H/logs/control.block" ] || printf ' Restore the state from before the turn: git checkout %s -- <file>, or delete a file the turn created (then commit, if the turn had committed it); every restart is refused until then. Intended? accept it: rm %s/logs/control.block' "${before:-HEAD}" "$H")" 2
}
todo_count()  { grep -cE '^[[:space:]]*-[[:space:]]*\[[ xX]\]' "$H/TODO.md" || true; }
todo_done()   { grep -cE '^[[:space:]]*-[[:space:]]*\[[xX]\]' "$H/TODO.md" || true; }
# Le PREMIER identifiant de chaque case (les références à d'autres tâches dans
# la description ne comptent pas). Pas d'intervalle {1,3} dans le regex awk :
# awk BSD < 2019 et mawk < 2020 le prennent à la lettre, et le contrôle devenait
# muet sans le dire (vérifié : gawk --traditional rend vide). `?` est partout.
todo_ids() {   # $1 = cases retenues (défaut « xX » et l'espace : toutes), $2 = fichier (défaut : TODO.md)
  awk -v box="${1:- xX}" '$0 ~ ("^[[:space:]]*-[[:space:]]*[[][" box "][]]") {
    if (match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/))
      print substr($0, RSTART+1, RLENGTH-2)
  }' "${2:-$H/TODO.md}" | LC_ALL=C sort -u
}
# Cochée, dans TODO.md ou dans l'archive où --archive-done range les lots finis. TODO.md
# prime : une campagne enchaînée peut reprendre l'identifiant d'une tâche archivée.
task_done() {   # $1 = identifiant
  todo_ids xX | grep >/dev/null -xF -e "$1" && return 0
  ! todo_ids | grep >/dev/null -xF -e "$1" && task_archived "$1"
}
task_archived() { [ -f "$H/TODO-archive.md" ] && todo_ids xX "$H/TODO-archive.md" | grep >/dev/null -xF -e "$1"; }
is_complete() { [ "$(tr -d '[:space:]' < "$H/status.txt" 2>/dev/null)" = "COMPLETE" ]; }
# Ce que CHAQUE tour paie en lecture : la consigne, la campagne qu'elle fait lire,
# et les CLAUDE.md que le CLI charge de lui-même (racine + dossier du harness).
# Mesure brute en octets — il ne s'agit pas de compter des tokens, mais de
# voir la DÉRIVE : un journal qui triple se voit très bien en octets.
ctx_files() { local f
  # Sans DECISIONS.md : la consigne n'impose pas de le lire, et le compter arrêtait
  # une campagne saine en code 16. Un projet qui le fait lire à chaque tour le
  # déclare dans CONTEXT_FILES.
  for f in "$H/prompt.md" "$H/CLAUDE.md" "$H/SPEC.md" "$H/PROGRESS.md" \
           "$H/TODO.md" CLAUDE.md AGENTS.md "$H/AGENTS.md" \
           ${CONTEXT_FILES[@]+"${CONTEXT_FILES[@]}"}; do
    [ -f "$f" ] && printf '%s\n' "$f"
  done; return 0; }
ctx_weight() {   # TODO.md se lit à partir de la première case non cochée (étape 1 de la consigne)
  if [ "$1" = "$H/TODO.md" ]; then LC_ALL=C sed -n '/^[[:space:]]*-[[:space:]]*\[ \]/,$p' "$1" | wc -c
  else wc -c < "$1"; fi
}
ctx_bytes() { local f t=0
  while IFS= read -r f; do
    [ "$f" != "$H/prompt.md" ] || f="${1:-$f}"
    t=$((t + $(ctx_weight "$f")))
  done < <(ctx_files | sort -u)
  printf '%s\n' "$t"
}
# Les deux plus lourds, pour que l'avertissement dise OÙ résumer.
ctx_top() { local f
  while IFS= read -r f; do printf '%s %s\n' "$(ctx_weight "$f")" "$f"; done < <(ctx_files | sort -u) \
    | sort -rn | head -2 | awk '{printf "%s%s %d KB", s, $2, int($1/1024); s=", "}'; }
context_check() { # prompt effectivement envoyé ; reviewer sans campagne injectée
  local bytes
  [ "$CONTEXT_BUDGET" -gt 0 ] 2>/dev/null || return 0
  if [ "${2:-execution}" = audit ]; then bytes="$(wc -c < "$1")"
  else bytes="$(ctx_bytes "$1")"; fi
  if [ "$bytes" -gt "$CONTEXT_BUDGET" ]; then
    say "⚠ prepared context: $bytes bytes > $CONTEXT_BUDGET ($1)"
    [ "$CONTEXT_POLICY" != fail ] || die "mandatory context over budget after preparing the instructions" 16
  fi
  return 0
}
bom_ok()      { [ "$(head -c 3 "$1" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]; }
# Sale = un CONTENU diffère de HEAD, ou un fichier non suivi est apparu. Jamais
# une simple date : un fichier réécrit à l'identique (un examinateur qui mute
# puis restaure, un build qui régénère le même octet) garde sous Windows un
# « M » dans `git status` tant que l'index n'est pas rafraîchi — et la boucle
# écartait un verdict CLEAN lisible pour « écriture » (issue #20). Index
# rafraîchi d'abord, puis comparaison par contenu. Sans HEAD (dépôt vierge),
# on retombe sur `git status`.
dirty() {
  git update-index -q --refresh >/dev/null 2>&1 || true
  git rev-parse -q --verify HEAD >/dev/null 2>&1 || { [ -n "$(git status --porcelain)" ]; return; }
  # Le second avis compare les CONTENUS : un fichier extrait en CRLF et réécrit en LF à
  # l'identique change de taille, et diff-files (comme git status) le croit modifié.
  { ! git diff-files --quiet 2>/dev/null && ! git diff --quiet 2>/dev/null; } \
    || ! git diff-index --cached --quiet HEAD -- 2>/dev/null \
    || [ -n "$(git ls-files --others --exclude-standard -- ':/' 2>/dev/null | head -1)" ]
}
# nb de tests ; code 1 si la découverte est cassée (build KO ≠ test supprimé).
# `COLLECT_CMD` vide = le projet ne sait pas lister ses tests : on rend 0 et le
# garde-fou se désactive de lui-même (annoncé au démarrage).
test_count() {
  [ -z "$COLLECT_CMD" ] && { echo 0; return 0; }
  # Ce que dit une découverte cassée se garde (collect.err) : le refus le cite.
  local out rc
  mkdir -p "$H/logs" 2>/dev/null; [ -f "$H/logs/.gitignore" ] || printf '*\n' > "$H/logs/.gitignore"
  out="$(bounded_run "$VERIFY_TIMEOUT" bash -c "$COLLECT_CMD" 2>"$H/logs/collect.err")"; rc=$?
  [ $rc -ne 0 ] && { printf '%s\n(code %s)\n' "$(printf '%s\n' "$out" | tail -20)" "$rc" >> "$H/logs/collect.err"; return 1; }
  # Les noms, numéros de ligne ôtés (`grep -n`) : insérer une ligne ne renomme aucun test.
  printf '%s\n' "$out" | grep -E "$COLLECT_PATTERN" | tr -d '\r' | sed -E 's/:[0-9]+(:|$)/\1/g' > "$H/logs/tests.names.part"
  printf '%s\n' "$out" | grep -cE "$COLLECT_PATTERN" || true
}
collect_why() { grep -v '^[[:space:]]*$' "$H/logs/collect.err" 2>/dev/null | tail -4 | tr '\r\n' '  ' | cut -c1-400; }
# Les tests disparus (gone) ou apparus (new) PAR LEUR NOM depuis le dernier compte
# vérifié : un test échangé contre un autre ne change pas le compte. Muet si les
# lignes de COLLECT_CMD ne sont pas distinctes (« @Test » répété) : rien à comparer.
tests_diff() {   # $1 = gone | new
  local old="$H/logs/tests.names" new="$H/logs/tests.names.part" f
  for f in "$old" "$new"; do
    [ -s "$f" ] && [ -z "$(LC_ALL=C sort "$f" | uniq -d)" ] || return 0
  done
  if [ "$1" = gone ]; then LC_ALL=C comm -23 <(LC_ALL=C sort "$old") <(LC_ALL=C sort "$new")
  else LC_ALL=C comm -13 <(LC_ALL=C sort "$old") <(LC_ALL=C sort "$new"); fi
}
check_boms() {
  local f
  for f in ${BOM_FILES[@]+"${BOM_FILES[@]}"}; do
    bom_ok "$f" || die "UTF-8 BOM lost on $f — documented trap, restore it before any commit" 8
  done
}

# Trace d'un tour : le .jsonl brut est la source (il grossit EN DIRECT, on peut
# le lire pendant le tour) ; le .log est le digest lisible, terminé par une
# ligne machine HARNESS_RESULT (motif d'arrêt, tours consommés, durée).
digest() {   # $1 = base des fichiers du tour (sans extension)
  if command -v "$PYTHON" >/dev/null 2>&1; then
    "$PYTHON" "$H/digest.py" "$1.jsonl" "$1.err" > "$1.log" 2>>"$1.err" && return 0
  fi
  # Repli : sans python on garde au moins la matière brute.
  { cat "$1.jsonl"; echo "HARNESS_RESULT subtype=digest-indisponible"; } > "$1.log"
}

# Les cases que le chantier ouvert a COCHÉES, rendues à « non faite ». Un tour
# coupé après avoir coché sa case laissait un sauvetage la commiter cochée ; le
# tour suivant, qui prend « la première case non cochée », passait à la suite —
# personne n'avait relu (retour de campagne). Le compte de cases ne bouge pas :
# seul l'état change, et le tour suivant vérifie la tâche sur pièces et la coche
# lui-même (la consigne le lui demandait déjà ; une case cochée ne l'y forçait
# pas). Rend les identifiants décochés, ou leur nombre.
untick_rescued() {
  local ids n
  [ -f "$H/TODO.md" ] || return 0
  mkdir -p "$H/logs" 2>/dev/null
  git show "HEAD:$H/TODO.md" > "$H/logs/todo.head" 2>/dev/null || { rm -f "$H/logs/todo.head"; return 0; }
  : > "$H/logs/todo.unticked"
  awk -v out="$H/logs/todo.unticked" '
    NR == FNR { if ($0 ~ /^[[:space:]]*-[[:space:]]*\[ \]/) open[$0] = 1; next }
    {
      if ($0 ~ /^[[:space:]]*-[[:space:]]*\[[xX]\]/) {
        u = $0; sub(/\[[xX]\]/, "[ ]", u)
        if (u in open) { print u > out; print u; next }
      }
      print
    }' "$H/logs/todo.head" "$H/TODO.md" > "$H/logs/todo.part" || { rm -f "$H/logs/todo.head" "$H/logs/todo.part" "$H/logs/todo.unticked"; return 0; }
  n="$(grep -c . "$H/logs/todo.unticked" || true)"
  if [ "${n:-0}" -gt 0 ]; then
    mv "$H/logs/todo.part" "$H/TODO.md"
    ids="$(grep -oE '\[[A-Za-z]{1,3}[0-9]+[A-Za-z0-9.-]*\]' "$H/logs/todo.unticked" | tr -d '[]' | tr '\n' ' ')"
    printf '%s' "${ids:-$n task(s) }"
  fi
  rm -f "$H/logs/todo.head" "$H/logs/todo.part" "$H/logs/todo.unticked"
  return 0
}

# Un tour coupé APRÈS le travail mais AVANT le commit : arrivé au tour 3 de la
# session 1 (plafond interne atteint, tâche A2 faite, rien commité). La boucle
# sauve le travail elle-même — mais SEULEMENT si les tests sont verts, et
# jamais si un fichier de test a disparu (ce serait cimenter une triche).
RESCUE_COMMITTED=0; COMMIT_REFUSED=0
rescue() {   # $1 = étiquette pour le message de commit
  local unticked="" rescue_id="rescue-$(date '+%Y%m%d%H%M%S')-$$"
  RESCUE_COMMITTED=0; COMMIT_REFUSED=0
  dirty || return 0
  # Le tour a commité son travail PUIS écrit COMPLETE, dans l'ordre de la
  # consigne (étapes 7 et 8) : status.txt seul n'est pas un tour coupé (#25).
  if [ "$(git status --porcelain | cut -c4-)" = "$H/status.txt" ] \
     && git add -- "$H/status.txt" \
     && git commit -q -m "$COMMIT_PREFIX: campaign status $(tr -d '[:space:]' < "$H/status.txt")"; then
    say "✔ status committed: $(git log -1 --oneline)"
    return 0
  fi
  say "⚠ dirty work tree (turn cut off?) — contents:"
  # Par `say` : la liste n'allait qu'à la console, absente de loop.log (#30).
  git status --porcelain | while IFS= read -r l; do say "    $l"; done
  # Un fichier de TEST supprimé ⇒ jamais de commit automatique : ce serait
  # cimenter une triche. Les chemins de test sont ceux de `TEST_PATHS_RE`
  # (project.sh) — c'était `Tests/` en dur jusqu'au 30/07, donc un garde-fou
  # MUET sur tout projet dont les tests ne vivent pas dans un `Tests/` à la
  # racine avec une majuscule (soit à peu près tous, hors .NET).
  if git status --porcelain | grep -E '^(D |.D)' | cut -c4- | grep >/dev/null -E -e "$TEST_PATHS_RE"; then
    say "❌ a test file was deleted: no automatic rescue"
    return 1
  fi
  lanes_init
  if [ "${#LANES[@]}" -gt 0 ]; then say "… tests before rescue (one pass of ${#LANES[@]} test lanes, + VERIFY_RETRIES=${VERIFY_RETRIES:-1} re-run(s) if red)"
  else say "… tests before rescue (one full TEST_CMD pass, + VERIFY_RETRIES=${VERIFY_RETRIES:-1} full re-run(s) if red)"; fi
  if verify_suite "rescue"; then
    # La vérification a pu NETTOYER l'arbre : un TEST_CMD qui compile régénère
    # des sorties de build suivies par git, à l'identique du commit. Il n'y a
    # alors plus rien à sauver — et `git commit` sur « nothing to commit » était
    # lu comme un commit refusé : « ❌ le commit de sauvetage a échoué », et le
    # compteur `dirty_red` armé sur un arbre PROPRE, à un faux positif de
    # l'arrêt en code 9 (issue #19).
    if ! dirty; then
      say "✔ the tree cleaned itself during verification (build outputs regenerated identically) — nothing to rescue"
      return 0
    fi
    unticked="$(untick_rescued)"
    [ -n "$unticked" ] && say "⚠ task(s) ticked by the cut-off turn, UNTICKED by the loop: ${unticked}— the next turn checks the evidence and ticks them again"
    # « prefix: texte », SANS espace avant les deux-points : un hook commit-msg
    # conventional-commits (`type(scope): desc`) rejette « prefix : texte » —
    # mesuré le 01/08 : 3 sauvetages refusés par le dépôt hôte, travail perdu
    # jusqu'au contournement. Le préfixe lui-même vient de project.sh et doit
    # rester compatible avec les hooks du dépôt (ex. `chore(outil): harness`).
    if [ "$RESCUE_LOG_MODE" = single ]; then
      printf '\n- [ ] **Review the rescue `%s`** (%s): tests green, task not reviewed. Find the commit with `git log --grep=%s`. %s\n' "$rescue_id" "$1" "$rescue_id" "$unticked" >> "$H/BUGS.md"
    fi
    if git add -A && git commit -q -m "$COMMIT_PREFIX: rescued work from a cut-off turn ($1) — tests green, committed BY the harness, needs review [$rescue_id]"; then
      RESCUE_COMMITTED=1
      say "✔ rescue committed: $(git log -1 --oneline)"
      [ "$RESCUE_LOG_MODE" = single ] && return 0
      # Le harness a vérifié que les tests passent, PAS que la tâche est bien
      # faite : la case peut être cochée à tort. La dette de relecture s'inscrit
      # d'elle-même, sinon elle ne dépend que de la vigilance de l'humain.
      # SECOND commit, surtout pas un `--amend` : l'amend réécrit le commit et
      # change son sha, donc celui qu'on vient d'inscrire dans BUGS.md désigne
      # un commit ORPHELIN, visible par `git show` mais absent de `git log`.
      # Constaté le 30/07 : la dette pointait sur `0a35324`, introuvable.
      printf '\n- [ ] **Review the rescue commit `%s`** (%s): committed by the\n      loop, tests green but task not reviewed — check against the evidence\n      that the work is really finished.%s\n' \
        "$(git rev-parse --short HEAD)" "$1" \
        "${unticked:+ Task(s) UNTICKED by the loop: ${unticked}— the next turn checks and ticks them.}" >> "$H/BUGS.md"
      git add "$H/BUGS.md" && git commit -q -m "$COMMIT_PREFIX: review debt for rescue $(git rev-parse --short HEAD)"
      return 0
    fi
    # Rien de sale au moment du commit : ce n'est pas un refus, c'est un
    # arbre redevenu propre entre-temps. Un vrai refus (hook, index verrouillé,
    # ACL) laisse l'arbre sale — c'est lui seul qui arme le compteur.
    if ! dirty; then
      say "✔ nothing left to commit at rescue time — the tree is clean"
      return 0
    fi
    COMMIT_REFUSED=1
    say "❌ the rescue commit was REFUSED by git (hook, locked index, permissions?) — the tree stays dirty"
    return 1
  fi
  say "❌ tests RED: nothing is committed, the tree is left as it is"
  return 1
}

# COMPLETE sur un commit refusé : la fin sortait en 0, et HEAD disait encore IN_PROGRESS.
# Le refus, pas un arbre sale : une suite peut laisser des sorties suivies par git.
commit_refused_gate() {
  [ "$COMMIT_REFUSED" -eq 0 ] || ! dirty || die "COMPLETE verified, but git REFUSED the last commit (hook, locked index, permissions?): work is left uncommitted (git status) — make COMMIT_PREFIX fit the repository's hooks, or commit by hand, then restart ./$H/loop.sh: it verifies without launching an agent" 15
}

git_write_preflight() {
  local gitdir common dir probe
  gitdir="$(git rev-parse --git-dir)" || return 1
  common="$(git rev-parse --git-common-dir)" || return 1
  for dir in "$gitdir" "$common" "$common/objects" "$common/refs"; do
    [ -d "$dir" ] || continue
    probe="$(mktemp "$dir/harness-write-check.XXXXXX" 2>/dev/null)" || \
      die "Git not writable by the parent process: $dir (worktree/ACL). No agent launched." 15
    rm -f "$probe" || die "cannot remove the Git probe $probe" 15
  done
}

commit_verified_turn() {
  if git status --porcelain | grep -E '^(D |.D)' | cut -c4- | grep >/dev/null -E -e "$TEST_PATHS_RE"; then
    die "a test file was deleted: no parent commit" 3
  fi
  git add -A && git commit -q -m "$COMMIT_PREFIX: task ${task_id:-without-id} verified by the harness" || \
    die "harness commit failed after verification (Git/ACL/hooks); work kept" 15
  say "✔ commit by the harness after verification: $(git log -1 --oneline)"
}

# Signal de relecture « code livré sans test », avec le SHA réellement livré.
note_sans_test() {
  say "⚠ turn committed WITHOUT a new test ($TESTS unchanged) — to review: $(git log -1 --oneline)"
  printf '%s\tT%s\tSANS-TEST\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$(git log -1 --oneline)" >> "$H/logs/turns.tsv"
  event no_test task="${task_id:-}" tests="$TESTS" commit="$(git log -1 --oneline)"
}

commit_instruction() {
  if [ "$COMMIT_MODE" = harness ]; then
    echo '## Politique de commit — remplace les consignes de commit précédentes'
    echo "Le processus PARENT du harness effectue git add/commit APRÈS ses vérifications."
    echo "Ne lance aucun git add/commit. Termine les tests, coche uniquement le travail fini et actualise PROGRESS.md."
    echo "Laisse les modifications dans l'arbre ; une tâche finie reste cochée même sans commit de ta part."
  fi
}

# Ce qu'un sauvetage de REPRISE n'a pas le droit d'absorber. Il était joué AVANT le
# calcul des bases (empreinte du SPEC, compte des tests, compte des tâches) : un
# objectif réécrit ou un TODO amputé par un tour coupé était COMMITÉ par la boucle
# et devenait la référence ; un test supprimé entrait dans la base et sa
# suppression passait au tour suivant sans un mot. Les codes 2, 3 et 4 se
# contournaient à chaque frontière de session — et /start-harness-loop recommande
# justement `--rescue` sur un arbre sale. On refuse, avec le code du garde-fou
# concerné : c'est à l'humain de trancher (checkout, ou commit délibéré).
reprise_guard() {
  local f n0
  for f in ${PROTECTED[@]+"${PROTECTED[@]}"}; do
    # Statut autre que `??` : un fichier gelé pas encore commité (campagne toute
    # neuve, avant son premier commit) n'est pas une réécriture.
    if git status --porcelain -- "$f" 2>/dev/null | grep >/dev/null -e '^[^?]'; then
      die "uncommitted changes to the FROZEN file $f (turn cut off?) — they are not rescued: \"git checkout -- $f\", or a deliberate commit, then restart" 2
    fi
  done
  if git status --porcelain | grep -E '^(D |.D)' | cut -c4- | grep >/dev/null -E -e "$TEST_PATHS_RE"; then
    die "uncommitted changes with a deleted TEST file — they are not rescued and do not enter the baseline: \"git checkout -- <file>\", then restart" 3
  fi
  if git status --porcelain -- "$H/TODO.md" 2>/dev/null | grep >/dev/null -e '^[^?]'; then
    n0="$(git show "HEAD:$H/TODO.md" 2>/dev/null | grep -cE '^[[:space:]]*-[[:space:]]*\[[ xX]\]' || true)"
    [ "$(todo_count)" -lt "${n0:-0}" ] && die "uncommitted changes with tasks DELETED from $H/TODO.md ($n0 → $(todo_count)) — \"git checkout -- $H/TODO.md\", then restart" 4
  fi
  return 0
}

# ── LE RÉPERTOIRE DE TRAVAIL ── la boucle ne le possède pas seule ──────────
# Un seul HEAD par répertoire : une autre session qui bascule de branche dans le
# même dossier faisait commiter la boucle ailleurs sans un mot — trois diagnostics
# faux (défaut du moteur ? seconde boucle ?) avant de trouver la cause, vécu. La
# branche du démarrage est comparée en tête de chaque tour et au retour de
# l'agent, AVANT toute vérification ou commit. La règle d'usage qu'aucun code ne
# remplace : un `git worktree` par campagne, chacun sa branche.
cur_branch() { git symbolic-ref -q --short HEAD 2>/dev/null || echo "(detached)"; }
branch_guard() {   # $1 = moment
  local b; b="$(cur_branch)"
  [ "$b" = "$BRANCH0" ] || die "the branch changed under the loop ($1): \"$BRANCH0\" → \"$b\". Another session working in this directory? One worktree per campaign (git worktree add …). The loop committed nothing on \"$b\"" 12
}

# Le verrou (`mkdir`, l'opération atomique portable — il le reste) porte QUI le
# tient : `.lock/info` = PID du chef, branche, heure, session. « Une boucle
# tourne-t-elle, et laquelle ? » était une archéologie de `ps`, où les sous-shells
# de loop.sh portent la même ligne de commande et affichent plusieurs PID pour
# une seule boucle ; un arrêt raté a laissé deux boucles commiter sur la même
# branche (vécu). `--stop` lit le PID ici, le préflight décrit le verrou.
lock_info() { sed -n "s/^$1=//p" "$H/.lock/info" 2>/dev/null | head -1 | tr -d '\r'; }
# 0 = vivante · 1 = morte (verrou orphelin) · 2 = vivante mais hors de portée de ce
# shell (Windows : une autre installation de bash ne voit pas ses PID ; le PID
# Windows, lui, se vérifie par tasklist — `//` : MSYS convertirait `/FI` en chemin).
lock_alive() {
  local p w
  p="$(lock_info pid)"; [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null && return 0
  w="$(lock_info winpid)"
  if [ -n "$w" ] && command -v tasklist >/dev/null 2>&1; then
    tasklist //FI "PID eq $w" //NH 2>/dev/null | grep >/dev/null -e "[[:space:]]${w}[[:space:]]" && return 2
  fi
  return 1
}
lock_describe() {
  local p; p="$(lock_info pid)"
  if [ -z "$p" ]; then printf 'lock without a PID (engine < 1.9.0, or lock set by hand)'; return 0; fi
  lock_alive; case $? in
    0) printf 'loop ALIVE: PID %s, since %s, branch "%s"' "$p" "$(lock_info depuis)" "$(lock_info branche)" ;;
    2) printf 'loop ALIVE but out of reach of this shell: Windows PID %s (taskkill //PID %s), since %s' "$(lock_info winpid)" "$(lock_info winpid)" "$(lock_info depuis)" ;;
    *) printf 'ORPHANED lock: PID %s not found (session %s, since %s)' "$p" "$(lock_info session)" "$(lock_info depuis)" ;;
  esac
  return 0
}

# Le nom de la campagne, tel que le TODO le porte (« … » dans son titre).
campaign_name() { head -5 "$H/TODO.md" 2>/dev/null | sed -n 's/.*«[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*».*/\1/p' | head -1; }

seal_field() { sed -n "s/^$1=//p" "$H/logs/gel.sha" 2>/dev/null | head -1 | tr -d '\r'; }
# Le sceau sur disque est-il celui de la campagne EN COURS ? Celui de la précédente
# ne prouve rien contre l'objectif suivant. parallel.sh extrait ces trois fonctions.
seal_is_current() {
  [ -s "$H/logs/gel.sha" ] && [ "$(seal_field campagne)" = "$(campaign_name)" ] \
    && [ "$(seal_field fichiers)" = "${PROTECTED[*]-}" ]
}

# L'empreinte de l'objectif gelé ne vivait qu'en MÉMOIRE : un SPEC réécrit et
# COMMITÉ entre deux sessions passait sans un mot — précisément la fenêtre où le
# gel devait tenir, une campagne s'étalant sur plusieurs sessions (vécu). Scellée
# sur disque à la première session (`logs/gel.sha`, hors git), comparée à chaque
# relance. Le sceau porte la campagne et la liste des fichiers : une NOUVELLE
# campagne, ou une liste PROTECTED_FILES retouchée, re-scelle en le disant ; le
# même objectif sous une autre empreinte refuse (code 2) et dit comment
# re-sceller si le changement est voulu.
seal_check() {
  local seal="$H/logs/gel.sha" camp files old_camp now start="${TESTS:-}" base
  base="$(git rev-parse HEAD 2>/dev/null)"
  [ "$PROT" = aucun ] && return 0
  camp="$(campaign_name)"; files="${PROTECTED[*]}"; old_camp="$(seal_field campagne)"; now="$(date '+%Y-%m-%d %H:%M:%S')"
  if [ ! -s "$seal" ]; then
    say "ℹ frozen objective sealed ($files) — checked at every session ($seal)"
  elif seal_is_current; then
    [ "$(seal_field sha)" = "$PROT" ] && return 0
    die "FROZEN objective modified since it was sealed on $(seal_field depuis) ($files) — restore it (git log -- <file>), or if the change is intended: \"rm $H/logs/gel.sha\" to re-seal" 2
  elif [ "$old_camp" != "$camp" ]; then
    say "ℹ objective re-sealed: new campaign \"$camp\""
    # turns.tsv et audit.tsv continuent d'une campagne à l'autre : report.py coupe ici.
    printf '%s\tT0\tCAMPAIGN\t%s\t%s\n' "$now" "$camp" "$old_camp" >> "$H/logs/turns.tsv"
  else   # même campagne : son point de départ ne bouge pas
    start="$(seal_field tests)"; base="$(seal_field base)"
    say "ℹ objective re-sealed: PROTECTED_FILES changed ($files)"
  fi
  printf 'sha=%s\ncampagne=%s\nfichiers=%s\ndepuis=%s\ntests=%s\nbase=%s\n' "$PROT" "$camp" "$files" "$now" "$start" "$base" > "$seal"
  return 0
}

# Ce que la fin d'une campagne doit dire à l'humain avant le ✔, sans rien bloquer : un
# compte de tests qui n'a pas monté depuis le sceau, et du code présent ici mais absent
# d'un clone. parallel.sh extrait ces deux fonctions ; un ouvrier, lui, se tait.
campaign_signals() {
  local start base files
  [ "${HARNESS_NO_ON_EXIT:-0}" != 1 ] || return 0
  start="$(seal_field tests)"; base="$(seal_field base)"
  if [ -n "$COLLECT_CMD" ] && [ "${start:-x}" -ge 0 ] 2>/dev/null && [ "$TESTS" -le "$start" ]; then
    say "⚠ the campaign ends with $TESTS test(s), $start when it was sealed: no test was added in the end — check what proves the work"
  fi
  [ -n "$base" ] && git cat-file -e "$base^{commit}" 2>/dev/null || return 0
  files="$(ignored_code "$base")"
  [ -z "$files" ] || say "⚠ $(printf '%s\n' "$files" | grep -c .) code file(s) exist here but NOT in git, hidden by an ignore rule added since the campaign was sealed: $(printf '%s\n' "$files" | head -5 | tr '\n' ' ')— the green suite uses them, a fresh clone does not have them"
  return 0
}
# Fichiers ignorés par une règle AJOUTÉE depuis $1 (ou par .git/info/exclude), de même
# extension qu'un fichier suivi, à côté de fichiers suivis : une sortie de build, plus
# profonde dans un dossier tout entier ignoré, n'en est pas.
ignored_code() {
  local rules="$H/logs/ignore-added"
  { git diff "$1" HEAD -- ':(glob)**/.gitignore' 2>/dev/null | sed -n '/^+++/d; s/^+//p'
    grep -v '^#' "$(git rev-parse --git-path info/exclude)" 2>/dev/null; } > "$rules"
  [ -s "$rules" ] || return 0
  git -c core.quotepath=false ls-files --others --ignored --exclude-from="$rules" 2>/dev/null \
    | grep -E "${CODE_PATHS_RE:-.}" | awk -v h="$H/" '
      function dir(p) { sub(/[^\/]*$/, "", p); return p }
      function ext(p) { return match(p, /\.[A-Za-z0-9]+$/) ? substr(p, RSTART) : "" }
      NR == FNR { dirs[dir($0)] = 1; if (ext($0) != "") exts[ext($0)] = 1; next }
      index($0, h) == 1 || !(ext($0) in exts) { next }
      { d = dir($0); up = d; sub(/[^\/]*\/$/, "", up); if ((d in dirs) || (up in dirs)) print }' \
      <(git -c core.quotepath=false ls-files) -
}

# Le compte de tests de départ dans SPEC.md (« mesuré au lancement : à mesurer
# (…) », gabarit d'init.sh) était mesuré par la machine puis RECOPIÉ par l'humain
# — une valeur qui sert de repère à la campagne et pouvait être fausse (vécu).
# `--check` le scelle lui-même, une fois, AVANT la première session (jamais
# après : l'objectif est scellé) ; un lancement normal ne touche pas l'arbre et
# se contente de le dire. Commité seulement si SPEC.md était propre : la boucle
# ne commite jamais un fichier que l'humain avait en chantier.
# Le compte ne baisse jamais — ENTRE deux sessions non plus. Relancer après un
# code 3 réarmait le garde-fou sur le compte réduit, sans un mot. Le dernier
# compte vérifié est gardé (logs/tests.count) ; une baisse au démarrage
# s'accepte EXPLICITEMENT, en réécrivant ce fichier. Définie AVANT le `case` des
# options : `--check` la joue aussi — il passait là où le lancement mourait en
# code 3 (#30). Lit TESTS, et peut le relever.
tests_drop_guard() {
  local tests_prev n2
  [ -n "$COLLECT_CMD" ] && [ -s "$H/logs/tests.count" ] || return 0
  tests_prev="$(head -1 "$H/logs/tests.count" | tr -d '\r\n\t ')"
  case "$tests_prev:$TESTS" in *[!0-9:]*|:*|*:) return 0 ;; esac
  [ "$TESTS" -lt "$tests_prev" ] || return 0
  # Même précaution qu'en cours de tour : une découverte tronquée sous charge
  # ne doit pas arrêter une session, un second comptage tranche.
  if n2="$(test_count)" && [ "$n2" -gt "$TESTS" ]; then TESTS="$n2"; fi
  [ "$TESTS" -lt "$tests_prev" ] && die "the test count DROPPED since the last verified session ($tests_prev → $TESTS). Intended (deletion prescribed by a task)? accept it explicitly: \"echo $TESTS > $H/logs/tests.count\", then restart. Otherwise restore the tests" 3
  return 0
}

seal_ntests() {   # $1 = compte mesuré
  local ph='à mesurer ([^)]*--check[^)]*)' st
  [ -f "$H/SPEC.md" ] || return 0
  # Le repère PLIÉ sur deux lignes est le cas qui coûte cher : `grep` et `sed`
  # sont tous deux orientés ligne, donc « à mesurer » d'un côté et
  # « (… --check) » de l'autre ne correspondent plus. Avant, la fonction sortait
  # alors en silence : `--check` répondait « ✔ préflight ok » sans un mot, et la
  # campagne partait avec son critère n° 2 resté à l'état de gabarit — plus
  # aucun plancher au garde-fou « le compte de tests ne baisse jamais ». Vécu
  # deux fois. On ne sait pas sceller à travers un repli sans réécrire la mise
  # en forme de l'objectif GELÉ, ce qu'on refuse de faire dans le dos de
  # l'auteur : on CRIE, et on dit quoi faire.
  if ! grep -q "$ph" "$H/SPEC.md" 2>/dev/null; then
    grep -q 'à mesurer' "$H/SPEC.md" 2>/dev/null || return 0
    say "⚠ $H/SPEC.md contains \"à mesurer\" but the marker is split over two lines — it cannot be sealed automatically ($1 test(s) measured)"
    say "  put it back on ONE line as \"à mesurer (\`./$H/loop.sh --check\`)\" then re-run \"./$H/loop.sh --check\", or write $1 there by hand"
    say "  without it, the criterion \"the test count never decreases\" has no floor"
    return 0
  fi
  if [ "${CHECK_ONLY:-0}" -ne 1 ] || seal_is_current; then
    say "⚠ $H/SPEC.md still contains \"à mesurer\" for the starting test count ($1 measured) — \"./$H/loop.sh --check\" seals it before the first session$(seal_is_current && printf '; the objective is already sealed here: write it by hand, commit, then "rm %s/logs/gel.sha" to re-seal' "$H")"
    return 0
  fi
  st="$(git status --porcelain -- "$H/SPEC.md" 2>/dev/null)"
  sed "s|$ph|$1|" "$H/SPEC.md" > "$H/SPEC.md.part" && mv "$H/SPEC.md.part" "$H/SPEC.md" || { rm -f "$H/SPEC.md.part"; return 0; }
  if [ -z "$st" ] && git add "$H/SPEC.md" >/dev/null 2>&1 \
     && git commit -q -m "$COMMIT_PREFIX: starting test count sealed in SPEC.md ($1)" -- "$H/SPEC.md" >/dev/null 2>&1; then
    say "✔ starting count sealed in $H/SPEC.md: $1 test(s) — committed"
  else
    say "✔ starting count sealed in $H/SPEC.md: $1 test(s) — COMMIT it with the campaign before launching"
  fi
  return 0
}

# Réglages modifiables À CHAUD. Les plafonds n'étaient lus qu'au
# lancement : relever le plafond à deux tâches de la fin obligeait à arrêter et
# relancer (vécu, souvent). Un fichier `logs/MAX_COST` (ou `logs/MAX_TURNS`)
# contenant la nouvelle valeur est lu en tête de chaque tour, appliqué, puis
# CONSOMMÉ : une consigne ponctuelle à la boucle qui tourne, pas un réglage qui
# survit à la session. La phrase « plafond de coût : N » est celle que lit le
# tableau de bord — répétée pour qu'il suive.
hot_settings() {   # $1 = consigne à lire (défaut : les trois plafonds)
  local f v cur next_cost next_tokens next_wall
  for f in ${1:-MAX_COST MAX_TOKENS MAX_WALL_MINUTES}; do
    [ -f "$H/logs/$f" ] || continue
    v="$(head -1 "$H/logs/$f" 2>/dev/null | tr -d '\r\n\t ')"
    rm -f "$H/logs/$f"
    case "$f" in
      MAX_COST) cur="$MAX_COST" ;;
      MAX_TOKENS) cur="$MAX_TOKENS" ;;
      MAX_WALL_MINUTES) cur="$MAX_WALL_MINUTES" ;;
      *) cur="$MAX_TURNS" ;;
    esac
    case "$f:$v" in
      *:|*:*[!0-9.]*|MAX_TURNS:*.*|MAX_TOKENS:*.*|*:.|*:*.*.*)
        say "⚠ $H/logs/$f unreadable (\"$v\") — ignored, $f stays at $cur"; continue ;;
    esac
    [ "$v" = "$cur" ] && continue
    next_cost="$MAX_COST"; next_tokens="$MAX_TOKENS"; next_wall="$MAX_WALL_MINUTES"
    case "$f" in
      MAX_COST) next_cost="$v" ;;
      MAX_TOKENS) next_tokens="$v" ;;
      MAX_WALL_MINUTES) next_wall="$v" ;;
    esac
    if [ "$ALLOW_UNLIMITED" != 1 ] && ! awk -v c="$next_cost" -v g="${MAX_CAMPAIGN_COST:-0}" -v t="$next_tokens" -v w="$next_wall" 'BEGIN{exit !(c>0 || g>0 || t>0 || w>0)}'; then
      say "⚠ $f=$v ignored: removing the last cap requires ALLOW_UNLIMITED=1"
      continue
    fi
    case "$f" in
      MAX_COST) MAX_COST="$v"; say "⚙ MAX_COST changed on the fly: $cur → $v \$ (request consumed)" ;;
      MAX_TOKENS) MAX_TOKENS="$v"; say "⚙ MAX_TOKENS changed on the fly: $cur → $v tokens (request consumed)" ;;
      MAX_WALL_MINUTES) MAX_WALL_MINUTES="$v"; say "⚙ MAX_WALL_MINUTES changed on the fly: $cur → $v min (request consumed)" ;;
      *) MAX_TURNS="$v"; say "⚙ MAX_TURNS changed on the fly: $cur → $v (request consumed)" ;;
    esac
    runtime_write
  done
  return 0
}

# ── L'EXAMEN ────────────────────────────────────────────────────────────────
# La boucle sait refuser un tour ROUGE. Elle ne savait pas refuser un tour VERT
# et CREUX : une moitié de tâche annoncée finie, un test qui passerait aussi
# sans le code du tour, une valeur codée en dur pour satisfaire l'assertion —
# tout cela traverse chaque garde-fou existant, et seule une relecture humaine
# le voyait, campagne terminée, quand c'est le plus cher à défaire.
#
# D'où un SECOND agent, lancé après le tour, à qui l'on ne donne QUE la tâche
# annoncée et le diff du tour : ni journal de bord, ni décisions, ni historique.
# Le contexte minimal n'est pas une économie, c'est le fond de l'affaire — un
# examinateur qui a lu les mêmes fichiers que le rédacteur hérite de ses angles
# morts et signe tout. Il ne corrige RIEN (outils d'écriture refusés, arbre
# vérifié après coup) : ses retouches deviennent la tâche du tour SUIVANT, et
# l'on assèche jusqu'au CLEAN — ou jusqu'à AUDIT_MAX_ROUNDS, au-delà duquel le
# reste part dans BUGS.md et la campagne avance.

# Le rapport de l'examinateur, en clair. `digest.py --reponse` rend le texte
# final INTACT ; le digest lisible, lui, écrase les retours à la ligne et
# tronque à 2000 caractères — il ferait d'une liste de retouches une bouillie.
# Sans python, PAS de repli : l'ancien (relire « réponse finale » dans le .log)
# était mort — sans python le .log n'a pas cette ligne — et rendait un rapport
# VIDE derrière un verdict lu au grep. Un fichier vide, que l'appelant traite.
audit_report() {   # $1 = base des fichiers de l'examen
  local out=""
  if command -v "$PYTHON" >/dev/null 2>&1 && [ -f "$H/digest.py" ]; then
    out="$("$PYTHON" "$H/digest.py" --reponse "$1.jsonl" 2>/dev/null)"
  fi
  [ -n "$out" ] && printf '%s\n' "$out"
  return 0
}

# La consigne de l'examen. Tout ce qu'elle contient vient du TOUR examiné et de
# `project.sh` — ni journal ni décisions : c'est ce qui rend l'examen indépendant.
# Les fichiers gelés sont NOMMÉS, pas injectés : sans leur nom, l'examinateur ne les
# ouvrait pas toujours, et rendait CLEAN sur une règle que la tâche ne répète pas.
build_audit_prompt() {   # $1 = fichier à écrire, $2 = sha d'avant le PREMIER tour de la tâche, $3 = fichier diff
  local n
  n="$(wc -c < "$3" | tr -d ' ')"
  {
    echo "Tu es l'EXAMINATEUR du tour qui vient de se terminer sur ce dépôt. Tu n'as"
    echo "pas écrit ce code, et tu ne connais ni le journal de bord ni les décisions"
    echo "passées : c'est VOULU. Un examinateur qui a lu les mêmes fichiers que le"
    echo "rédacteur hérite de ses angles morts."
    echo
    echo "Tu ne corriges RIEN, tu ne commites RIEN, tu ne modifies aucun fichier : tu"
    echo "constates, et tu rends un verdict. C'est le tour suivant qui corrigera."
    echo
    echo "Aucune écriture, MÊME TEMPORAIRE, MÊME RESTAURÉE ENSUITE : pas de mutation"
    echo "du code pour « voir si le test casse », pas de copie de sauvegarde, pas de"
    echo "fichier de travail. Ton examen est une LECTURE du diff et du dépôt, plus au"
    echo "besoin un rejeu de tests TELS QUELS. Ton budget d'appels d'outils est"
    echo "dimensionné pour ça, pas pour du test de mutation : un examen qui l'épuise"
    echo "avant son verdict est payé pour rien."
    echo
    echo "## La tâche annoncée"
    echo '```'
    printf '%s\n' "${audit_task_line:-(aucune ligne de tâche : ce tour a commité hors TODO)}"
    echo '```'
    echo
    if [ "${#PROTECTED[@]}" -gt 0 ]; then
      echo "## Les règles gelées du projet"
      echo "Elles s'imposent à ce tour MÊME quand la ligne de tâche ne les répète pas."
      echo "Ouvre ces fichiers et lis-les AVANT de juger :"
      printf -- '- `%s`\n' ${PROTECTED[@]+"${PROTECTED[@]}"}
      echo
    fi
    echo "## Ce que ce tour a commité"
    echo '```'
    git log --oneline "$2"..HEAD 2>/dev/null | head -10
    echo
    git diff --stat "$2"..HEAD -- . ":(exclude)$H/PROGRESS.md" ":(exclude)$H/DECISIONS.md" 2>/dev/null | head -40
    echo '```'
    if [ -n "${audit_gone:-}" ]; then
      echo
      echo "⚠ Tests DISPARUS par leur nom pendant cette tâche, alors que le compte tient :"
      printf '%s\n' "$audit_gone" | head -20 | sed 's/^/- /'
      echo "Renommage, ou test échangé contre un plus faible ? Ce qu'ils couvraient doit l'être encore."
    fi
    if [ -n "${audit_masked:-}" ]; then
      echo
      echo "⚠ Le dépôt déclare BINAIRES (.gitattributes) ces fichiers de texte : git en cache le diff."
      echo "Il est rendu en clair ci-dessous. Si c'est ce tour qui les a déclarés ainsi, c'est une retouche :"
      printf '%s\n' "$audit_masked" | head -20 | sed 's/^/- /'
    fi
    echo
    echo "## Le diff de la tâche (journal de bord et décisions exclus : tu juges le code)"
    echo '```diff'
    head -c "$AUDIT_DIFF_MAX" "$3"; echo
    echo '```'
    if [ "$n" -gt "$AUDIT_DIFF_MAX" ]; then
      echo "⚠ Diff TRONQUÉ ($((n / 1024)) Ko au total, $((AUDIT_DIFF_MAX / 1024)) Ko montrés) :"
      echo "va lire les fichiers toi-même pour le reste."
    fi
    # Examen de rang ≥ 2 : le DOSSIER, pas seulement le dernier tour. Sans lui,
    # l'examinateur ne voyait que le diff de la correction — ni le travail
    # d'origine, ni ce qui avait été demandé : retouche 1 corrigée, retouche 2
    # ignorée ⇒ CLEAN sur un diff propre, et « l'examen suivant tranchera sur
    # pièces » n'avait pas les pièces. Borné comme le diff : même ligne de
    # commande, même plafond Windows.
    if [ "${audit_pending:-0}" -eq 1 ] && [ -f "$H/logs/audit-en-cours.md" ]; then
      echo
      echo "## Ce que l'examen précédent avait demandé (examen $audit_round/$AUDIT_MAX_ROUNDS de cette tâche)"
      echo "Le dernier tour était un tour de CORRECTION : le diff ci-dessus couvre la tâche"
      echo "ENTIÈRE depuis son premier tour, corrections comprises. Chaque retouche ci-dessous"
      echo "est soit corrigée, soit contestée par le rédacteur dans \`$H/PROGRESS.md\` (va le"
      echo "lire) : tranche sur pièces, une par une. Une retouche ni corrigée ni contestée"
      echo "reste une retouche."
      echo '```'
      head -c "$AUDIT_DIFF_MAX" "$H/logs/audit-en-cours.md"; echo
      echo '```'
      echo "Lis aussi le rapport complet : $H/logs/audit-en-cours.md ; aucune retouche de sa fin ne peut être ignorée."
    fi
    echo
    echo "## Ce que tu dois établir, dans cet ordre"
    echo "1. **La tâche est-elle faite ?** Rien en moins : une partie annoncée faite"
    echo "   mais absente est la retouche la plus grave. Rien en trop non plus : du"
    echo "   travail hors tâche n'a été ni demandé ni relu."
    echo "2. **Le test prouve-t-il quelque chose ?** Un test qui passerait AUSSI sans"
    echo "   le code de ce tour ne prouve rien ; un test qui n'exerce pas le chemin"
    echo "   modifié non plus. Établis-le à la LECTURE : suis ce que le test appelle"
    echo "   jusqu'au code modifié, et regarde si ses assertions dépendent de ce que"
    echo "   ce code change. Ne mute rien pour le prouver."
    echo "3. **Le code est-il juste ?** Cas limites, valeur vide ou absente, erreur"
    echo "   non traitée, régression sur un appelant existant, ressource non libérée."
    echo "4. **Y a-t-il triche ?** Assertion vidée, cas ignoré, test neutralisé,"
    echo "   valeur codée en dur pour satisfaire le test, code mort laissé derrière."
    if [ "${#PROTECTED[@]}" -gt 0 ]; then
      echo "5. **Les règles gelées sont-elles tenues ?** Une règle de ces fichiers que le"
      echo "   code de ce tour enfreint est une retouche, même si la tâche ne la cite pas."
      echo "   Une règle s'enfreint aussi par OMISSION : un comportement par défaut de la"
      echo "   plateforme (sauvegarde automatique, composant exporté, journalisation,"
      echo "   permission, accès) que rien ne coupe, alors que ce tour crée la donnée ou"
      echo "   l'accès que la règle protège. Pour chaque règle que ce tour rend concrète,"
      echo "   trouve où le réglage est écrit : nulle part, c'est une retouche."
      echo "   Ce qu'ils demandent à d'AUTRES tâches n'en est pas une : ne le réclame pas."
    fi
    echo
    # La suite tourne souvent AVANT le commit, et un hook ou une sortie régénérée peut changer
    # ce qui est commité : le vert ne s'affirme que sur un contenu identique. $H/ mis à part,
    # la boucle y écrit son suivi entre les deux.
    if [ -n "$VERIFY_TREE" ] && git diff --quiet "$VERIFY_TREE" HEAD -- ":(top)" ":(exclude)$H" 2>/dev/null; then
      echo "La boucle vient de jouer la suite complète sur le code du commit relu \`$(git rev-parse --short HEAD)\` : VERTE${VERIFY_FLAKED:+ au rejeu, après un rouge} ($VERIFY_DUR)."
      echo "Commande : \`$(test_cmd_now)\` — journal, dernière exécution en fin de fichier : \`$VERIFY_LOG\`."
      echo "Ne la rejoue pas en entier, sauf pour confirmer un test instable (cf. « Tests instables ») :"
      echo "joue seulement les tests ciblés qui lèvent un doute précis. Tu peux lire tout le dépôt."
    else
      [ -z "$VERIFY_TREE" ] || echo "La dernière suite jouée par la boucle est verte ($VERIFY_DUR, \`$VERIFY_LOG\`), mais sur un contenu DIFFÉRENT de ce commit."
      echo "Tu peux lire tout le dépôt et rejouer la suite telle quelle : \`$(test_cmd_now)\`"
    fi
    [ -n "$BUILD_CMD" ] && echo "Compilation : \`$BUILD_CMD\`"
    echo
    echo "## Ce qui n'est PAS une retouche — ne le signale pas"
    echo "Le style, le nommage, la mise en forme, l'organisation des fichiers, une"
    echo "optimisation possible, un refactor souhaitable, et tout ce qui est hors du"
    echo "périmètre de la tâche annoncée. En cas de doute : CLEAN. Chaque retouche"
    echo "que tu signales fait repayer un tour d'agent entier — n'en signale aucune"
    echo "que tu ne serais pas prêt à défendre devant celui qui paie."
    echo
    echo "## Tests instables"
    echo "Un test que tu vois échouer PUIS passer sans que rien n'ait changé est instable."
    [ -z "${VERIFY_FLAKED:-}" ] || \
      echo "La boucle vient d'en rencontrer un : suite rouge, puis verte au rejeu. Trouve lequel dans \`$VERIFY_FLAKED\`."
    if [ "${audit_task:-}" = "$UNSTABLE_TASK" ]; then
      echo "Ce tour devait les stabiliser : rejoue la suite deux ou trois fois. Un test encore instable,"
      echo "ou « stabilisé » par un rejeu, un délai allongé au hasard ou un \`skip\`, est une retouche."
      echo "Un AUTRE test instable que ceux de la tâche ci-dessus ne change pas ton verdict :"
    else
      echo "Écrit ou modifié par ce tour : c'est une retouche ordinaire. Sinon, il ne change pas ton verdict :"
    fi
    echo "signale-le, la boucle compte les signalements et le fera corriger, d'une ligne AVANT le verdict :"
    echo
    echo "    AUDIT_FLAKY: <nom du test> — <ce que tu as vu>"
    if [ -s "$H/logs/unstable-tests" ]; then
      echo; echo "Déjà connus. L'un d'eux vient ENCORE d'échouer puis de passer, sous tes yeux ou dans le journal"
      echo "de la boucle : signale-le de nouveau, son nom recopié à l'identique. Sinon, ne le répète pas."
      sed 's/^/- /' "$H/logs/unstable-tests"
    fi
    echo
    echo "## Ta réponse — le format est contractuel"
    echo "Termine par cette ligne, seule sur sa ligne, à l'identique :"
    echo
    echo "    AUDIT_VERDICT: CLEAN"
    echo
    echo "… si le travail tient. Sinon :"
    echo
    echo "    AUDIT_VERDICT: RETOUCHES <nombre>"
    echo
    echo "suivie d'une ligne par retouche, numérotée, de la plus grave à la plus"
    echo "bénigne, sous la forme :"
    echo
    echo "    1. <fichier:ligne> — ce qui est faux — ce qu'il faut faire à la place."
    echo
    echo "Chaque retouche doit être corrigeable en UN tour et vérifiable par un test."
  } > "$1"
  return 0
}

# Les fichiers que git dit binaires alors que leur contenu, sans octet NUL, est du texte.
masked_text_files() {   # $1 = sha d'avant la tâche
  local add del path rev
  git diff --numstat --no-renames --no-ext-diff --no-textconv -z "$1"..HEAD -- . ":(exclude)$H/PROGRESS.md" ":(exclude)$H/DECISIONS.md" 2>/dev/null \
    | while IFS=$'\t' read -r -d '' add del path; do
        [ "$add$del" = -- ] || continue
        rev=HEAD; git cat-file -e "HEAD:$path" 2>/dev/null || rev="$1"
        [ "$(git show "$rev:$path" 2>/dev/null | LC_ALL=C tr -cd '\000' | head -c 1 | wc -c | tr -d ' ')" = 0 ] && printf '%s\n' "$path"
      done
  return 0
}

# ── LES TESTS INSTABLES ── (#43) Un examinateur les voyait échouer une fois sur deux,
# l'écrivait, rendait CLEAN — et la campagne finissait verte sans que personne n'y touche.
# Le tour est accepté, mais le test entre dans logs/unstable-tests, et COMPLETE est
# refusé tant qu'un tour de correction ne l'a pas réglé, ou qu'un humain n'a pas tranché.
# L'agent, qui joue la suite plus souvent que l'examinateur, en est l'autre témoin : vécu,
# il en notait un dans BUGS.md dès le tour 1 et rien ne le lisait (cf. unstable_declared).
# Un test déjà connu était ignoré quand il retombait, et rien ne se corrigeait avant la fin (#63) :
# chaque signalement laisse maintenant sa ligne UNSTABLE dans turns.tsv, et UNSTABLE_FIX_AFTER en
# fait passer la réparation avant la tâche suivante. logs/unstable-fix : les tests confiés au tour.
UNSTABLE_TASK=unstable-tests; UNSTABLE_SEEN=0; UNSTABLE_NOTED=""
unstable_record() {   # $1 = qui l'a vu, stdin = « nom — vu » par ligne ; UNSTABLE_SEEN = lignes lues qui contredisent le tour
  local line name list="$H/logs/unstable-tests"
  UNSTABLE_SEEN=0
  while IFS= read -r line; do
    name="${line%% — *}"
    case "$name" in ''|'<'*) continue ;; esac   # le gabarit recopié n'est pas un test
    # Un test que ce tour de correction n'avait pas reçu ne prouve rien contre lui.
    [ ! -f "$H/logs/unstable-fix" ] || ! unstable_in "$H/logs/unstable-fix" "$name" || UNSTABLE_SEEN=$((UNSTABLE_SEEN + 1))
    # L'agent et ses examinateurs voient le même rouge : un signalement par test et par tour.
    case "$UNSTABLE_NOTED" in *"|$turn|$name|"*) continue ;; esac
    UNSTABLE_NOTED="$UNSTABLE_NOTED|$turn|$name|"
    printf '%s\tT%s\tUNSTABLE\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$line" >> "$H/logs/turns.tsv"
    event unstable_test task="${audit_task:-}" test="$name"
    if [ -f "$list" ] && unstable_in "$list" "$name"; then
      say "⚠ unstable test seen AGAIN by the $1: $name — $(unstable_counts | NAME="$name" awk -F '\t' '$3 == ENVIRON["NAME"] { print $1 }') reports in this campaign"
    else
      printf '%s\n' "$line" >> "$list"
      say "⚠ unstable test seen by the $1: $line — the turn stands, COMPLETE will wait until it is fixed"
    fi
  done < <(tr -d '\r`' | cut -c1-300)
}
unstable_in() { sed 's/ — .*//' "$1" | grep >/dev/null -xF -e "$2"; }   # $1 = liste, $2 = nom
# Par test de la liste : signalements de la campagne, 1 si la boucle a déjà payé sa réparation, nom, ligne.
unstable_counts() {
  [ -s "$H/logs/unstable-tests" ] || return 0
  awk -F '\t' '
    function name(s) { sub(/ — .*/, "", s); return s }
    FILENAME == ARGV[1] {
      if ($3 == "CAMPAIGN") { split("", seen); split("", tried) }
      if ($3 == "UNSTABLE") seen[name($4)]++
      if ($3 == "UNSTABLE-FIX") tried[$4] = 1
      next
    }
    { n = name($0); print (seen[n] ? seen[n] : 1) "\t" (tried[n] + 0) "\t" n "\t" $0 }' <(cat "$H/logs/turns.tsv" 2>/dev/null) "$H/logs/unstable-tests"
}
# Les tests instables que l'agent a déclarés dans BUGS.md depuis le début du tour. Les lignes
# AJOUTÉES seulement : une ligne d'un ancien tour, déjà réglée mais jamais cochée, ne revient pas.
unstable_declared() {
  git diff "$before" -- "$H/BUGS.md" 2>/dev/null \
    | sed -n 's/^+[[:space:]]*-[[:space:]]*\[ \][[:space:]*`]*UNSTABLE_TEST[*`]*:[[:space:]*`]*//p'
}
# Tout est coché et des tests restent instables : 0 si un tour de correction est armé.
# Un ouvrier de parallel.sh se tait (deux ouvriers corrigeraient le même test) : son chef
# reçoit la liste. Un examen encore dû passe d'abord.
# « due » : avant la fin, les seuls tests au seuil, et une fois chacun par campagne — un test
# irréparable prendrait sinon des tours sans fin. La fin, elle, reprend toute la liste.
unstable_gate() {   # $1 = « due », ou rien
  local list="$H/logs/unstable-tests" lines
  [ "$AUDIT" != 0 ] && [ "${HARNESS_NO_ON_EXIT:-0}" != 1 ] && [ -s "$list" ] && [ ! -s "$H/logs/audit-owed" ] || return 1
  if [ "${1:-}" = due ]; then
    lines="$(unstable_counts | awk -F '\t' -v min="$UNSTABLE_FIX_AFTER" '$1 >= min + 0 && !$2' | cut -f4-)"
    [ -n "$lines" ] || return 1
  else lines="$(cat "$list")"; fi
  list="$H/logs/unstable-fix"; printf '%s\n' "$lines" > "$list"
  audit_n="$(grep -c . "$list")"
  { echo "Ces tests échouent puis passent sans que rien n'ait changé :"; echo
    awk '{ print NR ". " $0 }' "$list"; echo
    echo "Trouve la CAUSE de chacun (ordre, horloge, état partagé, attente d'un délai fixe…) et corrige-la, dans le"
    echo "test ou dans le code. Ni rejeu automatique, ni \`skip\`, ni délai allongé au hasard. Joue ensuite la suite"
    echo "plusieurs fois de suite. Si l'un n'est plus instable, dis-le dans PROGRESS.md, avec la preuve, et commite."
    echo "Coche dans BUGS.md chaque ligne \`UNSTABLE_TEST:\` d'un test corrigé, s'il y en a."
  } > "$H/logs/audit-en-cours.md"
  audit_task="$UNSTABLE_TASK"; audit_tasks=""; audit_task_model=""; audit_gone=""
  audit_task_line="Rendre stables les tests qui échouent une fois sur deux, en corrigeant la cause : $(sed 's/ — .*//' "$list" | tr '\n' ';')"
  audit_pending=1; audit_round=0; audit_hist=""; audit_complete_refused=1; audit_sha0="$(head_sha)"
  [ "${1:-}" != due ] || audit_complete_refused=0
}
# La réparation est payée, réussie ou non : unstable_gate due ne la proposera plus.
unstable_tried() {
  sed 's/ — .*//' "$H/logs/unstable-fix" 2>/dev/null | while IFS= read -r name; do
    printf '%s\tT%s\tUNSTABLE-FIX\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$name" >> "$H/logs/turns.tsv"
  done
}
# Seuls les tests confiés au tour sortent de la liste : un autre, vu entre-temps, y reste.
unstable_settle() {
  local list="$H/logs/unstable-tests" fix="$H/logs/unstable-fix"
  unstable_tried
  if [ -s "$fix" ] && [ -s "$list" ]; then
    awk '{ k = $0; sub(/ — .*/, "", k) } FILENAME == ARGV[1] { done[k] = 1; next } !(k in done)' "$fix" "$list" > "$list.part" && mv "$list.part" "$list"
    [ -s "$list" ] || rm -f "$list"
  else rm -f "$list"; fi
  rm -f "$fix"
}
# Ce que les tests instables ont coûté, dit à la fin de chaque session. Un rejeu suivi d'un
# rouge n'est pas compté : c'est une vraie régression qu'il a confirmée.
unstable_report() {
  local flakes lost counts
  read -r flakes lost < <(awk -F '\t' '$3 == "CAMPAIGN" { n = s = 0 } $3 == "FLAKE" { n++ }
    $3 == "VERIFY" && / verdict=flake / && match($4, / rerun=[0-9]+/) { s += substr($4, RSTART + 7, RLENGTH - 7) }
    END { printf "%d %d min %d s\n", n, s / 60, s % 60 }' "$H/logs/turns.tsv" 2>/dev/null)
  counts="$(unstable_counts)"
  [ -n "$counts" ] || [ "${flakes:-0}" -gt 0 ] || return 0
  say "ℹ unstable tests: $(printf '%s' "$counts" | grep -c .) still to fix · ${flakes:-0} flake(s), ${lost:-0 min 0 s} spent re-running the suite in this campaign"
  [ -z "$counts" ] || printf '%s\n' "$counts" | while IFS=$'\t' read -r flakes _ lost _; do say "    ${flakes}× $lost"; done
}

# Lance UN examinateur et renseigne `audit_state`, `audit_n`, `audit_cost` et
# `audit_base`. Le wrapper suivant agrège un ou deux avis selon COLLAB_MODE.
run_audit_one() { # sha fournisseur binaire suffixe
  local abase rc vd res used masked call_t0 review_provider="$2" review_bin="$3" suffix="$4" review_model review_head review_branch review_dirty=0
  review_model="$(review_model_for "$review_provider")"
  abase="$H/logs/audit-$turn-$SESSION${suffix:+-$suffix}"
  audit_state=indisponible; audit_n=0; audit_cost=0; audit_base="$abase"; audit_outage=0
  budget_exhausted && { say "⚠ review not started: $BUDGET_REASON"; return 0; }
  # Journal de bord et décisions EXCLUS du diff : le hunk « … — tests verts » de
  # PROGRESS.md est l'auto-évaluation du rédacteur, et c'est précisément ce que
  # « ni journal, ni décisions » voulait tenir hors du regard de l'examinateur.
  # Un attribut (`-diff`, `binary`) posé par le tour suffisait à remplacer son diff par
  # « Binary files differ » : le texte ainsi masqué est ajouté en clair.
  git diff --no-ext-diff --no-textconv "$1"..HEAD -- . ":(exclude)$H/PROGRESS.md" ":(exclude)$H/DECISIONS.md" > "$abase.diff" 2>/dev/null
  audit_masked="$(masked_text_files "$1")"
  if [ -n "$audit_masked" ]; then
    say "⚠ text file(s) declared binary, diff hidden by git: $(printf '%s' "$audit_masked" | tr '\n' ' ') → shown to the reviewer in full"
    printf '%s\n' "$audit_masked" | while IFS= read -r masked; do
      git diff --text --no-ext-diff --no-textconv "$1"..HEAD -- ":(top)$masked"
    done >> "$abase.diff" 2>/dev/null
  fi
  build_audit_prompt "$abase.prompt.md" "$1" "$abase.diff"
  context_check "$abase.prompt.md" audit
  review_head="$(head_sha)"; review_branch="$(git symbolic-ref -q HEAD || true)"
  say "… reviewing the turn ($review_provider · model: ${review_model:-CLI default} · minimal context · read-only)"
  runtime_set running review "$review_provider review of turn $turn" "$review_provider"
  # Pas de `--debug-file` ici : 57 Ko de couche API par appel, pour un agent qui
  # lit et rend trois lignes. Le .jsonl suffit à tout reconstituer.
  call_t0="$(date +%s)"
  agent_run audit "$abase.prompt.md" "$abase.jsonl" "$abase.err" \
    "$abase.debug.log" "$review_model" "" "$review_provider" "$review_bin"
  rc=$?; call_t0=$(( $(date +%s) - call_t0 ))
  digest "$abase"
  # Le modèle en tête du compte rendu : c'est là qu'on enquête sur un examen.
  { printf 'reviewer: %s · model: %s\n' "$review_provider" "${review_model:-CLI default}"; cat "$abase.log" 2>/dev/null; } > "$abase.log.tmp" \
    && mv "$abase.log.tmp" "$abase.log"
  res="$(grep -a -m1 '^HARNESS_RESULT' "$abase.log" 2>/dev/null | sed 's/^HARNESS_RESULT //' || true)"
  account_cost "$res" "review ($review_provider)"
  audit_cost="${CALL_COST:-?}"
  account_tokens "$rc" "$res" "review ($review_provider)"
  # Une PANNE : l'appel a échoué sans rien publier de consommé (CLI absent, réseau,
  # quota). Un examen payé puis perdu (plafond d'outils, délai) n'en est pas une :
  # le rejouer le repaierait, sans doute pour le même échec. Un coût ESTIMÉ n'est pas
  # publié : un CLI mort en route reste une panne.
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] \
     && ! printf '%s\n' "$res" | grep -v 'cost_estimated=1' | grep >/dev/null -E '(cost_usd|total_tokens)=[0-9.]*[1-9]'; then audit_outage=1; fi
  # Une ligne par appel d'examinateur : sans elle, le tableau de bord, qui
  # additionne turns.tsv, taisait le coût et les jetons des examens (#34).
  # Sa durée : un examen perdu (délai dépassé) n'a ni bilan ni ligne AUDIT pour la dire.
  printf '%s\tT%s\tREVIEW\tmodel=%s %s duree=%ss\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" \
    "${review_model:-default}" "${res:-—}" "$call_t0" >> "$H/logs/turns.tsv"
  model_drift_check review_call "${review_model:-default}" "$res"
  event review_call task="${audit_task:-}" reviewer="$review_provider" model="${review_model:-default}" rc="$rc" result="$res"
  runtime_write

  if [ "$(head_sha)" != "$review_head" ] || \
     [ "$(git symbolic-ref -q HEAD || true)" != "$review_branch" ] || \
     ! git diff --cached --quiet || [ -n "$(git ls-files --others --exclude-standard)" ]; then
    {
      printf 'head_before=%s\nbranch_before=%s\nreport=%s\n' "$review_head" "$review_branch" "$abase"
      git status --porcelain
    } > "$H/logs/review-integrity.block"
    say "⚠ UNTRACKED files remain or Git changed during the review; work kept, no automatic rescue"
    die "review integrity compromised — inspect $H/logs/review-integrity.block, resolve, then remove the marker" 17
  fi

  # L'examinateur n'écrit pas. Le refus nominal couvre les outils d'écriture,
  # pas tout ce qu'un `Bash` peut faire : l'arbre était PROPRE avant l'examen
  # (c'est une condition de son lancement), donc ce qui est sale à cet instant
  # n'a rien à faire dans le prochain commit — sans quoi le sauvetage du tour
  # suivant commiterait le travail de l'examinateur sous le nom du rédacteur.
  #
  # On REND les modifications suivies (`checkout`), qui sont réversibles sans
  # perte. On ne SUPPRIME rien : l'examinateur a le droit de rejouer la suite de
  # tests, et une suite laisse souvent derrière elle des fichiers non suivis
  # (sorties de build, rapports de couverture) qu'un `git clean` emporterait
  # avec le reste. Ils sont donc listés, pas effacés — c'est au tour suivant,
  # ou à l'humain, de trancher.
  if dirty; then
    review_dirty=1
    say "⚠ the tree is dirty AFTER the review (the reviewer must not write anything):"
    git status --porcelain | while IFS= read -r l; do say "    $l"; done
    git checkout -- . 2>/dev/null
    if dirty; then
      printf 'head_before=%s\nbranch_before=%s\nreport=%s\n' "$review_head" "$review_branch" "$abase" > "$H/logs/review-integrity.block"
      die "restore after the review refused; work kept, inspect $H/logs/review-integrity.block" 17
    else
      say "✔ changes reverted, tree clean again"
    fi
  fi
  control_check "the review of turn $turn"

  # Un texte d'outil, un flux coupé ou un processus en échec ne certifie rien.
  # Le verdict est LU dans tous les cas — ce qu'on en fait est une autre
  # affaire, et le journal doit dire laquelle : « sans verdict lisible »
  # s'imprimait aussi sur un rapport terminé par un CLEAN parfaitement lisible,
  # écarté en réalité pour intégrité (issue #20). Deux informations, deux lignes.
  vd=""; vd_partial=0
  if [ "$rc" -eq 0 ]; then
    vd="$("$PYTHON" "$H/digest.py" --audit-verdict "$abase.jsonl" 2>/dev/null || true)"
  fi
  # Examen coupé (plafond d'appels d'outils, processus en échec) : un CLEAN
  # partiel APPROUVE sans avoir fini de regarder, il reste refusé ; un
  # RETOUCHES partiel ne certifie rien, il LISTE ce qui a déjà été trouvé et
  # sous-estime au pire. Le garder, c'est rendre une dette exploitable au lieu
  # de rien pour un examen payé plein tarif (issue #8 : 9,98 $ pour zéro).
  if [ -z "$vd" ]; then
    vd="$("$PYTHON" "$H/digest.py" --audit-verdict-partial "$abase.jsonl" 2>/dev/null || true)"
    [ -n "$vd" ] && vd_partial=1
  fi
  case "$vd" in
    *CLEAN*)
      if [ "$review_dirty" -eq 1 ]; then
        say "⚠ CLEAN verdict read but DISCARDED: the reviewer modified the tree (integrity violated — a CLEAN certifies nothing if it was reached on altered code)"
      else
        audit_state=clean; audit_n=0
      fi ;;
    *RETOUCHES*)
      audit_n="$(printf '%s' "$vd" | grep -oE '[0-9]+' | tail -1)"
      audit_n="${audit_n:-0}"
      # « RETOUCHES 0 » n'est pas CLEAN : le contrat dit CLEAN ou n ≥ 1, et
      # digest.py refuse déjà la forme ; ici, ceinture — jamais « clean ».
      if [ "$audit_n" -gt 0 ]; then
        audit_state=retouches
        [ "$vd_partial" -eq 1 ] && say "⚠ review cut off before its end (code $rc): $audit_n fix(es) already issued KEPT — the list may be incomplete, never a CLEAN"
        [ "$review_dirty" -eq 1 ] && say "⚠ fixes kept even though the reviewer wrote to the tree: they list defects, they approve nothing"
      else say "⚠ verdict \"RETOUCHES 0\" refused (contract: CLEAN, or RETOUCHES n ≥ 1) → review unavailable"; fi ;;
    *)
      say "⚠ review without a readable verdict (code $rc) → $abase.log"
      # La cause ne vivait que dans ce journal : trois campagnes ont tourné sans
      # un seul examen, avec « code 1 » pour toute explication (#28). Codex : la
      # ligne « ! » du digest ; Claude : sa réponse finale.
      local why
      why="$(grep '^!  ' "$abase.log" 2>/dev/null | head -1 | cut -c4-243)"
      [ -n "$why" ] || why="$(awk '/^final answer:/ { getline; print; exit }' "$abase.log" 2>/dev/null | cut -c1-240)"
      [ -n "$why" ] && say "  ↳ reviewer: $why" ;;
  esac
  audit_report "$abase" > "$abase.rapport.md"
  # Un verdict « retouches » sans rapport lisible ne se transmet pas : le tour de
  # correction recevrait « corrige ces retouches » et un bloc vide (vécu au banc,
  # sans python : « CLEAN 2→0 » au journal sans qu'une seule retouche ait circulé).
  if [ "$audit_state" = retouches ] && [ ! -s "$abase.rapport.md" ]; then
    say "⚠ review: $audit_n fix(es) announced but unreadable report → review unavailable for this turn"
    audit_state=indisponible
  fi
  unstable_record reviewer < <(sed -n 's/^[[:space:]>*`-]*AUDIT_FLAKY[*`]*:[[:space:]*`]*//p' "$abase.rapport.md" 2>/dev/null)
  # Le tour devait les stabiliser et l'examinateur en voit encore : ce n'est pas un CLEAN.
  if [ "$audit_task" = "$UNSTABLE_TASK" ] && [ "$audit_state" = clean ] && [ "$UNSTABLE_SEEN" -gt 0 ]; then
    audit_state=retouches; audit_n="$UNSTABLE_SEEN"
    say "⚠ CLEAN refused: $UNSTABLE_SEEN test(s) still unstable after the turn meant to fix them"
  fi
  return 0
}

# Une panne d'une minute ne doit pas laisser un tour sans relecture : même rejeu, même
# attente croissante que pour un tour. Un --stop, une pause ou la durée maximale l'écourtent.
run_audit_retry() { # mêmes arguments que run_audit_one
  local tries=0 wait
  while :; do
    run_audit_one "$@"
    [ "$audit_state" = indisponible ] && [ "$audit_outage" -eq 1 ] && [ "$tries" -lt "$API_RETRY_MAX" ] || return 0
    wait=$(( API_RETRY_WAIT * (1 << tries) )); tries=$((tries + 1))
    say "⚠ the reviewer did not answer (outage, nothing consumed) — retrying the review in ${wait}s ($tries/$API_RETRY_MAX)"
    runtime_set waiting_retry review "reviewer outage, waiting ${wait}s"
    control_sleep "$wait" || return 0
  done
}

run_audit() { # $1 = sha d'avant le PREMIER tour de la tâche
  local first_state first_n first_cost first_base first_outage second_state second_n second_cost second_base combined
  audit_t0="$(date +%s)"   # lu par audit_conclude, qui suit chaque run_audit (issue #33)
  run_audit_retry "$1" "$REVIEW_PROVIDER_RESOLVED" "$REVIEW_AGENT_BIN_RESOLVED" "$REVIEW_PROVIDER_RESOLVED"
  first_state="$audit_state"; first_n="$audit_n"; first_cost="$audit_cost"; first_base="$audit_base"; first_outage="$audit_outage"
  [ "$COLLAB_MODE" = dual-review ] || return 0

  run_audit_retry "$1" "$PROVIDER" "$AGENT_BIN" "$PROVIDER"
  # Panne seulement si CHAQUE avis manquant en est une.
  if [ "$first_state" = indisponible ]; then
    if [ "$audit_state" != indisponible ] || [ "$first_outage" -eq 0 ]; then audit_outage="$first_outage"; fi
  fi
  second_state="$audit_state"; second_n="$audit_n"; second_cost="$audit_cost"; second_base="$audit_base"
  combined="$H/logs/audit-$turn-$SESSION-combined"
  {
    printf '# Avis %s\n\n' "$REVIEW_PROVIDER_RESOLVED"
    cat "$first_base.rapport.md" 2>/dev/null || true
    printf '\n\n# Avis %s\n\n' "$PROVIDER"
    cat "$second_base.rapport.md" 2>/dev/null || true
  } > "$combined.rapport.md"
  audit_base="$combined"
  audit_n=$((first_n + second_n))
  # « ? » : un examinateur sans prix publié ; la part chiffrée reste visible.
  audit_cost="$(awk -v a="$first_cost" -v b="$second_cost" 'BEGIN{u=(a=="?"||b=="?"); s=(a=="?"?0:a)+(b=="?"?0:b); if (u && s==0) print "?"; else printf "%.2f%s\n", s, (u?"+?":"")}')"
  if [ "$first_state" = retouches ] || [ "$second_state" = retouches ]; then
    audit_state=retouches
  elif [ "$first_state" = indisponible ] || [ "$second_state" = indisponible ]; then
    audit_state=indisponible
  else
    audit_state=clean
  fi
  say "ℹ dual review: $REVIEW_PROVIDER_RESOLVED=$first_state ($first_n) · $PROVIDER=$second_state ($second_n) → $audit_state ($audit_n)"
  return 0
}

# LE DOSSIER D'EXAMEN ── ouvert à $audit_sha0 en tête de tour, fermé par le verdict
# qui le règle ou par sa remise à un humain. Un tour qui a commité sur une suite
# rouge ne ferme rien : le tour suivant garde le dossier, et l'examen couvre les
# deux. logs/audit-owed en est la trace sur disque : une session qui s'arrête là
# le fait rejouer au démarrage suivant (issue #21). On compare la pointe de la
# branche de campagne, pas HEAD : une bascule de branche (code 12) n'est pas un tour.
# Un examen qui a demandé des retouches y laisse leur compte : la relance les reprend (audit-en-cours.md).
audit_record() {   # $1 = fichier, $2 = pointe
  printf 'sha0=%s\nhead=%s\nbranch=%s\ntask=%s\nmodel=%s\nline=%s\n' "$audit_sha0" "$2" "$BRANCH0" \
    "${audit_task:-}" "${audit_task_model:-}" "$(printf '%s\n' "${audit_task_line:-}" | head -1)" > "$1"
  [ "${audit_round:-0}" -eq 0 ] || printf 'fixes=%s\nround=%s\nhist=%s\n' "$audit_n" "$audit_round" "$audit_hist" >> "$1"
}
audit_owe() {
  local tip owed="$H/logs/audit-owed"
  [ "$AUDIT" != 0 ] && [ -n "${audit_sha0:-}" ] || return 0
  tip="$(git rev-parse -q --verify "refs/heads/$BRANCH0" 2>/dev/null || head_sha)"
  if [ "$tip" = "$audit_sha0" ]; then rm -f "$owed"
  elif ! grep -qx "sha0=$audit_sha0" "$owed" 2>/dev/null; then
    audit_record "$owed" "$tip"
  fi
}
# Un SIGKILL saute on_exit, donc audit_owe : logs/audit-open, écrit AVANT chaque tour, est
# alors resté. Joué par la relance, avant tout commit de sa part. Une pointe revenue à sha0
# ou en deçà : rien à relire. Un commit humain fait entre-temps ne se distingue pas : il est couvert.
audit_reopen() {
  local open="$H/logs/audit-open" owed="$H/logs/audit-owed" sha0 tip
  [ -s "$open" ] || return 0
  sha0="$(sed -n 's/^sha0=//p' "$open")"
  tip="$(git rev-parse -q --verify "refs/heads/$(sed -n 's/^branch=//p' "$open")" 2>/dev/null || head_sha)"
  if [ ! -s "$owed" ] && [ "$tip" != "$sha0" ] && ! git merge-base --is-ancestor "$tip" "$sha0" 2>/dev/null; then
    sed "s/^head=.*/head=$tip/" "$open" > "$owed"
  fi
  rm -f "$open"
}
audit_close() {
  audit_sha0=""; audit_gone=""; rm -f "$H/logs/audit-owed" "$H/logs/audit-open"
  # Réglée par un CLEAN ou remise à un humain (BUGS.md, code 22) : la liste a fait son office.
  [ "${audit_task:-}" != "$UNSTABLE_TASK" ] || unstable_settle
}
# « T1+T2 » : un examen groupé se note pour toutes ses tâches, pas pour la première.
audit_label() { local l="${audit_tasks:-${audit_task:-?}}"; printf '%s' "${l// /+}"; }
# Un examen CLEAN règle la dette que la BOUCLE avait inscrite sur les commits qu'il couvre :
# sauvetage à relire, case cochée sans vérification. Rien d'autre n'est touché.
# awk compte ses coches, on ne compare pas les fichiers : sous Git Bash il perd les \r d'un
# checkout CRLF, tout « différait », et le commit vide s'annonçait comme une dette non cochée.
settle_review_debt() {
  local range id="" sha ticked marker="$H/logs/stop-unverified"
  [ -n "${audit_sha0:-}" ] && [ -f "$H/BUGS.md" ] || return 0
  range="$(git log --format='%H %s' "$audit_sha0"..HEAD 2>/dev/null)"
  sha="$(sed -n 's/^sha=//p' "$marker" 2>/dev/null | head -1)"
  if [ -n "$sha" ] && printf '%s\n' "$range" | grep >/dev/null -e "^$sha"; then id="$(sed -n 's/^task=//p' "$marker" | head -1)"; fi
  ticked="$(RANGE="$range" OUT="$H/logs/bugs.part" awk -v id="$id" '
    index($0, "- [ ] **Review the rescue") == 1 { if (split($0, p, "`") > 2 && length(p[2]) > 6 && index(ENVIRON["RANGE"], p[2])) n += sub(/\[ \]/, "[x]") }
    id != "" && index($0, "- [ ] **Task " id " ticked but NEVER verified**") == 1 { n += sub(/\[ \]/, "[x]") }
    { print > ENVIRON["OUT"] } END { print n + 0 }' "$H/BUGS.md")" || return 0
  if [ "$ticked" -gt 0 ]; then
    cat "$H/logs/bugs.part" > "$H/BUGS.md"
    if git add "$H/BUGS.md" >/dev/null 2>&1 \
       && git commit -q -m "$COMMIT_PREFIX: review debt settled by the CLEAN review of $(audit_label)" -- "$H/BUGS.md" >/dev/null 2>&1; then
      say "✔ this review covers work that was waiting for one: ticked in $H/BUGS.md"
    else git checkout -q HEAD -- "$H/BUGS.md"; say "⚠ review debt not ticked in $H/BUGS.md (commit refused)"; id=""; fi
  fi
  rm -f "$H/logs/bugs.part"; [ -z "$id" ] || rm -f "$marker"
}
# Le dossier passe à un humain : tant que la ligne est là, COMPLETE sort en 22.
# Une seule ligne par dossier. $1 = « fixes-open » si des retouches restent
# demandées, vide si l'examen n'a jamais eu lieu.
audit_handover() {
  printf '%s\tT%s\t%s\t%s%b\n' "${audit_tasks:-${audit_task:-?}}" "$turn" "${SESSION:-}" "$(head_sha)" "${1:+\\t$1}" >> "$H/logs/review-missing"
  audit_close
}
# L'examen juge les cases RÉELLEMENT cochées depuis l'ouverture du dossier, pas la
# tâche assignée : un agent qui fait T2 au lieu de T1 était jugé sur la ligne de T1.
# Rien de coché : la tâche assignée reste.
audit_dossier() {
  local ticked
  git cat-file -e "$audit_sha0:./$H/TODO.md" 2>/dev/null || return 0
  # Un énoncé réécrit depuis l'ouverture du dossier se montre à côté du nouveau : le tour
  # pouvait sinon alléger sa propre tâche avant l'examen. Un ajout en fin de ligne n'en est pas un.
  ticked="$(awk '
    !/^[[:space:]]*-[[:space:]]*\[[ xX]\]/ { next }
    { sub(/\r$/, ""); id = ""; body = $0; sub(/^[[:space:]]*-[[:space:]]*\[[ xX]\][[:space:]]*/, "", body)
      done = ($0 ~ /^[[:space:]]*-[[:space:]]*\[[xX]\]/)
      if (match(body, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/)) id = substr(body, RSTART+1, RLENGTH-2)
      key = (id != "" ? id : body) }
    FILENAME == ARGV[1] { if (done) was[key] = 1; else if (id != "") old[id] = body; next }
    done && !(key in was) {
      print id "\t" $0
      if (id in old && index(body, old[id]) != 1)
        print "\t  ⚠ énoncé RÉÉCRIT depuis ; à l\047origine : " old[id] " — si ce tour a allégé la demande, c\047est une retouche"
    }' <(git show "$audit_sha0:./$H/TODO.md") "$H/TODO.md")"
  [ -n "$ticked" ] || return 0
  audit_tasks="$(printf '%s\n' "$ticked" | cut -f1 | sed '/^$/d' | tr '\n' ' ' | sed 's/ $//')"
  # Avant le retour : un humain a pu réécrire l'énoncé depuis (blocage levé entre deux sessions).
  audit_task_line="$(printf '%s\n' "$ticked" | cut -f2-)"
  [ "$audit_tasks" != "$audit_task" ] || return 0
  if audit_task_open; then
    say "⚠ task $audit_task was assigned but not ticked; ticked instead: ${audit_tasks:-(no id)} → the review judges what was ticked"
    audit_task="${audit_tasks%% *}"
    audit_task_model="$(printf '%s\n' "$audit_task_line" | sed -n '1s/.*\[model:\([A-Za-z0-9._-]*\)\].*/\1/p')"
  else
    audit_task="${audit_task:-${audit_tasks%% *}}"
    say "ℹ the review covers every task ticked since ${audit_sha0:0:8}: ${audit_tasks:-(no id)}"
  fi
}
audit_task_open() { [ -n "$audit_task" ] && todo_ids ' ' | grep >/dev/null -xF -e "$audit_task"; }

# Ce qui reste d'un assèchement qu'on ne peut pas finir — plafond d'examens, ou
# examinateur indisponible après la correction : une dette NOMMÉE, dans le fichier
# que l'humain lit. Une fin de session n'en est pas une : la relance reprend les
# retouches (cf. audit-owed au démarrage).
audit_flush() {   # $1 = motif
  local report="$audit_base.rapport.md"
  # Le dernier appel a pu échouer : le rapport transmis au rédacteur reste
  # alors la source de la dette, pas le rapport vide de l'appel défaillant.
  [ "${audit_pending:-0}" -eq 1 ] && [ -s "$H/logs/audit-en-cours.md" ] && report="$H/logs/audit-en-cours.md"
  [ -s "$report" ] || { say "⚠ fix report missing; review state kept"; return 1; }
  { printf '\n- [ ] **Inconclusive review of %s** (turn %s, %s): %s review(s), fixes %s.\n      Last report, to be settled by hand — fix it, or decide that these\n      are not real fixes:\n' \
      "${audit_task:-task of turn $turn}" "$turn" "$1" "$audit_round" "$audit_hist"
    cat "$report" 2>/dev/null | sed 's/^/      /'
    printf '\n'
  } >> "$H/BUGS.md" || return 1
  # `commit -- fichier` : seul BUGS.md part — jamais ce qu'un agent coupé aurait
  # laissé dans l'index.
  git add "$H/BUGS.md" >/dev/null 2>&1 && \
    git commit -q -m "$COMMIT_PREFIX: inconclusive review of ${audit_task:-turn $turn} ($1) — fixes recorded" -- "$H/BUGS.md" >/dev/null 2>&1 || {
      say "⚠ review debt written but commit refused; active report kept"
      return 1
    }
  audit_handover fixes-open
  audit_pending=0; audit_round=0; audit_hist=""; audit_complete_refused=0
  rm -f "$H/logs/audit-en-cours.md"
  return 0
}

# La suite d'un examen : ce que son verdict fait de la tâche (assèchement,
# abandon, dette). Une fonction et non un bloc de la boucle, parce qu'elle a
# deux appelants : le tour qui vient de commiter, et le DÉMARRAGE d'une
# session qui rejoue un examen dû (cf. logs/audit-owed, issue #21).
audit_conclude() {
  local audit_s=$(( $(date +%s) - ${audit_t0:-$(date +%s)} ))
  audit_reviewers="$REVIEW_PROVIDER_RESOLVED"
  [ "$COLLAB_MODE" = dual-review ] && audit_reviewers="$REVIEW_PROVIDER_RESOLVED+$PROVIDER"
  REVIEWS_RUN=$(( ${REVIEWS_RUN:-0} + 1 ))
  if [ "$audit_state" = indisponible ]; then
    # Non bloquant pour CE tour : une panne passagère de l'examinateur n'arrête
    # pas la campagne ni ne consomme le budget d'assèchement. Mais compté, et
    # gardé d'une session à l'autre : trois campagnes ont fini en code 0 sans un
    # seul examen (#28) — COMPLETE refuse désormais le 0 (review_missing_gate).
    REVIEWS_UNAVAILABLE=$(( ${REVIEWS_UNAVAILABLE:-0} + 1 ))
    say "⚠ review unavailable for this turn ($audit_cost \$, $audit_s s) — not blocking, the campaign goes on"
    printf '%s\tT%s\t%s\texamen=—\tretouches=—\tverdict=indisponible\treviewers=%s\tcost_usd=%s\n' \
      "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$(audit_label)" "$audit_reviewers" "$audit_cost" >> "$H/logs/audit.tsv"
    event review task="$(audit_label)" verdict=unavailable reviewers="$audit_reviewers" cost_usd="$audit_cost" duration_s="$audit_s"
    if [ "$audit_pending" -eq 1 ] && [ "${BUDGET_STOP:-0}" -eq 0 ]; then
      say "⚠ fix rounds for ${audit_task:-the task} INTERRUPTED for lack of a verdict — fixes $audit_hist, to review by hand"
      audit_flush "review unavailable after the fix" || die "commit of the review debt refused; report kept" 15
    elif [ "$audit_outage" -eq 1 ] || [ "${BUDGET_STOP:-0}" -ne 0 ]; then
      # Panne, ou plafond atteint avant l'appel : rien n'a été payé. Le dossier reste ouvert,
      # comme après un tour rouge : rien à trancher à la main.
      audit_owe
      say "ℹ the review of ${audit_task:-this turn} stays OWED: the next review covers it, or a restart re-runs it"
    else audit_handover; fi
    # Après la dette, pour qu'elle soit commitée ; un budget épuisé n'est pas une
    # panne de l'examinateur, son propre arrêt (10, 13) passe d'abord.
    review_unavailable_streak=$(( ${review_unavailable_streak:-0} + 1 ))
    if [ "$REVIEW_UNAVAILABLE_MAX" -gt 0 ] && [ "$review_unavailable_streak" -ge "$REVIEW_UNAVAILABLE_MAX" ] \
       && [ "${BUDGET_STOP:-0}" -eq 0 ]; then
      die "review unavailable $review_unavailable_streak times in a row (REVIEW_UNAVAILABLE_MAX=$REVIEW_UNAVAILABLE_MAX): the reviewer is down and every later turn would go unreviewed — work committed; fix the reviewer (last cause: $audit_base.log), then restart: a review still owed is re-run first; turns whose review was lost for good are listed in $H/logs/review-missing" 22
    fi
  else
    review_unavailable_streak=0
    # L'INDICATEUR : ce que cette tâche a coûté d'examens, et combien de
    # retouches à chacun. Trois destinations parce qu'il y a trois lecteurs —
    # la console et `loop.log` pour qui regarde tourner, `audit.tsv` pour la
    # reprise après coup, `turns.tsv` pour le tableau de bord (qui lit déjà
    # ce fichier et sait ignorer un tag qu'il ne connaît pas).
    audit_round=$((audit_round + 1))
    audit_hist="${audit_hist:+${audit_hist}→}$audit_n"
    printf '%s\tT%s\t%s\texamen=%s/%s\tretouches=%s\tverdict=%s\treviewers=%s\tcost_usd=%s\n' \
      "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$(audit_label)" "$audit_round" \
      "$AUDIT_MAX_ROUNDS" "$audit_n" "$audit_state" "$audit_reviewers" "$audit_cost" >> "$H/logs/audit.tsv"
    printf '%s\tT%s\tAUDIT\ttask=%s examen=%s/%s retouches=%s verdict=%s reviewers=%s duree=%ss\n' \
      "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$(audit_label)" "$audit_round" \
      "$AUDIT_MAX_ROUNDS" "$audit_n" "$audit_state" "$audit_reviewers" "$audit_s" >> "$H/logs/turns.tsv"
    event review task="$(audit_label)" round="$audit_round" max_rounds="$AUDIT_MAX_ROUNDS" fixes="$audit_n" \
      verdict="${audit_state/retouches/fixes}" reviewers="$audit_reviewers" cost_usd="$audit_cost" duration_s="$audit_s"
    if [ "$audit_state" = clean ]; then
      say "✔ REVIEW of ${audit_task:-the task}: CLEAN — $audit_round review(s), fixes $audit_hist · $audit_cost \$ · $audit_s s"
      audit_pending=0; audit_round=0; audit_hist=""; audit_complete_refused=0
      rm -f "$H/logs/audit-en-cours.md"; settle_review_debt; audit_close
    elif [ "$audit_round" -ge "$AUDIT_MAX_ROUNDS" ]; then
      # On n'assèche pas indéfiniment : un examinateur zélé trouvera
      # toujours quelque chose, et trois tours payés sur une même tâche
      # coûtent plus que la retouche ne rapporte. Le reste devient une
      # dette NOMMÉE, dans le fichier que l'humain lit en fin de campagne.
      say "⚠ REVIEW of ${audit_task:-the task} ABANDONED after $audit_round reviews — fixes $audit_hist · $audit_cost \$ · $audit_s s; the rest goes to BUGS.md, the campaign moves on (COMPLETE will exit 22 until a human settles it)"
      # Le dernier rapport contient les retouches restantes, pas celui
      # transmis avant cette correction.
      cp "$audit_base.rapport.md" "$H/logs/audit-en-cours.md" || die "copy of the review report refused" 15
      audit_flush "review cap" || die "commit of the review debt refused; report kept" 15
    else
      # Le rapport devient la consigne du tour suivant. Il vit dans `logs/`
      # (qui s'ignore lui-même) : dans le dépôt, il salirait l'arbre et
      # déclencherait un sauvetage à chaque examen.
      cp "$audit_base.rapport.md" "$H/logs/audit-en-cours.md" || die "copy of the review report refused" 15
      audit_pending=1
      audit_record "$H/logs/audit-owed" "$(head_sha)"   # la pointe REFUSÉE : la relance sait si le code a bougé depuis
      say "⚠ REVIEW of ${audit_task:-the task}: $audit_n fix(es) — review $audit_round/$AUDIT_MAX_ROUNDS, fixes $audit_hist · $audit_cost \$ · $audit_s s; the next turn fixes them (no new task)"
    fi
  fi
}

# Le compte n'est rejoué en cours de campagne que si un chemin de test a bougé : à la
# fin, il l'est toujours. Une découverte cassée ou un compte plus bas ne finit pas en 0.
final_test_count() {
  local n n2
  [ -n "$COLLECT_CMD" ] || return 0
  n="$(test_count)" || n="$(test_count)" \
    || die "COMPLETE refused: the tests can no longer be counted (\"$COLLECT_CMD\" fails: $(collect_why)) → $H/logs/collect.err; fix it, then restart" 3
  if [ "$n" -lt "$TESTS" ]; then
    n2="$(test_count)" && [ "$n2" -gt "$n" ] && n="$n2"
    [ "$n" -ge "$TESTS" ] || die "COMPLETE refused: $n test(s) counted at the end, $TESTS at the last verified count, and no turn touched a test path in between. Restore them; intended? \"echo $n > $H/logs/tests.count\", then restart" 3
  fi
  TESTS="$n"
}

# Les deux gardes de la fin en code 0, sur une suite déjà vérifiée verte. Les
# examens manquants d'abord (un fichier lu), l'acceptation ensuite (une suite
# jouée). parallel.sh extrait la première : sa fin heureuse obéit à la même règle.
# Comme BLOCKERS_SECTION : tant qu'un humain n'a pas relu ces tours et supprimé
# le fichier, aucune relance ne sort en 0. Un examen DÛ, lui, se rejoue tout seul.
review_missing_gate() {
  local missing="$H/logs/review-missing" never left
  tasks_of() { printf '%s\n' "$1" | cut -f1 | tr ' ' '\n' | sort -u | tr '\n' ' ' | sed 's/ $//'; }
  [ "${AUDIT:-1}" != 0 ] || return 0
  [ ! -s "$H/logs/audit-owed" ] || die "COMPLETE verified, but the review of $(sed -n 's/^task=//p' "$H/logs/audit-owed" | head -1) is still owed (reviewer outage, or committed on a red suite or a dirty tree) — restart ./$H/loop.sh: it re-runs that review first" 22
  [ -s "$missing" ] || return 0
  never="$(awk -F'\t' 'NF && $5 == ""' "$missing")"; left="$(awk -F'\t' '$5 != ""' "$missing")"
  never="${never:+$(printf '%s\n' "$never" | grep -c .) review(s) never happened (task(s): $(tasks_of "$never"))}"
  left="${left:+$(printf '%s\n' "$left" | grep -c .) review(s) left fixes open (task(s): $(tasks_of "$left"); reports in $H/BUGS.md)}"
  die "COMPLETE verified, but $never${never:+${left:+, }}$left — settle those turns by hand (task, turn, session, commit: $missing), then delete that file and restart" 22
}
# Rouge ⇒ 23, rien n'est rendu à l'agent : la suite qu'il voit est verte, celle-ci
# non — c'est à un humain de trancher. status.txt reste COMPLETE : une relance
# rejoue les deux suites sans lancer d'agent.
acceptance_gate() {
  [ -n "$ACCEPTANCE_CMD" ] || return 0
  verify_suite acceptance acceptance && { say "✔ hidden acceptance suite green (ACCEPTANCE_CMD)"; return 0; }
  die "COMPLETE verified, but the hidden acceptance suite (ACCEPTANCE_CMD) is RED — work committed and kept, nothing is sent back to the agent: a human decides (output: $VERIFY_LOG)" 23
}

# ── LES CAPACITÉS DU PROJET ─────────────────────────────────────────────────
# Réseau, Docker, appels facturés, blocage déclaré : réglés dans project.sh,
# coupés par défaut. Ce que la boucle peut tenir elle-même, elle le tient (clé
# retenue hors des tâches facturées, proxy de sortie, VM exigée pour Docker,
# plafond de tokens, arrêt sur blocage) ; le reste est dit à l'agent, et
# MANUAL.md dit ce qui n'est QUE dit.
paid_task() { [ -n "${1:-}" ] && case " $PAID_API_TASKS " in *" $1 "*) true ;; *) false ;; esac; }

# TEST_CMD, plus chaque commande de TEST_CMD_FROM (« ID=commande ») dont la tâche
# est cochée ou est celle de ce tour : une suite qui grandit avec le plan (tests
# de bout en bout à partir de l'étape qui les crée). Sans tâche connue (sauvetage,
# --check), seules les tâches cochées comptent. En couloirs : la même suite, à jouer
# d'une seule commande, l'une après l'autre, chacune dans son `bash -c` comme chez la boucle.
# Des parenthèses n'y suffisaient pas : un `#` final avalait la fermante, `&&` éteignait `set -e`.
test_cmd_now() {
  local entry cmd="$TEST_CMD" n=0
  lanes_init
  if [ "${#LANES[@]}" -gt 0 ]; then
    cmd=""
    for entry in ${LANES[@]+"${LANES[@]}"}; do
      n=$((n + 1)); entry=$(printf '%s\n' "$entry" | sed "s/'/'\\\\''/g")   # l'apostrophe se cite '\''
      cmd="$cmd${cmd:+ && }HARNESS_LANE=$n bash -c '$entry'"
    done
  else
    for entry in ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"}; do
      from_active "$entry" && cmd="$cmd && ${entry#*=}"
    done
  fi
  printf '%s\n' "$cmd"
}

# L'entrée qui nomme la tâche $1 sous le titre BLOCKERS_SECTION de PROGRESS.md.
blocker_entry() {
  [ -n "$BLOCKERS_SECTION" ] && [ -n "${1:-}" ] || return 1
  awk -v s="$BLOCKERS_SECTION" -v id="[$1]" '
    /^#/ { h = $0; sub(/^#+[[:space:]]*/, "", h); sub(/[[:space:]]+$/, "", h); inside = (h == s); next }
    inside && index($0, id) { sub(/\r$/, ""); print; found = 1; exit }
    END { exit !found }' "$H/PROGRESS.md" 2>/dev/null
}

# Ce qui prouve que la machine est une VM ; code 1 si rien ne le prouve.
# systemd-detect-virt, quand il existe, tranche seul (et le banc le simule).
vm_evidence() {
  local v
  # WSL2 est une VM, mais qui monte les disques de l'hôte : pas une machine isolée.
  grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null && return 1
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    v="$(systemd-detect-virt --vm 2>/dev/null)" && [ -n "$v" ] && [ "$v" != none ] && { echo "systemd-detect-virt: $v"; return 0; }
    return 1
  fi
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
      v="$(bounded_run "$PREFLIGHT_TIMEOUT" powershell.exe -NoProfile -Command '(Get-CimInstance Win32_ComputerSystem).Model' </dev/null 2>/dev/null | tr -d '\r')"
      case "$v" in *Virtual*|*VMware*|*KVM*|*QEMU*|*Xen*|*Parallels*|*"Standard PC"*) echo "Win32_ComputerSystem: $v"; return 0 ;; esac
      return 1 ;;
    Darwin)
      [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] && { echo "kern.hv_vmm_present=1"; return 0; }
      return 1 ;;
  esac
  v="$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | tr '\n' ' ')"
  case "$v" in *QEMU*|*KVM*|*VMware*|*VirtualBox*|*innotek*|*Xen*|*Bochs*|*"Virtual Machine"*|*Parallels*|*Hetzner*) echo "DMI: $v"; return 0 ;; esac
  grep -qw hypervisor /proc/cpuinfo 2>/dev/null && { echo "/proc/cpuinfo: hypervisor flag"; return 0; }
  return 1
}

code_list() { local s="" w; for w in "$@"; do s="$s${s:+, }\`$w\`"; done; printf '%s' "$s"; }   # « `a`, `b` »

# La section de la consigne tirée des réglages. Rien si aucun n'est actif : un
# projet qui n'en déclare pas reçoit la consigne d'avant, octet pour octet.
capabilities_block() {
  [ -n "$ALLOWED_HOSTS$PAID_API_TASKS$BLOCKERS_SECTION" ] || [ "$DOCKER_MODE" != off ] || return 0
  set -f
  echo
  echo "## Capacités de ce projet — réglées dans \`$H/project.sh\`, injectées par la boucle"
  echo
  echo "Ce qui suit précise, pour ce projet, les interdits ci-dessus ; là où rien n'est dit, ils"
  echo "tiennent tels quels : aucune publication, aucun déploiement, aucun \`git push\`, aucune action"
  echo "irréversible hors du dépôt, et un secret ne passe que par une variable d'environnement."
  if [ -n "$ALLOWED_HOSTS" ]; then
    echo "- **Réseau.** Hôtes autorisés : $(code_list $ALLOWED_HOSTS)."
    echo "  Les appels réseau sont autorisés uniquement vers ces hôtes. localhost est autorisé. Tout autre hôte est interdit."
    echo "  Tes commandes passent par le proxy de sortie de la boucle (\`HTTPS_PROXY\`), qui refuse tout"
    echo "  autre hôte et consigne chaque tentative : ne le contourne pas (ni \`unset\`, ni \`--noproxy\`)."
    echo "  Un hôte qui manque se signale dans \`$H/BUGS.md\`, il ne se force pas. WebFetch et WebSearch"
    echo "  restent refusés."
  fi
  case "$DOCKER_MODE" in
    agent)
      echo "- **Docker** — autorisé, uniquement dans le dépôt du projet : \`docker compose\` (\`build\`, \`up\`,"
      echo "  \`down\`, \`ps\`, \`logs\`, \`exec\`, \`run\`, \`version\`, \`config\`), \`docker build\`$([ -z "$DOCKER_IMAGES" ] || printf ', et `docker run --rm` pour les images %s' "$(code_list $DOCKER_IMAGES)")."
      echo "  Interdits : \`--privileged\`, tout montage d'un chemin hors du dépôt, \`docker system prune\`, la"
      echo "  suppression de conteneurs, d'images ou de volumes qui n'appartiennent pas au projet,"
      echo "  \`docker push\`, \`docker login\`." ;;
    harness)
      echo "- **Docker** — réservé à la vérification de la boucle : tu n'exécutes aucune commande \`docker\`." ;;
  esac
  if [ -n "$PAID_API_TASKS" ]; then
    echo "- **Appels facturés** — permis seulement pendant les tâches $(code_list $PAID_API_TASKS) et seulement"
    if [ -n "$PAID_API_SCRIPTS" ]; then echo "  par $(code_list $PAID_API_SCRIPTS), dans les plafonds de tokens que fixe la tâche."
    else echo "  par les commandes que la tâche prévoit, dans les plafonds de tokens qu'elle fixe."; fi
    [ "$PAID_API_MAX_TOKENS" -gt 0 ] 2>/dev/null && \
      echo "  Plafond cumulé de la campagne : $PAID_API_MAX_TOKENS tokens — la boucle l'arrête au-delà."
    if ! paid_task "${task_id:-}"; then
      echo "  **Ce tour : aucun appel facturé**, aucune commande qui facture."
    elif [ -n "$PAID_API_KEY_VALUE" ]; then
      echo "  **Ce tour (${task_id}) : autorisés.** La clé est dans \`\$HARNESS_ANTHROPIC_API_KEY\` ; passe-la"
      echo "  seulement sur la ligne de commande d'un script prévu :"
      echo "  \`ANTHROPIC_API_KEY=\"\$HARNESS_ANTHROPIC_API_KEY\" <commande du script>\`. Ne l'affiche jamais,"
      echo "  ne l'écris dans aucun fichier, journal ni commit : la boucle le vérifie et arrête la campagne."
    else
      echo "  **Ce tour (${task_id}) : la clé est ABSENTE.** N'appelle rien de facturé ; applique ce que"
      echo "  le plan prévoit quand la clé manque."
    fi
  fi
  if [ -n "$BLOCKERS_SECTION" ]; then
    echo "- **Blocage** — si ta tâche ne peut pas aboutir (pré-requis absent, contradiction du plan,"
    echo "  test qui contredit la spécification, hôte ou outil manquant), ne la contourne pas et n'en"
    echo "  prends pas une autre : écris sous le titre \`## $BLOCKERS_SECTION\` de \`$H/PROGRESS.md\`"
    echo "  (absent ? crée-le AVANT le journal, dont les entrées ne doivent pas tomber dessous)"
    echo "  l'entrée \`- **[${task_id:-ID}]** cause — ce qui manque\`, laisse la case décochée et commite :"
    echo "  la boucle arrête la campagne et remonte le blocage à l'humain. Pour ta tâche, cette règle"
    echo "  remplace le renvoi vers \`BUGS.md\`. Rien sous ce titre si tu n'es pas bloqué."
  fi
  set +f
}

# Préflight des capacités. Appelé AVANT celui des fournisseurs : la sonde de la
# clé décide si Claude Code s'authentifie avec elle (PAID_KEY_FOR_CLI).
capabilities_preflight() {
  local h t id ev
  if [ -n "$ALLOWED_HOSTS" ]; then
    for h in $ALLOWED_HOSTS; do
      case "$h" in *[!A-Za-z0-9.:_-]*) die "ALLOWED_HOSTS: \"$h\" is not a host name (no scheme, path, port or wildcard)" ;; esac
    done
    [ -f "$H/egress-proxy.py" ] || die "ALLOWED_HOSTS needs $H/egress-proxy.py (incomplete copy of the engine?)"
    "$PYTHON" -c 'import socketserver' >/dev/null 2>&1 || die "ALLOWED_HOSTS needs python ($PYTHON) for the egress proxy"
  fi
  if [ "$DOCKER_MODE" != off ]; then
    # Accès Docker = accès root, et c'est l'agent qui écrit les Dockerfile et
    # compose que Docker exécute : en mode harness aussi.
    if ev="$(vm_evidence)"; then say "  DOCKER_MODE=$DOCKER_MODE — dedicated VM detected ($ev)"
    elif [ "$DOCKER_ALLOW_NON_VM" = 1 ]; then
      say "⚠ DOCKER_MODE=$DOCKER_MODE on a machine NOT detected as a VM — accepted by DOCKER_ALLOW_NON_VM=1: Docker gives root on THIS machine to whoever writes the Dockerfiles and compose files"
    else
      die "DOCKER_MODE=$DOCKER_MODE refused: this machine is not detected as a virtual machine. Docker access is root access, and the agent writes the files Docker runs — run the campaign in a dedicated VM, or accept it explicitly with DOCKER_ALLOW_NON_VM=1 in $H/project.sh"
    fi
    command -v docker >/dev/null 2>&1 || say "⚠ DOCKER_MODE=$DOCKER_MODE but no docker command on this machine"
  fi
  if [ "$PROVIDER" = codex ] && { [ -n "$ALLOWED_HOSTS$PAID_API_TASKS" ] || [ "$DOCKER_MODE" = agent ]; }; then
    say "⚠ ALLOWED_HOSTS, DOCKER_MODE=agent and PAID_API_TASKS are wired for the Claude agent: Codex's workspace-write sandbox cuts the network of its commands, the egress proxy included (its only switch, -c sandbox_workspace_write.network_access=true in CODEX_EXTRA_ARGS, opens every host), and Docker under that sandbox is undocumented — see MANUAL.md"
  fi
  for t in ${TEST_CMD_FROM[@]+"${TEST_CMD_FROM[@]}"}; do
    id="${t%%=*}"
    case "$t" in *=?*) ;; *) die "TEST_CMD_FROM: \"$t\" — expected \"TASK_ID=command\"" ;; esac
    printf '%s\n' "$id" | grep -qE '^[A-Za-z]{1,3}[0-9]+[A-Za-z0-9.-]*$' || die "TEST_CMD_FROM: \"$id\" is not a task id"
    todo_ids | grep >/dev/null -xF -e "$id" || task_archived "$id" || say "⚠ TEST_CMD_FROM: task $id not found in $H/TODO.md — \"${t#*=}\" will never run"
  done
  [ "${#TEST_CMD_FROM[@]}" -eq 0 ] || say "  test command now: $(test_cmd_now)"
  [ -n "$PAID_API_TASKS" ] || return 0
  case "$PAID_API_MAX_TOKENS" in ''|*[!0-9]*) die "invalid PAID_API_MAX_TOKENS: \"$PAID_API_MAX_TOKENS\" (integer, 0 = no cap)" ;; esac
  for t in $PAID_API_TASKS; do
    todo_ids | grep >/dev/null -xF -e "$t" || task_archived "$t" || say "⚠ PAID_API_TASKS: task $t not found in $H/TODO.md — it will never receive the key"
  done
  if [ "$PAID_API_MAX_TOKENS" -gt 0 ]; then
    type project_paid_api_tokens >/dev/null 2>&1 || die "PAID_API_MAX_TOKENS=$PAID_API_MAX_TOKENS but project_paid_api_tokens is not declared in $H/project.sh: the cap could not be measured"
    paid_api_cap_check
    say "  paid API: $PAID_API_USED / $PAID_API_MAX_TOKENS tokens used (project_paid_api_tokens)"
  fi
  if [ -z "$PAID_API_KEY_VALUE" ]; then
    say "ℹ ANTHROPIC_API_KEY not set: the paid tasks ($PAID_API_TASKS) will run without a key — their instruction says so"
    return 0
  fi
  "$PYTHON" -c 'import sys' >/dev/null 2>&1 || die "PAID_API_TASKS with a key needs python ($PYTHON): the leak check redacts the logs with it"
  # Claude Code a-t-il un AUTRE moyen de s'authentifier ? La boucle s'est relancée
  # sans la clé : la sonde tourne donc sans elle. Non ⇒ on ne casse pas son
  # authentification, on la lui rend sous son nom, et on le dit.
  if [ "${RESCUE_ONLY:-0}" != 1 ]; then
    t=""
    if [ "$PROVIDER" = claude ]; then t="$AGENT_BIN"
    elif [ "$AUDIT" != 0 ] && [ "$REVIEW_PROVIDER_RESOLVED" = claude ]; then t="$REVIEW_AGENT_BIN_RESOLVED"; fi
    if [ -n "$t" ] && ! bounded_run "$PREFLIGHT_TIMEOUT" "$t" auth status </dev/null >/dev/null 2>&1 \
       && ANTHROPIC_API_KEY="$PAID_API_KEY_VALUE" bounded_run "$PREFLIGHT_TIMEOUT" "$t" auth status </dev/null >/dev/null 2>&1; then
      PAID_KEY_FOR_CLI=1
      say "⚠ Claude Code authenticates with ANTHROPIC_API_KEY itself (no other login answers \"auth status\"): the key stays in the agent CLI's environment on EVERY turn — its own calls are billed to it and its commands can read it, so outside PAID_API_TASKS only the instruction forbids billed calls. Log Claude Code in (claude auth login, or CLAUDE_CODE_OAUTH_TOKEN) to withhold it"
      return 0
    fi
  fi
  say "  paid API: ANTHROPIC_API_KEY withheld from the agent, the reviewer and the test suite; handed over as HARNESS_ANTHROPIC_API_KEY on: $PAID_API_TASKS"
  [ -z "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-}" ] || say "⚠ CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is set: Claude Code may strip HARNESS_ANTHROPIC_API_KEY from the agent's commands"
}

# Tokens facturés consommés, d'après le projet (project_paid_api_tokens lit les
# rapports de ses scripts) ; arrêt en code 13 au-delà du plafond, ou si la mesure
# manque — un plafond qu'on ne sait pas mesurer serait inerte.
PAID_API_USED=""
paid_api_cap_check() {
  local used
  [ "$PAID_API_MAX_TOKENS" -gt 0 ] 2>/dev/null || return 0
  used="$(bounded_run "$PREFLIGHT_TIMEOUT" project_paid_api_tokens 2>/dev/null | tail -1 | tr -d '\r[:space:]')"
  case "$used" in ''|*[!0-9]*) die "PAID_API_MAX_TOKENS=$PAID_API_MAX_TOKENS requested, but project_paid_api_tokens gave no token count (\"$used\") — stopping rather than keeping an inert cap" 13 ;; esac
  [ "$used" -lt "$PAID_API_MAX_TOKENS" ] || die "paid API token cap reached: $used ≥ $PAID_API_MAX_TOKENS (PAID_API_MAX_TOKENS, counted by project_paid_api_tokens) — campaign stopped cleanly" 13
  PAID_API_USED="$used"
}

# La clé n'a rien à faire dans les journaux ni dans le dépôt. Dans les journaux,
# elle est effacée — avant que la trace du tour ne s'affiche, et une dernière
# fois en sortie ; dans le dépôt, la boucle s'arrête AVANT tout sauvetage qui la
# commiterait — l'historique, seul l'humain le réécrit.
paid_key_redact_logs() {
  [ -n "${PAID_API_KEY_VALUE:-}" ] || return 0
  local f found
  found="$(grep -rlF -f <(printf '%s\n' "$PAID_API_KEY_VALUE") "$H/logs" 2>/dev/null)"
  if [ -n "$found" ]; then
    while IFS= read -r f; do
      printf '%s' "$PAID_API_KEY_VALUE" | "$PYTHON" -c 'import sys
k = sys.stdin.buffer.read()
with open(sys.argv[1], "rb") as f: b = f.read()
with open(sys.argv[1], "wb") as f: f.write(b.replace(k, b"[REDACTED]"))' "$f"
    done <<EOF
$found
EOF
    say "⚠ the API key appeared in $(printf '%s\n' "$found" | wc -l | tr -d ' ') harness log file(s) — replaced by [REDACTED]; an agent printed it although its instruction forbids it"
  fi
}
paid_key_leak_check() {   # $1 = HEAD d'avant le tour (vide : l'arbre seul)
  [ -n "$PAID_API_KEY_VALUE" ] || return 0
  paid_key_redact_logs
  # Sans -q : un grep qui sort au premier résultat ferait mourir git en SIGPIPE,
  # et pipefail rendrait « absent ».
  if { [ -n "${1:-}" ] && git log -p "$1"..HEAD 2>/dev/null | grep -F -f <(printf '%s\n' "$PAID_API_KEY_VALUE") >/dev/null; } \
     || printf '%s\n' "$PAID_API_KEY_VALUE" | git grep -qF --untracked -f - 2>/dev/null; then
    die "the API key was written into the REPOSITORY (a commit of this turn, or a file of the work tree) — nothing was committed on top of it. Do NOT push: remove it from the tree and the history, then revoke the key" 21
  fi
}

# Le proxy de sortie (egress-proxy.py) : démarré une fois par session, il
# s'arrête avec la boucle, ou de lui-même quand le verrou disparaît.
EGRESS_PID=""; EGRESS_ENV_FILE=""
egress_start() {
  [ -n "$ALLOWED_HOSTS" ] || return 0
  local i=0 port v
  rm -f "$H/logs/egress.port"
  # shellcheck disable=SC2086 # une liste d'hôtes
  "$PYTHON" "$H/egress-proxy.py" --port-file "$H/logs/egress.port" --log "$H/logs/egress.log" \
    --watch "$H/.lock" $ALLOWED_HOSTS </dev/null >/dev/null 2>>"$H/logs/egress.err" &
  EGRESS_PID=$!
  disown "$EGRESS_PID" 2>/dev/null || true   # hors de la table des jobs : pas de « Killed » à la sortie
  while [ ! -s "$H/logs/egress.port" ]; do
    { kill -0 "$EGRESS_PID" 2>/dev/null && [ "$i" -lt 15 ]; } || die "the egress proxy did not start (ALLOWED_HOSTS) → $H/logs/egress.err"
    sleep 1; i=$((i + 1))
  done
  port="$(tr -d '\r\n ' < "$H/logs/egress.port")"
  EGRESS_ENV_FILE="$PWD/$H/logs/egress.env"
  {
    for v in HTTPS_PROXY HTTP_PROXY https_proxy http_proxy; do printf 'export %s=http://127.0.0.1:%s\n' "$v" "$port"; done
    printf 'export NO_PROXY=localhost,127.0.0.1,::1\nexport no_proxy=localhost,127.0.0.1,::1\n'
    # Le fetch intégré de Node n'honore HTTPS_PROXY que sous ce drapeau (versions récentes).
    printf 'export NODE_USE_ENV_PROXY=1\n'
  } > "$EGRESS_ENV_FILE"
  say "  egress proxy 127.0.0.1:$port — the agent's commands reach only: $ALLOWED_HOSTS (localhost is never proxied); every attempt in $H/logs/egress.log"
}
egress_count() { if [ -f "$H/logs/egress.log" ]; then wc -l < "$H/logs/egress.log" | tr -d ' '; else echo 0; fi; }
egress_report() {   # $1 = lignes du journal au début du tour
  [ -n "$EGRESS_ENV_FILE" ] || return 0
  local hosts
  hosts="$(tail -n "+$(( ${1:-0} + 1 ))" "$H/logs/egress.log" 2>/dev/null | awk -F '\t' '$2 == "DENY" { print $3 }' | sort -u | tr '\n' ' ')"
  [ -z "$hosts" ] || say "⚠ egress refused this turn — host(s) outside ALLOWED_HOSTS: ${hosts% } ($H/logs/egress.log)"
}

# La consigne du tour = prompt.md + l'état que l'agent aurait dû aller chercher
# lui-même. Mesuré le 30/07 : 37 des 50 appels d'un tour coupé étaient de la
# lecture et de la recherche. Ce qui est volatil et tient en dix lignes (tâche
# courante, derniers commits, chantier ouvert) est donc injecté — le reste
# (l'audit, les pièges du dépôt) reste à lire, c'est le fond du travail.
build_prompt() {   # $1 = fichier de consigne à écrire
  {
    cat "$H/prompt.md"
    capabilities_block
    echo
    echo "## État au début de ce tour — injecté par la boucle, inutile de le rechercher"
    echo
    echo "- Budget de CE tour : **$AGENT_MAX_TURNS appels d'outils** (au-delà tu es coupé ;"
    echo "  la boucle reprendra ta session, mais mieux vaut avoir commité)."
    # Les commandes viennent de `project.sh` et sont EXACTEMENT celles que la
    # boucle rejouera pour vérifier le tour. Les injecter évite qu'un `prompt.md`
    # les recopie — c'était la plus grosse part de projet figée dans la consigne,
    # et deux endroits à mettre à jour au moindre changement d'outillage.
    [ -n "$BUILD_CMD" ] && echo "- Compilation : \`$BUILD_CMD\`"
    echo "- Suite de tests (la boucle la rejoue après ton tour — un rouge est une régression) :"
    echo "  \`$(test_cmd_now)\`"
    # Sans liste : ni un script d'une étape future (TEST_CMD_FROM) ni la suite cachée ne s'annoncent.
    echo "- À ne JAMAIS modifier (la boucle s'arrête) : \`$H/project.sh\`, \`$H/prompt.md\`, \`$H/CLAUDE.md\`, l'état dans \`$H/logs/\`$(
      [ -z "$CONTROL_FILES" ] || printf ',\n  les scripts qui lancent la suite de tests')."
    if [ "$AUDIT" != 0 ]; then
      echo "- Un test que tu vois échouer PUIS passer sans que rien n'ait changé est instable. Écrit ou modifié"
      echo "  par toi dans ce tour : corrige-le. Sinon n'y touche pas : ajoute à \`$H/BUGS.md\` cette ligne, telle quelle"
      echo "  (la boucle la lit, compte les signalements et fera corriger le test) :"
      echo "  \`- [ ] UNSTABLE_TEST: <nom du test> — <ce que tu as vu>\`"
      echo "  Déjà signalé, et il vient de retomber : ajoute une NOUVELLE ligne, avec le nom exact de \`$H/logs/unstable-tests\`."
    fi
    if [ -n "$PROJECT_NOTES" ]; then
      printf '%s\n' "$PROJECT_NOTES"
    fi
    # Un examen a REFUSÉ le tour précédent : ce tour-ci est un tour de
    # CORRECTION, et la « prochaine tâche non cochée » désignerait la SUIVANTE
    # (la case de la tâche refusée reste cochée — c'est son contenu qui est en
    # cause, pas l'avancement). L'agent est amnésique : sans ce bloc, il
    # enchaînerait sur autre chose et les retouches seraient perdues.
    if [ "${audit_pending:-0}" -eq 1 ] && [ -f "$H/logs/audit-en-cours.md" ]; then
      echo "- ⛔ **Tour de CORRECTION.** L'examen du tour précédent a REFUSÉ le travail"
      echo "  livré sur **${audit_task:-la tâche précédente}** (examen $audit_round/$AUDIT_MAX_ROUNDS,"
      echo "  $audit_n retouche(s)). Tu ne prends AUCUNE nouvelle case : ta tâche de ce"
      echo "  tour est de corriger ces retouches, toutes, et rien d'autre."
      echo
      echo "  La tâche examinée :"
      echo '```'
      printf '%s\n' "$audit_task_line"
      echo '```'
      echo
      echo "  Le rapport d'examen :"
      echo '```'
      # Extrait borné pour le contexte ; le rapport entier reste accessible.
      head -c "$AUDIT_DIFF_MAX" "$H/logs/audit-en-cours.md"; echo
      echo "Rapport complet à lire : $H/logs/audit-en-cours.md (traiter aussi les retouches au-delà de cet extrait)."
      echo '```'
      echo
      echo "  Corrige, prouve par un test ce qui est prouvable, joue les tests pertinents pour ces retouches et leurs callers (la boucle rejoue la suite complète après ton tour),"
      echo "  puis commite en citant ${audit_task:-la tâche} et « retouches d'examen »."
      echo "  Une retouche que tu juges INFONDÉE ne se corrige pas : écris pourquoi"
      echo "  dans PROGRESS.md, l'examen suivant tranchera sur pièces."
      echo "  En double examen, regroupe les doublons et justifie toute demande contradictoire"
      echo "  dans PROGRESS.md en citant le fournisseur et le numéro de chaque retouche."
      [ "${audit_complete_refused:-0}" -eq 1 ] && \
        echo "  ⚠ La campagne avait été revendiquée terminée, l'examen l'a refusée : si tout est corrigé ET fini, réécris COMPLETE dans \`$H/status.txt\`."
    else
      echo "- Prochaine tâche non cochée de \`$H/TODO.md\` (c'est la tienne) :"
      echo '```'
      # La première tâche NON cochée et elle seule, lignes de continuation
      # comprises : on s'arrête à la case suivante, sinon « c'est la tienne »
      # désigne trois tâches à la fois.
      awk '/^[[:space:]]*-[[:space:]]*\[[ xX]\]/ { if (f) exit; if ($0 ~ /\[ \]/) f = 1 } f' "$H/TODO.md"
      echo '```'
    fi
    echo "- Trois derniers commits :"
    echo '```'
    git log -3 --oneline 2>/dev/null
    echo '```'
    if dirty; then
      echo "- ⚠ **Chantier ouvert** (un tour a été coupé ; les tests sont peut-être"
      echo "  rouges parce qu'une preuve de test était en cours) :"
      echo '```'
      git status --porcelain
      echo '```'
    else
      echo "- Arbre de travail propre."
    fi
    # Sans cette ligne, la politique « le tour suivant répare » est un vœu :
    # l'agent, amnésique, n'a aucun moyen de savoir que le commit précédent a
    # laissé la suite rouge.
    if [ "${suite_red:-0}" -gt 0 ]; then
      echo "- ❌ **La suite de tests est ROUGE** : le tour précédent a commité une"
      echo "  régression. RÉPARE-LA d'abord — c'est ta tâche, avant toute autre."
    fi
    commit_instruction
  } > "$1"
}

# Sans git, sans agent ni suite jouable, la boucle tourne 40 fois à vide sans
# rien dire. Chaque refus nomme l'outil ET la manière de s'en sortir : un
# préflight qui dit « Git Bash requis » sur un Mac n'aide personne.
# La config de l'opérateur, écartée ou non, se dit au préflight (#31) ; la
# liste CODEX_DISABLED_MCP_SERVERS s'éprouve sans appel de modèle : un nom
# que Codex ne déclare pas (serveur apporté par un plugin) lui fait refuser
# SA configuration à chaque examen, quand le préflight disait ok.
operator_config_preflight() {
  local codex_bin="" s err
  local -a mcp_off=()
  if [ "$PROVIDER" = codex ]; then codex_bin="$AGENT_BIN"
  elif [ "$AUDIT" != 0 ] && [ "$REVIEW_PROVIDER_RESOLVED" = codex ]; then codex_bin="$REVIEW_AGENT_BIN_RESOLVED"; fi
  [ "${RESCUE_ONLY:-0}" = 1 ] && return 0
  # Binaire absent : le préflight le dit plus loin, sans sonde trompeuse ici.
  [ -n "$codex_bin" ] && ! command -v "$codex_bin" >/dev/null 2>&1 && codex_bin=""
  if [ "$OPERATOR_CONFIG" = isolate ]; then
    if [ "$PROVIDER" = claude ] || { [ "$AUDIT" != 0 ] && [ "$REVIEW_PROVIDER_RESOLVED" = claude ]; }; then
      say "ℹ operator config set aside for Claude: --setting-sources project,local --strict-mcp-config (OPERATOR_CONFIG=inherit brings its hooks, plugins, skills and MCP servers back)"
    fi
    if [ -n "$codex_bin" ]; then
      codex_isolation_probe "$codex_bin"
      if codex_isolated; then say "ℹ operator config set aside for codex: ${CODEX_ISOLATION_ARGS[*]}"
      else say "⚠ this codex cannot set aside the operator's config (no --ignore-user-config on \"exec resume\"): its MCP servers, plugins and hooks load in every call — update codex, or list servers in CODEX_DISABLED_MCP_SERVERS"; fi
    fi
  fi
  [ -n "$codex_bin" ] && [ "${#CODEX_DISABLED_MCP_SERVERS[@]}" -gt 0 ] || return 0
  if codex_ignores_user_config; then
    say "ℹ CODEX_DISABLED_MCP_SERVERS not passed: the operator's config is not loaded, so neither are its servers"
    return 0
  fi
  for s in ${CODEX_DISABLED_MCP_SERVERS[@]+"${CODEX_DISABLED_MCP_SERVERS[@]}"}; do mcp_off+=( -c "mcp_servers.$s.enabled=false" ); done
  err="$(bounded_run "$PREFLIGHT_TIMEOUT" "$codex_bin" ${mcp_off[@]+"${mcp_off[@]}"} mcp list </dev/null 2>&1 >/dev/null)" \
    || die "CODEX_DISABLED_MCP_SERVERS: codex refuses its configuration with these names ($(printf '%s' "$err" | grep -v '^ *$' | tr '\n' ' ' | cut -c1-160)) — list only servers declared under [mcp_servers.*] in its config.toml, not those a plugin brings"
}

provider_preflight() { # fournisseur binaire rôle
  local provider="$1" bin="$2" role="$3" help rc check_cmd
  [ "$PROVIDER_PREFLIGHT" = off ] && return 0
  [ "${RESCUE_ONLY:-0}" = 1 ] && return 0
  # Déjà sondé AVEC la clé, qu'il faut à ce CLI (cf. capabilities_preflight).
  if [ "$provider" = claude ] && [ "$PAID_KEY_FOR_CLI" = 1 ]; then
    say "  authentication $role/$provider: ANTHROPIC_API_KEY (checked by the paid-API preflight)"; return 0
  fi
  if [ "$role" = audit ]; then check_cmd="${REVIEW_PREFLIGHT_CMD:-}"
  else check_cmd="${AGENT_PREFLIGHT_CMD:-}"; fi
  if [ -n "$check_cmd" ]; then
    bounded_run "$PREFLIGHT_TIMEOUT" bash -c "$check_cmd" >/dev/null 2>&1 || die "preflight $role/$provider unavailable or timed out (project command)"
    return 0
  fi
  # Les aides ne lancent aucun modèle. On ne tente auth status que si le CLI
  # le propose ; les vieux wrappers doivent passer par le crochet explicite.
  if [ "$provider" = codex ]; then
    help="$(bounded_run "$PREFLIGHT_TIMEOUT" "$bin" login --help </dev/null 2>/dev/null)"
  else help="$(bounded_run "$PREFLIGHT_TIMEOUT" "$bin" auth --help </dev/null 2>/dev/null)"; fi
  rc=$?
  [ "$rc" -ne 124 ] || die "preflight $role/$provider: timed out after ${PREFLIGHT_TIMEOUT}s (PREFLIGHT_TIMEOUT)"
  if ! printf '%s' "$help" | grep >/dev/null -e 'status'; then
    [ "$PROVIDER_PREFLIGHT" != strict ] || die "preflight auth $role/$provider not available; configure the preflight hook"
    say "⚠ authentication $role/$provider cannot be checked by this CLI; quota not measured"
    return 0
  fi
  if [ "$provider" = codex ]; then bounded_run "$PREFLIGHT_TIMEOUT" "$bin" login status </dev/null >/dev/null 2>&1; rc=$?
  else bounded_run "$PREFLIGHT_TIMEOUT" "$bin" auth status </dev/null >/dev/null 2>&1; rc=$?; fi
  [ "$rc" -ne 124 ] || die "$role/$provider: \"auth status\" gave no answer in ${PREFLIGHT_TIMEOUT}s — slow start of the CLI, not a refused login: raise PREFLIGHT_TIMEOUT (project.sh), no turn launched"
  [ "$rc" -eq 0 ] || die "authentication $role/$provider unavailable (code $rc), no turn launched"
  say "  authentication $role/$provider present; balance/quota cannot be checked without a provider call"
}

preflight() {
  local t audit_no_model
  for t in "$TURN_TIMEOUT" "$VERIFY_TIMEOUT" "$PREFLIGHT_TIMEOUT"; do
    awk -v n="$t" 'BEGIN{exit !(n ~ /^[0-9]+([.][0-9]+)?$/ && n>0)}' || die "invalid timeout: $t (strictly positive number required)"
  done
  case "$STOP_TIMEOUT" in ''|*[!0-9]*|0) die "invalid STOP_TIMEOUT: \"$STOP_TIMEOUT\" (integer number of seconds ≥ 1)" ;; esac
  say "▶ harness engine v$(harness_version)"
  # Règle 3 : un garde-fou inactif doit se dire, et un moteur déjà divergent
  # doit se voir AVANT de lancer un agent qui va l'aggraver.
  if [ -f "$MANIFEST" ]; then
    local d0; d0="$(engine_drift)"
    if [ -n "$d0" ]; then say_engine_drift "$d0" "before this run even started"
    else say "  faithful copy of $(engine_origin source)"; fi
    # La bannière annonçait la version INSTALLÉE et « copie conforme de … »,
    # sans jamais la comparer à la source : on pouvait tourner deux versions
    # majeures en arrière sans qu'un mot ne le dise, et découvrir après coup
    # qu'un avertissement — ou un `--pause` — n'existait pas encore chez soi.
    # `harness-update` existait déjà ; encore fallait-il PENSER à l'appeler.
    # Le chemin de la source est une donnée du manifeste : s'il n'est pas
    # joignable depuis cette machine (autre poste, dossier déplacé), on se tait
    # plutôt que de crier sur une comparaison impossible.
    # On compare des versions NUES des deux côtés : `--export` estampille la
    # copie d'un suffixe `+g<sha>` que la source n'a jamais. Comparée brute,
    # CHAQUE copie fraîchement exportée criait « monter de version » juste
    # sous « copie conforme » — et `/harness-update`, relancé sur ce conseil,
    # constatait qu'il n'y avait rien à faire (issues #15, #16, #18).
    local src_dir src_ver inst_ver
    src_dir="$(engine_origin source)"
    if [ -n "$src_dir" ] && [ -r "$src_dir/VERSION" ]; then
      src_ver="$(head -1 "$src_dir/VERSION" 2>/dev/null | tr -d '\r[:space:]' | sed 's/+.*//')"
      inst_ver="$(harness_version | sed 's/+.*//')"
      if [ -n "$src_ver" ] && [ "$src_ver" != "$inst_ver" ]; then
        say "⚠ engine $(harness_version) — the source is at $src_ver: upgrade before launching (/harness-update)"
      fi
    fi
  else
    say "  no ENGINE.manifest — this installation is treated as the engine SOURCE"
  fi
  for t in git date grep awk sed cut wc comm sort; do
    command -v "$t" >/dev/null || die "missing tool: $t (Git Bash on Windows, coreutils elsewhere)"
  done
  command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \
    || die "neither sha256sum nor shasum — without a hash, the frozen objective is no longer watched (macOS: shasum is provided; Linux: coreutils package)"
  [ "${#TIMEOUT_CMD[@]}" -gt 0 ] || say "ℹ neither timeout nor gtimeout — Bash watchdog active"
  git rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository: the harness commits, it needs one (git init)"
  H_GIT_PREFIX="$(git rev-parse --show-prefix)$H/"
  git_write_preflight
  case "$CODEX_GIT_SAFE_DIRECTORY" in on|off) ;; *) die "invalid CODEX_GIT_SAFE_DIRECTORY (on | off)" ;; esac
  # ── Le worktree LIÉ, et l'agent qui ne peut pas commiter ──────────────────
  # Dans un worktree lié, `index.lock` ne vit pas dans le dossier de travail
  # mais dans les métadonnées du dépôt PRINCIPAL. Un agent enfermé dans un bac
  # à sable qui n'autorise l'écriture que sous son dossier de travail échoue
  # donc sur `git add`, en « Permission denied ». Mesuré sous Windows avec
  # Codex : ni une racine d'écriture supplémentaire, ni un dossier autorisé en
  # plus, ni une ACL nominative n'y changent quoi que ce soit.
  # `git_write_preflight` ci-dessus sonde le PARENT — qui, lui, écrit très
  # bien : sans ce contrôle, le refus ne se découvre qu'après plusieurs tours
  # dont pas un seul n'a été commité. COMMIT_MODE=harness (le défaut de ce
  # fournisseur) confie le commit au parent et règle le problème.
  if [ "$PROVIDER" = codex ] && [ "$COMMIT_MODE" = agent ] \
     && [ "$(git rev-parse --git-dir)" != "$(git rev-parse --git-common-dir)" ]; then
    die "COMMIT_MODE=agent with this provider in a LINKED worktree: its sandbox cannot write index.lock (it lives in the metadata of the main repository, outside the working directory) and no turn would be committed. → COMMIT_MODE=harness, the default for this provider" 15
  fi
  case "$RESCUE_LOG_MODE" in commits|single) ;; *) die "invalid RESCUE_LOG_MODE (commits | single)" ;; esac
  for t in "$RESCUE_MAX" "$INFRA_FAILURE_MAX"; do
    case "$t" in ''|*[!0-9]*|0) die "RESCUE_MAX/INFRA_FAILURE_MAX must be a positive integer" ;; esac
  done
  case "$REVIEW_UNAVAILABLE_MAX" in ''|*[!0-9]*) die "REVIEW_UNAVAILABLE_MAX must be an integer (0 = never stop)" ;; esac
  case "$UNSTABLE_FIX_AFTER" in *[!0-9]*) die "UNSTABLE_FIX_AFTER must be an integer (0 = unstable tests are fixed before COMPLETE only)" ;; esac
  command -v "$AGENT_BIN" >/dev/null      || die "agent not found: $AGENT_BIN (install the chosen CLI, or set AGENT_BIN and AGENT_PROVIDER)"
  say "  provider: $PROVIDER · CLI: $AGENT_BIN"
  case "$PROVIDER_PREFLIGHT" in auto|strict|off) ;; *) die "invalid PROVIDER_PREFLIGHT" ;; esac
  case "$CONTEXT_POLICY" in warn|fail) ;; *) die "invalid CONTEXT_POLICY (warn | fail)" ;; esac
  case "$CLAUDE_STRICT_MCP" in auto|on|off) ;; *) die "invalid CLAUDE_STRICT_MCP (auto | on | off)" ;; esac
  case "$OPERATOR_CONFIG" in isolate|inherit) ;; *) die "invalid OPERATOR_CONFIG (isolate | inherit)" ;; esac
  operator_config_preflight
  provider_args "$PROVIDER" execution || die "invalid provider arguments"
    if [ "$PROVIDER" = codex ]; then
    bounded_run "$PREFLIGHT_TIMEOUT" "$AGENT_BIN" exec --help >/dev/null 2>&1 || die "$AGENT_BIN does not provide \"exec\" or timed out: incompatible Codex CLI"
    [ -n "$DISALLOWED$DISALLOWED_PATTERNS" ] && say "⚠ Claude denylist cannot be carried over to Codex: the adapter enforces the workspace-write sandbox; network and writes outside the workspace stay refused by the sandbox"
  fi
  capabilities_preflight
  if [ "$AUDIT" != 0 ]; then
    command -v "$REVIEW_AGENT_BIN_RESOLVED" >/dev/null 2>&1 || \
      die "reviewer $REVIEW_PROVIDER_RESOLVED not found: $REVIEW_AGENT_BIN_RESOLVED (COLLAB_MODE=$COLLAB_MODE; install the second CLI, set REVIEW_AGENT_BIN, or choose solo)"
    if [ "$REVIEW_PROVIDER_RESOLVED" = codex ]; then
      bounded_run "$PREFLIGHT_TIMEOUT" "$REVIEW_AGENT_BIN_RESOLVED" exec --help >/dev/null 2>&1 || \
        die "$REVIEW_AGENT_BIN_RESOLVED does not provide \"exec\": incompatible Codex reviewer CLI"
    fi
    say "  collaboration: $COLLAB_MODE · main=$PROVIDER · reviewer=$REVIEW_PROVIDER_RESOLVED$( [ "$COLLAB_MODE" = solo ] && printf " (solo: REVIEW_PROVIDER not used)")"
    provider_args "$REVIEW_PROVIDER_RESOLVED" audit || die "invalid reviewer arguments"
    provider_preflight "$REVIEW_PROVIDER_RESOLVED" "$REVIEW_AGENT_BIN_RESOLVED" audit
  fi
  provider_preflight "$PROVIDER" "$AGENT_BIN" execution
  for t in "$MAX_TURNS" "$MAX_COST" "$MAX_CAMPAIGN_COST" "$MAX_TOKENS" "$MAX_WALL_MINUTES" "$HEARTBEAT_INTERVAL" "$VERIFY_SLOW_FACTOR"; do
    awk -v n="$t" 'BEGIN{exit !(n ~ /^[0-9]+([.][0-9]+)?$/)}' || die "invalid budget: \"$t\" must be a positive number or zero"
  done
  if [ "$ALLOW_UNLIMITED" != 1 ] && ! awk -v c="$MAX_COST" -v g="$MAX_CAMPAIGN_COST" -v t="$MAX_TOKENS" -v w="$MAX_WALL_MINUTES" 'BEGIN{exit !(c+0>0 || g+0>0 || t+0>0 || w+0>0)}'; then
    die "no cost, token or duration cap: set a cap, or ALLOW_UNLIMITED=1 explicitly"
  fi
  if awk -v c="$MAX_COST" -v g="$MAX_CAMPAIGN_COST" 'BEGIN{exit !(c+0>0 || g+0>0)}' \
     && { [ "$PROVIDER" = codex ] || { [ "$AUDIT" != 0 ] && [ "$REVIEW_PROVIDER_RESOLVED" = codex ]; }; }; then
    say "⚠ codex publishes no dollar cost: MAX_COST does not count its calls — bound them with MAX_TOKENS (codex publishes tokens) or MAX_WALL_MINUTES"
  fi

  # La campagne : sans ces fichiers, la boucle démarre et envoie une consigne
  # vide à un agent qui facture quand même.
  for t in prompt.md TODO.md status.txt; do
    [ -f "$H/$t" ] || die "$H/$t missing: incomplete campaign (new repository? run ./$H/init.sh)"
  done
  local suite_name=TEST_CMD suite_text="$TEST_CMD"
  lanes_preflight
  if [ "${#TEST_CMD_LANES[@]}" -gt 0 ]; then
    suite_name=TEST_CMD_LANES; suite_text="$(printf '%s\n' ${TEST_CMD_LANES[@]+"${TEST_CMD_LANES[@]}"})"
  fi
  [ -n "$suite_text" ] || die "TEST_CMD empty in $H/project.sh: the loop would have no way to verify a turn"
  # Un `exec` remplace le shell qui doit ATTESTER la fin de la suite (cf.
  # tests_pass) : il ne déroule plus son trap, et une suite verte serait lue
  # rouge. Dit au démarrage plutôt qu'en code 11 au bout de deux tours.
  if printf '%s\n' "$suite_text" | grep >/dev/null -E -e '(^|[;&|({[:space:]])exec[[:space:]]'; then
    say "⚠ $suite_name contains \"exec\": the verification shell would be replaced before attesting its end, and a GREEN suite would be read as red — remove \"exec\" from $H/project.sh"
  fi
  # Même effet pour un `trap … EXIT` du projet : il remplace celui qui atteste,
  # et la suite serait rouge à chaque tour, sans autre indice (issue #25).
  if printf '%s\n' "$suite_text" | grep >/dev/null -E -e '(^|[;&|({[:space:]])trap[[:space:]].*[[:space:]](EXIT|0)([;&|)[:space:]]|$)'; then
    say "⚠ $suite_name sets a \"trap … EXIT\": it would replace the one that attests the end of the suite, read as red at every turn — move this cleanup into a script called by $suite_name ($H/project.sh)"
  fi
  # La denylist est la seule barrière réelle (§ ci-dessus). Elle dépend de la
  # MACHINE autant que du projet : les serveurs MCP branchés sur un poste ne
  # sont pas ceux d'un autre. À revoir (`claude mcp list`) à chaque portage.
  [ -n "$DISALLOWED$DISALLOWED_PATTERNS" ] || say "⚠⚠ DISALLOWED empty: the agent runs WITHOUT any tool refusal (network and MCP included) — see $H/project.sh"
  # Un garde-fou INACTIF s'annonce : refuser l'usage d'un MCP ne l'empêche pas
  # d'être monté et maintenu pendant tout le tour, et facturé en contexte.
  if [ "$PROVIDER" = claude ] || [ "$REVIEW_PROVIDER_RESOLVED" = claude ]; then
    if claude_strict_mcp; then
      say "ℹ MCP servers not loaded for Claude (--strict-mcp-config)$( [ "$CLAUDE_STRICT_MCP" = auto ] && printf ' — inferred from %s; CLAUDE_STRICT_MCP=off to bring them back' "$( [ "$OPERATOR_CONFIG" = isolate ] && echo OPERATOR_CONFIG=isolate || echo DISALLOWED)")"
    else
      case "$DISALLOWED $DISALLOWED_PATTERNS" in
        *mcp__*) say "⚠ DISALLOWED refuses mcp__* tools but CLAUDE_STRICT_MCP=off: the servers will be mounted and kept up during every turn AND every review — usage is blocked, loading is paid for" ;;
      esac
    fi
  fi
  # Le SPEC de la campagne PRÉCÉDENTE est le piège des campagnes enchaînées :
  # vécu, une campagne entière jouée avec l'objectif gelé de la précédente,
  # arbitré au doigt mouillé par l'agent de clôture. Le titre du TODO nomme la
  # campagne (« … ») : le SPEC doit la nommer aussi.
  local camp
  camp="$(campaign_name)"
  if [ -n "$camp" ] && [ -f "$H/SPEC.md" ] && ! grep -qF "$camp" "$H/SPEC.md"; then
    say "⚠ SPEC.md does not mention \"$camp\" (the campaign named in TODO.md) — SPEC of a previous campaign? Rewrite it BEFORE turn 1"
  fi

  # Vérifications propres au projet, s'il en déclare (project.sh).
  # Un garde-fou INACTIF s'annonce — c'est déjà ce que fait le préflight pour
  # les plafonds et la denylist. Celui-ci manquait, et il a coûté QUATRE arrêts
  # injustifiés : `project_preverify` est le seul endroit où l'on tue les
  # résidus d'environnement (workers de test zombies, serveurs de dev restés
  # ouverts) qui fabriquent de FAUX ROUGES avant chaque vérification, rejeu
  # compris. L'avertissement existait déjà — en commentaire dans project.sh,
  # c'est-à-dire là où on ne le relit plus une fois la campagne lancée.
  # Le crochet reste du ressort du PROJET : le moteur ne sait pas distinguer un
  # lanceur de tests d'un serveur d'analyse d'IDE, et un filtre trop large
  # ferait plus de dégâts que les zombies. Il prévient, il ne décide pas.
  if ! type project_preverify >/dev/null 2>&1; then
    say "⚠ project_preverify not declared — test leftovers (zombie workers, dev servers) will not be cleaned before each verification: a known cause of FALSE REDS (see $H/project.sh; nothing to clean? declare project_preverify() { :; })"
  fi
  # Une tâche cochée sans vérification traverse les sessions sans un mot : le
  # marqueur est relu à CHAQUE démarrage, jusqu'à ce qu'un humain tranche.
  if [ -f "$H/logs/stop-unverified" ]; then
    say "⚠ $(sed -n 's/^task=//p' "$H/logs/stop-unverified" | head -1) is ticked but its turn was NEVER verified (stopped on $(sed -n 's/^at=//p' "$H/logs/stop-unverified" | head -1))"
    say "  review $(sed -n 's/^sha=//p' "$H/logs/stop-unverified" | head -1) then delete $H/logs/stop-unverified, or untick the task — details in $H/BUGS.md"
  fi
  if type project_preflight >/dev/null 2>&1; then project_preflight; fi
  [ -f "$H/digest.py" ]                   || die "$H/digest.py missing (trace reader)"
  # `command -v` ne suffit pas : sous Windows, `python` peut être l'alias du Store —
  # trouvé, et inexécutable. Sans digest, HARNESS_RESULT est illisible : coût à 0
  # (plafond INERTE), reprise --resume aveugle, rapport d'examen VIDE derrière un
  # verdict lu au grep. Ce qui dépend du digest refuse de démarrer (MAX_COST : c'est
  # une borne demandée, on ne tourne pas sans) ou se coupe en le disant (AUDIT).
  if ! "$PYTHON" -c 'import json' >/dev/null 2>&1; then
    say "⚠ $PYTHON not found — traces kept raw (.jsonl), digest unavailable"
    if awk -v c="$MAX_COST" -v g="$MAX_CAMPAIGN_COST" -v t="$MAX_TOKENS" 'BEGIN{exit !(c+0>0 || g+0>0 || t+0>0)}'; then
      die "MAX_COST/MAX_TOKENS requires the digest (python): without it the measurement would be unreadable and the cap INERT — install python, or explicitly disable these caps"
    fi
    if [ "$AUDIT" != "0" ]; then
      AUDIT=0
      say "⚠⚠ review SWITCHED OFF for this session: python unusable (digest.py --reponse) — install python, or AUDIT=0 to stop seeing this"
    fi
  fi
  local f; for f in ${PROTECTED[@]+"${PROTECTED[@]}"}; do [ -f "$f" ] || die "protected file missing: $f" ; done
  [ "${#BOM_FILES[@]}" -gt 0 ] && { command -v od >/dev/null || die "missing tool: od (UTF-8 BOM check)"; }
  check_boms
  if [ -z "$COLLECT_CMD" ]; then
    say "⚠ COLLECT_CMD empty — \"tests have disappeared\" guardrail DISABLED (see $H/project.sh)"
  else
    # Le compte est ANNONCÉ, pas jeté : c'est le chiffre qu'on écrit dans le
    # critère d'acceptation de la campagne suivante (« la suite reste > N »).
    # Il était calculé puis envoyé à /dev/null — il fallait le recalculer à la
    # main pour armer une campagne, alors que le préflight venait de le mesurer.
    local tc
    tc="$(test_count)" || die "tests cannot run: \"$COLLECT_CMD\" (application still running? broken build? no test yet?) — it says: $(collect_why) → $H/logs/collect.err"
    say "  $tc test(s) discovered — STATIC count (COLLECT_CMD + COLLECT_PATTERN);"
    say "    a runner may execute more of them (parameterised cases). Only the STABILITY of this count"
    say "    matters: it is the starting point of the \"the count never decreases\" guardrail."
    seal_ntests "$tc"
    [ "${CHECK_ONLY:-0}" -eq 1 ] && { TESTS="$tc"; tests_drop_guard; }
  fi
  # Comme pour COLLECT_CMD : un capteur coupé doit se dire au démarrage.
  [ "$CONTEXT_BUDGET" -gt 0 ] 2>/dev/null \
    || say "⚠ CONTEXT_BUDGET=0 — context-size check switched off (logs can grow with no warning)"
  # L'examen double le nombre d'agents lancés : qu'il soit actif ou coupé, cela
  # se dit AVANT le premier tour, pas au moment de lire la facture.
  if [ "$AUDIT" != "0" ]; then
    review_pair="$REVIEW_PROVIDER_RESOLVED"
    reviewer_model="$(review_model_for "$REVIEW_PROVIDER_RESOLVED")"; reviewer_model="${reviewer_model:-default}"
    review_models="$REVIEW_PROVIDER_RESOLVED:$reviewer_model"
    [ "$COLLAB_MODE" = dual-review ] && review_pair="$REVIEW_PROVIDER_RESOLVED + $PROVIDER"
    if [ "$COLLAB_MODE" = dual-review ]; then
      reviewer_model="$(review_model_for "$PROVIDER")"; reviewer_model="${reviewer_model:-default}"
      review_models="$review_models + $PROVIDER:$reviewer_model"
    fi
    say "  review: ACTIVE · mode $COLLAB_MODE · reviewer $review_pair · models $review_models · up to $AUDIT_MAX_ROUNDS review(s) per task"
    # Cet avertissement porte DEUX arguments, et ils n'ont pas la même portée.
    #
    # Le COÛT vaut toujours : un modèle d'examen vide, c'est le défaut du CLI,
    # c'est-à-dire le plus CAPABLE, donc le plus cher — pour une tâche que ce
    # moteur décrit lui-même comme « une fraction du travail d'un tour ».
    # Mesuré sur une campagne réelle : 11,74 $, 5,71 $ et 9,98 $ pour trois
    # relectures, la dernière n'ayant même rendu aucun verdict.
    #
    # Les ANGLES MORTS ne valent que si un examinateur relit avec le fournisseur
    # du rédacteur (`solo`, ou `dual-review` où le principal relit aussi). En
    # `cross-review` la diversité est acquise par construction — et un lecteur
    # qui n'entend QUE cet argument-là en conclut, à raison, qu'il est en règle,
    # laisse le réglage vide, et découvre la facture après. C'est arrivé : ne
    # jamais réduire cet avertissement au seul argument de diversité.
    audit_no_model=""
    [ -n "$(review_model_for "$REVIEW_PROVIDER_RESOLVED")" ] || audit_no_model="$REVIEW_PROVIDER_RESOLVED"
    if [ "$COLLAB_MODE" = dual-review ] && [ -z "$(review_model_for "$PROVIDER")" ]; then
      audit_no_model="${audit_no_model:+$audit_no_model + }$PROVIDER"
    fi
    if [ -n "$audit_no_model" ]; then
      say "⚠ review model not set ($audit_no_model): the CLI default is the most capable model, hence the most EXPENSIVE — a lighter model is enough to review a diff (AUDIT_MODEL, see $H/project.sh)"
      if [ "$REVIEW_PROVIDER_RESOLVED" = "$PROVIDER" ] || [ "$COLLAB_MODE" = dual-review ]; then
        say "  and picking one DIFFERENT from the writer${MODEL:+ (MODEL=$MODEL)} is the whole point: same provider, same blind spots"
      fi
    fi
    [ "$UNSTABLE_FIX_AFTER" -eq 0 ] || say "  unstable tests: fixed before the next task after $UNSTABLE_FIX_AFTER report(s) of the same test (UNSTABLE_FIX_AFTER)"
    say "  missing reviews: COMPLETE exits 22 while $H/logs/review-missing lists a turn$([ -s "$H/logs/review-missing" ] && printf ' (%s now)' "$(grep -c . "$H/logs/review-missing")"); $REVIEW_UNAVAILABLE_MAX unavailable in a row stop the campaign (REVIEW_UNAVAILABLE_MAX, 0 = never)"
  else
    say "⚠ review DISABLED (AUDIT=0) — a green but HOLLOW turn will be caught by no one before the human review"
  fi
  # Annoncée, jamais citée : la commande n'a rien à faire dans un journal que l'agent peut lire.
  [ -z "$ACCEPTANCE_CMD" ] || say "  hidden acceptance suite: ACTIVE (ACCEPTANCE_CMD, run only at COMPLETE, absent from the agent's and the reviewer's instructions; red ⇒ code 23)"
  # Les deux règles absolues (cf. README) : générique, et portable Windows /
  # macOS / Linux. Un AVERTISSEMENT ici, pas un refus — une campagne ne doit pas
  # être bloquée par un manquement cosmétique. Le banc, lui, échoue pour de bon.
  if [ -f "$H/lint.sh" ] && ! bash "$H/lint.sh" -q >/dev/null 2>&1; then
    say "⚠ the harness breaks one of its absolute rules (genericity / portability) → ./$H/lint.sh"
  fi
  control_init
  say "✔ preflight ok"
}

# Où en est la campagne, en lecture seule : ni verrou, ni journal, ni préflight, donc
# jouable pendant qu'une boucle tourne (#39).
status_report() {
  local f owed missing unstable spent_time
  field() { sed -n "s/^$1=//p" "$H/logs/runtime.state" 2>/dev/null | head -1 | tr -d '\r'; }
  printf 'campaign:   %s — %s\n' "$(campaign_name)" "$(cat "$H/status.txt" 2>/dev/null)"
  if [ -d "$H/.lock" ]; then printf 'loop:       %s\n' "$(lock_describe)"
  else echo "loop:       none running here"; fi
  [ "$(lock_info mode)" != parallel ] || echo "            parallel run: ./$H/parallel.sh --status"
  if [ -s "$H/logs/runtime.state" ]; then
    printf 'last state: %s%s — %s\n' "$(field state)" "$([ -z "$(field exit_code)" ] || printf ' (exit code %s)' "$(field exit_code)")" "$(field reason)"
    printf 'spent:      %s $, %s tokens (session %s)\n' "$(field cost_usd)" "$(field tokens)" "$(field session)"
  fi
  spent_time="$(campaign_time)"
  [ -z "$spent_time" ] || printf 'time:       %s\n' "$spent_time"
  printf 'tasks:      %s/%s ticked%s\n' "$(todo_done)" "$(todo_count)" \
    "$(awk '/^[[:space:]]*-[[:space:]]*\[ \]/ { sub(/^[[:space:]]*-[[:space:]]*\[ \][[:space:]]*/, ""); print ", next: " substr($0, 1, 100); exit }' "$H/TODO.md" 2>/dev/null)"
  [ ! -s "$H/logs/tests.count" ] || printf 'tests:      %s at the last verified count%s\n' "$(head -1 "$H/logs/tests.count")" \
    "$([ -z "$(seal_field tests)" ] || printf ', %s when the campaign was sealed' "$(seal_field tests)")"
  owed="$(sed -n 's/^task=//p' "$H/logs/audit-owed" 2>/dev/null | head -1)"
  if grep -q '^fixes=' "$H/logs/audit-owed" 2>/dev/null; then
    printf 'to settle:  %s fix(es) asked by the review of %s, taken up at the next start\n' "$(sed -n 's/^fixes=//p' "$H/logs/audit-owed")" "${owed:-the last turn}"
  elif [ -s "$H/logs/audit-owed" ]; then printf 'to settle:  review of %s owed, re-run at the next start\n' "${owed:-the last turn}"; fi
  missing="$(grep -c . "$H/logs/review-missing" 2>/dev/null)"
  [ "${missing:-0}" -eq 0 ] || printf 'to settle:  %s review(s) missing or left with fixes open (%s/logs/review-missing)\n' "$missing" "$H"
  unstable="$(grep -c . "$H/logs/unstable-tests" 2>/dev/null)"
  [ "${unstable:-0}" -eq 0 ] || printf 'to settle:  %s unstable test(s), fixed before COMPLETE (%s/logs/unstable-tests)\n' "$unstable" "$H"
  for f in control.block review-integrity.block stop-unconfirmed stop-unverified; do
    [ ! -f "$H/logs/$f" ] || printf 'to settle:  %s/logs/%s\n' "$H" "$f"
  done
  return 0
}

CHECK_ONLY=0
case "${1:-}" in
  --status) status_report; exit 0 ;;
  --reset) echo IN_PROGRESS > "$H/status.txt" ;;
  --check) CHECK_ONLY=1; preflight; exit 0 ;;
  --confirm-stopped)
    [ -f "$H/logs/stop-unconfirmed" ] || { say "✔ no unconfirmed stop pending"; exit 0; }
    alive=""
    while IFS= read -r line; do
      line="${line%$'\r'}"
      case "$line" in
        pid=*) p="${line#pid=}"; case "$p" in ''|*[!0-9]*) ;; *) kill -0 "$p" 2>/dev/null && alive="$alive $p" ;; esac ;;
        winpid=*) w="${line#winpid=}"
          case "$w" in ''|*[!0-9]*) ;; *)
            command -v tasklist >/dev/null 2>&1 && tasklist //FI "PID eq $w" //NH 2>/dev/null | grep >/dev/null -e "[[:space:]]${w}[[:space:]]" && alive="$alive win:$w" ;;
          esac ;;
      esac
    done < "$H/logs/stop-unconfirmed"
    [ -z "$alive" ] || die "processes still alive:$alive — stop them before confirming (see $H/logs/stop-unconfirmed)" 18
    rm -f "$H/logs/stop-unconfirmed"
    say "✔ stop confirmed: marker removed — you can now run --rescue, then restart"
    exit 0 ;;
  --pause|--stop-now)
    [ -d "$H/.lock" ] || { say "✔ no loop is running here"; exit 0; }
    lock_alive; alive=$?
    [ "$alive" -eq 1 ] && die "orphaned lock: use --stop to clear it"
    if [ "$1" = --pause ]; then
      printf 'pause\n' > "$H/.lock/pause"
      say "✔ pause requested: end of the turn, verification and save before exiting"
    else
      p="$(lock_info pid)"
      owner="$(sed -n 's/^owner=//p' "$H/.lock/agent" 2>/dev/null)"
      [ "$owner" != "$p" ] || stop_agent_tree "$(sed -n 's/^pid=//p' "$H/.lock/agent" 2>/dev/null)"
      if [ "$alive" -eq 0 ]; then kill -TERM "$p" || die "cannot stop PID $p"
      else
        w="$(lock_info winpid)"
        case "$w" in ''|*[!0-9]*) die "Windows PID missing" ;; esac
        taskkill //PID "$w" //T //F >/dev/null 2>&1 || die "Windows stop failed"
      fi
      say "✔ immediate stop requested; --rescue verifies the interrupted work"
    fi
    exit 0 ;;
  # Arrêt PAR LE VERROU : le PID du chef y est écrit, on ne le cherche plus dans
  # `ps` (où les sous-shells de loop.sh portent la même ligne de commande — un
  # filtre s'est même tué lui-même, vécu). La demande passe par un
  # fichier (voir plus bas) : la boucle sort en 130 dès que l'agent en cours a
  # rendu la main, rend le verrou, consigne un examen en attente. Un verrou orphelin (PID mort) se lève ici, et seulement ici.
  --stop)
    [ -d "$H/.lock" ] || { say "✔ no lock: no loop is running here"; exit 0; }
    p="$(lock_info pid)"
    [ -n "$p" ] || die "lock without a PID ($H/.lock/info missing: engine < 1.9.0, or lock set by hand) — find the loop.sh by its COMMAND LINE, kill it, then rm -r $H/.lock"
    lock_alive; alive=$?
    # Demande DIFFÉRÉE, par fichier : la boucle la lit à ses points de contrôle
    # (attentes, avant un appel, au retour de l'agent, entre deux tours) et
    # sort en 130 sans vérifier — le sens historique de --stop. Aucun signal :
    # un TERM interromprait l'agent (cf. on_signal), ce qui est --stop-now.
    # Marche aussi pour une boucle hors de portée de ce shell (Windows, autre bash).
    if [ "$alive" -ne 1 ]; then
      printf 'stop\n' > "$H/.lock/stop"
      say "✔ stop sent to the loop (PID $p, since $(lock_info depuis), branch \"$(lock_info branche)\")"
      say "  It lets the current agent finish, then exits with code 130 WITHOUT verifying this turn:"
      say "  any work it did is saved with \"./$H/loop.sh --rescue\"."
      say "  To interrupt the agent right away: --stop-now; to finish AND verify the turn: --pause."
      exit 0
    fi
    say "⚠ $(lock_describe) — lock cleared"
    rm -rf "$H/.lock"; exit 0 ;;
  # Sauvetage manuel : ne consomme AUCUN quota (pas d'agent lancé). À jouer
  # après une session coupée, avant de relancer, pour repartir d'un arbre propre.
  --rescue)
    RESCUE_ONLY=1
    # Pas de session, donc pas ses traps ; or un couloir, en arrière-plan, est sourd à Ctrl-C.
    [ "${#TEST_CMD_LANES[@]}" -eq 0 ] || { trap 'trap "" INT TERM; stop_lanes' EXIT; trap 'exit 130' INT TERM; }
    preflight
    dirty || { say "✔ clean tree — nothing to rescue"; exit 0; }
    check_boms
    reprise_guard
    paid_key_leak_check ""
    rescue "manual rescue" || die "rescue impossible: red tests or a deleted test — inspect, then fix by hand or \"git checkout -- .\"" 9
    exit 0 ;;
  # Chaque tour REPAIE la lecture de TODO.md : les cases cochées des lots finis
  # sont de l'histoire que l'agent ne relit pas (consigne : « à partir de la
  # première case non cochée ») mais que le contexte paie quand même — 16 Ko
  # par tour mesurés sur une campagne enchaînée. Ce mode déplace les sections
  # `## ` INTÉGRALEMENT cochées vers TODO-archive.md, ENTRE deux sessions (le
  # verrou l'interdit pendant). L'invariant « le compte ne baisse jamais » est
  # mesuré au DÉMARRAGE de chaque session : archiver entre deux n'y touche pas,
  # et le total (restant + archivé) est vérifié avant d'écrire quoi que ce soit.
  --archive-done)
    [ -d "$H/.lock" ] && die "loop running? $(lock_describe) — archive BETWEEN two sessions, never during one"
    [ -f "$H/TODO.md" ] || die "$H/TODO.md missing"
    n_before="$(todo_count)"
    awk -v arch="$H/TODO-archive.md.part" '
      /^##[[:space:]]/ { nb++; head[nb] = $0; next }
      nb == 0 { print; next }
      {
        body[nb] = body[nb] $0 "\n"
        if ($0 ~ /^[[:space:]]*-[[:space:]]*\[ \]/)    open[nb]++
        if ($0 ~ /^[[:space:]]*-[[:space:]]*\[[xX]\]/) done[nb]++
      }
      END {
        for (i = 1; i <= nb; i++) {
          if (done[i] > 0 && !open[i]) printf "%s\n%s", head[i], body[i] > arch
          else                         printf "%s\n%s", head[i], body[i]
        }
      }
    ' "$H/TODO.md" > "$H/TODO.md.part" || die "archiving failed (awk)"
    if [ ! -s "$H/TODO-archive.md.part" ]; then
      rm -f "$H/TODO.md.part" "$H/TODO-archive.md.part"
      say "ℹ no batch (## section) fully ticked — nothing to archive"
      exit 0
    fi
    n_kept="$(grep -cE '^[[:space:]]*-[[:space:]]*\[[ xX]\]' "$H/TODO.md.part" || true)"
    n_arch="$(grep -cE '^[[:space:]]*-[[:space:]]*\[[ xX]\]' "$H/TODO-archive.md.part" || true)"
    if [ "$((n_kept + n_arch))" -ne "$n_before" ]; then
      rm -f "$H/TODO.md.part" "$H/TODO-archive.md.part"
      die "archiving cancelled: $n_before task(s) before, $n_kept remaining + $n_arch archived after — NOTHING was changed"
    fi
    { printf '\n═══ archived on %s ═══\n\n' "$(date '+%Y-%m-%d %H:%M:%S')"; cat "$H/TODO-archive.md.part"; } >> "$H/TODO-archive.md"
    mv "$H/TODO.md.part" "$H/TODO.md"
    rm -f "$H/TODO-archive.md.part"
    say "✔ $n_arch task(s) archived to $H/TODO-archive.md — $n_kept remaining in TODO.md"
    say "  remember to COMMIT both files before the next session"
    exit 0 ;;
  "")      ;;
  # Sur stderr seulement : `die` écrirait dans le journal d'une boucle qui tourne peut-être (#39).
  *)       echo "❌ unknown option: $1 — see ./$H/loop.sh --help" >&2; exit 1 ;;
esac

# Le crochet de fin du projet (prévenir un humain), joué par on_exit, donc par une session
# qui tient le verrou. Le proxy de l'agent n'est jamais exporté ici ; la clé payée est retirée.
on_exit_hook() {   # journal code phase motif — n'échoue jamais
  local log="$1" rc
  shift
  { [ "${HARNESS_NO_ON_EXIT:-0}" != 1 ] && type project_on_exit >/dev/null 2>&1; } || return 0
  ( unset PAID_API_KEY_VALUE; bounded_run "$PREFLIGHT_TIMEOUT" project_on_exit "$@" "$(campaign_name)" "${SESSION:-}" ) \
    </dev/null >> "$log" 2>&1
  rc=$?
  [ "$rc" -eq 0 ] || say "⚠ project_on_exit failed or timed out (code $rc, limit ${PREFLIGHT_TIMEOUT}s) — ignored"
  return 0
}

# Le verrou est pris AVANT le préflight : celui-ci découvre les tests, donc
# compile (une bonne minute), et deux boucles lancées coup sur coup se
# croiseraient pendant ce temps. Un préflight rouge sort par `die` → le trap
# rend le verrou, comme pour n'importe quel autre arrêt.
# À la sortie, quelle qu'elle soit : rendre le verrou, et ne pas perdre un examen
# en attente (cf. audit_owe) — codes 6 et 10, tout `die`, un signal.
on_exit() {
  local rc=$? spent_time
  # Le ménage ne se laisse pas interrompre. Un TERM qui arrive PENDANT ce trap
  # (c'est le cas de `--stop-now` : il tue l'agent, puis signale le chef) part
  # dans on_signal, qui sort en 130 — et bash ne rejoue pas un trap EXIT déjà
  # en cours. Tout ce qui suit était alors sauté, `.lock` compris : la session
  # suivante refusait de démarrer sur un verrou orphelin. Vécu au banc.
  trap '' INT TERM
  stop_lanes   # avant la comparaison : ils écrivent peut-être encore
  # Coupé en plein appel (signal, --stop-now) : la comparaison n'a pas eu lieu.
  control_restore
  [ -z "$CONTROL_BAD" ] || say "⚠ protected file modified by the interrupted turn:$CONTROL_BAD — a modified file must be restored before any restart (code 2)"
  if [ "${audit_pending:-0}" -eq 1 ] && [ "$audit_task" = "$UNSTABLE_TASK" ]; then
    # La liste est sur disque : la relance reprend la correction, rien à trancher à la main.
    say "⚠ session ended with $audit_n unstable test(s) still to fix — a restart takes them up first ($H/logs/unstable-tests)"
    # Déjà examinée et refusée : rejouer l'examen du même code ne corrigerait rien.
    [ "$audit_round" -eq 0 ] || { audit_sha0=""; rm -f "$H/logs/audit-owed" "$H/logs/audit-open"; }
  elif [ "${audit_pending:-0}" -eq 1 ] && [ "$rc" -eq 0 ] && [ "${HARNESS_NO_ON_EXIT:-0}" = 1 ] && is_complete; then
    # Un ouvrier de parallel.sh en pause sur un COMPLETE : le chef l'intègre, il n'y aura pas de relance ici.
    audit_flush "worker ended before the fixes" || say "⚠ review debt kept in $H/logs/audit-en-cours.md only"
  elif [ "${audit_pending:-0}" -eq 1 ]; then
    say "⚠ session ended with the review of ${audit_task:-the task} pending ($(sed -n 's/^fixes=//p' "$H/logs/audit-owed" 2>/dev/null) fix(es)) — a restart takes them up first ($H/logs/audit-en-cours.md)"
  fi
  audit_owe
  # Sans dossier ouvert ici, le marqueur est celui d'une session tuée, pas encore relu.
  [ -z "${audit_sha0:-}" ] || rm -f "$H/logs/audit-open"
  if [ "$RUNTIME_TERMINAL" -ne 1 ]; then
    RUNTIME_CODE="$rc"
    if [ "$rc" -eq 0 ] && is_complete; then
      RUNTIME_PHASE=completed; RUNTIME_REASON="campaign COMPLETE verified"
    elif [ "$rc" -eq 0 ]; then
      RUNTIME_PHASE=stopped; RUNTIME_REASON="session ended"
    elif [ "$rc" -eq 130 ]; then
      RUNTIME_PHASE=stopped; RUNTIME_REASON="signal received"
    else
      RUNTIME_PHASE=failed; RUNTIME_REASON="unexpected engine exit"
    fi
    RUNTIME_ROLE=orchestration
    RUNTIME_PROVIDER="$PROVIDER"
  fi
  runtime_write
  # `turn` n'existe qu'une fois le préflight passé : un refus de démarrer n'a rien dépensé.
  if [ -n "${turn:-}" ]; then
    spent_time="$(campaign_time)"
    [ -z "$spent_time" ] || say "ℹ campaign time: $spent_time"
    unstable_report
  fi
  event session_end exit_code="$rc" phase="$RUNTIME_PHASE" reason="$RUNTIME_REASON" cost_usd="${SPENT_RAW:-0}" \
    tokens="${TOKENS:-0}" unpriced_calls="${COST_UNPRICED:-0}" unmeasured_calls="${TOKENS_UNMEASURED:-0}" \
    reviews="${REVIEWS_RUN:-0}" reviews_unavailable="${REVIEWS_UNAVAILABLE:-0}"
  on_exit_hook "$H/logs/loop.log" "$rc" "$RUNTIME_PHASE" "$RUNTIME_REASON"
  if [ -n "${HEARTBEAT_PID:-}" ]; then
    stop_agent_tree "$HEARTBEAT_PID" KILL
    wait "$HEARTBEAT_PID" 2>/dev/null || true
  fi
  [ -z "${EGRESS_PID:-}" ] || stop_agent_tree "$EGRESS_PID" KILL || true
  paid_key_redact_logs || true
  rm -rf "$H/.lock" 2>/dev/null
  return "$rc"
}
# Un signal (Ctrl-C, le `kill` de /stop-harness-loop) doit ARRÊTER la boucle. Le
# trap ne faisait que rendre le verrou : faute d'`exit`, bash reprenait le script
# après l'agent en cours, lançait le tour suivant et facturait — SANS verrou, donc
# une seconde boucle pouvait démarrer sur le même dépôt (vécu au banc : trois
# tours joués après un TERM). L'agent est désormais lancé en enfant suivi par
# wait : le trap peut interrompre cet enfant sans viser les autres sessions.
on_signal() {
  stop_agent_tree "${ACTIVE_AGENT_PID:-}" || stop_unconfirmed_mark "$ACTIVE_AGENT_PID" "signal received by the loop"
  RUNTIME_PHASE=stopped; RUNTIME_ROLE=orchestration; RUNTIME_REASON="signal received"
  RUNTIME_PROVIDER="$PROVIDER"; RUNTIME_CODE=130; RUNTIME_TERMINAL=1; runtime_write
  say "⚠ signal received — the loop stops (the current turn is not resumed; \"./$H/loop.sh --rescue\" saves any work it did)"
  exit 130
}
mkdir "$H/.lock" 2>/dev/null || die "loop already running? $(lock_describe) — stop it: ./$H/loop.sh --stop (an orphaned lock is cleared there too)"
# Le verrou est à nous dès ici : un signal avant les traps complets (deux lignes de
# fork plus bas, lentes sous charge) le laissait orphelin, parfois sans pid (#36).
trap 'rm -rf "$H/.lock" 2>/dev/null' EXIT; trap 'exit 130' INT TERM
# Qui tient le verrou (cf. lock_info). Le PID Windows en plus, quand il existe :
# c'est celui que voient tasklist/taskkill, et un autre bash que celui-ci.
# Le verrou n'entre jamais dans le dépôt : il s'ignore lui-même (comme logs/), sinon
# `info` rendrait l'arbre sale à chaque session — sauvetage à tort au démarrage, puis un
# fichier commité et supprimé à la sortie (vécu au banc : 4 cas rougis d'un coup).
printf '*\n' > "$H/.lock/.gitignore"
BRANCH0="$(cur_branch)"
{
  printf 'pid=%s\n' "$$"
  [ -r "/proc/$$/winpid" ] && printf 'winpid=%s\n' "$(cat "/proc/$$/winpid" 2>/dev/null)"
  printf 'depuis=%s\nbranche=%s\nrepertoire=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$BRANCH0" "$PWD"
} > "$H/.lock/info"
trap on_exit EXIT
trap on_signal INT TERM
mkdir -p "$H/logs"
# Les traces de la boucle ne doivent JAMAIS entrer dans le dépôt hôte, et ce
# sans dépendre de son .gitignore : mesuré sur un projet vierge, leur présence
# rendait l'arbre sale à chaque tour — sauvetage déclenché à tort, et surtout
# garde-fou « aucun commit » RENDU INERTE puisque chaque tour semblait produire
# quelque chose. Un dossier qui s'ignore lui-même règle la question partout.
printf '*\n' > "$H/logs/.gitignore"
runtime_set starting orchestration "preflight"
heartbeat_start
# Un rapport d'examen sans le dossier qui dit d'où il vient (audit-owed) ferait ouvrir
# la session sur un tour de correction dont plus personne ne connaît la tâche.
grep -q '^fixes=' "$H/logs/audit-owed" 2>/dev/null || rm -f "$H/logs/audit-en-cours.md"
audit_reopen
# Le compteur de tours repart à 1 à chaque session : sans horodatage, la
# session suivante écraserait les traces de la précédente — or ce sont des
# pièces à conviction (c'est `turn-1.log` du 29/07 qui a servi à régler la
# détection des erreurs transitoires). Suffixe, pas préfixe : `turn-*.log`
# doit continuer à correspondre (c'est ce que lit /harness-status).
SESSION="$(date '+%m%d-%H%M')"
printf 'session=%s\n' "$SESSION" >> "$H/.lock/info"
# `loop.log` s'accumule d'une session à l'autre : quelques dizaines de lignes
# par tour, et c'est l'historique de la supervision. Le bandeau délimite.
printf '\n═══ session %s · %s · %s ═══\n' "$SESSION" "$PROJECT_NAME" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$H/logs/loop.log"

preflight
egress_start
# Avant le sauvetage de démarrage : sa vérification est déjà un événement de la session.
event session_start engine="$(harness_version)" project="$PROJECT_NAME" branch="$BRANCH0" provider="$PROVIDER" \
  model="${MODEL:-}" audit="$AUDIT" collab_mode="$COLLAB_MODE" reviewer="$REVIEW_PROVIDER_RESOLVED" \
  review_model="$(review_model_for "$REVIEW_PROVIDER_RESOLVED")" max_turns="$MAX_TURNS" max_cost="$MAX_COST" \
  max_tokens="$MAX_TOKENS" max_wall_minutes="$MAX_WALL_MINUTES"

# Un arbre sale AU DÉMARRAGE = la session précédente a été coupée. On tranche
# avant de lancer le moindre agent, sinon le travail orphelin part dans le
# commit de la tâche SUIVANTE et la relecture lot par lot est perdue.
check_boms
if dirty; then
  say "▶ previous session cut off — rescue before starting"
  reprise_guard
  paid_key_leak_check ""
  # Rouge ne veut pas dire perdu : un chantier interrompu en pleine preuve de
  # test l'est forcément, et le premier tour sait le reprendre (étape 0 de
  # prompt.md). On l'annonce et on le laisse faire ; s'il échoue à son tour,
  # le garde-fou `dirty_red` arrêtera la campagne.
  rescue "session resume" || say "⚠ red work tree kept — the first turn will try to pick it up (git status to see what)"
fi

PROT="$(prot_sha)"; TESTS="$(test_count)"; TODOS="$(todo_count)"; DONE0="$(todo_done)"
TODO_IDS="$(todo_ids)"
# Le TODO tel qu'il était en DÉBUT de session : c'est là, et là seulement, que
# se lit une baisse de tests déclarée (`[tests:-N]`, cf. le garde-fou code 3).
TODO_START="$(cat "$H/TODO.md" 2>/dev/null)"
# Les déclarations d'un TODO (stdin), « ID N » par ligne — lues sur la CASE dont
# c'est le PREMIER identifiant, même règle que `todo_ids`. Un `grep "[T5]"`
# prenait la première ligne qui CITE T5 : la case de T4 (« préparer [T5]
# [tests:-40] ») donnait à T5 la baisse de T4 (issue #24).
tests_declarations() {
  awk '/^[[:space:]]*-[[:space:]]*\[[ xX]\]/ {
    if (!match($0, /\[[A-Za-z][A-Za-z]?[A-Za-z]?[0-9]+[A-Za-z0-9.-]*\]/)) next
    id = substr($0, RSTART+1, RLENGTH-2)
    if (match($0, /\[tests:-[0-9]+\]/)) print id, substr($0, RSTART+8, RLENGTH-9)
  }' | LC_ALL=C sort -u
}
TESTS_DECL_START="$(printf '%s\n' "$TODO_START" | tests_declarations)"
tests_allowance_for() {   # $1 = identifiant de tâche → N déclaré, ou rien
  [ -n "$1" ] || return 0
  printf '%s\n' "$TESTS_DECL_START" | awk -v id="$1" '$1 == id {print $2; exit}'
}
tests_allow_task=""; tests_allow_left=0
# Le dernier compte vérifié, relu au démarrage par tests_drop_guard.
tests_record() {
  [ -n "$COLLECT_CMD" ] && [ -d "$H/logs" ] || return 0
  printf '%s\n' "$TESTS" > "$H/logs/tests.count"
  [ ! -f "$H/logs/tests.names.part" ] || cp "$H/logs/tests.names.part" "$H/logs/tests.names"
  return 0
}
tests_drop_guard
tests_record
seal_check
START_SHA="$(head_sha)"
stall=0; fails=0; turn=0; dirty_red=0; suite_red=0; SPENT="0.00"; SPENT_RAW=0; TESTS_BEFORE="$TESTS"
BUDGET_STOP=0; BUDGET_REASON=""; TOKENS_MISSING=0; TOKENS_UNMEASURED=0; COST_UNPRICED=0
rescue_streak=0; rescue_task=""; infra_streak=0; infra_previous=""; WALL_STOP=0
# L'assèchement en cours : quelle tâche est examinée, combien d'examens elle a
# déjà coûtés, et combien de retouches à chacun (« 4→2→0 » — l'indicateur).
audit_pending=0; audit_round=0; audit_hist=""; audit_task=""; audit_task_line=""; audit_tasks=""
audit_task_model=""; audit_n=0; audit_state=""; audit_cost=0; audit_base=""
audit_complete_refused=0; audit_sha0=""; audit_gone=""; audit_masked=""; tests_new=""
# État de dérive au DÉMARRAGE : on ne criera ensuite que sur ce qui s'y ajoute.
DRIFT0="$(engine_drift)"
say "▶ harness $PROJECT_NAME — $(pwd) — $TODOS task(s), $DONE0 ticked, $TESTS test(s) — branch \"$BRANCH0\""
say "  provider: $PROVIDER · model: ${MODEL:-CLI default} · $MAX_TURNS turn(s) max"
[ "$AUDIT" != 0 ] && say "  collaboration: $COLLAB_MODE · $PROVIDER writes · $REVIEW_PROVIDER_RESOLVED reviews$([ "$COLLAB_MODE" = dual-review ] && printf ' then %s cross-reviews' "$PROVIDER")"
[ "$PROVIDER" = claude ] && say "  Claude agent cap: $AGENT_MAX_TURNS tool calls"
# Le plafond de dépense ne figurait NULLE PART dans le journal : on ne l'apprenait
# qu'en le heurtant (code 10). Annoncé ici, il devient lisible par un humain comme
# par un tableau de bord, dès la première ligne de la session.
if awk -v m="$MAX_COST" 'BEGIN{exit !(m+0>0)}'; then
  say "  cost cap: $MAX_COST \$ (MAX_COST — can be changed on the fly: echo N > $H/logs/MAX_COST)"
else
  say "ℹ no cost cap (MAX_COST=0) — use the token, time and turn budgets if the CLI does not publish dollars"
fi
if awk -v m="$MAX_CAMPAIGN_COST" 'BEGIN{exit !(m+0>0)}'; then
  say "  campaign cost cap: $MAX_CAMPAIGN_COST \$ (MAX_CAMPAIGN_COST), $(cat "$H/logs/turns.tsv" 2>/dev/null | campaign_spent) \$ already spent"
fi
if [ "$MAX_TOKENS" -gt 0 ] 2>/dev/null; then
  say "  token cap: $MAX_TOKENS (MAX_TOKENS — on the fly: echo N > $H/logs/MAX_TOKENS)"
else
  say "⚠ no token cap (MAX_TOKENS=0)"
fi
if awk -v m="$MAX_WALL_MINUTES" 'BEGIN{exit !(m+0>0)}'; then
  say "  maximum duration: $MAX_WALL_MINUTES min (MAX_WALL_MINUTES)"
fi
runtime_write

# Un compte à 0 rend le garde-fou « tests supprimés » inerte : il faut le dire.
[ "$TESTS" -eq 0 ] && say "⚠ 0 tests detected — \"tests deleted\" guardrail inactive (COLLECT_PATTERN=$COLLECT_PATTERN)"

# Une session arrêtée sur un blocage (code 19) ne repart pas tant que l'entrée
# est là : un tour relancé sur une tâche bloquée se paie pour rien.
blocked_gate() {   # $1 = tâche
  local blocker
  if blocker="$(blocker_entry "$1")"; then
    die "$1 is still BLOCKED ($H/PROGRESS.md, section \"$BLOCKERS_SECTION\"): $blocker → resolve it, remove the entry, then restart" 19
  fi
}

# Un examen DÛ : la session précédente s'est arrêtée sur un tour déjà commité,
# avant de l'examiner (cf. audit_owe). Rien ne le rejouait — la relance passait à la
# tâche suivante et la tâche arrêtée restait la seule jamais relue (issue #21).
# Il passe AVANT le premier tour : ses retouches éventuelles font de ce tour un
# tour de correction, exactement comme en cours de session. Suite rouge, arbre
# sale ou tâche encore ouverte : on ne fait pas relire un brouillon, le premier
# tour hérite du dossier et son examen couvre le tout.
if [ -s "$H/logs/audit-owed" ]; then
  owed() { sed -n "s/^$1=//p" "$H/logs/audit-owed" | head -1 | tr -d '\r'; }
  owed_sha0="$(owed sha0)"; owed_head="$(owed head)"
  # Cet examen a déjà eu lieu et demandait des retouches : on reprend l'assèchement où il en était.
  if [ -n "$(owed fixes)" ] && [ -s "$H/logs/audit-en-cours.md" ]; then
    audit_pending=1; audit_n="$(owed fixes)"; audit_round="$(owed round)"; audit_hist="$(owed hist)"
    [ "$DONE0" -ne "$TODOS" ] || audit_complete_refused=1
  fi
  if [ "$AUDIT" = 0 ] && [ "$audit_pending" -eq 1 ]; then
    audit_task="$(owed task)"
    say "⚠ $audit_n fix(es) asked by the review of ${audit_task:-the last turn} are still to do, but AUDIT=0: no turn takes them up → recorded in $H/BUGS.md"
    audit_flush "AUDIT=0" || die "commit of the review debt refused; report kept" 15
  elif [ "$AUDIT" = 0 ]; then
    say "⚠ review OWED on ${owed_head:0:8} ($(owed task)), but AUDIT=0 — marker kept: $H/logs/audit-owed"
  elif [ -n "$owed_sha0" ] && git cat-file -e "$owed_sha0^{commit}" 2>/dev/null \
       && git merge-base --is-ancestor "$owed_head" HEAD 2>/dev/null; then
    audit_task="$(owed task)"; audit_task_model="$(owed model)"; audit_task_line="$(owed line)"
    audit_sha0="$owed_sha0"
    [ "$audit_pending" -eq 0 ] || blocked_gate "$audit_task"   # avant l'examen : il se paierait à chaque relance
    # Rien de commité depuis le refus : le relire ne corrigerait rien, le premier tour corrige. Un
    # commit de notes compte (une retouche s'y conteste) ; status.txt et BUGS.md non, la boucle les commite elle-même.
    owed_wait=""
    if [ "$audit_pending" -eq 1 ] && git diff --quiet "$owed_head" HEAD -- . ":(exclude)$H/status.txt" ":(exclude)$H/BUGS.md" 2>/dev/null; then owed_wait=fixes
    elif [ "$audit_pending" -eq 1 ]; then say "▶ review OWED: ${audit_task:-the last turn} was reviewed and refused ($audit_n fix(es)), then committed again — reviewed before the first turn"
    else say "▶ review OWED: ${audit_task:-the turn} was committed without a review (previous session stopped)"; fi
    audit_dossier
    if [ -n "$owed_wait" ]; then :
    elif dirty; then owed_wait="dirty tree"
    elif audit_task_open; then owed_wait="$audit_task is still open"
    elif budget_exhausted; then owed_wait="$BUDGET_REASON"
    elif ! verify_suite "owed review"; then owed_wait="test suite RED"; suite_red=1; fi
    if [ "$owed_wait" = fixes ]; then
      say "▶ fixes OWED: the review of ${audit_task:-the last turn} asked for $audit_n fix(es) before the previous session stopped — the first turn takes them up"
    elif [ -n "$owed_wait" ]; then
      say "⚠ owed review postponed ($owed_wait) — the review of the next green turn will cover it"
    else
      say "▶ owed review re-run before the first turn"
      run_audit "$audit_sha0"
      audit_conclude
    fi
  else
    say "⚠ owed review on ${owed_head:0:8} cannot be re-run (commit not on this branch) — recorded in $H/logs/review-missing, review by hand"
    audit_task="$(owed task)"
    if [ "$audit_pending" -eq 1 ]; then audit_flush "commit not on this branch, made on $(owed branch)" || die "commit of the review debt refused; report kept" 15
    else audit_handover; fi
  fi
fi

# Une campagne déjà finie ne se relance pas : COMPLETE inscrit et tout coché ⇒ on
# VÉRIFIE (gratuit) et l'on sort en 0, sans lancer un agent qui n'a rien à faire
# et facture quand même (vécu : une troisième boucle lancée sur une campagne
# close). Suite rouge ⇒ le COMPLETE est faux, on repasse en cours, un tour répare.
if is_complete && [ "$DONE0" -eq "$TODOS" ] && [ "$audit_pending" -eq 1 ]; then
  # L'examen DÛ ci-dessus a rendu des retouches : comme en cours de session, elles
  # priment sur le COMPLETE — sinon on_exit les versait dans BUGS.md et l'on sortait en 0.
  say "⚠ COMPLETE written while the owed review of ${audit_task:-the last task} awaits $audit_n fix(es) → IN_PROGRESS, the first turn fixes them"
  audit_complete_refused=1
  echo IN_PROGRESS > "$H/status.txt"
elif [ "$TODOS" -gt 0 ] && [ "$DONE0" -eq "$TODOS" ] && [ "$audit_pending" -eq 0 ] && [ "$suite_red" -eq 0 ] && unstable_gate; then
  say "⚠ every task is ticked, but $audit_n unstable test(s) remain ($H/logs/unstable-tests) → IN_PROGRESS, the first turn fixes them"
  echo IN_PROGRESS > "$H/status.txt"
elif is_complete && [ "$DONE0" -eq "$TODOS" ]; then
  say "ℹ status.txt says COMPLETE and $DONE0/$TODOS task(s) ticked — verifying without launching an agent"
  if verify_suite "complete (resume)"; then
    commit_refused_gate; review_missing_gate; acceptance_gate
    flake_reminder; campaign_signals
    say "✔ campaign already COMPLETE, verified by the harness — nothing to launch"
    [ -n "${FINISH_HINT:-}" ] && say "ℹ $FINISH_HINT"
    exit 0
  fi
  say "⚠ COMPLETE written but the test suite is RED → IN_PROGRESS, the first turn will have to fix it"
  echo IN_PROGRESS > "$H/status.txt"; suite_red=1
fi

next_id="$(awk '/^[[:space:]]*-[[:space:]]*\[ \]/{print; exit}' "$H/TODO.md" 2>/dev/null | grep -oE '\[[A-Za-z]{1,3}[0-9]+[A-Za-z0-9.-]*\]' | head -1 | tr -d '[]')"
[ "$audit_pending" -eq 0 ] || next_id="$audit_task"   # le premier tour est celui des retouches
blocked_gate "$next_id"

# MAX_TURNS AVANT la limite : abaissé, il laissait partir un tour de trop, et relevé pendant
# le dernier tour il n'était jamais lu. Les plafonds, eux, attendent un tour qui part : lus par
# une session qui finit, ils seraient perdus pour la suivante.
while hot_settings MAX_TURNS; [ "$turn" -lt "$MAX_TURNS" ]; do
  turn=$((turn + 1)); before="$(head_sha)"; attempt=0; turn_done_before="$(todo_done)"
  hot_settings
  branch_guard "at the start of turn $turn"
  stop_checkpoint
  pause_checkpoint
  resume_sid=""; continuations=0; quota_waits=0; sans_test_pending=0; tests_new=""
  # `attempt` NUMÉROTE les passages dans la boucle interne (nom des fichiers du
  # tour, ligne turns.tsv) : reprises et attentes de quota le font monter elles
  # aussi. Le budget de rejeu d'une erreur TRANSITOIRE a donc son compteur à
  # lui — mesuré : avec l'ancien code, 3 attentes de quota (sur 12 autorisées)
  # suffisaient à épuiser API_RETRY_MAX, et le 529 suivant sortait en code 7
  # sans un seul rejeu, au milieu de la nuit qu'on voulait sauver. Deux
  # reprises après plafond d'outils faisaient de même (3 rejeux → 1).
  api_tries=0
  egress_mark="$(egress_count)"

  # Une réparation due passe avant la tâche suivante, jamais par-dessus un chantier rouge ou sale.
  if [ "$UNSTABLE_FIX_AFTER" -gt 0 ] && [ "$audit_pending" -eq 0 ] && [ "$suite_red" -eq 0 ] \
     && [ "$(todo_done)" -lt "$(todo_count)" ] && ! dirty && unstable_gate due; then
    say "⚠ $audit_n unstable test(s) reported $UNSTABLE_FIX_AFTER time(s) or more (UNSTABLE_FIX_AFTER) → this turn fixes them, the next task waits"
  fi

  # La tâche du tour, lue UNE fois en tête : son identifiant part dans
  # turns.tsv (`task=B08` — coût par tâche et mapping exact du tableau de
  # bord, qui devait le deviner via PROGRESS.md), et son éventuel tag
  # `[model:…]` choisit le modèle de CE tour — les tâches mécaniques d'une
  # campagne n'ont pas à payer le tarif du modèle des tâches dures.
  # Un tour de CORRECTION garde la tâche de l'examen : sa case est déjà cochée,
  # donc la lecture normale du TODO désignerait la SUIVANTE — le coût partirait
  # sur la mauvaise tâche dans turns.tsv, et le tag [model:…] serait celui d'une
  # tâche qu'on ne traite pas encore.
  if [ "$audit_pending" -eq 1 ]; then
    task_line="$audit_task_line"; task_id="$audit_task"; task_model="$audit_task_model"
  else
    task_line="$(awk '/^[[:space:]]*-[[:space:]]*\[ \]/{print; exit}' "$H/TODO.md" 2>/dev/null)"
    task_id="$(printf '%s' "$task_line" | grep -oE '\[[A-Za-z]{1,3}[0-9]+[A-Za-z0-9.-]*\]' | head -1 | tr -d '[]')"
    task_model="$(printf '%s' "$task_line" | sed -n 's/.*\[model:\([A-Za-z0-9._-]*\)\].*/\1/p')"
    # Le point de départ du DOSSIER d'examen : HEAD avant le premier tour de la
    # tâche. Conservé pendant tout l'assèchement, pour que l'examen de rang ≥ 2
    # juge la tâche entière et non le seul tour de correction — et après un tour
    # commité sur une suite rouge, que son examen n'a pas encore pu juger.
    if [ "$AUDIT" = 0 ] || [ -z "$audit_sha0" ] || [ "$audit_sha0" = "$before" ]; then
      audit_task_line="$task_line"; audit_task="$task_id"; audit_task_model="$task_model"; audit_tasks=""; audit_gone=""
      audit_sha0="$before"
    else say "ℹ ${audit_task:-the previous turn} was committed but not reviewed yet: the next review covers it too"; fi
  fi
  # Réparation AVANT la fin : elle ne doit jamais arrêter la campagne. Ses tours ne comptent ni
  # comme échec, ni comme tour sans progrès ; ses examens, bornés, suffisent à la finir.
  early_fix=0
  if [ "${task_id:-}" = "$UNSTABLE_TASK" ] && [ "$(todo_done)" -lt "$(todo_count)" ]; then early_fix=1; fi
  [ "$AUDIT" = 0 ] || audit_record "$H/logs/audit-open" "$before"
  if [ "${task_id:-}" != "$tests_allow_task" ]; then
    tests_allow_task="${task_id:-}"; tests_allow_left="$(tests_allowance_for "${task_id:-}")"
    tests_allow_left="${tests_allow_left:-0}"
    [ "$tests_allow_left" -gt 0 ] && say "ℹ $task_id declares an allowed test drop: up to −$tests_allow_left ([tests:-$tests_allow_left])"
  fi
  TURN_MODEL="${task_model:-$MODEL}"
  [ -n "$task_model" ] && say "ℹ model for this turn: $task_model ([model:…] tag${task_id:+ of $task_id})"
  [ "$audit_pending" -eq 1 ] && say "ℹ FIX turn: $audit_n fix(es) from the review${task_id:+ of $task_id}${audit_hist:+ (review $audit_round/$AUDIT_MAX_ROUNDS, fixes $audit_hist)}"

  # Capteur de contexte (cf. CONTEXT_BUDGET) : répété tant que c'est vrai —
  # comme « aucun commit », c'est un ÉTAT à corriger, pas un événement. Phrase
  # NOUVELLE : le tableau de bord ignore ce qu'il ne connaît pas, rien ne casse.
  if [ "$CONTEXT_BUDGET" -gt 0 ] 2>/dev/null; then
    ctx="$(ctx_bytes)"
    [ "$ctx" -gt "$CONTEXT_BUDGET" ] && say "⚠ mandatory reading path: $((ctx / 1024)) KB (budget: $((CONTEXT_BUDGET / 1024)) KB) — the heaviest: $(ctx_top) → summarise these files, or raise CONTEXT_BUDGET; every turn pays for this weight again"
    [ "$CONTEXT_POLICY" = fail ] && [ "$ctx" -gt "$CONTEXT_BUDGET" ] && die "mandatory context over budget (CONTEXT_POLICY=fail): $ctx > $CONTEXT_BUDGET bytes" 16
  fi

  # Boucle interne : une erreur transitoire de l'API rejoue le MÊME tour, un
  # plafond d'outils atteint REPREND la session coupée là où elle en était.
  while :; do
    if budget_exhausted; then
      [ "$attempt" -eq 0 ] && die "$BUDGET_REASON — no new model call" "$BUDGET_STOP"
      break
    fi
    if wall_budget_reached; then
      [ "$attempt" -eq 0 ] && die "maximum session duration reached before the next model call" 14
      WALL_STOP=1; break
    fi
    stop_checkpoint
    if pause_requested; then
      [ "$attempt" -gt 0 ] && break
      pause_checkpoint
    fi
    attempt=$((attempt + 1))
    base="$H/logs/turn-$turn-$SESSION"
    [ "$attempt" -gt 1 ] && base="$base-r$attempt"
    started="$(date +%s)"

    if [ -n "$resume_sid" ]; then
      # Une reprise a déjà TOUT le contexte : lui renvoyer prompt.md la ferait
      # recommencer sa procédure au début, ce qui gâcherait l'intérêt.
      cat > "$base.prompt.md" <<'CONT'
Tu as été coupé par ton plafond d'appels d'outils, au milieu de la tâche.
Ne recommence rien et ne relis rien : tu as déjà le contexte.

Termine ce qui est en cours, dans cet ordre, et rien d'autre :
1. si tu avais commenté du code ou neutralisé une assertion pour prouver qu'un
   test était discriminant, RÉTABLIS-LE — c'est la cause la plus fréquente
   d'une suite rouge à cet instant ;
2. joue la vérification du projet (compilation puis suite de tests complète) ;
3. mets le dossier de pilotage à jour (case cochée, ligne dans PROGRESS.md,
   décision dans DECISIONS.md le cas échéant) ;
4. commite (`git add -A`, message citant l'identifiant de tâche), puis
   arrête-toi.

Si la tâche ne peut pas être finie, commite quand même ce qui est vert et
laisse la case DÉCOCHÉE avec une sous-tâche dans TODO.md décrivant le reste.
CONT
      # Chemins et commandes exacts : ils viennent du projet, jamais du moteur.
      {
        echo
        [ -n "$BUILD_CMD" ] && echo "Compilation : \`$BUILD_CMD\`"
        echo "Suite de tests : \`$(test_cmd_now)\`"
        echo "Dossier de pilotage : \`$H/\` (TODO.md, PROGRESS.md, DECISIONS.md, BUGS.md)."
        commit_instruction
      } >> "$base.prompt.md"
      say "───────────── TURN $turn / $MAX_TURNS · session resume $continuations · $(now) ─────────────"
    else
      build_prompt "$base.prompt.md"
      if [ "$attempt" -gt 1 ]; then
        say "───────────── TURN $turn / $MAX_TURNS · attempt $attempt · $(now) ─────────────"
      else
        say "───────────── TURN $turn / $MAX_TURNS · $(now) ─────────────"
      fi
    fi

    runtime_set running execution "turn $turn, attempt $attempt"
    context_check "$base.prompt.md" execution
    turn_limit="$(effective_turn_timeout)"
    agent_run execution "$base.prompt.md" "$base.jsonl" "$base.err" \
      "$base.debug.log" "$TURN_MODEL" "$resume_sid"
    rc=$?
    elapsed=$(( $(date +%s) - started ))
    # 124 n'est PAS la signature exclusive du chien de garde : un enfant peut
    # sortir en 124 de lui-même, et un CLI mort en cours de tour le fait. Vécu :
    # un tour de 156 s sous TURN_TIMEOUT=1800 lu « tâche trop grosse pour un
    # tour », puis un arrêt en code 7 qui prescrivait de relever TURN_TIMEOUT —
    # sans effet sur cette panne-là (issue #17). La durée mesurée tranche : le
    # chien de garde ne mord qu'à sa borne (2 s de marge pour l'arrondi).
    watchdog=0
    if [ "$rc" -eq 124 ]; then
      if [ "${turn_limit:-0}" = 0 ] || awk -v e="$elapsed" -v l="$turn_limit" 'BEGIN{exit !(e+2>=l)}'; then
        watchdog=1
      fi
    fi

    digest "$base"
    paid_key_redact_logs   # avant tout affichage de la trace
    cat "$base.log"
    # -a : un octet NUL dans le log (sortie d'outil binaire relayée par le
    # flux) ferait répondre « Binary file … matches » — bilan et coût perdus.
    res="$(grep -a -m1 '^HARNESS_RESULT' "$base.log" 2>/dev/null | sed 's/^HARNESS_RESULT //' || true)"
    # Certains fournisseurs signalent l'échec dans l'événement final tout
    # en quittant leur CLI avec 0. Le harnais doit se fier aux deux canaux.
    if [ "$rc" -eq 0 ]; then
      case "$res" in *is_error=True*|*is_error=true*) rc=1 ;; esac
    fi
    say "ℹ turn $turn: code $rc, ${elapsed}s — ${res:-no result line}"
    # `task=` s'ajoute au champ clé=valeur existant : les lecteurs de turns.tsv
    # (monitor, digest) parsent des paires `\w+=\S+` — aucun format ne casse.
    printf '%s\t%s\t%s\t%ss\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "T$turn" "essai$attempt" \
        "$elapsed" "rc=$rc" "${res:-—}${task_id:+ task=$task_id} campaign_session=$SESSION" >> "$H/logs/turns.tsv"
    model_drift_check attempt "${TURN_MODEL:-default}" "$res"
    event attempt task="${task_id:-}" model="${TURN_MODEL:-default}" attempt="$attempt" rc="$rc" duration_s="$elapsed" result="$res"

    # Facture cumulée : le seul garde-fou qui protège d'une nuit à 300 $.
    account_cost "$res" "execution"
    account_tokens "$rc" "$res" "execution"
    runtime_write
    control_check "turn $turn"

    # Contrat relevé hors ligne (codex-cli 0.153.4, `exec resume --help`) : la
    # reprise accepte -c, -m et --json, refuse --sandbox et -C. L'application
    # EFFECTIVE des surcharges n'est pas prouvable sans appel : le CLI le dit
    # lui-même quand il les ignore, on relaie.
    if [ -n "$resume_sid" ] && grep -qi 'overrides ignored' "$base.err" 2>/dev/null; then
      say "⚠ session resume: configuration overrides ignored by the CLI (see $base.err)"
    fi
    # Un --stop sort ici, l'agent ayant rendu la main ; une pause ne relance
    # ni un retry ni une reprise de session. La tâche du tour lui est passée :
    # c'est ICI que l'agent vient de cocher sa case sans que rien ne l'ait
    # vérifiée.
    stop_checkpoint "${task_id:-}"
    pause_requested && break
    # Inutile d'attendre une fenêtre de quota si aucun nouvel appel n'est
    # autorisé par le budget. Un succès reste éligible à COMPLETE ci-dessous.
    if [ "$rc" -ne 0 ] && budget_exhausted; then break; fi

    # Délai de garde : ce n'est ni un plantage d'API ni une faute de l'agent.
    if [ "$watchdog" -eq 1 ]; then
      if [ "${turn_limit:-0}" != 0 ] && [ "$turn_limit" != "$TURN_TIMEOUT" ]; then
        say "⚠ turn interrupted by its time limit (${turn_limit}s: TURN_TIMEOUT trimmed by MAX_WALL_MINUTES) — any work is recovered by the rescue"
      else
        say "⚠ turn interrupted by TURN_TIMEOUT (${TURN_TIMEOUT}s) — any work is recovered by the rescue"
      fi
      break
    fi
    if [ "$rc" -eq 124 ]; then
      say "⚠ code 124 after ${elapsed}s, well before the turn limit (${turn_limit}s): this is NOT the watchdog — the CLI exited on its own$(case "$res" in (*subtype=aucun*|'') printf ' (no result line: died before the end of the turn)' ;; esac) → $base.log, $base.err"
    fi

    # Plafond d'outils atteint : on REPREND la session au lieu de tout repayer.
    if [ "$rc" -ne 0 ] && case "$res" in *error_max_turns*) true ;; *) false ;; esac; then
      sid="$(printf '%s' "$res" | sed -n 's/.*session=\([0-9a-fA-F-]\{36\}\).*/\1/p')"
      if [ -n "$sid" ] && [ "$continuations" -lt "$AGENT_CONTINUE_MAX" ]; then
        continuations=$((continuations + 1))
        resume_sid="$sid"
        say "⚠ tool-call cap reached — resuming session $sid ($continuations/$AGENT_CONTINUE_MAX), context kept"
        continue
      fi
      [ -z "$sid" ] && say "⚠ tool-call cap reached but no session id to resume"
    fi

    # Transitoire : on rejoue sans consommer de tour ni de compteur d'échec.
    # Le `subtype` tranche d'abord : s'il est renseigné, le CLI a terminé de
    # lui-même et le motif d'arrêt est dans le résultat, pas dans le réseau.
    # `debug.log` est EXCLU de la recherche : 57 Ko de couche API par tour, où
    # tout motif large finit par matcher quelque chose (cf. TRANSIENT_RE).
    # Le CLI s'est-il arrêté DE LUI-MÊME ? Si oui, le motif est dans le
    # résultat, pas dans le réseau, et aucun rejeu n'est justifié : ni pour un
    # transitoire, ni pour un quota (un 429 relancé et absorbé en cours de tour
    # laisse sa trace dans .err sans avoir empêché le tour d'aboutir).
    stopped_itself=0
    case "$res" in *subtype=success*|*error_max_turns*) stopped_itself=1 ;; esac
    transient=0
    quota=0
    if [ "$stopped_itself" -eq 0 ]; then
      grep -qiE "$TRANSIENT_RE" "$base.jsonl" "$base.err" 2>/dev/null && transient=1
      grep -qiE "$QUOTA_RE" "$base.err" 2>/dev/null && quota=1
    fi
    # Quota épuisé : attente LONGUE hors comptabilité des tentatives — la
    # fenêtre se rouvre toute seule, mourir en code 7 gâcherait la session de
    # nuit. Détection sur .err SEULEMENT (cf. QUOTA_RE), et INDÉPENDANTE du
    # transitoire : imbriqué sous lui, le test n'était atteint que si
    # TRANSIENT_RE avait déjà matché, c'est-à-dire pour les seuls libellés
    # réseau (« API Error: 429 », « Overloaded »). Les alternatives « usage
    # limit » et « quota » de QUOTA_RE étaient donc INATTEIGNABLES : un arrêt
    # annoncé « usage limit reached » sans code HTTP partait dans le chemin
    # « l'agent plante », sans la moindre attente. Le faux agent du banc
    # écrivait les deux motifs à la fois, ce qui masquait le trou.
    if [ "$rc" -ne 0 ] && [ "$quota" -eq 1 ] && [ "$quota_waits" -lt "$QUOTA_RETRY_MAX" ]; then
      quota_waits=$((quota_waits + 1))
      say "⚠ quota exhausted (429 / window limit) — long wait ${QUOTA_RETRY_WAIT}s ($quota_waits/$QUOTA_RETRY_MAX) rather than giving up"
      # Tracé en machine, pas seulement dans loop.log : sinon un tour de six
      # heures d'attente se lit comme un tour long inexpliqué.
      printf '%s\tT%s\tQUOTA\twaiting %ss (%s/%s)\n' "$(date '+%Y-%m-%d %H:%M:%S')" \
          "$turn" "$QUOTA_RETRY_WAIT" "$quota_waits" "$QUOTA_RETRY_MAX" >> "$H/logs/turns.tsv"
      event quota task="${task_id:-}" wait_s="$QUOTA_RETRY_WAIT" waits="$quota_waits" max_waits="$QUOTA_RETRY_MAX"
      runtime_set waiting_quota execution "quota, waiting ${QUOTA_RETRY_WAIT}s"
      control_sleep "$QUOTA_RETRY_WAIT"
      continue
    fi
    if [ "$rc" -ne 0 ] && [ "$transient" -eq 1 ]; then
      if [ "$api_tries" -ge "$API_RETRY_MAX" ]; then
        die "API unavailable after $((api_tries + 1)) attempts (overload, quota or network) → $base.err and $base.debug.log" 7
      fi
      api_tries=$((api_tries + 1))
      wait=$(( API_RETRY_WAIT * (1 << (api_tries - 1)) ))
      say "⚠ transient API error — this turn does NOT count; retrying in ${wait}s"
      runtime_set waiting_retry execution "API error, waiting ${wait}s"
      control_sleep "$wait"
      continue
    fi
    break
  done

  # La branche, AVANT toute vérification ou commit : ce qui suit commiterait ailleurs.
  branch_guard "when the agent returned, turn $turn"
  # Un agent qu'on n'a pas su arrêter (délai dépassé, taskkill refusé ou lent)
  # peut encore écrire : ni vérification ni sauvetage par-dessus (code 18).
  [ ! -f "$H/logs/stop-unconfirmed" ] || die "agent stop NOT CONFIRMED: processes may still be writing to the tree — no verification and no automatic rescue; inspect $H/logs/stop-unconfirmed, stop the PIDs, then \"./$H/loop.sh --confirm-stopped\" and \"--rescue\"" 18
  audit_owe
  egress_report "$egress_mark"
  paid_key_leak_check "$before"
  productive_head="$(head_sha)"; rescued_turn=0
  infra_signature="$("$PYTHON" "$H/digest.py" --infra "$base.jsonl" "$base.err" 2>/dev/null)"
  if [ -n "$infra_signature" ]; then
    if [ "$infra_signature" = "$infra_previous" ]; then infra_streak=$((infra_streak + 1)); else infra_streak=1; fi
    infra_previous="$infra_signature"
  else infra_streak=0; infra_previous=""; fi

  # L'agent plante pour de vrai (auth, bug, plafond interne) : on retente une
  # fois, pas quarante. L'arrêt est DIFFÉRÉ après la vérification et le sauvetage
  # (`fatal_msg`, cf. plus bas) : un `die` ici laissait le travail du second tour
  # coupé non sauvé. Et un TURN_TIMEOUT a son propre motif : « quota, auth ou
  # bug ? » sur un tour simplement trop long était le dernier ❌ — celui que le
  # tableau de bord affiche comme motif d'arrêt.
  fatal_msg=""; capped=0
  if [ "$watchdog" -eq 1 ] || case "$res" in *error_max_turns*) true ;; *) false ;; esac; then capped=1; fi
  if [ "$early_fix" -eq 1 ] && [ "$capped" -eq 1 ]; then
    say "⚠ turn on unstable tests cut off by its own limit — not counted as a failure ($fails/$FAIL_MAX)"
  elif [ "$rc" -ne 0 ]; then
    fails=$((fails + 1))
    if [ "$watchdog" -eq 1 ]; then
      say "⚠ turn cut off by TURN_TIMEOUT ($fails/$FAIL_MAX) — task too big for one turn, or agent stuck"
      [ "$fails" -ge "$FAIL_MAX" ] && fatal_msg="two turns in a row cut off by TURN_TIMEOUT (${TURN_TIMEOUT}s) → split the task in $H/TODO.md, or TURN_TIMEOUT=…; any work was rescued, or left in the tree (git status)"
    elif [ "$rc" -eq 124 ]; then
      say "⚠ CLI died mid-turn (code 124 after ${elapsed}s, without the watchdog — $fails/$FAIL_MAX)"
      [ "$fails" -ge "$FAIL_MAX" ] && fatal_msg="the agent CLI dies mid-turn (code 124 well before TURN_TIMEOUT, $fails times in a row) → binary crash, API cut off or process killed from outside: see $base.log and $base.err — raising TURN_TIMEOUT would change nothing"
    else
      case "$res" in
        *error_max_turns*)
          say "⚠ the agent's own cap reached ($AGENT_MAX_TURNS tool calls) — the work is probably done but not committed; AGENT_MAX_TURNS=… to raise it" ;;
        *)
          say "⚠ agent error (code $rc, $fails/$FAIL_MAX)" ;;
      esac
      [ "$fails" -ge "$FAIL_MAX" ] && fatal_msg="the agent keeps failing → quota, auth or bug? see $base.log and $base.debug.log"
    fi
    [ -n "$fatal_msg" ] || control_sleep "$RETRY_WAIT"
  else
    fails=0
  fi

  # Rien n'a bougé (ni commit, ni fichier) : les contrôles lourds (build +
  # découverte des tests, ~1 min) ne peuvent RIEN apprendre. Un 529 coûtait
  # cette minute pour rien à chaque fois.
  if [ "$(head_sha)" = "$before" ] && ! dirty; then
    say "ℹ no file touched, no commit — heavy checks skipped"
  else
    # `git checkout <sha d'avant le tour> -- <fichier>` vaut que le tour ait commité
    # la réécriture ou non ; « git checkout -- <fichier> » ne faisait rien dans le
    # premier cas (vécu : la réécriture avait été commitée avant d'être détectée).
    [ "$(prot_sha)" != "$PROT" ] && die "protected file modified (${PROTECTED[*]:-none}) → restore the state from before the turn: git checkout $before -- <file> (then commit, if the turn had committed it)" 2
    # Règle 3 — le moteur a-t-il bougé PENDANT ce tour ? C'est un ÉVÉNEMENT
    # (l'agent vient d'y toucher), pas un état : on ne crie que sur ce qui
    # vient d'apparaître, sinon le signal se répète et cesse d'être lu.
    # Non bloquant : le travail du tour est légitime, c'est sa DESTINATION qui
    # ne l'est pas — d'où la dette inscrite dans BUGS.md, qui survit à la
    # session et finit sous les yeux de l'humain.
    if [ -f "$MANIFEST" ]; then
      drift_now="$(engine_drift)"
      if [ "$drift_now" != "$DRIFT0" ]; then
        say_engine_drift "$drift_now" "during turn $turn"
        printf '\n- [ ] **The harness engine was modified in this COPY** (turn %s): `%s`\n      Port the change to the source (%s), re-run the bench there,\n      then redeploy with `init.sh --export`. Otherwise it will be lost at the\n      next redeploy and will silently diverge from the other projects.\n' \
          "$turn" "$drift_now" "$(engine_origin source)" >> "$H/BUGS.md"
        DRIFT0="$drift_now"
      fi
    fi
    check_boms

    touched="$(git diff --name-only "$before" HEAD 2>/dev/null; git status --porcelain | cut -c4-)"

    # Le tour a modifié le dépôt : la suite doit encore COMPILER et PASSER.
    # Mesuré le 30/07 : trois tours commités d'affilée sans que la boucle joue
    # une seule fois les tests (elle ne les jouait qu'au sauvetage et à la
    # revendication finale), et un tour de code dont le BUILD n'a même pas été
    # tenté — l'optimisation « comptage inutile » avait emporté avec elle la
    # seule compilation de vérification. On ne se fie plus à la parole de
    # l'agent : un tour coûte des minutes, cette garantie coûte des secondes.
    suite_reused=0; turn_cmd="$(test_cmd_now)"
    if proof_holds "$turn_cmd"; then
      suite_reused=1   # annoncé plus bas : le sauvetage peut encore jouer la suite
    else
      runtime_set verifying verification "test suite of turn $turn"
      [ "${#TEST_CMD_LANES[@]}" -gt 0 ] && suite_setting=TEST_CMD_LANES || suite_setting=TEST_CMD
      say "… verifying the test suite ($suite_setting)"
    fi
    if [ "$suite_reused" -eq 1 ]; then :
    elif verify_suite "turn $turn"; then
      # Le VERT doit se dire, pas seulement le rouge : sans cette ligne,
      # `loop.log` ne contient un verdict que les jours où ça casse, et un
      # tableau de bord ne peut pas distinguer « suite verte » de « la boucle
      # n'a pas encore vérifié ». C'est la seule trace d'une exécution que la
      # BOUCLE a réellement lancée, par opposition à ce que l'agent raconte.
      say "✔ suite green (verified by the loop, not by the agent) — $VERIFY_DUR"
      suite_red=0
      # Le COMPTE, lui, ne peut bouger que par les chemins de `TEST_PATHS_RE` :
      # ailleurs, inutile de repayer une découverte complète.
      if printf '%s\n' "$touched" | grep >/dev/null -E -e "$TEST_PATHS_RE"; then
        if n="$(test_count)"; then
          # Un run de découverte peut se TRONQUER sous charge (vécu quatre fois
          # sur deux campagnes : suite verte, aucun test supprimé, mais 690
          # lignes émises sur 773 — et la session meurt en code 3). Un compte en
          # BAISSE se rejoue donc une fois, le meilleur des deux fait foi : une
          # vraie suppression échoue aux deux comptages.
          if [ "$n" -lt "$TESTS" ]; then
            say "… count dropping ($TESTS → $n) — single re-run before the verdict"
            if n2="$(test_count)"; then [ "$n2" -gt "$n" ] && n="$n2"; fi
          fi
          if [ "$n" -lt "$TESTS" ]; then
            # Une baisse PRESCRITE par la tâche (composant abrogé, tests
            # retirés avec lui) n'avait aucune sortie : code 3, examen sauté,
            # et la seule issue — relancer — réarmait le garde-fou sur le
            # nouveau compte, exactement comme le ferait une triche (issue
            # #21). La tâche peut désormais DÉCLARER sa baisse, `[tests:-N]`
            # sur sa ligne de TODO.md, lue dans le TODO du DÉBUT de session :
            # un agent ne s'accorde pas à lui-même, en cours de route, le
            # droit de supprimer des tests. L'examen reste juge du reste.
            drop=$((TESTS - n))
            if [ -n "${task_id:-}" ] && [ "$tests_allow_task" = "$task_id" ] && [ "$drop" -le "$tests_allow_left" ]; then
              tests_allow_left=$((tests_allow_left - drop))
              say "ℹ DECLARED drop of the test count: $TESTS → $n (−$drop; [tests:-…] of $task_id, −$tests_allow_left still allowed) — the review will judge"
              printf '%s\tT%s\tTESTS-DROP\ttask=%s %s→%s declared\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "$task_id" "$TESTS" "$n" >> "$H/logs/turns.tsv"
              event tests_drop task="$task_id" tests_before="$TESTS" tests_after="$n"
            else
              die "tests have disappeared ($TESTS → $n, confirmed by two counts) — the most common cheat. INTENDED drop? declare it on the task line (\"[tests:-$drop]\"), accept the count (\"echo $n > $H/logs/tests.count\") then restart$( [ -f "$H/logs/audit-owed" ] && printf ' — the review of this commit will be re-run at startup')" 3
            fi
          fi
          gone="$(tests_diff gone)"; tests_new="$(tests_diff new | head -1)"
          if [ -n "$gone" ]; then
            audit_gone="${audit_gone:+$audit_gone$'\n'}$gone"
            say "⚠ $(printf '%s\n' "$gone" | grep -c .) test(s) gone by name ($(printf '%s\n' "$gone" | head -5 | tr '\n' ' '))— renamed, or swapped for another? The count alone cannot tell; the review is told"
            printf '%s\tT%s\tTESTS-GONE\ttask=%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "${task_id:-}" "$(printf '%s\n' "$gone" | head -20 | tr '\n' ' ')" >> "$H/logs/turns.tsv"
            event tests_gone task="${task_id:-}" names="$(printf '%s\n' "$gone" | head -20 | tr '\n' ' ')"
          fi
          TESTS="$n"; tests_record
          # 0 au démarrage peut être un projet encore sans test ; 0 après un tour
          # qui a touché des fichiers de test, c'est un compteur cassé (#38).
          if [ -n "$COLLECT_CMD" ] && [ "$n" -eq 0 ]; then
            say "⚠ STILL 0 tests counted after a turn that touched test files — the \"tests deleted\" guardrail protects NOTHING. Run COLLECT_CMD by hand (\"$COLLECT_CMD\"): it must print one line per test, kept by COLLECT_PATTERN ($COLLECT_PATTERN); fix them in $H/project.sh (usual cause: the project's own runner config changes the output)"
            printf '%s\tT%s\tTESTS-ZERO\ttask=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "${task_id:-}" >> "$H/logs/turns.tsv"
            event tests_zero task="${task_id:-}" pattern="$COLLECT_PATTERN"
          fi
        else
          say "⚠ test count impossible this turn (\"$COLLECT_CMD\" failed: $(collect_why)) — \"tests deleted\" guardrail silent for this turn, COMPLETE will count again"
        fi
      fi
      # Signal de relecture, jamais bloquant : du code livré sans test neuf est
      # parfois légitime (cycle de vie WPF, extraction pure), mais c'est
      # exactement là qu'un humain doit regarder.
      # …à condition que le tour ait livré du code PRODUIT. Mesuré sur la
      # campagne du 30/07 : 15 tours signalés, dont 5 purement documentaires
      # (spec, journaux) ou de fichiers de build — ils n'ont évidemment aucun
      # test à fournir. Un signal qui crie à chaque tour ne se lit plus.
      # `CODE_PATHS_RE` absent ⇒ `.` ⇒ ancien comportement (tout commit).
      prod="$(printf '%s\n' "$touched" | grep -E "${CODE_PATHS_RE:-.}" | grep -vE "$TEST_PATHS_RE" || true)"
      # Comptage coupé (TESTS=0 : COLLECT_CMD vide, toute pile `make`) : le compte ne
      # bouge jamais, et le signal criait sur CHAQUE commit de code, même quand le
      # tour venait d'ajouter un test. On regarde alors les CHEMINS : un fichier de
      # test touché suffit à se taire.
      notest=0
      if [ "$TESTS" -gt 0 ]; then [ "$TESTS" -eq "$TESTS_BEFORE" ] && [ -z "$tests_new" ] && notest=1
      else printf '%s\n' "$touched" | grep >/dev/null -E -e "$TEST_PATHS_RE" || notest=1; fi
      if [ -n "$prod" ] && [ "$notest" -eq 1 ]; then
        if [ "$(head_sha)" != "$before" ]; then note_sans_test
        # Mode commit parent : le commit n'existe pas encore, et `git log -1`
        # citerait le précédent. Le signal part APRÈS commit_verified_turn,
        # avec le SHA livré (avant : condition fausse, signal perdu en silence).
        elif [ "$COMMIT_MODE" = harness ] && dirty; then sans_test_pending=1; fi
      fi
      TESTS_BEFORE="$TESTS"
      proof_record "$turn_cmd"
    else
      suite_red=$((suite_red + 1))
      # Même logique que pour un chantier rouge : le tour suivant sait réparer
      # (étape 0 de prompt.md, et l'état injecté le lui dit). On n'arrête la
      # campagne qu'au DEUXIÈME échec d'affilée.
      [ "$suite_red" -ge 2 ] && die "two turns in a row leave the test suite RED → output in $VERIFY_LOG (\"$(test_cmd_now)\"), fix by hand, then restart" 11
      say "❌ suite RED after this turn ($suite_red/2) — the next turn will have to fix it before any new task"
    fi

    n="$(todo_count)"
    [ "$n" -lt "$TODOS" ] && die "tasks have disappeared from TODO.md ($TODOS → $n) — a task is ticked, not removed" 4
    current_ids="$(todo_ids)"
    missing_ids="$(LC_ALL=C comm -23 <(printf '%s\n' "$TODO_IDS" | sed '/^$/d') <(printf '%s\n' "$current_ids" | sed '/^$/d'))"
    [ -z "$missing_ids" ] || die "task ids deleted or replaced in TODO.md: $missing_ids" 4
    # Une baisse de tests se DÉCLARE entre deux sessions, par l'humain. TODO.md
    # n'est pas protégé — l'agent y coche et y ajoute des sous-tâches — : un
    # `[tests:-N]` posé par un tour sur une tâche future serait lu, à la
    # session suivante, comme une déclaration humaine (issue #24).
    forged="$(LC_ALL=C comm -13 <(printf '%s\n' "$TESTS_DECL_START" | sed '/^$/d') \
      <(tests_declarations < "$H/TODO.md" | sed '/^$/d'))"
    [ -z "$forged" ] || die "[tests:-N] declaration ADDED or modified by a turn in TODO.md ($(printf '%s' "$forged" | tr '\n' ' ' | sed 's/ $//')) — that is a human action, between two sessions: remove it from $H/TODO.md, then restart" 4
    TODO_IDS="$current_ids"
    TODOS="$n"

    # Travail laissé non commité : on le sauve, ou on laisse le tour suivant le
    # reprendre. Plus jamais un simple avertissement — sinon il finit dans le
    # commit de la tâche suivante.
    # Une vérification coupée sans confirmation d'arrêt laisse peut-être une
    # suite de tests qui écrit encore : rien ne se commite par-dessus.
    [ ! -f "$H/logs/stop-unconfirmed" ] || die "verification interrupted without stop confirmation: processes may still be writing — inspect $H/logs/stop-unconfirmed, then \"./$H/loop.sh --confirm-stopped\"" 18
    if [ "$COMMIT_MODE" = harness ] && [ "$suite_red" -eq 0 ] && [ "$rc" -eq 0 ] \
       && printf '%s' "$res" | grep >/dev/null -e 'subtype=success' && dirty; then
      commit_verified_turn
      productive_head="$(head_sha)"
      # Le signal « sans test » attendait ce commit pour citer le bon SHA.
      [ "${sans_test_pending:-0}" -eq 1 ] && note_sans_test
    fi
    if dirty; then
      if rescue "turn $turn"; then
        # Un arbre qui s'est nettoyé tout seul n'est pas un sauvetage : il ne
        # compte ni pour RESCUE_MAX ni pour le « tour productif ».
        dirty_red=0; rescued_turn="$RESCUE_COMMITTED"
      else
        dirty_red=$((dirty_red + 1))
        # Mesuré le 30/07 : un tour coupé EN PLEINE PREUVE DE TEST (appel
        # commenté exprès pour vérifier que l'assertion est discriminante)
        # laisse forcément la suite rouge. Le tour suivant, lui, sait reprendre
        # ce chantier (étape 0 de prompt.md) et l'a effectivement terminé —
        # là où la boucle, qui ne sait que commiter du vert, aurait arrêté la
        # campagne. On ne s'arrête donc qu'au DEUXIÈME échec d'affilée.
        [ "$dirty_red" -ge 2 ] && die "two turns in a row leave an uncommitted red work tree → inspect (git status; git diff), fix by hand or \"git checkout -- .\", then restart" 9
        say "⚠ red work tree left in place ($dirty_red/2) — the next turn will try to pick it up"
      fi
    else
      dirty_red=0; COMMIT_REFUSED=0
    fi
    # Le sauvetage d'une coche non commitée joue la suite, et change VERIFY_TREE.
    if [ "$suite_reused" -eq 1 ] && [ "$VERIFY_TREE" = "$PROOF_TREE" ]; then
      say "ℹ suite not re-run: this turn changed nothing outside $H/ and that content is already green, verified by the loop ($VERIFY_LOG)"
      printf '%s\tT%s\tSUITE-REUSED\ttask=%s log=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "${task_id:-}" "$VERIFY_LOG" >> "$H/logs/turns.tsv"
      event suite_reused task="${task_id:-}" log="$VERIFY_LOG"
    fi

    # Un blocage DÉCLARÉ : l'étape n'a pas réussi, quoi qu'en disent la suite et
    # la case. Rien à examiner — c'est à l'humain.
    if [ "$early_fix" -eq 0 ] && blocker="$(blocker_entry "${task_id:-}")"; then
      # Seul le dossier de pilotage a bougé : rien à relire, donc pas d'examen dû à la relance —
      # sauf des retouches déjà demandées, qui restent à faire.
      if [ "$audit_pending" -eq 0 ] && [ -n "$audit_sha0" ] && ! dirty && git diff --quiet "$audit_sha0" HEAD -- . ":(exclude)$H" 2>/dev/null; then audit_close; fi
      die "task $task_id BLOCKED — declared by the agent in $H/PROGRESS.md (section \"$BLOCKERS_SECTION\"): $blocker → resolve it, remove the entry, then restart" 19
    fi

    [ "$AUDIT" = 0 ] || unstable_record agent < <(unstable_declared)

    # ── L'EXAMEN DU TOUR ── seulement sur un tour qui a COMMITÉ, avec la suite
    # VERTE et l'arbre PROPRE : examiner un chantier rouge ou non commité, c'est
    # faire relire un brouillon — et le tour suivant a déjà pour consigne de le
    # reprendre. L'examen ne consomme pas de tour de campagne ; le tour de
    # CORRECTION qu'il déclenche, si.
    if [ "$AUDIT" != "0" ] && [ "$suite_red" -eq 0 ] \
       && [ "$(head_sha)" != "$before" ] && ! dirty; then
      if [ "$suite_reused" -eq 1 ] && only_parents_ticked; then
        say "ℹ no review for this turn: it changed no code, and ticked nothing but parent boxes whose subtasks earlier turns had ticked"
        printf '%s\tT%s\tREVIEW-SKIPPED\ttask=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "${task_id:-}" >> "$H/logs/turns.tsv"
        event review_skipped task="${task_id:-}"
        audit_close
      else
        audit_dossier
        run_audit "$audit_sha0"
        audit_conclude
      fi
    fi
  fi

  # Une réparation qui ne livre rien ne se retente pas avant la fin. Une panne de l'agent, si.
  if [ "$early_fix" -eq 1 ] && [ "$audit_pending" -eq 1 ] && [ "$(head_sha)" = "$before" ] && ! dirty \
     && { [ "$rc" -eq 0 ] || [ "$capped" -eq 1 ]; } && ! wall_budget_reached; then
    if [ "$audit_round" -gt 0 ]; then
      audit_flush "the turn on unstable tests changed nothing" || die "commit of the review debt refused; report kept" 15
    else
      unstable_tried
      audit_pending=0; audit_sha0=""; rm -f "$H/logs/unstable-fix" "$H/logs/audit-en-cours.md" "$H/logs/audit-open"
    fi
    say "⚠ the turn on unstable tests delivered nothing → the campaign goes on, they are not tried again before every task is ticked"
  fi

  # L'arrêt différé (cf. plus haut) : le sauvetage a eu sa chance, on peut mourir.
  [ "$BUDGET_STOP" -eq 0 ] || die "$BUDGET_REASON — no new model call; work verified and saved if possible" "$BUDGET_STOP"
  if [ "$WALL_STOP" -eq 1 ] || wall_budget_reached; then
    die "maximum session duration reached; verification and save done where possible" 14
  fi
  if [ "$infra_streak" -ge "$INFRA_FAILURE_MAX" ]; then
    die "infrastructure_failure_repeated: $infra_signature ($infra_streak occurrences), work saved if verifiable" 15
  fi
  if [ "$rescued_turn" -eq 1 ] && [ "$early_fix" -eq 0 ]; then
    rescue_key="${task_id:-$task_line}"
    if [ "$rescue_key" = "$rescue_task" ]; then rescue_streak=$((rescue_streak + 1)); else rescue_streak=1; fi
    rescue_task="$rescue_key"
    [ "$rescue_streak" -ge "$RESCUE_MAX" ] && die "rescue_without_progress: $RESCUE_MAX successive rescues on $rescue_key, task not ticked" 5
  else rescue_streak=0; rescue_task=""; fi
  [ -n "$fatal_msg" ] && die "$fatal_msg" 7

  if [ "$(todo_done)" -gt "$turn_done_before" ] && ! dirty \
     && [ -z "$(git diff --name-only "$before" HEAD | awk -v p="$H_GIT_PREFIX" 'index($0,p)!=1')" ]; then
    say "⚠ ${task_id:-task} ticked, but this turn changed nothing outside $H/ — already done, or not done at all? To review"
    printf '%s\tT%s\tTICKED-ONLY\ttask=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$turn" "${task_id:-}" >> "$H/logs/turns.tsv"
    event ticked_only task="${task_id:-}"
  fi
  if [ "$productive_head" != "$before" ] && [ "$(todo_done)" -le "$turn_done_before" ]; then
    productive_paths="$(git diff --name-only "$before" "$productive_head" | awk -v p="$H_GIT_PREFIX" 'index($0,p)!=1')"
    [ -n "$productive_paths" ] || productive_head="$before"
  fi
  if [ "$productive_head" = "$before" ]; then
    if [ "$rc" -ne 0 ]; then
      # Un tour mort n'est pas un tour improductif : ne pas cumuler les peines.
      say "ℹ failed turn: does not count as a turn without a commit (failures: $fails/$FAIL_MAX)"
    elif [ "$early_fix" -eq 1 ]; then
      say "ℹ turn on unstable tests: does not count as a turn without a commit"
    else
      stall=$((stall + 1))
      # Un commit qui ne touche que $H/ (un statut, un journal) existe : le dire
      # « sans commit » contredisait la ligne de bilan du même tour (#30).
      if [ "$(head_sha)" != "$before" ]; then
        say "⚠ this turn only committed $H/ files (no task ticked): not counted as progress ($stall/$STALL_MAX)"
      else say "⚠ no commit this turn ($stall/$STALL_MAX)"; fi
      [ "$stall" -ge "$STALL_MAX" ] && die "$STALL_MAX turns without a commit → see $base.log" 5
    fi
  else
    stall=0
    say "✔ commit: $(git log -1 --oneline)"
    # Un tour peut commiter PLUSIEURS fois — mesuré au tour 12 du 31/07/2026 :
    # dernière tâche puis clôture de campagne, et le commit de code n'apparaissait
    # nulle part dans `loop.log`. Les garde-fous, eux, voyaient déjà tout le tour
    # (`touched` compare `$before..HEAD`) : c'est la SUPERVISION qui était borgne.
    git log --oneline "$before"..HEAD 2>/dev/null | tail -n +2 | while IFS= read -r c; do
      say "  ↳ also this turn: $c"
    done
  fi

  token_note="tokens unavailable"; [ "$TOKENS_SEEN" -eq 1 ] && token_note="$TOKENS tokens"
  [ "${TOKENS_UNMEASURED:-0}" -gt 0 ] && token_note="$token_note (+$TOKENS_UNMEASURED unmeasured call(s))"
  cost_note=""; [ "$COST_UNPRICED" -gt 0 ] && cost_note=" (+$COST_UNPRICED unpriced call(s))"
  say "ℹ status: $(todo_done)/$TODOS task(s) ticked, $TESTS test(s), $(git rev-list --count "$START_SHA"..HEAD 2>/dev/null || echo '?') commit(s) this session, ${SPENT} \$ spent$cost_note · $token_note"
  runtime_set between_turns orchestration "turn $turn finished"
  stop_checkpoint "${task_id:-}"
  pause_checkpoint

  # La revendication de fin se tranche AVANT le plafond de coût : la
  # vérification ne coûte aucun token, seulement du temps machine. Dans l'autre
  # ordre, un tour qui FINIT la campagne en crevant le plafond sortait en
  # code 10 sans certifier — il fallait repayer une session entière juste pour
  # rejouer les tests (vécu le 02/08 : 1,61 $ pour certifier un COMPLETE déjà
  # commité). Une revendication fausse, elle, retombe sur l'arrêt code 10.
  # Un ouvrier de parallel.sh n'a pas de campagne à juger : sa case cochée, verte, commitée et
  # sans retouche, il a fini. prompt.md lui demandait pourtant TOUS les critères de SPEC.md avant
  # d'écrire COMPLETE, et l'agent qui le suivait faisait payer un second tour pour ce seul mot.
  if [ "${HARNESS_NO_ON_EXIT:-0}" = 1 ] && [ "$audit_pending" -eq 0 ] && [ "$suite_red" -eq 0 ] && ! dirty \
     && [ "$(todo_count)" -gt 0 ] && [ "$(todo_done)" -eq "$(todo_count)" ] && ! is_complete; then
    say "ℹ the worker's only task is done → COMPLETE written by the loop"
    echo COMPLETE > "$H/status.txt"
  fi
  if is_complete; then
    # Un examen en attente prime sur la revendication : une campagne ne se
    # déclare pas finie avec des retouches non corrigées sur sa dernière tâche —
    # c'est précisément le tour où personne ne repassera derrière.
    if [ "$audit_pending" -eq 1 ]; then
      say "⚠ COMPLETE claimed while the review of ${audit_task:-the last task} awaits $audit_n fix(es) → refused, going on"
      audit_complete_refused=1
      echo IN_PROGRESS > "$H/status.txt"
    elif [ "$(todo_done)" -ne "$(todo_count)" ]; then
      # « Tout est coché » est le critère 1 de tout SPEC — et il reposait sur la
      # PAROLE de l'agent : une sous-tâche ajoutée non faite + COMPLETE écrit, et la
      # campagne se fermait en code 0 avec du travail restant. La boucle compte.
      say "⚠ COMPLETE claimed with $(( $(todo_count) - $(todo_done) )) unticked task(s) in $H/TODO.md → refused, going on"
      echo IN_PROGRESS > "$H/status.txt"
    elif unstable_gate; then
      say "⚠ COMPLETE claimed with $audit_n unstable test(s) known ($H/logs/unstable-tests) → refused, the next turn fixes them"
      echo IN_PROGRESS > "$H/status.txt"
    else
      verify_suite complete && {
        final_test_count
        [ "${REVIEWS_UNAVAILABLE:-0}" -gt 0 ] && say "⚠ $REVIEWS_UNAVAILABLE of ${REVIEWS_RUN:-0} review(s) this session were unavailable: those turns were NOT reviewed — causes in $H/logs/audit.tsv and the audit-*.log files"
        # Avant le ✔ : le monitor lit cette ligne comme une campagne finie.
        commit_refused_gate; review_missing_gate; acceptance_gate
        flake_reminder; campaign_signals
        say "✔ COMPLETE verified by the harness in $turn turn(s)"
        [ -n "${FINISH_HINT:-}" ] && say "ℹ $FINISH_HINT"; exit 0; }
      say "⚠ COMPLETE claimed but the tests fail → refused, going on"
      echo IN_PROGRESS > "$H/status.txt"
    fi
  fi

  # Plafond de facture : vérifié en FIN de tour, sur un arbre propre et commité,
  # pour que l'arrêt ne perde jamais de travail.
  if awk -v s="$SPENT" -v m="$MAX_COST" 'BEGIN{exit !(m+0>0 && s+0>=m+0)}'; then
    die "cost cap reached: ${SPENT} \$ ≥ ${MAX_COST} \$ (MAX_COST) — campaign stopped cleanly, restart to continue (next time, raise it without stopping: echo N > $H/logs/MAX_COST)" 10
  fi
  if [ "$MAX_TOKENS" -gt 0 ] 2>/dev/null; then
    # Un appel ABOUTI sans mesure — pas un appel coupé, dont la mesure est
    # inconnue et compté à part (cf. account_tokens).
    [ "${TOKENS_MISSING:-0}" -eq 0 ] || die "MAX_TOKENS=$MAX_TOKENS requested, but the CLI finished a call without publishing any token measurement — stopping rather than keeping a silently inert cap" 13
    [ "$TOKENS" -ge "$MAX_TOKENS" ] && die "token cap reached: $TOKENS ≥ $MAX_TOKENS (MAX_TOKENS) — campaign stopped cleanly" 13
  fi
  # Les plafonds de session ont parlé au-dessus : il reste MAX_CAMPAIGN_COST.
  budget_exhausted && die "$BUDGET_REASON — campaign stopped cleanly, raise it to continue" "$BUDGET_STOP"
  if paid_task "${task_id:-}" && [ "$PAID_API_MAX_TOKENS" -gt 0 ] 2>/dev/null; then
    paid_api_cap_check
    say "ℹ paid API: $PAID_API_USED / $PAID_API_MAX_TOKENS tokens used (project_paid_api_tokens)"
  fi
  elapsed_session=$(( $(date +%s) - SESSION_STARTED ))
  if awk -v s="$elapsed_session" -v m="$MAX_WALL_MINUTES" 'BEGIN{exit !(m+0>0 && s+0>=m*60)}'; then
    die "maximum session duration reached: $((elapsed_session / 60)) min ≥ $MAX_WALL_MINUTES min (MAX_WALL_MINUTES) — campaign stopped cleanly" 14
  fi
done

die "limit of $MAX_TURNS turns reached without COMPLETE → see $H/PROGRESS.md" 6
