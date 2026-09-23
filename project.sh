# project.sh — TOUT ce que le harness sait du projet hôte. Sourcé par loop.sh.
# Généré par init.sh (pile : autre) — à relire, ce sont des propositions.
# Chaque réglage est surchargeable à la volée :  TEST_CMD="…" ./harness-loop/loop.sh

# Nom affiché dans la bannière de démarrage.
PROJECT_NAME="${PROJECT_NAME:-skill_agent_harness-}"

# Modèle de l'agent de tour. VIDE = le défaut du CLI, c'est-à-dire un choix que
# personne n'a fait : c'est pourtant le premier levier de coût de la campagne —
# mesuré sur une campagne réelle, 5,9 $ le tour sur le modèle le plus capable,
# et la facture d'un lot de 60 tâches en dépend plus que de tout le reste.
# Le régler ICI plutôt qu'à chaque lancement évite qu'une session lancée à la
# hâte reparte sur autre chose que les précédentes (le monitor affiche le
# modèle du tour en cours, mais après coup).
# Surchargeable à la volée :  MODEL=… ./harness-loop/loop.sh
MODEL="${MODEL:-}"

# ── L'EXAMEN ── après chaque tour vérifié, un SECOND agent relit le diff (la
# tâche annoncée et le diff, rien d'autre : ni journal, ni décisions) et rend un
# verdict. Ses retouches deviennent la tâche du tour suivant, et l'on assèche
# jusqu'à ce que ce soit propre. C'est la seule garantie du harness qui porte
# sur le CONTENU du travail — tout le reste vérifie qu'on n'a rien cassé.
# Il double le nombre d'agents lancés : 0 le coupe.
AUDIT="${AUDIT:-1}"

# ⚠ Le réglage qui décide de la valeur de l'examen : le prendre DIFFÉRENT de
# MODEL. Un examinateur qui raisonne comme le rédacteur hérite de ses angles
# morts et signe tout — et un modèle plus léger suffit largement à relire un
# diff. Vide = défaut du CLI.
AUDIT_MODEL="${AUDIT_MODEL:-}"

# Tours d'assèchement par tâche. Au-delà, les retouches restantes sont
# consignées dans BUGS.md et la campagne avance : un examinateur zélé trouvera
# toujours une virgule, et trois tours payés sur une tâche coûtent plus que la
# retouche ne rapporte.
AUDIT_MAX_ROUNDS="${AUDIT_MAX_ROUNDS:-3}"

# Préfixe des messages de commit que la BOUCLE écrit elle-même (sauvetages) :
# le message composé est « <préfixe>: <texte> ». ⚠ Il doit rester compatible
# avec les hooks commit-msg du dépôt hôte — face à du conventional-commits,
# choisir un préfixe de la forme `chore(scope): harness`.
COMMIT_PREFIX="${COMMIT_PREFIX:-harness}"

# Commande jouée par la boucle AVANT CHAQUE vérification de la suite (arrêter
# une application qui verrouille ses propres fichiers, par exemple).
# Best-effort : son échec ne rougit rien. `true` s'il n'y a rien à arrêter.
STOP_APP="${STOP_APP:-true}"

# ⚠ LE réglage vital : code de sortie 0 = tout vert. C'est ce qui vérifie CHAQUE
# tour, autorise un sauvetage et tranche une revendication de fin de campagne.
# Vide (pile inconnue) ⇒ le préflight REFUSE de démarrer, et c'est voulu : une
# commande qui réussit toujours validerait chaque tour sans rien vérifier.
# Le shell qui l'exécute ATTESTE sa fin par un trap EXIT : n'y remplacez pas
# ce trap pour finir par `exit` ni employer `exec` : la fin ne serait plus
# attestée, et la suite lue rouge.
TEST_CMD="${TEST_CMD:-}"

# Compilation seule, facultative : uniquement citée dans la consigne de l'agent.
BUILD_CMD="${BUILD_CMD:-}"

# LISTER les tests sans les jouer : garde-fou « leur nombre ne descend jamais »
# (la triche la plus fréquente d'un agent : supprimer un test gênant).
# VIDE = garde-fou désactivé, et la boucle le dit au démarrage.
COLLECT_CMD="${COLLECT_CMD:-}"

