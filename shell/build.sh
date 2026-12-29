#!/bin/sh
# Build the doodad shell: Gh0st OS at UPSTREAM_BASE + shell/patches/, packaged
# with upstream's own pipeline. Runs on a build machine (Linux or macOS), not
# on the CardputerZero.
#
#   shell/build.sh apply      clone upstream at the base commit, git am the patches
#   shell/build.sh binaries   apply, then cross-build the arm64 binaries with the
#                             host's cargo (no Docker) into shell/out/bin/
#   shell/build.sh debs       apply, then upstream's `os/build.sh fetch` and
#                             `os/build.sh debs` (Docker, arm64 container), then
#                             re-version gh0st, gh0st-term and gh0st-media as
#                             <base>+doodad.<suffix> into shell/out/   (default)
#
# Environment (all optional):
#   UPSTREAM      where to clone Gh0st from (default UPSTREAM_URL in UPSTREAM_BASE;
#                 a local clone works and saves the download)
#   WORK          work dir (default shell/work; holds the patched tree in src/)
#   OUT           output dir (default shell/out)
#   SUFFIX        version suffix (default <UTC date>.<patched HEAD short hash>)
#   DOODAD_VOLUME Docker volume for the upstream build (default doodad-work, so a
#                 separate Gh0st checkout's gh0st-work volume is never touched)
#
# What's verified and what isn't: shell/README.md, "Building".
set -eu

here=$(cd "$(dirname "$0")" && pwd)
mode=${1:-debs}
case $mode in apply|binaries|debs) ;; *) sed -n '2,22p' "$0" >&2; exit 2 ;; esac

conf() { sed -n "s/^$1=//p" "$here/UPSTREAM_BASE" | tail -1; }
BASE=$(conf UPSTREAM_COMMIT)
TAG=$(conf UPSTREAM_TAG)
BASE_VERSION=${DOODAD_BASE_VERSION:-$(conf DOODAD_BASE_VERSION)}
UPSTREAM=${UPSTREAM:-$(conf UPSTREAM_URL)}
WORK=${WORK:-$here/work}
OUT=${OUT:-$here/out}
VOLUME=${DOODAD_VOLUME:-doodad-work}
src=$WORK/src
# A fixed identity and dates make the patched tree, and its commit hashes,
# the same on every machine.
GIT_ID="-c user.name=doodad-build -c user.email=build@localhost"

say() { printf '\n== %s\n' "$*"; }
die() { echo "build.sh: $*" >&2; exit 1; }

