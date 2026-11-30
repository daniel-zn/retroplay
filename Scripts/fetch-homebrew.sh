#!/bin/bash
# The free homebrew games the app tests and the App Store screenshots use, fetched into DEST
# (default: the homebrew folder of RETROPLAY_TEST_GAMES, ~/.local/share/retroplay/test-games/homebrew).
#   fetch-homebrew.sh [DEST]
# Each one is freely licensed and published by its authors; it's pinned by commit or release and
# by SHA-256, and never kept in git (CONTRIBUTING.md). A file already there with the right hash is
# kept, and a file that isn't one of them (a game since replaced or renamed) is removed. Exit 1
# when any is missing afterwards. Sources and licences: docs/app-store/homebrew.md.
set -u
cd "$(dirname "$0")/.."
DEST=${1:-${RETROPLAY_TEST_GAMES:-${XDG_DATA_HOME:-$HOME/.local/share}/retroplay/test-games}/homebrew}
mkdir -p "$DEST" || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

failed=0
names=()
# name, URL, SHA-256, file inside the zip (when the URL is a zip); tab separated.
while IFS=$'\t' read -r name url sha member; do
  case $name in '' | '#'*) continue ;; esac
  names+=("$name")
  out=$DEST/$name
  [ -f "$out" ] && [ "$(shasum -a 256 "$out" | cut -d' ' -f1)" = "$sha" ] && continue
  dl=$tmp/dl
  if ! curl -fsSL --retry 2 --max-time 300 -o "$dl" "$url"; then
    echo "fetch-homebrew: $name: download failed ($url)"; failed=1; continue
  fi
  if [ -n "$member" ]; then
    unzip -p "$dl" "$member" > "$tmp/member" 2>/dev/null && mv "$tmp/member" "$dl" ||
      { echo "fetch-homebrew: $name: $member isn't in the zip"; failed=1; continue; }
  fi
  got=$(shasum -a 256 "$dl" | cut -d' ' -f1)
  [ "$got" = "$sha" ] || { echo "fetch-homebrew: $name: SHA-256 $got, expected $sha"; failed=1; continue; }
  mv "$dl" "$out" && echo "fetch-homebrew: $name fetched"
done <<'EOF'
# Breakout, the PVSnesLib example (alekmaul, after Ulrich Hecht's SNES SDK one); MIT; PVSnesLib 4.6.0 release
breakout.sfc	https://github.com/alekmaul/pvsneslib/releases/download/4.6.0/pvsneslib_460_64b_darwin_release.zip	6ddad5301fafdc861ed98774a085113c0031884a7838745d444fd7c583586ff8	pvsneslib/snes-examples/bin/breakout.sfc
# The SGDK "cube 3D" sample (Stephane Dallongeville); MIT
sgdk-cube.bin	https://raw.githubusercontent.com/Stephane-D/SGDK/9f4df87e49539708adc2d399cedd9c289c7a7a27/sample/bitmap/cube-3D/out/release/rom.bin	6f87e1d0d6b4826c6f553296d62d35b8a3db6c4a83fd870c86365ba4ec3c4527
# KleleAtoms MD 1.2.1 (Nightwolf-47); MIT
kleleatoms.bin	https://github.com/Nightwolf-47/KleleAtoms-MD/releases/download/v1.2.1/kleleatoms-md-121.bin	d0660df5af9d39696272b0c6774f25f296ee38e86eacf8b52645eab3ea8b003a
# The nesdoug tutorial's full game (Doug Fraker); MIT
full_game.nes	https://raw.githubusercontent.com/nesdoug/26_Full_Game/6a2cd49545b4c5f75ca9f2fa4e890741784eced6/BUILD/full_game.nes	5aaa80f136c6fb38c3716913bc456d9813c3d965068d7cf8cd55e065ffeee504
# The Hat Chooses the Wizard (Corwin and Gwilym Kuiper), the agb example game; MPL-2.0; from the gbadev games database
The Hat Chooses the Wizard.gba	https://raw.githubusercontent.com/gbadev-org/games/c35cb226d2fc3c900e5f65d538fb76b8fc21ea13/entries/the-hat-chooses-the-wizard/the-hat-chooses-the-wizard.gba	77d180e4d4668256e7af39403d107ff522bdaa0ede27a206772ac05d5b36a066
EOF
for f in "$DEST"/*; do
  [ -f "$f" ] || continue
  keep=0
  for n in "${names[@]}"; do [ "$(basename "$f")" = "$n" ] && keep=1; done
  [ $keep = 1 ] || { rm -f "$f" && echo "fetch-homebrew: $(basename "$f") removed (not in the set)"; }
done
exit $failed
