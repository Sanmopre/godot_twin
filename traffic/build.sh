#!/usr/bin/env bash
# Builds the optional traffic module of godot_twin (see README.md in this folder): SUMO into third_party/sumo (once),
# then the TwinTraffic extension (template_debug and template_release) and traffic_cli into
# ../godot_digital_twin/addons/twin_traffic/lib, with SUMO's runtime next to them.
#
#   traffic/build.sh [scons arguments]
#
# Needs Python 3, git, a C++20 compiler (MSVC 2022 / GCC 12) and, on Linux, cmake, ninja and libxerces-c-dev (SUMO is
# built from source there). Uses godot_twin's .venv (the core build's) for SCons, or makes it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TWIN="$(dirname "$HERE")"
JOBS="$(nproc 2>/dev/null || echo 4)"
"$HERE/tools/fetch_sumo.sh"
if [ ! -d "$TWIN/.venv" ]; then
  python3 -m venv "$TWIN/.venv" 2>/dev/null || python -m venv "$TWIN/.venv"
fi
if [ -d "$TWIN/.venv/Scripts" ]; then PY="$TWIN/.venv/Scripts/python"; else PY="$TWIN/.venv/bin/python"; fi
"$PY" -c "import SCons" 2>/dev/null || "$PY" -m pip install --quiet scons
cd "$HERE"
for target in template_debug template_release; do
  "$PY" -m SCons -j"$JOBS" arch=x86_64 target="$target" "$@"
done
ls -la "$TWIN/godot_digital_twin/addons/twin_traffic/lib"
