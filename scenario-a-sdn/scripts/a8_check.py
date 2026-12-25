#!/usr/bin/python3
"""A8 gate — packet capture, OpenFlow measurement, cross-layer observability.

Validates one --observe UDP experiment directory produced by
measurement/run_experiment.py:

  * stable MAC state (h1/h4 MACs identical before and after);
  * before/after flow and port snapshots exist with a coherent timeline;
  * the learned h1->h4 rule is present on s1/s2/s3 before and after traffic and
    its packet/byte deltas are identical on the three switches
    (s1 1->3, s2 1->2, s3 3->2);
  * inter-switch port counters agree: s1 p3 TX vs s2 p1 RX, s2 p2 TX vs s3 p3
    RX;
  * the pcap on h1 is bounded at the configured limit, contains only the UDP
    flow, uses the configured payload size and falls inside the traffic window;
  * the aggregate flow counter is compared with the protocol-specific UDP
    packet count (the learning rule also counts iperf3's TCP control frames).

Exit code 0 only if every check passes.
"""

import json
import os
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'measurement'))

from snapshot_parse import parse_flows, find_unicast_flow, parse_ports  # noqa: E402
from pcap_summary import parse_pcap                                    # noqa: E402

PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))
LINKS = (('s1', 3, 's2', 1), ('s2', 2, 's3', 3))
FAILS = 0


def ok(msg):
    print('[ok]   %s' % msg)


def fail(msg):
    global FAILS
    FAILS += 1
    print('[FAIL] %s' % msg)


def check(cond, msg, detail=''):
    if cond:
        ok(msg)
    else:
        fail(msg + ((' -> ' + detail) if detail else ''))


def iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(
        timespec='milliseconds')


def read_snapshot(run_dir, obs, label):
    return open(os.path.join(run_dir, obs[label]['file'])).read()


def port_delta(before, after, switch, port):
    if switch not in before or switch not in after:
        return None
    if port not in before[switch] or port not in after[switch]:
        return None
    lo = before[switch][port]
    hi = after[switch][port]
    return {key: hi[key] - lo[key]
            for key in ('rx_pkts', 'rx_bytes', 'tx_pkts', 'tx_bytes')}


