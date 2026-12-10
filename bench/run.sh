#!/bin/sh
# Runs a benchmark against the emulator in its own process.
#
#   bench/run.sh throughput|deliver [LATENCY_MS [LIB_DIR]]
#
# LATENCY_MS delays each send (50 is a realistic internet round trip); LIB_DIR defaults to this checkout's lib and can
# name another checkout, for a before/after comparison.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
info=$(mktemp)
ruby "$root/bench/emulator_server.rb" "$info" "${2:-0}" &
server=$!
trap 'kill $server 2>/dev/null; rm -f "$info"' EXIT
for _ in $(seq 100); do [ -s "$info" ] && break; sleep 0.2; done
ruby -I"${3:-$root/lib}" "$root/bench/$1.rb" "$info"
