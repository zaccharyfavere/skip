# Installation de la chaîne Skip

`bash skai/setup.sh` (lancé par `skai/test.sh`) installe `skc`, `skfmt` et `skargo`, compilés depuis ce clone, dans `/usr/local` (variable `SKAI_SKIP_PREFIX`). Il reprend la méthode du repo (`INSTALL.md`, `Dockerfile`) :

1. accès au sous-module privé `mistralai/skiplang-bootstrap` (`git ls-remote`, sans invite) ; sinon, arrêt immédiat avec la marche à suivre (`gh auth setup-git`) ;
2. dépendances système (LLVM 20, lld, automake...) : `bin/apt-install.sh skiplang-build-deps`, seulement si un paquet manque ou si `clang++` n'est pas en version 20 ;
3. `git submodule sync --recursive`, puis `git submodule update --init --recursive` si un sous-module n'est pas au bon commit ;
4. `make -C skiplang/compiler STAGE=1 install prefix=/usr/local`, seulement si le tampon `/usr/local/share/skai/skip-toolchain.stamp` ne correspond pas à l'arbre git de `skiplang/` (`git rev-parse HEAD:skiplang`) ;
5. vérification que `skc` et `skargo` du `PATH` sont bien ceux de `/usr/local/bin`.

## Durées (devbox 32 cœurs)

- Première installation, clone neuf : environ 14 min 30, dont 14 min de compilation (stage0 depuis l'IR du bootstrap, puis stage1 depuis les sources).
- Avec stage0 déjà construit dans le clone : environ 9 min 30.
- Relance, rien à faire : environ 4 s pour tout `skai/test.sh`, `skargo test` compris.

## Pièges

- **Un vieux `skc` dans `/usr/bin`** : l'image des devbox contient déjà `skc` et `skargo` dans `/usr/bin` (le stage0 de l'image CI, `skc 0.10.2`). Ce n'est pas celui de ce clone. `/usr/local/bin` passe avant `/usr/bin` dans le `PATH` par défaut ; `setup.sh` vérifie que c'est bien le cas. `skc --version` du bon compilateur affiche le commit du clone au moment de la compilation, par exemple `skc 0.36.15 (d78ba3a77, ...)`.
- **`make STAGE=1` recompile toujours** : les cibles `stageN` sont phony et le stage1 se compile en « one-shot », sans incrémental. Relancer `make` sur un arbre déjà construit reprend plusieurs minutes. D'où le tampon : ne relance pas `make` à la main pour « vérifier ».
- **`skc` trouve `libstd.sklib` à côté de lui** : le sysroot par défaut est `<dossier de l'exécutable>/../lib`. Garde `bin/` et `lib/` sous le même préfixe (c'est ce que fait `make install`).
- **Le `PATH` ne remonte pas** : `test.sh` lance `bash setup.sh` dans un sous-processus ; un `export PATH=...` dans `setup.sh` ne servirait à rien. Il faut installer dans un dossier déjà dans le `PATH`.
- **Clone ancien** : sans `git submodule sync`, un clone fait avant le passage à `mistralai/` garde l'URL `SkipLabs/skiplang-bootstrap`.
- **Modification sous `skiplang/`** : `setup.sh` le signale et recompile à chaque fois. Ça ne devrait pas arriver : on ne modifie rien hors de `skai/`.

## Un paquet Skai

Les paquets de `skai/` dépendent de `std` et `sktest` par chemin, comme ceux de `skiplang/` :

```toml
[package]
name = "skai-interface"
version = "0.1.0"

[dependencies]
std = { path = "../../skiplang/prelude" }

[dev-dependencies]
sktest = { path = "../../skiplang/sktest" }
```

Les tests vont dans `tests/*.sk`, avec `@test` et `SKTest.expectEq` ; `skargo test` les compile (profil `dev`, environ 1 s pour un petit paquet) et les lance :

```skip
module alias T = SKTest;

module SkaiInterfaceTests;

@test
fun interfaceVersion(): void {
  T.expectEq(SkaiInterface.kVersion, 1)
}

module end;
```
