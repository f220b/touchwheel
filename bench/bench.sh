#!/bin/bash
# Measures the release build: cold start, idle CPU, RSS, and 3 fixed conversion jobs (median of RUNS).
# Wheel latency needs a human drag: run `bench/bench.sh latency` and follow the prompt.
# Usage: bench/bench.sh [latency]      env: RUNS (default 5), FIXTURES (default $TMPDIR/touchwheel-bench)
set -euo pipefail
cd "$(dirname "$0")/.."
RUNS=${RUNS:-5}
FIX=${FIXTURES:-${TMPDIR:-/tmp}/touchwheel-bench}
BIN=.build/bench

scripts/build-app.sh >/dev/null
REL="$(swift build -c release --show-bin-path)"
swiftc -O -I "$REL" -Xcc -fmodule-map-file=.build/out/Intermediates.noindex/GeneratedModuleMaps/CWebP.modulemap \
  bench/bench.swift "$REL/TouchWheelCore.o" "$REL/TouchWheelKit.o" "$REL/CWebP.o" -o "$BIN"

if [ "${1:-}" = latency ]; then
  open -n build/TouchWheel.app; sleep 2
  PID=$(pgrep -nf build/TouchWheel.app/Contents/MacOS/TouchWheel)
  "$BIN" latency "$PID" "${SAMPLES:-10}"; kill "$PID"; exit
fi

[ -f "$FIX/clip1080p60s.mov" ] || { echo "making fixtures in $FIX…"; "$BIN" fixtures "$FIX"; }
echo "machine: $(sysctl -n machdep.cpu.brand_string), $(($(sysctl -n hw.memsize) / 1073741824)) GB, macOS $(sw_vers -productVersion)"
echo "binary: $(stat -f %z build/TouchWheel.app/Contents/MacOS/TouchWheel) bytes"
"$BIN" launch "$PWD/build/TouchWheel.app" "$RUNS"
"$BIN" convert "$FIX/photo20mp.heic" jpg "$RUNS"
"$BIN" convert "$FIX/clip1080p60s.mov" mp4 "$RUNS"
"$BIN" convert "$FIX/doc30p.pdf" png "$RUNS"