def main():
    if len(sys.argv) != 2:
        print('[a8] usage: a8_check.py MANIFEST')
        return 2
    with open(sys.argv[1]) as handle:
        dirs = [line.strip() for line in handle if line.strip()]
    check(len(dirs) == 1, 'manifest holds exactly one observability run',
          '%d found' % len(dirs))
    if not dirs:
        print('\n### verdict\nA8 FAIL (no run)')
        return 1
    run_dir = dirs[0]
    with open(os.path.join(run_dir, 'result.json')) as handle:
        result = json.load(handle)
    obs = result.get('observability')
    check(isinstance(obs, dict), 'observability block present in result.json')
    if not isinstance(obs, dict):
        print('\n### verdict\nA8 FAIL (no observability block)')
        return 1

    print('### record files')
    for label in ('flows_before', 'ports_before', 'flows_after', 'ports_after'):
        path = os.path.join(run_dir, obs.get(label, {}).get('file', ''))
        check(os.path.isfile(path) and os.path.getsize(path) > 0,
              '%s snapshot present' % label, path)
    capture = obs.get('capture') or {}
    pcap_file = capture.get('pcap_file', 'capture.pcap')
    pcap_path = os.path.join(run_dir, pcap_file)
    check(os.path.isfile(pcap_path), 'bounded pcap present', pcap_path)
    for name in ('iperf3-client.json', 'iperf3-server.txt', 'summary.txt'):
        path = os.path.join(run_dir, name)
        check(os.path.isfile(path) and os.path.getsize(path) > 0,
              '%s present' % name, path)

    print('\n### stable MAC state')
    macs = result.get('macs', {})
    macs_after = obs.get('macs_after', {})
    check(bool(macs.get('h1')) and bool(macs.get('h4')),
          'h1/h4 MACs recorded', str(macs))
    check(macs.get('h1') == macs_after.get('h1')
          and macs.get('h4') == macs_after.get('h4'),
          'h1/h4 MACs unchanged across the experiment',
          '%r -> %r' % (macs, macs_after))

    print('\n### flow counter stabilization')
    settle = obs.get('flow_settle')
    if isinstance(settle, dict):
        history = settle.get('history', [])
        print('# settle: stable=%s waited=%.3f s over %d poll(s)'
              % (settle.get('stable'), settle.get('waited_s', 0), len(history)))
        if history:
            print('# last poll counts: %s' % history[-1].get('counts'))
        check(settle.get('stable') is True,
              'flow counters stabilized across s1/s2/s3 before the after snapshot',
              'last=%r' % (history[-1].get('counts') if history else None))
    else:
        fail('flow_settle evidence missing')

    print('\n### learned flow counters (h1 -> h4)')
    before_flows = parse_flows(read_snapshot(run_dir, obs, 'flows_before'))
    after_flows = parse_flows(read_snapshot(run_dir, obs, 'flows_after'))
    deltas = {}
    for switch, in_port, out_port in PATH:
        before = find_unicast_flow(before_flows.get(switch, []),
                                   macs.get('h1'), macs.get('h4'),
                                   in_port, out_port)
        after = find_unicast_flow(after_flows.get(switch, []),
                                  macs.get('h1'), macs.get('h4'),
                                  in_port, out_port)
        check(before is not None,
              '%s learned flow in_port=%d -> output:%d present before traffic'
              % (switch, in_port, out_port))
        check(after is not None,
              '%s learned flow in_port=%d -> output:%d present after traffic'
              % (switch, in_port, out_port))
        if before is None or after is None:
            continue
        dpkts = after['n_packets'] - before['n_packets']
        dbytes = after['n_bytes'] - before['n_bytes']
        check(dpkts >= 0 and dbytes >= 0, '%s flow counters non-decreasing'
              % switch, 'pkts %d->%d bytes %d->%d'
              % (before['n_packets'], after['n_packets'],
                 before['n_bytes'], after['n_bytes']))
        deltas[switch] = (dpkts, dbytes)
        print('  %s in_port=%d -> output:%d: +%d packets, +%d bytes'
              % (switch, in_port, out_port, dpkts, dbytes))

    if len(deltas) == 3:
        pkts = {value[0] for value in deltas.values()}
        byts = {value[1] for value in deltas.values()}
        check(len(pkts) == 1 and 0 not in pkts,
              'identical packet delta on s1/s2/s3',
              str({key: value[0] for key, value in deltas.items()}))
        check(len(byts) == 1 and 0 not in byts,
              'identical byte delta on s1/s2/s3',
              str({key: value[1] for key, value in deltas.items()}))
    else:
        fail('not every switch yielded a flow delta')

    print('\n### inter-switch port deltas')
    before_ports = parse_ports(read_snapshot(run_dir, obs, 'ports_before'))
    after_ports = parse_ports(read_snapshot(run_dir, obs, 'ports_after'))
    for a_switch, a_port, b_switch, b_port in LINKS:
        left = port_delta(before_ports, after_ports, a_switch, a_port)
        right = port_delta(before_ports, after_ports, b_switch, b_port)
        if left is None or right is None:
            fail('port stats missing for %s p%d <-> %s p%d'
                 % (a_switch, a_port, b_switch, b_port))
            continue
        print('  %s p%d tx +%d pkts/+%d bytes  <->  %s p%d rx +%d pkts/+%d bytes'
              % (a_switch, a_port, left['tx_pkts'], left['tx_bytes'],
                 b_switch, b_port, right['rx_pkts'], right['rx_bytes']))
        check(left['tx_pkts'] > 0 and left['tx_bytes'] > 0,
              '%s p%d carries the traffic' % (a_switch, a_port))
        ptol = max(5, int(0.005 * max(1, left['tx_pkts'])))
        btol = max(1000, int(0.005 * max(1, left['tx_bytes'])))
        check(abs(left['tx_pkts'] - right['rx_pkts']) <= ptol,
              '%s p%d TX packets agree with %s p%d RX'
              % (a_switch, a_port, b_switch, b_port),
              '%d vs %d' % (left['tx_pkts'], right['rx_pkts']))
        check(abs(left['tx_bytes'] - right['rx_bytes']) <= btol,
              '%s p%d TX bytes agree with %s p%d RX'
              % (a_switch, a_port, b_switch, b_port),
              '%d vs %d' % (left['tx_bytes'], right['rx_bytes']))

    print('\n### bounded pcap on h1')
    if os.path.isfile(pcap_path):
        expect = {
            'proto': 'udp',
            'src_ip': result['topology']['hosts']['h1'],
            'dst_ip': result['topology']['hosts']['h4'],
            'dst_port': int(result['parameters'].get('port', 5201)),
        }
        pcap = parse_pcap(pcap_path, expect)
        limit = int(capture.get('packets_limit') or 0)
        check(limit > 0, 'finite packet limit recorded', str(limit))
        check(pcap['count'] == limit,
              'capture bounded at %d packets' % limit,
              'captured %d' % pcap['count'])
        check(pcap['count'] > 0 and pcap['matching_filter'] == pcap['count'],
              'all captured packets match the UDP flow filter',
              '%d/%d' % (pcap['matching_filter'], pcap['count']))
        check(set(pcap['src_ips']) == {expect['src_ip']},
              'pcap source address is h1', str(pcap['src_ips']))
        check(set(pcap['dst_ips']) == {expect['dst_ip']},
              'pcap destination address is h4', str(pcap['dst_ips']))
        check(set(pcap['protocols']) == {'udp'},
              'pcap transport protocol is UDP', str(pcap['protocols']))
        check(set(pcap['dst_ports']) == {str(expect['dst_port'])},
              'pcap destination port is %d' % expect['dst_port'],
              str(pcap['dst_ports']))
        expected_payload = str(result['parameters'].get('udp_length_bytes', 1470))
        payload_sizes = pcap['payload_sizes']
        data_packets = int(payload_sizes.get(expected_payload, 0))
        other_sizes = {key: value for key, value in payload_sizes.items()
                       if key != expected_payload}
        large_other = {key: value for key, value in other_sizes.items()
                       if int(key) > 64}
        check(not large_other and data_packets >= pcap['count'] - 5,
              'pcap UDP data payload is %s bytes' % expected_payload,
              str(payload_sizes))
        if other_sizes:
            print('# non-data UDP datagrams in the capture: %s '
                  '(iperf3 sends a 4-byte "9876" probe datagram)'
                  % other_sizes)
        print('# pcap: %d packets, %.2f MiB, span %.3f s (%s -> %s)'
              % (pcap['count'], pcap['file_size_bytes'] / 1048576.0,
                 pcap['duration_s'],
                 iso(pcap['first_ts']) if pcap['first_ts'] else '-',
                 iso(pcap['last_ts']) if pcap['last_ts'] else '-'))
        print('# frame sizes: %s' % pcap['sizes'])
        print('# payload sizes: %s' % pcap['payload_sizes'])
        traffic = obs.get('traffic', {})
        check(pcap['duration_s'] > 0, 'pcap spans a positive time window',
              '%.3f s' % pcap['duration_s'])
        if pcap['first_ts'] is not None and traffic:
            check(pcap['first_ts'] >= traffic['started_epoch'] - 1.0,
                  'pcap starts inside the traffic window',
                  '%s vs %s' % (iso(pcap['first_ts']),
                                iso(traffic['started_epoch'])))
            check(pcap['last_ts'] <= traffic['finished_epoch'] + 1.0,
                  'pcap ends inside the traffic window',
                  '%s vs %s' % (iso(pcap['last_ts']),
                                iso(traffic['finished_epoch'])))

    print('\n### aggregate flow counter vs protocol-specific UDP packets')
    udp_packets = result.get('metrics', {}).get('packets')
    if deltas and udp_packets:
        flow_pkts = deltas.get('s1', (0, 0))[0]
        diff = flow_pkts - udp_packets
        check(diff >= 0 and diff <= max(20, int(0.01 * udp_packets)),
              'flow delta covers the UDP datagrams plus small control overhead',
              'flow %d, UDP %d, diff %+d' % (flow_pkts, udp_packets, diff))
        print('# aggregate flow delta=%d packets; filter-specific UDP=%d '
              '(difference %+d = iperf3 TCP control frames counted by the '
              'MAC-level rule)' % (flow_pkts, udp_packets, diff))

    print('\n### timeline')
    traffic = obs.get('traffic', {})
    before_end = max(obs['flows_before']['finished_epoch'],
                     obs['ports_before']['finished_epoch'])
    after_start = min(obs['flows_after']['started_epoch'],
                      obs['ports_after']['started_epoch'])
    check(before_end <= traffic.get('started_epoch', 0),
          'before snapshots precede the traffic')
    check(capture.get('started_epoch', 0) <= traffic.get('started_epoch', 0),
          'capture is armed before the traffic starts')
    check(traffic.get('finished_epoch', 0) <= after_start,
          'after snapshots follow the traffic')
    check(capture.get('finished_epoch', 0) <= after_start,
          'capture is stopped before the after snapshots')
    interval = obs.get('observation_interval_s', 0)
    check(interval > 0, 'observation interval is positive',
          '%.3f s' % interval)
    if traffic:
        print('# observation interval (snapshot midpoints): %.3f s'
              % interval)
        print('# iperf3 test duration: %.3f s'
              % (traffic['finished_epoch'] - traffic['started_epoch']))
        print('# timeline: before_end=%s traffic_start=%s traffic_end=%s '
              'after_start=%s'
              % (iso(before_end), iso(traffic['started_epoch']),
                 iso(traffic['finished_epoch']), iso(after_start)))

    print('\n### verdict')
    if FAILS == 0:
        print('A8 PASS')
        return 0
    print('A8 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    sys.exit(main())
