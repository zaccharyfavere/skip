#!/usr/bin/env bash
# test.sh : tous les tests de Skai. Code de sortie 0 si tout est vert.
#
#   bash skai/test.sh
#
# 1. Vérifie les scripts shell de skai/ (bash -n, et shellcheck s'il est installé).
# 2. Lance skai/setup.sh s'il existe : installation de la chaîne Skip, idempotente.
# 3. Lance skargo test dans chaque paquet Skip de skai/ (chaque dossier avec un Skargo.toml).
# Vert tant qu'il n'y a aucun paquet.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

echo "== Scripts shell"
mapfile -t scripts < <(find . -name '*.sh' -not -path '*/target/*' | sort)
for s in "${scripts[@]}"; do
  bash -n "$s"
done
if command -v shellcheck >/dev/null; then
  shellcheck -S error "${scripts[@]}"
else
  echo "shellcheck absent : bash -n seulement"
fi

if [ -f setup.sh ]; then
  echo "== Chaîne Skip (setup.sh)"
  bash setup.sh
fi

echo "== Paquets Skip"
mapfile -t paquets < <(find . -name Skargo.toml -not -path '*/target/*' -printf '%h\n' | sort)
if [ "${#paquets[@]}" -eq 0 ]; then
  echo "aucun paquet pour l'instant"
fi
for p in "${paquets[@]}"; do
  echo "-- skargo test : skai/${p#./}"
  (cd "$p" && skargo test)
done

echo "== Vert"
