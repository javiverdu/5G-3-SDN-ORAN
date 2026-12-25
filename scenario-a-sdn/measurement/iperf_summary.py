"""Extract the A7 receiver/sender metrics from an iperf3 JSON result.

Shared by the experiment driver (which stores the extracted values in
result.json) and the A7 gate checker (which re-validates the run records).
One parser for both sides keeps the units and field names consistent.
"""


def _r(value, digits=3):
    return round(float(value), digits) if value is not None else None


def summarize(data, proto):
    """Return a flat dict of the metrics A7 reports for one iperf3 run.

    TCP: throughput from sum_sent / sum_received, retransmits from sum_sent.
    UDP: offered rate from sum_sent; delivered rate, jitter and loss from
    sum_received (the receiver-side summary the brief asks us to report).
    Note that end.sum mirrors sum_sent in iperf3 3.22, so it is NOT the
    receiver throughput.
    """
    proto = proto.lower()
    end = data['end']

    if proto == 'udp':
        sent = end.get('sum_sent', {})
        recv = end.get('sum_received', end.get('sum', {}))
        return {
            'protocol': 'udp',
            'offered_mbit': _r(sent.get('bits_per_second', 0) / 1e6),
            'received_mbit': _r(recv.get('bits_per_second', 0) / 1e6),
            'jitter_ms': _r(recv.get('jitter_ms'), 4),
            'packets': recv.get('packets'),
            'lost_packets': recv.get('lost_packets'),
            'lost_percent': _r(recv.get('lost_percent'), 4),
            'retransmits': None,
            'duration_s': _r(recv.get('seconds'), 3),
        }

    sent = end.get('sum_sent', {})
    recv = end.get('sum_received', {})
    return {
        'protocol': 'tcp',
        'offered_mbit': _r(sent.get('bits_per_second', 0) / 1e6),
        'received_mbit': _r(recv.get('bits_per_second', 0) / 1e6),
        'jitter_ms': None,
        'packets': None,
        'lost_packets': None,
        'lost_percent': None,
        'retransmits': sent.get('retransmits'),
        'duration_s': _r(recv.get('seconds'), 3),
    }


def target_settings(data):
    """Return the iperf3 test_start block (protocol, blksize, duration)."""
    return data.get('start', {}).get('test_start', {})
