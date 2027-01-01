#!/usr/bin/env bash
# Runs the loader's tests (test_project/tests) and fails if one of them fails or prints a script error. The extension
# must be built (see README, "Build") and Godot 4.8 at GODOT (default: godot).
#   tools/run_tests.sh                  every test
#   tools/run_tests.sh test_lod_fade    only these
# Tests that draw (pictures, lights, shadows) need a display and a graphics driver: on a machine without one they
# run under xvfb-run with a software Vulkan driver (Mesa's lavapipe), if xvfb-run is there.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GODOT="${GODOT:-godot}"
PROJECT="$ROOT/test_project"
# name : how it runs (headless, or window: with a display) : arguments after --
TESTS=(
  "smoke_local_tileset:headless:"
  "test_globe_maths:headless:"
  "test_multiview:headless:"
  "test_shadow_shapes:headless:"
  "test_slivers:headless:"
  "test_lod_fade:headless:"
  "test_packed_pieces:headless:"
  "test_tile_buildings:headless:"
  "test_tileset_changes:headless:"
  "test_shadow_stand_in:headless:"
  "test_motion:headless:"
  "test_tree_views:headless:"
  "test_geo_camera_zoom:headless:"
  "test_web_tileset:headless:"
  "test_light_groups:window:"
  "test_surface_shader:window:0/4"
)
python3 "$PROJECT/link_addon.py" > /dev/null 2>&1 || python "$PROJECT/link_addon.py" > /dev/null
"$GODOT" --headless --path "$PROJECT" --import > /dev/null 2>&1 || true
WINDOW=()
if [ -z "${DISPLAY:-}" ] && [ "$(uname -s)" = Linux ]; then
  command -v xvfb-run > /dev/null && WINDOW=(xvfb-run -a)
fi
failed=()
ran=0
for entry in "${TESTS[@]}"; do
  IFS=: read -r name mode args <<< "$entry"
  if [ $# -gt 0 ] && [[ ! " $* " == *" $name "* ]]; then continue; fi
  LOG="$(mktemp)"
  echo "::group::$name"
  if [ "$mode" = headless ]; then
    timeout 900 "$GODOT" --headless --path "$PROJECT" --script "res://tests/$name.gd" ${args:+-- $args} > "$LOG" 2>&1
  else
    timeout 1800 "${WINDOW[@]}" "$GODOT" --path "$PROJECT" --audio-driver Dummy --resolution 480x480 \
      --script "res://tests/$name.gd" ${args:+-- $args} > "$LOG" 2>&1
  fi
  code=$?
  cat "$LOG"
  echo "exit code: $code"
  echo "::endgroup::"
  ran=$((ran + 1))
  if [ "$code" != 0 ] || grep -q "SCRIPT ERROR" "$LOG"; then
    echo "::error::$name failed (exit code $code)"
    failed+=("$name")
  fi
done
if [ ${#failed[@]} -gt 0 ]; then
  echo "failed: ${failed[*]}"
  exit 1
fi
echo "all $ran tests passed"
