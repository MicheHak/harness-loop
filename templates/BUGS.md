# Défauts trouvés hors tâche & reste-à-faire humain — « @@CAMPAIGN@@ »

> Deux choses, volontairement au même endroit : c'est la file d'action de
> l'humain quand la campagne se termine.
>
> 1. **Défauts découverts hors tâche** — l'agent les CONSIGNE et ne les corrige
>    pas : une correction non demandée n'est ni testée ni relue.
> 2. **Reste-à-faire humain** — tout ce qui ne passe pas la grille d'une tâche
>    automatisable : vérification à l'œil, recette manuelle, décision produit,
>    appel réseau, publication. À poser D'AVANCE, avant de lancer la boucle.
>
<!-- # lint-ignore-begin : la règle 4 DOIT nommer le dépôt du moteur — c'est son adresse de remontée, pas une dépendance au projet hôte. -->
> La boucle ajoute elle-même une ligne ici quand elle commite un **sauvetage**
> (travail d'un tour coupé, tests verts mais tâche non relue).
>
> ⚠ **Un défaut DU MOTEUR ne s'arrête pas ici.** Si ce qui cloche vient du
> harness lui-même (la boucle, le préflight, le banc, `init.sh`, une commande, un
> message trompeur), l'agent l'écrit ici, préfixé « moteur : », et l'**humain** en
> ouvre une **issue GitHub sur MicheHak/harness-loop** (règle 4) : l'agent, lui, ne
> publie rien. Ce dépôt est public : l'issue décrit le
> défaut du moteur, jamais ce projet (ni nom, ni code, ni donnée). Le corriger ici serait perdu au prochain
> portage (règle 3), et le taire condamne le projet suivant à le redécouvrir.
> Dire ce qui était attendu, ce qui s'est produit, et comment le reproduire.
<!-- # lint-ignore-end -->

## Reste-à-faire humain

- [ ] <!-- ex. : recette manuelle après la campagne -->

## Défauts découverts hors tâche

<!-- Format : - [ ] **titre** (fichier:ligne) — ce qui cloche, ce qu'on attendait -->
