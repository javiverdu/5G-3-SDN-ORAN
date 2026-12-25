"""Parse the text snapshots written by Scenario A experiment runs.

`flows-*.txt` and `ports-*.txt` are `ovs-ofctl --no-names` dumps with one
`=== sX ===` section per switch. These helpers keep the A8 gate and the A9
analyser on the same parsing rules.
"""

import re


def split_switches(text):
    """Return {'s1': body, 's2': body, ...} for a labelled snapshot file."""
    sections = {}
    current = None
    for line in text.splitlines():
        match = re.match(r'^=== (s\d+) ===\s*$', line)
        if match:
            current = match.group(1)
            sections[current] = []
        elif current is not None:
            sections[current].append(line)
    return {name: '\n'.join(lines) for name, lines in sections.items()}


def parse_flows(text):
    """Return {switch: [flow entries]} from a dump-flows snapshot."""
    result = {}
    for switch, body in split_switches(text).items():
        entries = []
        for raw_line in body.splitlines():
            line = raw_line.strip()
            if 'n_packets=' not in line:
                continue
            counters = re.search(r'n_packets=(\d+),\s*n_bytes=(\d+)', line)
            if not counters:
                continue
            match_part = line.split(' actions=')[0]
            fields = dict(re.findall(
                r'(in_port|dl_src|dl_dst|priority|eth_type|ip_proto|ipv4_src|'
                r'ipv4_dst|nw_src|nw_dst|tcp_src|tcp_dst|udp_src|udp_dst|'
                r'tp_src|tp_dst)=([^,\s]+)', line))
            actions = re.search(r'actions=(.*?)\s*$', line)
            cookie = re.search(r'cookie=(0x[0-9a-fA-F]+)', line)
            in_port = fields.get('in_port', '')
            # OVS prints either OF1.3 OXM names (ip_proto/ipv4_src/udp_dst)
            # or legacy aliases (tcp/udp/icmp flag + nw_src/nw_dst/tp_dst);
            # normalise both representations.
            legacy_proto = None
            if re.search(r'(?:^|[,\s])tcp(?:[,\s]|$)', match_part):
                legacy_proto = '6'
            elif re.search(r'(?:^|[,\s])udp(?:[,\s]|$)', match_part):
                legacy_proto = '17'
            elif re.search(r'(?:^|[,\s])icmp(?:[,\s]|$)', match_part):
                legacy_proto = '1'
            ip_proto = fields.get('ip_proto') or legacy_proto
            ipv4_src = fields.get('ipv4_src') or fields.get('nw_src')
            ipv4_dst = fields.get('ipv4_dst') or fields.get('nw_dst')
            tcp_src = fields.get('tcp_src')
            tcp_dst = fields.get('tcp_dst')
            udp_src = fields.get('udp_src')
            udp_dst = fields.get('udp_dst')
            if ip_proto == '6':
                tcp_src = tcp_src or fields.get('tp_src')
                tcp_dst = tcp_dst or fields.get('tp_dst')
            elif ip_proto == '17':
                udp_src = udp_src or fields.get('tp_src')
                udp_dst = udp_dst or fields.get('tp_dst')
            entries.append({
                'n_packets': int(counters.group(1)),
                'n_bytes': int(counters.group(2)),
                'priority': int(fields['priority']) if 'priority' in fields else None,
                'in_port': int(in_port) if in_port.isdigit() else None,
                'dl_src': fields.get('dl_src'),
                'dl_dst': fields.get('dl_dst'),
                'cookie': cookie.group(1) if cookie else None,
                'eth_type': fields.get('eth_type'),
                'ip_proto': ip_proto,
                'ipv4_src': ipv4_src,
                'ipv4_dst': ipv4_dst,
                'tcp_src': tcp_src,
                'tcp_dst': tcp_dst,
                'udp_src': udp_src,
                'udp_dst': udp_dst,
                'actions': actions.group(1).strip() if actions else '',
                'line': line,
            })
        result[switch] = entries
    return result


def find_unicast_flow(entries, src_mac, dst_mac, in_port, out_port):
    """Return the learned flow matching src/dst MAC, in_port and output port."""
    wanted = 'output:%d' % out_port
    for entry in entries:
        if (entry['in_port'] == in_port
                and entry['dl_src'] == src_mac
                and entry['dl_dst'] == dst_mac
                and entry['actions'] == wanted):
            return entry
    return None


def parse_ports(text):
    """Return {switch: {port: {rx_pkts, rx_bytes, tx_pkts, tx_bytes}}}."""
    result = {}
    for switch, body in split_switches(text).items():
        ports = {}
        matches = list(re.finditer(r'(?m)^\s*port\s+(\d+):', body))
        for index, match in enumerate(matches):
            end = (matches[index + 1].start()
                   if index + 1 < len(matches) else len(body))
            block = body[match.start():end]
            rx = re.search(r'rx pkts=(\d+),\s*bytes=(\d+)', block)
            tx = re.search(r'tx pkts=(\d+),\s*bytes=(\d+)', block)
            if not rx or not tx:
                continue
            ports[int(match.group(1))] = {
                'rx_pkts': int(rx.group(1)),
                'rx_bytes': int(rx.group(2)),
                'tx_pkts': int(tx.group(1)),
                'tx_bytes': int(tx.group(2)),
            }
        result[switch] = ports
    return result
