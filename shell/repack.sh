#!/bin/sh
# The fast path: swap rebuilt binaries into an existing gh0st-family deb, on
# the device. Works for gh0st, gh0st-term and gh0st-media. Does not install.
# Use it with `shell/build.sh binaries` when Docker isn't an option.
#
#   sh repack.sh BASE.deb BINDIR [SUFFIX]
#   e.g. sh repack.sh /var/cache/apt/archives/gh0st_0.7.1+*.deb ~/doodad-bin
#   ->   gh0st_0.7.3+doodad.<SUFFIX>_arm64.deb in the current directory
#
# A file in the package's /usr/bin or /usr/libexec is swapped when BINDIR has
# one by the same name. gh0st-helper is a hard link to gh0st (pkexec refuses
# a symlink), so it follows gh0st. Symlinks (gh0st-shell, xdg-open) stay.
# BASE should be the same upstream version the patches are based on (v0.7.1),
# so the files the binaries don't cover (units, polkit rules, .desktop files)
# match what the binaries expect.
set -eu
base=$1 bins=$2 suffix=${3:-$(date -u +%Y%m%d)}
work=$(mktemp -d "$HOME/.repack.XXXXXX")
trap 'rm -rf "$work"' EXIT
dpkg-deb -R "$base" "$work/pkg"
swapped=""
for f in "$work"/pkg/usr/bin/* "$work"/pkg/usr/libexec/*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    name=$(basename "$f")
    [ "$name" = gh0st-helper ] && continue
    if [ -f "$bins/$name" ]; then
        install -m 755 "$bins/$name" "$f"
        swapped="$swapped $name"
    fi
done
if [ -e "$work/pkg/usr/libexec/gh0st-helper" ] && [ -f "$work/pkg/usr/bin/gh0st" ]; then
    rm -f "$work/pkg/usr/libexec/gh0st-helper"
    ln "$work/pkg/usr/bin/gh0st" "$work/pkg/usr/libexec/gh0st-helper"
fi
[ -n "$swapped" ] || { echo "nothing to swap in $base" >&2; exit 1; }
pkg=$(sed -n 's/^Package: //p' "$work/pkg/DEBIAN/control")
# Gh0st's MIT notice travels with the binaries (build.sh binaries puts LICENSE in BINDIR).
if [ -f "$bins/LICENSE" ]; then
    mkdir -p "$work/pkg/usr/share/doc/$pkg"
    { echo "doodad's build of Gh0st OS (https://github.com/therezor/CardPuterZeroOS) with the"
      echo "doodad patch stack (https://github.com/isofuzz/doodad, shell/patches)."; echo
      cat "$bins/LICENSE"; } > "$work/pkg/usr/share/doc/$pkg/copyright"
fi
new="${DOODAD_BASE_VERSION:-0.7.3}+doodad.$suffix"
sed -i "s/^Version: .*/Version: $new/" "$work/pkg/DEBIAN/control"
sed -i 's/^Maintainer: .*/Maintainer: doodad contributors <doodad@users.noreply.github.com>/' "$work/pkg/DEBIAN/control"
# What Updates shows for it: our name, not upstream's.
sed -i 's/Gh0st OS/doodad/g' "$work/pkg/DEBIAN/control"
if [ -f "$work/pkg/DEBIAN/md5sums" ]; then
    (cd "$work/pkg" && find . -path ./DEBIAN -prune -o -type f -print | sed 's|^\./||' | sort | xargs md5sum > DEBIAN/md5sums)
fi
out="${pkg}_${new}_arm64.deb"
dpkg-deb --root-owner-group -b "$work/pkg" "$out" >/dev/null
echo "$out:$swapped"
