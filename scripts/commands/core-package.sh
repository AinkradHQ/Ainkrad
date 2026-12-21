#!/usr/bin/env bash
# Build Core and the CLI for a Linux server, in Docker, as one package.
#
#   ak core package [arm64|x64]
#
# Builds the last commit (never uncommitted changes) and writes
# .dev/packages/ainkrad-core-<commit>-linux-<arch>.tar.gz: ainkrad-core, ainkrad and SHA256SUMS,
# what `ainkrad core install --from` and `update --from` take. The architecture is this
# computer's if left out. A package already built for the commit is reused.
# The build uses 2 CPUs (AK_BUILD_CPUS=6 for more) and keeps its caches in the Docker volumes
# ainkrad-linux-cargo and ainkrad-linux-<arch>, which are safe to delete.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1
require docker "install Docker Desktop"

arch="${1:-$(uname -m)}"
case "$arch" in
  arm64|aarch64) arch=arm64 platform=linux/arm64 ;;
  x64|x86_64|amd64) arch=x64 platform=linux/amd64 ;;
  *) die "no Linux build for '$arch': use arm64 or x64" ;;
esac
# What is built is the commit itself. CORE_PACKAGE_AS only renames the build (ak e2e-install
# updates to "another" one).
commit="${CORE_PACKAGE_AS:-$(git describe --always --abbrev=12 --exclude='*')}"
[ -z "$(git status --porcelain -- apps/core apps/cli packages/rust config/rust)" ] ||
  warn "building the last commit: your uncommitted changes aren't in it"

out="$ROOT/.dev/packages"
package="$out/ainkrad-core-$commit-linux-$arch.tar.gz"
if [ -f "$package" ]; then ok "already built: ${package#"$ROOT/"}" >&2; echo "$package"; exit 0; fi
mkdir -p "$out"

step "build Core $commit for Linux $arch (the first time takes a while)" >&2
cpus="${AK_BUILD_CPUS:-2}"
# Debian 12's glibc, older than any server Core supports. The source goes in and the package
# comes out through the pipe, so nothing else of this folder is visible to the build. `tar -m`
# dates every file now: cargo compares dates, and an older commit would look already built.
# shellcheck disable=SC2016 # expanded in the container
git archive HEAD apps/core apps/cli packages/rust config/rust |
  docker run --rm -i --platform "$platform" --cpus "$cpus" \
    -e CARGO_BUILD_JOBS="$cpus" -e AINKRAD_COMMIT="$commit" -e CARGO_PROFILE_RELEASE_STRIP=symbols \
    -v ainkrad-linux-cargo:/usr/local/cargo/registry -v "ainkrad-linux-$arch:/target" \
    "rust:$RUSTUP_TOOLCHAIN-bookworm" bash -euc '
      mkdir /src /package && tar -xmf - -C /src
      cd /src/apps/core && CARGO_TARGET_DIR=/target/core cargo build -q --release --locked >&2
      cd /src/apps/cli && CARGO_TARGET_DIR=/target/cli cargo build -q --release --locked >&2
      cp /target/core/release/ainkrad-core /target/cli/release/ainkrad /package
      cd /package && sha256sum ainkrad-core ainkrad > SHA256SUMS
      tar -czf - SHA256SUMS ainkrad-core ainkrad' > "$package.part" ||
  { rm -f "$package.part"; die "the Linux build failed; the lines above say where"; }
mv "$package.part" "$package"
# One package per architecture is enough: each is tens of megabytes.
[ -n "${CORE_PACKAGE_AS:-}" ] || find "$out" -name "ainkrad-core-*-linux-$arch.tar.gz" ! -path "$package" -delete
ok "${package#"$ROOT/"} ($(du -h "$package" | cut -f1 | tr -d ' '))" >&2
echo "$package"
