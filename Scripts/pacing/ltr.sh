#!/bin/bash
# Fake-token recovery vs normal control, no encoder. Requires loopback sockets; a person runs
# this after Scripts/pacing/build.sh. The fake cannot establish HEVC reference correctness.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../.."
for mode in normal low-latency; do
    python3 "$here/run.py" "ltr-$mode" new 32 --encoder "$mode" --plain --gop 1000 --kf 1500000 --delta 8000 --icons 0 --thumbs 0 -- \
        --rate-mbps 20 --delay-ms 0 --queue-bytes 16384 --rate-at 8:0.5,12:20,20:0.5,24:20 -- --plain
done
python3 "$here/ltr-check.py"