# ---- apply ---------------------------------------------------------------
apply() {
    say "upstream $TAG ($BASE) from $UPSTREAM"
    mkdir -p "$WORK"
    if [ ! -d "$src/.git" ]; then
        git clone -q --no-checkout "$UPSTREAM" "$src"
    fi
    if ! git -C "$src" cat-file -e "$BASE^{commit}" 2>/dev/null; then
        git -C "$src" fetch -q "$UPSTREAM" "$BASE" || git -C "$src" fetch -q --tags "$UPSTREAM"
    fi
    git -C "$src" cat-file -e "$BASE^{commit}" 2>/dev/null || die "commit $BASE not found in $UPSTREAM"
    git -C "$src" am --abort >/dev/null 2>&1 || true
    git -C "$src" update-index --no-assume-unchanged os/build.sh 2>/dev/null || true
    git -C "$src" -c advice.detachedHead=false checkout -q -f -B doodad "$BASE"
    git -C "$src" clean -q -fdx -e target
    n=$(ls "$here"/patches/*.patch | wc -l | tr -d ' ')
    say "git am $n patches"
    # shellcheck disable=SC2086
    git -C "$src" $GIT_ID am -q --committer-date-is-author-date "$here"/patches/*.patch \
        || die "a patch did not apply; see 'git -C $src am --show-current-patch'"
    echo "patched tree at $src ($(git -C "$src" rev-parse --short HEAD))"
}

# The binaries upstream's step_debs builds, plus doodad-lock.
PKGS="gh0st gh0st-settings gh0st-term gh0st-update gh0st-store gh0st-camera gh0st-keyring
gh0st-files gh0st-text gh0st-media gh0st-keyboard gh0st-desktop doodad-lock"

# ---- binaries (host cargo, no Docker) ------------------------------------
binaries() {
    command -v cargo >/dev/null || die "no cargo (install rustup; rust-toolchain.toml picks the rest)"
    say "cargo build (aarch64-unknown-linux-musl, linked by rustup's rust-lld)"
    p=""; for x in $PKGS; do p="$p -p $x"; done
    # shellcheck disable=SC2086
    (cd "$src" && cargo build --release --locked --target aarch64-unknown-linux-musl $p)
    mkdir -p "$OUT/bin"
    rel=$src/target/aarch64-unknown-linux-musl/release
    for x in $PKGS; do [ -f "$rel/$x" ] && cp "$rel/$x" "$OUT/bin/"; done
    cp "$src/os/packages/gh0st-panel-modules/root/usr/lib/gh0st/boot/gh0st-splash.bin" "$OUT/bin/doodad-splash.bin"
    cp "$src/LICENSE" "$OUT/bin/LICENSE"
    echo "binaries in $OUT/bin. Swap them into installed debs on the device with shell/repack.sh."
}

# ---- debs (upstream pipeline in Docker) ----------------------------------
debs() {
    command -v docker >/dev/null && docker info >/dev/null 2>&1 || die "Docker isn't running"
    command -v jq >/dev/null || die "upstream's os/build.sh needs jq"
    # Upstream names its volume gh0st-work. Point this tree at its own volume
    # without dirtying it (a dirty tree changes upstream's version stamps).
    sed "s/gh0st-work/$VOLUME/g" "$src/os/build.sh" > "$src/os/build.sh.tmp"
    cat "$src/os/build.sh.tmp" > "$src/os/build.sh" && rm "$src/os/build.sh.tmp"
    git -C "$src" update-index --assume-unchanged os/build.sh

    say "upstream os/build.sh fetch (pinned debs, git sources, crates)"
    "$src/os/build.sh" fetch
    say "upstream os/build.sh debs (cargo, camd, mediad, every package)"
    "$src/os/build.sh" debs

    # The build image upstream's os/build.sh made (same formula).
    lock=$src/os/lock.json
    tag=gh0st-build:$({ cat "$src/os/Dockerfile"; echo "$(jq -r .base_image "$lock") $(jq -r .rust "$lock")"; } \
        | shasum | cut -c1-12)
    suffix=${SUFFIX:-$(date -u +%Y%m%d).$(git -C "$src" rev-parse --short HEAD)}
    new="$BASE_VERSION+doodad.$suffix"
    mkdir -p "$OUT"
    say "doodad-lock and the re-versioned debs ($new) into $OUT"
    docker run --rm -i -e NEW="$new" \
        -v "$VOLUME:/work" -v "$src:/src:ro" -v "$OUT:/out" "$tag" bash -s <<'IN'
set -euo pipefail
export CARGO_HOME=/work/cargo-home CARGO_TARGET_DIR=/work/target
cargo build -q --release --frozen --target aarch64-unknown-linux-musl \
    --manifest-path /src/Cargo.toml -p doodad-lock
cp /work/target/aarch64-unknown-linux-musl/release/doodad-lock /out/
for pkg in gh0st gh0st-term gh0st-media; do
    deb=$(ls /work/repo-ours/${pkg}_*_arm64.deb | head -1)
    w=$(mktemp -d)
    dpkg-deb -R "$deb" "$w/pkg"
    c=$w/pkg/DEBIAN/control
    sed -i "s/^Version: .*/Version: $NEW/" "$c"
    sed -i 's/^Maintainer: .*/Maintainer: doodad contributors <doodad@users.noreply.github.com>/' "$c"
    sed -i 's/Gh0st OS/doodad/g' "$c"
    # The MIT notice travels with the binaries (they are Gh0st's code, patched).
    d=$w/pkg/usr/share/doc/$pkg
    mkdir -p "$d"
    { echo "This package is doodad's build of Gh0st OS (https://github.com/therezor/CardPuterZeroOS)"
      echo "with the doodad patch stack (https://github.com/isofuzz/doodad, shell/patches)."
      echo
      cat /src/LICENSE; } > "$d/copyright"
    (cd "$w/pkg" && find . -path ./DEBIAN -prune -o -type f -print | sed 's|^\./||' | sort \
        | xargs md5sum > DEBIAN/md5sums)
    dpkg-deb --root-owner-group -Zxz -b "$w/pkg" "/out/${pkg}_${NEW}_arm64.deb" >/dev/null
    rm -rf "$w"
    echo "  ${pkg}_${NEW}_arm64.deb"
done
cp /src/os/packages/gh0st-panel-modules/root/usr/lib/gh0st/boot/gh0st-splash.bin /out/doodad-splash.bin
IN
    echo
    echo "install on the device (charger in): sudo apt install ./gh0st_*doodad*.deb ./gh0st-term_*doodad*.deb ./gh0st-media_*doodad*.deb"
    echo "then: sudo apt-mark hold gh0st gh0st-term gh0st-media; systemctl --user restart gh0st.service (locks the screen)"
}

apply
case $mode in
    binaries) binaries ;;
    debs) debs ;;
esac
