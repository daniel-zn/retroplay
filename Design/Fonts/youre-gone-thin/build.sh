#!/bin/bash
# Rebuilds You're Gone Thin (upright and italic) from source/ into the app's copies in
# AppHost/Supporting. Afterwards `git status AppHost/Supporting` shows whether the bytes changed.
# PY names a Python with fontTools and skia-pathops.
set -euo pipefail
cd "$(dirname "$0")"
PY="${PY:-python3}"
app=../../../AppHost/Supporting
for style in Regular Italic; do
  "$PY" -I build.py --style "$style" --out "$app/YoureGoneThin-$style.otf"
done
