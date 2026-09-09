---
description: Met le harness en pause après vérification et sauvegarde, ou interrompt immédiatement la boucle sur demande explicite
---

Tu arrêtes la boucle autonome du harness. Par défaut, termine la transaction du tour par une pause ; si l'utilisateur demande une interruption immédiate, utilise `--stop-now`.

## 1. Constater

- `@@HARNESS@@/.lock` : présent ou non. Absent = rien à arrêter, dis-le et propose `/harness-status`.
- Présent : lis `@@HARNESS@@/.lock/info` — `pid=` (le chef, celui qu'on arrête), `branche=`, `depuis=`, `session=`. `kill -0 <pid>` dit si la boucle est vivante. Ne cherche PAS la boucle dans `ps` : les sous-shells de `loop.sh` portent la même ligne de commande, et un filtre sur `claude -p` se trouve lui-même.
- Annonce ce que tu as trouvé (PID, branche, heure de départ, vivante ou non) et demande confirmation avant d'arrêter quoi que ce soit.

## 2. Arrêter

- `./@@HARNESS@@/loop.sh --pause` attend la fin du tour, vérifie et sauvegarde le travail vérifiable, puis sort sans lancer de nouveau tour. Le monitor montre la pause demandée.
- Si l'utilisateur veut interrompre immédiatement : `./@@HARNESS@@/loop.sh --stop-now`. Le moteur cible son processus enfant, rend le verrou et laisse le travail interrompu disponible pour `--rescue` ; ne tue jamais un CLI par son seul nom.
- Si le PID est mort (verrou orphelin), `./@@HARNESS@@/loop.sh --stop` le dit et lève le verrou.
- Vérifier après coup que `@@HARNESS@@/.lock` a disparu. S'il reste alors que le PID est mort : `./@@HARNESS@@/loop.sh --stop` une seconde fois le lève.

## 3. Récupérer le travail du tour interrompu

`git status --porcelain` : si l'arbre est sale, le tour a été coupé avant son commit. Deux voies :

- `./@@HARNESS@@/loop.sh --rescue` : joue les tests et commite le travail SI et seulement s'ils sont verts, sans consommer de quota. C'est la voie normale.
- Tests rouges : ne rien commiter. Laisser tel quel — le premier tour de la prochaine session sait reprendre un chantier ouvert (étape 0 de `prompt.md`) — ou `git checkout -- .` pour repartir propre, au choix de l'utilisateur.

## 4. Bilan

Dernières lignes de `@@HARNESS@@/PROGRESS.md` et de `@@HARNESS@@/logs/loop.log`, commits produits pendant la session. Rappelle que `/start-harness-loop` reprendra exactement où la campagne s'est arrêtée, et mentionne `FINISH_HINT` de `project.sh` s'il est renseigné (ce qu'il reste à relancer à la main).
