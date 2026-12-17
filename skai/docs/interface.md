# Interface des connecteurs (v1)

Ce document est le contrat entre le cœur de Skai et ses connecteurs de calcul : le connecteur de référence en pur Skip, le connecteur ArrayFire, d'autres plus tard. Le cœur ne voit que ce contrat ; chaque connecteur l'implémente, sa FFI comprise.

**Statut : v1.** Les choix de design (neutralité, ordre des données, formes, tolérance, opérations) ont été tranchés par Zacchary. Une fois fusionné, ce fichier est gelé : toute PR qui le touche passe par lui.

Origine : les appels `AF.` du Skai de 2019 (https://github.com/pikatchu/skai : `arrayfire/arrayfire.sk`, `tensor/tensor.sk`, `autograd/variable.sk`, `experiment/`).

## Conventions

- **Neutralité** : l'interface ne dépend d'aucun connecteur, et les connecteurs sont interchangeables : un programme du cœur donne les mêmes résultats avec chacun d'eux, à la tolérance près. L'interface ne promet que ce que tous les connecteurs savent faire. Ce qu'un connecteur fait autrement en interne (ordre des données, représentation des formes, précision des nombres), il le convertit chez lui, et la suite de conformité le vérifie. « C'est plus simple pour tel connecteur » ne suffit jamais à changer ce contrat.
- **Tableau** : un type opaque, propre au connecteur (noté `A`). Le cœur ne le lit que par les opérations du contrat. Un tableau est immuable : chaque opération rend un nouveau tableau.
- **Nombres** : `Float` côté Skip, soit 64 bits. Un connecteur peut calculer avec moins de précision, par exemple en 32 bits sur GPU. Une valeur obtenue est acceptée si `abs(obtenu - attendu) <= 1e-5 + 1.3e-6 * abs(attendu)` : un plancher fixe près de zéro, plus une part proportionnelle à la valeur attendue. Ce sont les valeurs par défaut de PyTorch pour le 32 bits (`torch.testing.assert_close`). Les formes, elles, se comparent à l'identique.
- **Formes** : une forme est un `Array<Int>` de 1 à 4 dimensions, chacune au moins égale à 1. Quatre au plus, parce que l'interface ne promet que ce que tous les connecteurs savent faire, et ArrayFire s'arrête là. Une forme est toujours **normalisée** : pas de 1 à la fin, sauf pour un tableau d'un seul élément, de forme `[1]`. Ainsi `[3, 1]` devient `[3]`, `[1, 1]` devient `[1]`, `[1, 3]` reste `[1, 3]`. Un vecteur `[n]` se comporte comme une colonne `[n, 1]`.
- **Ordre** : les données à plat sont rangées **ligne par ligne**, comme NumPy et PyTorch : l'élément (i, j) d'une matrice `[m, n]` est à l'indice `i * n + j`. Au-delà de 2 dimensions, c'est le dernier indice qui varie le plus vite. Un connecteur qui range autrement en interne (ArrayFire range colonne par colonne) convertit dans `fromFloats` et `toFloats`.
- **Pas de diffusion implicite** : les opérations élément par élément exigent deux formes identiques. Les opérations avec un scalaire ont leurs propres fonctions.
- **Erreurs** : une entrée invalide (formes incompatibles, données de la mauvaise taille, forme invalide) déclenche `invariant_violation`, avec un message qui donne les formes en cause. Jamais de résultat faux en silence.
- **Pas d'aléatoire** : le hasard (initialisation des poids) appartient au cœur, qui tire ses données avec une graine et les passe par `fromFloats`. Les connecteurs restent déterministes.

## Opérations

Les signatures sont indicatives : la forme exacte en Skip (classe de base, trait, paramètre de type) se décide dans l'issue « interface des connecteurs ».

### Création et lecture

| Opération | Sens | En 2019 |
| --- | --- | --- |
| `fromFloats(dims: Array<Int>, data: Array<Float>): A` | tableau de forme `dims` (le connecteur la normalise), `data` en ordre ligne par ligne ; erreur si la taille de `data` n'est pas le produit des dimensions | nouveau |
| `toFloats(a: A): Array<Float>` | les données, en ordre ligne par ligne | nouveau |
| `dims(a: A): Array<Int>` | la forme normalisée | `numDims`, `getDim`, `getDims` |
| `constant(dims: Array<Int>, value: Float): A` | tableau rempli de `value` | `constant` |
| `constantLike(like: A, value: Float): A` | même forme que `like`, rempli de `value` | `constant_of_float`, `constant_of_int`, `constant_one` |
| `scalar(a: A): Float` | la valeur d'un tableau d'un seul élément ; erreur sinon | `scalar` |
| `eval(a: A): void` | force le calcul en attente, pour les connecteurs qui calculent à la demande (comme ArrayFire) ; ne fait rien chez les autres ; aucun effet sur les valeurs | `eval` |

### Élément par élément, formes identiques

| Opération | Sens | En 2019 |
| --- | --- | --- |
| `add(a: A, b: A): A` | `a + b` | `plus_aa` |
| `sub(a: A, b: A): A` | `a - b` | `minus_aa` |
| `mul(a: A, b: A): A` | `a * b` (pas le produit matriciel) | `mult_aa` |
| `div(a: A, b: A): A` | `a / b` | `div_aa` |

### Scalaire et tableau

Le scalaire est toujours à gauche, comme en 2019.

| Opération | Sens | En 2019 |
| --- | --- | --- |
| `addScalar(s: Float, a: A): A` | `s + a` | `plus_fa` |
| `subScalar(s: Float, a: A): A` | `s - a` | `minus_fa` |
| `mulScalar(s: Float, a: A): A` | `s * a` | `mult_fa`, `mult_ia` |
| `divScalar(s: Float, a: A): A` | `s / a` | `div_fa` |

### Fonctions, élément par élément

`negate`, `abs`, `exp`, `sin`, `cos`, `tan`, de signature `(a: A): A`. La sigmoïde n'en fait pas partie : le cœur la compose, comme en 2019, avec `divScalar(1, addScalar(1, exp(negate(x))))`.

### Algèbre linéaire et structure

| Opération | Sens | En 2019 |
| --- | --- | --- |
| `matmul(a: A, b: A): A` | produit matriciel `[m, k] × [k, n] → [m, n]`, un vecteur `[k]` comptant pour `[k, 1]` ; erreur si les dimensions intérieures diffèrent ou au-delà de 2 dimensions | `matmul` |
| `transpose(a: A): A` | `[m, n] → [n, m]`, `[n] → [1, n]`, `[1, n] → [n]` ; erreur au-delà de 2 dimensions | `transpose` |
| `join(dim: Int, a: A, b: A): A` | met `b` à la suite de `a` le long de la dimension `dim` (0 : lignes, 1 : colonnes) ; les autres dimensions doivent être égales | `join` |

### Volontairement absents

- `randu` : pas d'aléatoire dans l'interface (voir les conventions).
- `lt_av`, `allTrue` : ils ne servaient qu'aux tests de 2019 ; la suite de conformité compare les résultats lus avec `toFloats`.
- `print` : l'affichage se fait côté cœur, avec `toFloats`.
- `getType` : un seul type de nombres, `Float`.

## Exemples de référence

Calculés à la main. La suite de conformité les reprend tels quels, avec la règle de tolérance des conventions. Notation : `T(dims ; données)` pour `fromFloats(dims, données)`.

1. **Ordre ligne par ligne.** `A = T([2, 3] ; 1, 2, 3, 4, 5, 6)` est la matrice

   ```text
   1 2 3
   4 5 6
   ```

   `dims(A) = [2, 3]` et `toFloats(A) = 1, 2, 3, 4, 5, 6`. Normalisation : `dims(T([3, 1] ; 1, 2, 3)) = [3]` et `dims(T([1, 1] ; 7)) = [1]`. Une liste entrée puis relue telle quelle ne dit rien de l'ordre : ce sont les exemples 6, 7 et 8 (transposée, produit, concaténation) qui le vérifient.
2. **Constantes.** `constant([2, 2], 1.5)` : forme `[2, 2]`, données `1.5, 1.5, 1.5, 1.5`. `constantLike(A, 0)` : forme `[2, 3]`, six zéros. `scalar(T([1] ; 7)) = 7`.
3. **Élément par élément.** Avec `a = T([3] ; 1, 2, 4)` et `b = T([3] ; 2, 2, 2)` : `add` donne `3, 4, 6` ; `sub` donne `-1, 0, 2` ; `mul` donne `2, 4, 8` ; `div` donne `0.5, 1, 2`.
4. **Scalaire et tableau.** Avec le même `a` : `addScalar(1, a)` donne `2, 3, 5` ; `subScalar(1, a)` donne `0, -1, -3` ; `mulScalar(2, a)` donne `2, 4, 8` ; `divScalar(1, a)` donne `1, 0.5, 0.25`.
5. **Fonctions.** Avec `x = T([3] ; 0, 1, -1)` : `negate` donne `0, -1, 1` ; `abs` donne `0, 1, 1` ; `exp` donne `1, 2.718282, 0.367879`. Avec `y = T([2] ; 0, 0.5)` : `sin` donne `0, 0.479426` ; `cos` donne `1, 0.877583` ; `tan` donne `0, 0.546302`.
6. **Transposée.** `transpose(A)` : forme `[3, 2]`, données `1, 4, 2, 5, 3, 6` (lignes `1 4`, `2 5` et `3 6`). `transpose(T([3] ; 1, 2, 4))` : forme `[1, 3]`, données `1, 2, 4` ; transposé une seconde fois, on retrouve la forme `[3]`.
7. **Produit matriciel.** Avec `B = T([3, 2] ; 1, 0, 0, 1, 1, 1)`, c'est-à-dire

   ```text
   1 0
   0 1
   1 1
   ```

   `matmul(A, B)` : forme `[2, 2]`, données `4, 5, 10, 11` (la matrice `4 5` sur `10 11`).
8. **Concaténation.** Avec `u = T([2] ; 1, 2)` et `v = T([2] ; 3, 4)`, deux colonnes : `join(1, u, v)` les met côte à côte, forme `[2, 2]`, données `1, 3, 2, 4` (la matrice `1 3` sur `2 4`) ; `join(0, u, v)` les met bout à bout, forme `[4]`, données `1, 2, 3, 4`.
9. **Composition : le MLP de 2019.** Avec `z = T([2] ; 0, 2)`, la sigmoïde `s = divScalar(1, addScalar(1, exp(negate(z))))` donne `0.5, 0.880797`. Avec `t = T([2] ; 0, 1)` et `r = sub(s, t)`, soit `0.5, -0.119203`, la perte `scalar(matmul(transpose(r), r))` vaut `0.264209`.

### Cas d'erreur

Tous déclenchent `invariant_violation` :

- `fromFloats([2, 2], [1, 2, 3])` : la taille des données ne correspond pas à la forme.
- `fromFloats([0, 2], [])` et `fromFloats([1, 1, 1, 1, 2], [1, 2])` : forme invalide (dimension nulle, plus de 4 dimensions).
- `add(T([3] ; 1, 2, 3), T([1, 3] ; 1, 2, 3))` : formes différentes, pas de diffusion.
- `matmul(A, A)` : `[2, 3] × [2, 3]`, les dimensions intérieures diffèrent.
- `scalar(A)` : plus d'un élément.
- `join(0, A, T([2] ; 1, 2))` : `[2, 3]` et `[2]` n'ont pas le même nombre de colonnes.
- `transpose(T([2, 2, 2] ; 1, 2, 3, 4, 5, 6, 7, 8))` : plus de 2 dimensions.

## Plus tard

- **Opérations modernes.** Cette version garde les opérations de 2019. Une fois les démos de 2019 reproduites (MLP et RNN, phase 2), l'étape suivante ajoute ce qu'utilisent les réseaux actuels : réductions (`sum`, `mean`), `log`, `tanh`, ReLU, etc. En 2019, la perte passait par `matmul`, sans réduction. Chaque ajout passe par une PR que Zacchary valide, y compris si le cœur en a besoin plus tôt.
