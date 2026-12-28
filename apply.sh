#!/bin/bash
# Puts the Galaxy S9 fingerprint code into a checkout of Scion-Project/scion-kernel.
#   ./apply.sh /path/to/scion-kernel     (run xnu/apply.sh in there first, so that its kernel tree exists)
# It checks that every patch fits before it changes anything.
set -e
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
S=$(cd "${1:?usage: ./apply.sh /path/to/scion-kernel}" && pwd)
X=${XNU_SRC:-$S/xnu-src/xnu-8796.121.2}
[ -f "$S/drivers/soc/exynos/hakios.exynos_tee.c" ] || { echo "apply.sh: $S is not a scion-kernel checkout" >&2; exit 1; }
[ -f "$X/iokit/Kernel/MiniAppleKeyStore.cpp" ] || { echo "apply.sh: no kernel tree in $X: run xnu/apply.sh in $S first" >&2; exit 1; }
[ ! -e "$S/drivers/soc/exynos/hakios.fptest.h" ] || { echo "apply.sh: it is already in $S" >&2; exit 1; }
for p in "$HERE"/patches/0*.patch; do (cd "$S" && patch -p1 -F0 -s --dry-run) < "$p" || { echo "apply.sh: ${p##*/} does not fit this version of scion-kernel; nothing was changed" >&2; exit 1; }; done
(cd "$X" && patch -p1 -F0 -s --dry-run) < "$HERE/patches/xnu-finger-unlock.patch" || { echo "apply.sh: xnu-finger-unlock.patch does not fit; nothing was changed" >&2; exit 1; }
for p in "$HERE"/patches/0*.patch; do (cd "$S" && patch -p1 -F0 -s) < "$p"; done
(cd "$X" && patch -p1 -F0 -s) < "$HERE/patches/xnu-finger-unlock.patch"
cp -R "$HERE/files/." "$S/"
chmod +x "$S/tools/exynos-tee-bio-test.sh"
echo "apply.sh: done. Now set CONFIG_HAKIOS_EXYNOS_TEE=y and build (README.md, step 3)."
