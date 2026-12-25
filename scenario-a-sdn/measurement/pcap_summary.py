"""Minimal stdlib reader for the classic pcap files captured in A8.

No external dependency: the packet records are decoded just deep enough to
summarise addresses, transport protocol, ports, frame/payload sizes and the
capture time span. It is used by the A8 gate and by the A9 analyser.
"""

import os
import struct
from collections import Counter

MAGICS = {
    b'\xd4\xc3\xb2\xa1': ('<', False),
    b'\xa1\xb2\xc3\xd4': ('>', False),
    b'\x4d\x3c\xb2\xa1': ('<', True),
    b'\xa1\xb2\x3c\x4d': ('>', True),
}

PROTO_NAMES = {1: 'icmp', 6: 'tcp', 17: 'udp'}


def _ip(raw):
    return '.'.join(str(byte) for byte in raw)


def parse_pcap(path, expect=None):
    """Return a summary dict for a classic pcap file.

    `expect` optionally names {'proto', 'src_ip', 'dst_ip', 'dst_port'}; the
    number of packets matching that tuple is returned as `matching_filter`.
    """
    counters = {
        'sizes': Counter(),
        'payload_sizes': Counter(),
        'src_ips': Counter(),
        'dst_ips': Counter(),
        'protocols': Counter(),
        'src_ports': Counter(),
        'dst_ports': Counter(),
    }
    count = 0
    matching = 0
    first_ts = last_ts = None

    with open(path, 'rb') as handle:
        header = handle.read(24)
        if len(header) < 24:
            raise ValueError('truncated pcap header: %s' % path)
        endian, nano = MAGICS.get(header[:4], (None, None))
        if endian is None:
            raise ValueError('unsupported pcap magic %r in %s'
                             % (header[:4], path))
        while True:
            record = handle.read(16)
            if len(record) < 16:
                break
            ts_sec, ts_frac, incl_len, _orig_len = struct.unpack(
                endian + 'IIII', record)
            data = handle.read(incl_len)
            if len(data) < incl_len:
                break
            ts = ts_sec + ts_frac / (1e9 if nano else 1e6)
            first_ts = ts if first_ts is None else min(first_ts, ts)
            last_ts = ts if last_ts is None else max(last_ts, ts)
            count += 1
            counters['sizes'][incl_len] += 1

            proto_name = None
            src_ip = dst_ip = None
            src_port = dst_port = None
            if len(data) >= 14:
                ethertype = struct.unpack('>H', data[12:14])[0]
                if ethertype == 0x0800 and len(data) >= 34:
                    ihl = (data[14] & 0x0F) * 4
                    proto = data[23]
                    src_ip = _ip(data[26:30])
                    dst_ip = _ip(data[30:34])
                    proto_name = PROTO_NAMES.get(proto, 'ip-%d' % proto)
                    counters['src_ips'][src_ip] += 1
                    counters['dst_ips'][dst_ip] += 1
                    counters['protocols'][proto_name] += 1
                    l4 = 14 + ihl
                    if proto in (6, 17) and len(data) >= l4 + 4:
                        src_port, dst_port = struct.unpack('>HH', data[l4:l4 + 4])
                        counters['src_ports'][str(src_port)] += 1
                        counters['dst_ports'][str(dst_port)] += 1
                    if proto == 17 and len(data) >= l4 + 8:
                        counters['payload_sizes'][incl_len - l4 - 8] += 1

            if expect:
                if (proto_name == expect.get('proto')
                        and src_ip == expect.get('src_ip')
                        and dst_ip == expect.get('dst_ip')
                        and dst_port == expect.get('dst_port')):
                    matching += 1

    return {
        'path': os.path.abspath(path),
        'file_size_bytes': os.path.getsize(path),
        'count': count,
        'first_ts': first_ts,
        'last_ts': last_ts,
        'duration_s': round(last_ts - first_ts, 6) if count > 1 else 0.0,
        'sizes': {str(k): v for k, v in sorted(counters['sizes'].items())},
        'payload_sizes': {str(k): v for k, v in sorted(counters['payload_sizes'].items())},
        'src_ips': dict(counters['src_ips']),
        'dst_ips': dict(counters['dst_ips']),
        'protocols': dict(counters['protocols']),
        'src_ports': dict(counters['src_ports']),
        'dst_ports': dict(counters['dst_ports']),
        'matching_filter': matching,
    }
