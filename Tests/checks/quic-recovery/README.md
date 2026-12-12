# quic-recovery

Generation 3's host recovery rules (step3-contract.md §5), `QUICRecovery`: the ack choice across an
audience (gen-3 decoded sets, TCP clients handed a frame whole, a gen-2 client blocking every ack), a
nack as a loss event once per frame, the retry after rtt + 2 frame intervals since the last recovery
frame, the ack timeout (2 intervals + 1.5 rtt with the decoded frame stuck), frames the host skipped,
`rec.nackToSendMs`'s clock and a new epoch forgetting it all.
