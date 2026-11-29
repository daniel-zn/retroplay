#!/bin/bash
# The App Store screenshots (AppStoreScreenshotsUITests) on the turn's Simulator (MERCURIUS_SIM, the
# sim-retroplay turn's lease; mercurius-agent docs/RESOURCES.md "The shared Simulators"): an iPhone 17
# Pro Max, `mercurius-agent turn run sim-retroplay --device "iPhone 17 Pro Max" -- Scripts/app-store-screenshots.sh`,
# copied to OUT (default build/app-store-screenshots) as <name>.png at 1320 x 2868 (6.9" iPhone).
#   app-store-screenshots.sh [OUT]
# Only free homebrew games may appear: app-tests.sh appstore installs the app anew and fills its
# library with the homebrew games of Scripts/fetch-homebrew.sh only (docs/app-store/homebrew.md).
# It builds and tests in one go (Scripts/app-tests.sh).
set -u
cd "$(dirname "$0")/.."
OUT=${1:-build/app-store-screenshots}
[ -n "${MERCURIUS_SIM:-}" ] || { echo 'app-store-screenshots: no leased Simulator (MERCURIUS_SIM): run inside turn run sim-retroplay --device "iPhone 17 Pro Max"'; exit 1; }

INTEGRATE_LOG_DIR=build Scripts/app-tests.sh appstore
r=$?
R=build/app-tests-appstore.xcresult
rm -rf "$OUT" build/appstore-attachments
mkdir -p "$OUT"
if [ -d "$R" ] && xcrun xcresulttool export attachments --path "$R" --output-path build/appstore-attachments >/dev/null; then
  python3 - build/appstore-attachments "$OUT" <<'PY'
import json, pathlib, shutil, sys
src, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
for test in json.load(open(src / "manifest.json")):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", "")
        if name.startswith("appstore-"):
            stem = name[len("appstore-"):].split("_")[0].removesuffix(".png")   # drops "_0_<UUID>.png"
            shutil.copy(src / a["exportedFileName"], out / f"{stem}.png")
PY
fi
rm -rf build/appstore-attachments
ls -l "$OUT"
echo "app-store-screenshots: exit $r"
exit $r
