#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/StreamProtocol/StreamMessage.swift Sources/StreamProtocol/QUICChannels.swift "$here/main.swift" -o "$out/check"
"$out/check"
