#!/usr/bin/env bash
# setup.sh: install the Skip toolchain (skc, skfmt, skargo) built from this clone.
#
#   bash skai/setup.sh
#
# Idempotent: a second run checks each step and skips what is already done.
#   1. Check access to the private bootstrap submodule (fail fast, no prompt).
#   2. Install the system build dependencies (LLVM 20, ...) with bin/apt-install.sh.
#   3. Sync and fetch the git submodules.
#   4. Build the stage1 toolchain (`make STAGE=1 install`) into $SKAI_SKIP_PREFIX,
#      unless the installed one was already built from the current skiplang/ tree.
#   5. Check that skc and skargo on the PATH are the installed ones.
#
# Environment:
#   SKAI_SKIP_PREFIX  installation prefix (default /usr/local; <prefix>/bin must be on the PATH)
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
prefix=${SKAI_SKIP_PREFIX:-/usr/local}
stamp="$prefix/share/skai/skip-toolchain.stamp"
bootstrap_url=https://github.com/mistralai/skiplang-bootstrap.git
llvm_version=20

say() { echo "setup.sh: $*"; }
die() {
  echo "setup.sh: error: $*" >&2
  exit 1
}

# 1. Access to the private bootstrap repository.
if ! GIT_TERMINAL_PROMPT=0 git ls-remote "$bootstrap_url" HEAD >/dev/null 2>&1; then
  die "no access to $bootstrap_url (private).
  The skiplang/compiler/bootstrap submodule is needed to build skc.
  Log in with a GitHub account that can read mistralai/skiplang-bootstrap, then:
      gh auth login
      gh auth setup-git
  and run this script again."
fi
say "bootstrap access: ok"

# 2. System build dependencies, as installed by the CI image (bin/apt-install.sh).
deps=(automake "clang-$llvm_version" file gawk git gzip "lld-$llvm_version" "llvm-$llvm_version" make openssh-client tar)
deps_ok() {
  local p
  for p in "${deps[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || return 1
  done
  # apt-install.sh also points clang, clang++, llvm-ar, ... at LLVM $llvm_version.
  clang++ --version 2>/dev/null | grep -q "clang version $llvm_version\."
}
if deps_ok; then
  say "system dependencies: ok"
else
  [ "$(id -u)" -eq 0 ] || die "missing system dependencies and not root: run as root, or run
      sudo $repo/bin/apt-install.sh skiplang-build-deps"
  say "installing system dependencies (bin/apt-install.sh skiplang-build-deps)"
  DEBIAN_FRONTEND=noninteractive "$repo/bin/apt-install.sh" skiplang-build-deps
  deps_ok || die "system dependencies still missing after bin/apt-install.sh"
fi

# 3. Submodules. Sync first: an old clone may still point at SkipLabs/skiplang-bootstrap.
git -C "$repo" submodule sync --recursive >/dev/null
if git -C "$repo" submodule status --recursive | grep -q '^[-+U]'; then
  say "updating submodules"
  git -C "$repo" submodule update --init --recursive
fi
say "submodules: ok"

# 4. Toolchain. The stage1 build reads only skiplang/, so the git tree of
# skiplang/ (submodule commits included) identifies it. Local changes under
# skiplang/ force a rebuild every time.
key=$(git -C "$repo" rev-parse HEAD:skiplang)
if [ -n "$(git -C "$repo" status --porcelain --ignore-submodules=dirty -- skiplang)" ]; then
  say "warning: local changes under skiplang/, rebuilding the toolchain"
  key="$key-dirty"
fi
installed() {
  [ "$key" = "${key%-dirty}" ] &&
    [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] &&
    "$prefix/bin/skc" --version >/dev/null 2>&1 &&
    "$prefix/bin/skargo" --version >/dev/null 2>&1
}
if installed; then
  say "toolchain: up to date in $prefix ($("$prefix/bin/skc" --version))"
else
  say "building the toolchain (make STAGE=1 install prefix=$prefix), about 15 minutes"
  start=$SECONDS
  CC=clang CXX=clang++ make -C "$repo/skiplang/compiler" STAGE=1 install prefix="$prefix"
  mkdir -p "$(dirname "$stamp")"
  echo "$key" >"$stamp"
  say "toolchain: built in $((SECONDS - start)) s ($("$prefix/bin/skc" --version))"
fi

# 5. PATH: skai/test.sh runs `skargo test` with the caller's PATH.
for tool in skc skargo; do
  found=$(command -v "$tool" || true)
  [ "$found" = "$prefix/bin/$tool" ] ||
    die "'$tool' on the PATH is '${found:-absent}', not $prefix/bin/$tool: put $prefix/bin first in PATH"
done
say "PATH: ok"
