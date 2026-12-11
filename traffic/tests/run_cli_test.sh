#!/usr/bin/env bash
# Builds the test town's network and runs SUMO on it for 2 simulated minutes (traffic_cli, no Godot): fails if the
# network cannot be built, no car runs, or an agent leaves the circle. Run after traffic/build.sh.
#   traffic/tests/run_cli_test.sh [template_release|template_debug]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/../../godot_digital_twin/addons/twin_traffic/lib"
TARGET="${1:-template_release}"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) CLI="$LIB/traffic_cli.windows.$TARGET.x86_64.exe" ;;
  *) CLI="$LIB/traffic_cli.linux.$TARGET.x86_64" ;;
esac
CACHE="$(mktemp -d)"
trap 'rm -rf "$CACHE"' EXIT
"$CLI" --tileset "$HERE/fixture/tileset.json" --lat 40 --lon -3 --radius 500 --cache "$CACHE" --run 120 --time-scale 20
# the second build of the same area comes from the cache
"$CLI" --tileset "$HERE/fixture/tileset.json" --lat 40 --lon -3 --radius 500 --cache "$CACHE" | tee "$CACHE/second.log"
grep -q "(cached)" "$CACHE/second.log"
