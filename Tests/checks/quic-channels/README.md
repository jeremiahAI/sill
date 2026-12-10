# `quic-channels`

**Checks:** current generation 2 and the unchanged generation-1 channel bytes; the routing table for every existing
message kind in both directions, every unknown byte defaulting to control, and kind 43's
format/packets/unknown-type split. A channel byte followed by an unchanged 14-byte-header message.
Automatically discovered by list.sh and run-all.sh.

**Compiles:** Sources/StreamProtocol/QUICChannels.swift and StreamMessage.swift with main.swift;
Foundation only, no sockets, encoder or device.

Also checks independent bulk byte/message bounds (including integer extremes) and fail-closed path endpoint equality (missing, same, changed).
