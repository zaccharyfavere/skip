# Agents Skai

Deux rôles, chacun sur sa devbox, chacun avec sa boucle (`boucle.sh`) :

- **dev** (une boucle par voie, par exemple `socle`) : prend une issue de sa voie et la code dans une session vibe, sur la branche `tache-<issue>` ; la boucle pousse et ouvre la PR.
- **reviewer** (une boucle pour toutes les voies) : lance `skai/test.sh`, puis relit la PR dans une session vibe ; la boucle publie l'avis, puis fusionne ou renvoie la PR.

Le script décide (quelle tâche, quels labels, quand fusionner) ; l'agent exécute. Chaque tâche est une session vibe neuve, sans mémoire des précédentes : tout ce que l'agent sait est dans l'issue, la PR, leurs commentaires et le repo. Tout l'état est sur GitHub, dans des labels : on peut arrêter et relancer les boucles à tout moment.

## Le circuit

1. Le dev prend, dans l'ordre :
   1. une PR de sa voie en `à-corriger` : il applique les retours, la boucle pousse et la remet en `à-relire` ;
   2. sinon, une issue de sa voie en `en-cours` sans PR (session interrompue, ou relancée par Zacchary) ;
   3. sinon, la plus petite issue libre de sa voie : la boucle pose `en-cours`, l'agent code, la boucle ouvre une PR avec `voie:<voie>` et `à-relire`.

   Une voie attend tant qu'une de ses issues est en `besoin-humain`, ou qu'elle a `SKAI_MAX_PR` PR ouvertes (1 par défaut).
2. Le reviewer prend la plus ancienne PR en `à-relire` :
   1. si la branche est en retard sur `main`, il demande à GitHub de la mettre à jour ; en cas de conflit, la PR repart en `à-corriger`, sans compter de refus ;
   2. il lance `bash skai/test.sh` ; rouge, la PR repart en `à-corriger` avec la fin du journal ;
   3. vert, session de review. `CHANGEMENTS` : review « changes requested » et `à-corriger`. `APPROUVE` : review « approved », fusion (squash) et suppression de la branche, sauf si la PR touche un chemin protégé.
3. Chemins protégés (`chemins-proteges.txt`, et tout ce qui est hors de `skai/`) : une PR approuvée qui en touche un passe en `besoin-humain`, et Zacchary la fusionne lui-même.
4. Au troisième refus de suite (tests rouges ou changements demandés), la PR passe en `besoin-humain`.
5. Une session qui échoue (vibe en erreur, verdict absent, agent bloqué, travail incohérent) met l'issue ou la PR en `besoin-humain`, avec un commentaire qui dit pourquoi.

## Labels

| Label | Sur | Sens |
| --- | --- | --- |
| `voie:socle`, `voie:core`, `voie:arrayfire` | issues, PR | la voie, donc la boucle dev qui s'en occupe |
| `en-cours` | issue | prise par le dev de sa voie |
| `à-relire` | PR | pour le reviewer |
| `à-corriger` | PR | pour le dev de la voie |
| `refus-1`, `refus-2` | PR | refus de suite ; le troisième appelle Zacchary |
| `besoin-humain` | issue, PR | les boucles n'y touchent plus : Zacchary tranche |

`bash skai/agents/boucle.sh labels` crée ou met à jour ces labels ; on peut le relancer sans risque.

## Le rôle de Zacchary

