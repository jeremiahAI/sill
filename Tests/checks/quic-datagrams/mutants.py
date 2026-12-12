#!/usr/bin/env python3
"""Compile real single-site mutants in an isolated module; stale/compile failures fail the run.
The check executable is compiled once against that module with no cross-module optimization.
Each mutant replaces only its dylib, keeping the same public/internal ABI and full check.
"""
import os
from pathlib import Path
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
out = root / '.build/checks/quic-datagrams/mutants'
out.mkdir(parents=True, exist_ok=True)
sources = ['StreamMessage.swift', 'Input.swift', 'QUICChannels.swift', 'QUICDatagrams.swift',
           'QUICReedSolomon.swift', 'QUICInput.swift']
original = {name: (root / 'Sources/StreamProtocol' / name).read_text() for name in sources}
mutants = [
    ('frame numbers include drops', 'QUICDatagrams.swift', 'frame += 1', 'frame += 2'),
    ('restart frame counter', 'QUICDatagrams.swift', 'epoch += 1; frame = 0', 'epoch += 1; frame = 1'),
    ('generation', 'QUICChannels.swift', 'current = 2', 'current = 1'),
    ('negotiation minimum', 'QUICChannels.swift', 'min(max(1, device ?? 1), current)', 'max(max(1, device ?? 1), current)'),
    ('polynomial', 'QUICReedSolomon.swift', 'x ^= 0x11D', 'x ^= 0x11B'),
    ('Cauchy columns', 'QUICReedSolomon.swift', 'data ^ (k + parity)', '(data + 1) ^ (k + parity + 1)'),
    ('parity zero padding', 'QUICReedSolomon.swift', 'for i in source.indices', 'for i in source.indices.dropLast()'),
    ('decode elimination', 'QUICReedSolomon.swift', 'add(rhs[col], times: c, to: &rhs[row])', 'add(rhs[col], times: 0, to: &rhs[row])'),
    ('missing packet placement', 'QUICReedSolomon.swift', 'result[i] = rhs[row]', 'result[i] = rhs[0]'),
    ('key threshold', 'QUICDatagrams.swift', 'loss > 5 ? 30 : 20', 'loss >= 5 ? 30 : 20'),
    ('delta threshold', 'QUICDatagrams.swift', 'loss >= deltaParityFloor', 'loss > deltaParityFloor'),
    ('residual target', 'QUICDatagrams.swift', 'residualLoss = 0.01', 'residualLoss = 0.02'),
    ('recovery tighter', 'QUICDatagrams.swift', 'keyframe || recovery ?', 'keyframe ?'),
    ('half-block cap', 'QUICDatagrams.swift', 'max(1, k / 2)', 'max(1, k)'),
    ('binomial term', 'QUICDatagrams.swift', '(m - Double(i)) / Double(i + 1)', '(m - Double(i)) / Double(i + 2)'),
    ('round parity up', 'QUICDatagrams.swift', '+ 99) / 100', '+ 0) / 100'),
    ('default reference', 'QUICDatagrams.swift', 'd.appendBigEndian(ref)', 'd.appendBigEndian(UInt32(0))'),
    ('tail length', 'QUICDatagrams.swift', '(unit.count - 1) % p + 1', 'unit.count % p'),
    ('frame field endianness', 'QUICDatagrams.swift', 'd.appendBigEndian(frame)', 'd.appendBigEndian(frame.littleEndian.byteSwapped)'),
    ('data before parity', 'QUICDatagrams.swift', 'return packets\n', 'return packets.reversed()\n'),
    ('short block R', 'QUICDatagrams.swift', 'k: UInt16(k), r: UInt8(r)', 'k: UInt16(k), r: UInt8(min(r, k))'),
    ('reject reserved flags', 'QUICDatagrams.swift', 'h.flags & ~UInt8(7) == 0', 'h.flags & ~UInt8(15) == 0'),
    ('recovery never with keyframe', 'QUICDatagrams.swift', 'h.flags & 3 != 3', 'true'),
    ('recovery flag set', 'QUICDatagrams.swift', '(recovery && !keyframe ? 2 : 0)', '0'),
    ('reject block mismatch', 'QUICDatagrams.swift', 'Int(h.block) == Int(h.index) / 100', 'true'),
    ('reject short payload', 'QUICDatagrams.swift', 'd.count - size == (h.index == h.k - 1', 'd.count - size <= (h.index == h.k - 1'),
    ('exact copy length', 'QUICInput.swift', 'offset == d.count', 'offset <= d.count'),
    ('oldest copy sequence', 'QUICInput.swift', 'seq - UInt32(count - 1) + UInt32(i)', 'seq'),
    ('move must be move', 'QUICInput.swift', 'case .pointer(.move, _, _) = event', 'case .pointer(_, _, _) = event'),
    ('dedup held', 'QUICInput.swift', ' || held[seq] != nil', ''),
    ('hold bound', 'QUICInput.swift', 'held.count < 256', 'held.count < 255'),
    ('click before move', 'QUICInput.swift', 'UInt64(after) < next', 'UInt64(after) <= next'),
    ('newest move only', 'QUICInput.swift', 'moveSeq > lastMove', 'moveSeq >= lastMove'),
    ('copyFirst means before stream', 'QUICInput.swift', 'arrivals[number]?.stream == nil', 'arrivals[number]?.copy != nil'),
    ('duplicate counter', 'QUICInput.swift', 'if UInt64(seq) < next || held[seq] != nil {\n            counters.dupDropped += 1', 'if UInt64(seq) < next || held[seq] != nil {\n            counters.dupDropped += 0'),
    ('arrival gap magnitude', 'QUICInput.swift', 'abs(stream - copy) * 1000', 'abs(stream - copy) * 500'),
]

def compile_module():
    return subprocess.run(['swiftc', '-O', '-enable-testing', '-emit-library', '-emit-module',
        '-module-name', 'QUICCheck', *[str(out / n) for n in sources],
        '-emit-module-path', str(out / 'QUICCheck.swiftmodule'), '-o', str(out / 'libQUICCheck.dylib')],
        capture_output=True, text=True)

for name, text in original.items():
    (out / name).write_text(text)
r = compile_module()
if r.returncode:
    sys.exit(r.stderr)
(out / 'main.swift').write_text('@testable import QUICCheck\n' + (root / 'Tests/checks/quic-datagrams/main.swift').read_text())
r = subprocess.run(['swiftc', '-O', '-I', str(out), '-L', str(out), '-lQUICCheck', str(out / 'main.swift'),
                    '-o', str(out / 'check')], capture_output=True, text=True)
if r.returncode:
    sys.exit(r.stderr)
r = subprocess.run([str(out / 'check')], capture_output=True, text=True)
if r.returncode:
    sys.exit('baseline failed: ' + r.stdout + r.stderr)
print('Baseline: ' + r.stdout.strip(), flush=True)
caught = 0
for label, name, before, after in mutants:
    if original[name].count(before) != 1:
        print('NOT APPLIED: ' + label, flush=True)
        continue
    (out / name).write_text(original[name].replace(before, after))
    r = compile_module()
    if r.returncode:
        print('DOES NOT COMPILE: ' + label + '\n' + r.stderr, flush=True)
    else:
        r = subprocess.run([str(out / 'check')], capture_output=True, text=True, timeout=90)
        if r.returncode:
            caught += 1
            print('caught: ' + label, flush=True)
        else:
            print('NOT CAUGHT: ' + label, flush=True)
    (out / name).write_text(original[name])
print(f'{caught} of {len(mutants)} mutants caught')
sys.exit(0 if caught == len(mutants) else 1)