# Une ligne de la sortie ci-dessus retenue par ce motif = UN test. C'est LE
# réglage à vérifier à la main avant de lancer : `./harness-loop/loop.sh --check`
# affiche le compte trouvé. S'il vaut 0 ou s'il compte des lignes de build, le
# garde-fou est inerte ou hystérique.
COLLECT_PATTERN="${COLLECT_PATTERN:-.}"

# Chemins dont un changement rend le comptage possiblement caduc — ailleurs, un
# test ne peut pas disparaître, donc on économise une découverte entière.
# Sert AUSSI à refuser un sauvetage automatique quand un fichier de test a été
# supprimé. EXPRESSION RÉGULIÈRE (ERE), pas un glob.
TEST_PATHS_RE="${TEST_PATHS_RE:-(^|/)([Tt]ests?|spec|__tests__)/}"

# Chemins de code PRODUIT — sert au SIGNAL « commité sans test neuf » (ligne
# SANS-TEST de logs/turns.tsv), qui ne doit crier que là où un test était
# concevable : un tour de documentation ou de fichiers de build n'a rien à
# tester. Les chemins de test en sont retranchés. VIDE = signaler TOUT commit.
CODE_PATHS_RE="${CODE_PATHS_RE:-}"

# Texte libre ajouté à la consigne de CHAQUE tour : les contraintes que l'agent
# doit connaître sans avoir à les découvrir. Court — c'est payé à chaque tour.
PROJECT_NOTES="${PROJECT_NOTES:-}"

# L'objectif GELÉ : réécrit par l'agent ⇒ arrêt immédiat (code 2). Ajouter ici
# le document de référence de la campagne (plan, audit, ticket) s'il y en a un.
# ⚠ Chaque fichier listé doit EXISTER : le préflight refuse de démarrer sinon.
PROTECTED_FILES="${PROTECTED_FILES:-harness-loop/SPEC.md}"

# Fichiers dont le BOM UTF-8 est vital (code 8 s'il saute). Piège rare — laisser
# vide désactive proprement la garde. Ne le remplir que si CE dépôt-là a
# vraiment des fichiers qui cassent sans BOM.
BOM_REQUIRED_FILES="${BOM_REQUIRED_FILES:-}"

# Rappel affiché quand la campagne se termine.
FINISH_HINT="${FINISH_HINT:-}"

# Vérifications de préflight propres au projet — appelée par loop.sh si elle
# existe. `die "message"` refuse le démarrage. Facultative.
# project_preflight() {
#   command -v node >/dev/null || die "node introuvable"
# }

# Assainissement joué par la boucle AVANT CHAQUE vérification de la suite —
# appelée si elle existe, best-effort (son échec ne rougit rien). C'est ici
# qu'on tue les résidus d'environnement qui fabriquent de FAUX ROUGES :
# workers de test zombies qui verrouillent un fichier, serveur de dev resté
# vivant sur le port de l'application. Vécu : trois arrêts injustifiés et un
# COMPLETE légitime rejeté, uniquement à cause de ces deux causes.
# project_preverify() {
#   pkill -f "mon-runner-de-tests" 2>/dev/null
#   true
# }

# ⚠ Refus nominal des outils. Avec --dangerously-skip-permissions, la denylist
# est la SEULE barrière : une allowlist ne fait que pré-approuver, elle
# n'interdit rien. Elle dépend de la MACHINE autant que du projet — les serveurs
# MCP branchés ici ne sont pas ceux d'ailleurs. À REVOIR avec `claude mcp list`
# à chaque portage, en préfixant chaque serveur par `mcp__`.
DISALLOWED="${DISALLOWED:-WebFetch WebSearch Artifact CronCreate CronList CronDelete Workflow SendMessage PushNotification RemoteTrigger ToolSearch}"

# Motifs d'outil À ESPACES (impossibles dans DISALLOWED, qui se découpe sur les
# espaces), séparés par « | ». Par défaut : la PUBLICATION est refusée
# MÉCANIQUEMENT — la boucle travaille, l'humain livre après relecture. Un agent
# de clôture a déjà poussé et ouvert une PR sur la foi d'un fichier du projet.
DISALLOWED_PATTERNS="${DISALLOWED_PATTERNS:-Bash(git push:*)|Bash(gh pr create:*)|Bash(gh pr merge:*)|Bash(gh release:*)}"
