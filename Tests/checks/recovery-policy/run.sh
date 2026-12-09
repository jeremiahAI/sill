#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O -package-name sill Sources/SillHost/EncoderMode.swift Sources/SillHost/RecoveryPolicy.swift "$here/main.swift" -o "$out/check"
if otool -L "$out/check" | grep -q VideoToolbox; then echo 'REFUSED: links VideoToolbox'; exit 1; fi
"$out/check"
