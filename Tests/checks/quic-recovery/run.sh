#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/QUICRate.swift Sources/SillHost/QUICRecovery.swift "$here/main.swift" -o "$out/check"
"$out/check"
