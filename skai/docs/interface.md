# Interface des connecteurs (brouillon v0)

Ce document est le contrat entre le cœur de Skai et ses connecteurs de calcul : le connecteur de référence en pur Skip, le connecteur ArrayFire, d'autres plus tard. Le cœur ne voit que ce contrat ; chaque connecteur l'implémente, sa FFI comprise.

**Statut : brouillon, à valider par Zacchary.** Une fois fusionné, ce fichier est gelé : toute PR qui le touche passe par lui.

Origine : les appels `AF.` du Skai de 2019 (https://github.com/pikatchu/skai : `arrayfire/arrayfire.sk`, `tensor/tensor.sk`, `autograd/variable.sk`, `experiment/`).

## Conventions

- **Tableau** : un type opaque, propre au connecteur (noté `A`). Le cœur ne le lit que par les opérations du contrat. Un tableau est immuable : chaque opération rend un nouveau tableau.
- **Nombres** : `Float` côté Skip. Un connecteur peut calculer en 32 bits (ArrayFire sur GPU) : les résultats se comparent avec une tolérance absolue de 1e-5.
- **Formes** : une forme est un `Array<Int>` de 1 à 4 dimensions, chacune au moins égale à 1. Elle est toujours **normalisée** : pas de 1 à la fin, sauf pour un tableau d'un seul élément, de forme `[1]`. Ainsi `[3, 1]` devient `[3]`, `[1, 1]` devient `[1]`, `[1, 3]` reste `[1, 3]`. Un vecteur `[n]` se comporte comme une colonne `[n, 1]`.
- **Ordre** : les données à plat sont rangées **colonne par colonne**, comme ArrayFire : l'élément (i, j) d'une matrice `[m, n]` est à l'indice `i + j * m`.
- **Pas de diffusion implicite** : les opérations élément par élément exigent deux formes identiques. Les opérations avec un scalaire ont leurs propres fonctions.
- **Erreurs** : une entrée invalide (formes incompatibles, données de la mauvaise taille, forme invalide) déclenche `invariant_violation`, avec un message qui donne les formes en cause. Jamais de résultat faux en silence.
- **Pas d'aléatoire** : le hasard (initialisation des poids) appartient au cœur, qui tire ses données avec une graine et les passe par `fromFloats`. Les connecteurs restent déterministes.

## Opérations

Les signatures sont indicatives : la forme exacte en Skip (classe de base, trait, paramètre de type) se décide dans l'issue « interface des connecteurs ».

### Création et lecture

| Opération | Sens | En 2019 |
| --- | --- | --- |
| `fromFloats(dims: Array<Int>, data: Array<Float>): A` | tableau de forme `dims` (le connecteur la normalise), `data` en ordre colonne par colonne ; erreur si la taille de `data` n'est pas le produit des dimensions | nouveau |
| `toFloats(a: A): Array<Float>` | les données, en ordre colonne par colonne | nouveau |
| `dims(a: A): Array<Int>` | la forme normalisée | `numDims`, `getDim`, `getDims` |
| `constant(dims: Array<Int>, value: Float): A` | tableau rempli de `value` | `constant` |
| `constantLike(like: A, value: Float): A` | même forme que `like`, rempli de `value` | `constant_of_float`, `constant_of_int`, `constant_one` |
| `scalar(a: A): Float` | la valeur d'un tableau d'un seul élément ; erreur sinon | `scalar` |
| `eval(a: A): void` | force le calcul en attente (ArrayFire calcule à la demande) ; aucun effet sur les valeurs | `eval` |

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

Calculés à la main. La suite de conformité les reprend tels quels, avec la tolérance de 1e-5. Notation : `T(dims ; données)` pour `fromFloats(dims, données)`.

1. **Ordre colonne par colonne.** `A = T([2, 3] ; 1, 2, 3, 4, 5, 6)` est la matrice

   ```text
   1 3 5
   2 4 6
   ```

   `dims(A) = [2, 3]` et `toFloats(A) = 1, 2, 3, 4, 5, 6`. Normalisation : `dims(T([3, 1] ; 1, 2, 3)) = [3]` et `dims(T([1, 1] ; 7)) = [1]`.
2. **Constantes.** `constant([2, 2], 1.5)` : forme `[2, 2]`, données `1.5, 1.5, 1.5, 1.5`. `constantLike(A, 0)` : forme `[2, 3]`, six zéros. `scalar(T([1] ; 7)) = 7`.
3. **Élément par élément.** Avec `a = T([3] ; 1, 2, 4)` et `b = T([3] ; 2, 2, 2)` : `add` donne `3, 4, 6` ; `sub` donne `-1, 0, 2` ; `mul` donne `2, 4, 8` ; `div` donne `0.5, 1, 2`.
4. **Scalaire et tableau.** Avec le même `a` : `addScalar(1, a)` donne `2, 3, 5` ; `subScalar(1, a)` donne `0, -1, -3` ; `mulScalar(2, a)` donne `2, 4, 8` ; `divScalar(1, a)` donne `1, 0.5, 0.25`.
5. **Fonctions.** Avec `x = T([3] ; 0, 1, -1)` : `negate` donne `0, -1, 1` ; `abs` donne `0, 1, 1` ; `exp` donne `1, 2.718282, 0.367879`. Avec `y = T([2] ; 0, 0.5)` : `sin` donne `0, 0.479426` ; `cos` donne `1, 0.877583` ; `tan` donne `0, 0.546302`.
6. **Transposée.** `transpose(A)` : forme `[3, 2]`, données `1, 3, 5, 2, 4, 6`. `transpose(T([3] ; 1, 2, 4))` : forme `[1, 3]`, données `1, 2, 4` ; transposé une seconde fois, on retrouve la forme `[3]`.
7. **Produit matriciel.** Avec `B = T([3, 2] ; 1, 0, 1, 0, 1, 1)`, c'est-à-dire

   ```text
   1 0
   0 1
   1 1
   ```

   `matmul(A, B)` : forme `[2, 2]`, données `6, 8, 8, 10` (la matrice `6 8` sur `8 10`).
8. **Concaténation.** Avec `u = T([2] ; 1, 2)` et `v = T([2] ; 3, 4)` : `join(1, u, v)` donne la forme `[2, 2]` et les données `1, 2, 3, 4` ; `join(0, u, v)` donne la forme `[4]` et les données `1, 2, 3, 4`.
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

## Questions ouvertes

- Tolérance : absolue (1e-5) pour l'instant, les exemples restent petits. Avec de grandes valeurs en 32 bits sur GPU, il faudra sans doute une tolérance relative.
- Réductions (`sum`, `mean`) : absentes en 2019, la perte passait par `matmul`. À ajouter en phase 1 si le cœur en a besoin, par une PR qui passe par Zacchary.
