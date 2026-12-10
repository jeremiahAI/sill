#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/StreamProtocol/StreamMessage.swift Sources/StreamProtocol/Input.swift Sources/StreamProtocol/QUIC*.swift "$here/main.swift" -o "$out/check"
"$out/check"