Sa boîte de réception : les [issues et PR ouvertes avec `besoin-humain`](https://github.com/search?q=repo%3Azaccharyfavere%2Fskip+label%3Abesoin-humain+is%3Aopen&type=issues). Chacune a un commentaire qui dit pourquoi, avec la devbox et le chemin du journal.

- **Relancer une PR** : laisser la consigne en commentaire, retirer `besoin-humain`, remettre `à-corriger`. Le compteur de refus repart de zéro.
- **Relancer une issue** : laisser la consigne en commentaire, retirer `besoin-humain`. Le dev la reprend depuis `main` (elle garde `en-cours`).
- **Fusionner soi-même** (chemin protégé, ou pour trancher) : relire et fusionner sur GitHub. La voie passe à la suite.
- **Abandonner** : fermer l'issue ou la PR.
- **Ajouter du travail** : une issue avec `voie:<voie>`. Elle doit se suffire à elle-même : l'agent ne sait que ce qui est écrit dans l'issue et dans le repo.

Les labels se changent dans l'interface web de GitHub, ou avec `gh api` (voir « gh 2.45 ») :

```bash
gh api -X DELETE repos/zaccharyfavere/skip/issues/12/labels/besoin-humain
echo '{"labels":["à-corriger"]}' | gh api repos/zaccharyfavere/skip/issues/12/labels --input -
```

La boucle dev publie ses commentaires avec le compte de Zacchary. Ils commencent par un marqueur invisible, `<!-- skai-boucle -->`, et les agents les voient signés « la boucle ». Les autres commentaires de `zaccharyfavere` sont ses consignes, et elles passent avant celles du reviewer.

## Démarrage

Prérequis, sur chaque devbox :

- le clone (`/work/skip`), avec `origin` sur `zaccharyfavere/skip` ;
- `gh` connecté (`gh auth status`) ; sur la devbox dev, c'est l'identité avec laquelle la boucle pousse et ouvre les PR ;
- sur les deux devbox : l'accès en lecture au repo privé `mistralai/skiplang-bootstrap` (le sous-module `skiplang/compiler/bootstrap`, sans lequel on ne compile pas Skip), avec git configuré pour s'authentifier par `gh` : `gh auth setup-git`, avec un compte qui a accès. Vérification, sans invite de mot de passe : `GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/mistralai/skiplang-bootstrap.git`. `skai/setup.sh` (lancé par `skai/test.sh`) fait cette vérification en premier et s'arrête si l'accès manque. Il installe ensuite la chaîne Skip ; la première fois, compter un quart d'heure (voir `skai/docs/notes-skip/installation.md`) ;
- sur la devbox dev : `git config --global user.name` et `user.email` ;
- sur la devbox reviewer : le token du compte bot dans `~/.skai-bot-token` (`chmod 600`), avec accès en écriture au repo ;
- `vibe` installé et connecté (`vibe --version`), assez récent pour connaître `--time-limit` (la boucle vérifie au démarrage).

Puis, depuis la racine du clone :

1. À blanc : `bash skai/agents/boucle.sh dev socle --a-blanc`, et `bash skai/agents/boucle.sh reviewer --a-blanc` sur l'autre devbox. La boucle dit quelle tâche elle prendrait et écrit le prompt dans les journaux, sans rien changer. Relis ce prompt.
2. Une tâche : `bash skai/agents/boucle.sh dev socle --une-fois`. La boucle s'arrête après. Suis le journal de session.
3. En continu, dans tmux : `tmux new -s skai 'bash skai/agents/boucle.sh dev socle'`. Détacher : Ctrl-b puis d. Revenir : `tmux attach -t skai`. Arrêter : Ctrl-c.

Une seule boucle par rôle et par devbox (verrou dans `~/.skai`). Avant chaque tâche, la boucle remet le clone à zéro (`git checkout -f`, `git clean -fd`) : ne travaille pas à la main dans ce clone pendant qu'elle tourne.

## Journaux

Dans `~/.skai/journaux/` :

- `dev-socle.log`, `reviewer.log` : le fil de la boucle (tâches, labels, erreurs) ;
- `<rôle>-<date>-<tâche>.log` : la sortie d'une session vibe ;
- `<rôle>-<date>-<tâche>.prompt.md` : le prompt exact de cette session ;
- `reviewer-<date>-pr<N>.tests.log` : la sortie de `skai/test.sh`.

## Réglages

Variables d'environnement, à poser au lancement, par exemple `SKAI_MAX_PR=2 bash skai/agents/boucle.sh dev socle`.

| Variable | Défaut | Rôle |
| --- | --- | --- |
| `SKAI_PAUSE` | `60` | secondes entre deux tours quand il n'y a rien à faire |
| `SKAI_MAX_PR` | `1` | PR ouvertes par voie avant de prendre une nouvelle issue |
| `SKAI_DUREE` | `5400` | durée maximale d'une session vibe, en secondes (`--time-limit`) |
| `SKAI_DUREE_TESTS` | `3600` | durée maximale de `skai/test.sh` chez le reviewer, en secondes |
| `SKAI_PRIX` | `500` | `--max-price` de vibe ; indicatif, la vraie limite est la durée |
| `SKAI_ETAT` | `~/.skai` | journaux et verrous |
| `SKAI_TOKEN_BOT` | `~/.skai-bot-token` | token du compte bot (reviewer) |

## Ce que la boucle lit sur `main`

Les prompts (`prompts/dev.md`, `prompts/reviewer.md`) et `chemins-proteges.txt` sont lus sur `origin/main` à chaque session, jamais sur la branche d'une PR : une PR ne peut pas changer ses propres règles, et un prompt fusionné sert dès la tâche suivante. `boucle.sh` est lu une fois, au démarrage : après la fusion d'une modification, relance les boucles.

## Sortie d'une session

L'agent écrit dans `.skai-sortie/`, à la racine du clone (git l'ignore) :

- dev : `verdict` (`OK` ou `BLOQUE`), `titre` (titre de la PR) et `resume.md` ;
- reviewer : `verdict` (`APPROUVE` ou `CHANGEMENTS`) et `avis.md`.

La boucle vérifie le reste : un `OK` sans commit, avec des modifications non commitées, ou sur une autre branche, passe en `besoin-humain`.

## gh 2.45

Les devbox ont gh 2.45.0. Avec cette version, `gh pr edit` échoue sur une erreur GraphQL liée à la fin des Projects (classic) ([cli/cli#11983](https://github.com/cli/cli/issues/11983)), et d'autres commandes `gh pr` et `gh issue` peuvent échouer de la même façon. La boucle n'utilise que `gh api` (REST) ; fais de même à la main.
