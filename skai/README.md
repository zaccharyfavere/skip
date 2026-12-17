# Skai

Skai fait revivre [pikatchu/skai](https://github.com/pikatchu/skai) (« SKIP for AI », Julien Verlaguet, 2018-2019, licence MIT) : un graphe de calcul en Skip, avec autograd, qui délègue le calcul au GPU. Le but n'est pas de remplacer PyTorch, mais d'en faire une couche de calcul réactive en Skip.

## Organisation

- `docs/interface.md` : le contrat des connecteurs de calcul (gelé une fois validé).
- `docs/notes-skip/` : ce que les agents apprennent sur Skip.
- `agents/` : les boucles d'agents et leurs prompts. Mode d'emploi : `agents/README.md`.
- `test.sh` : tous les tests de Skai.
- Paquets Skip, à venir : `interface/` (le contrat et la suite de conformité) et `reference/` (connecteur en pur Skip), puis `core/` (tenseurs, autograd) et `arrayfire/` (connecteur GPU).

## Règles

- Tout le code de Skai vit dans `skai/`. Le reste du repo est le Skip public, inchangé.
- Le cœur ne parle au calcul que par l'interface ; la FFI vit dans chaque connecteur.
- Les connecteurs sont interchangeables : l'interface ne dépend d'aucun d'eux (voir « Neutralité » dans `docs/interface.md`).

## Phases

0. Socle : chaîne Skip sur les devbox, interface, suite de conformité, connecteur de référence.
1. Cœur (`tensor`, `autograd`) et connecteur ArrayFire.
2. Démos MLP et RNN, couche réactive avec skstore.
