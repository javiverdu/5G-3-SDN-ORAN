#!/usr/bin/python3
"""A9 gate — verify the analyser reproduces the experiment record numbers.

Checks the CSV and human report emitted by analyze_experiment.py against an
independent re-derivation from the recorded files alone:

  * iperf3 receiver metrics match the raw iperf3 JSON;
  * the observation interval is recomputed from the snapshot timestamps and
    used for the normalised flow bitrate (not the iperf3 test duration);
  * flow deltas match a fresh parse of before/after dump-flows and are equal on
    s1/s2/s3;
  * inter-switch port deltas match a fresh parse of dump-ports;
  * pcap metadata and the bounded packet count match a fresh parse;
  * aggregate flow counters and protocol-specific UDP/pcap counts are present
    and kept separate.

Exit code 0 only if every check passes.
"""

import csv
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'measurement'))

from iperf_summary import summarize                    # noqa: E402
from pcap_summary import parse_pcap                    # noqa: E402
from snapshot_parse import (parse_flows, find_unicast_flow,
                            parse_ports)                  # noqa: E402

PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))
LINKS = (('s1', 3, 's2', 1), ('s2', 2, 's3', 3))
SECTIONS = ('iperf3', 'timing', 'flow', 'port_link', 'pcap', 'cross_layer')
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


def close(csv_value, expected, tol=1e-3):
    try:
        return abs(float(csv_value) - float(expected)) <= tol
    except (TypeError, ValueError):
        return False


def main():
    if len(sys.argv) != 4:
        print('[a9] usage: a9_check.py RUN_DIR CSV REPORT')
        return 2
    run_dir, csv_path, report_path = sys.argv[1:]
    check(os.path.isfile(csv_path) and os.path.getsize(csv_path) > 0,
          'CSV emitted', csv_path)
    check(os.path.isfile(report_path) and os.path.getsize(report_path) > 0,
          'human report emitted', report_path)
    if FAILS:
        print('\n### verdict\nA9 FAIL')
        return 1

    values = {}
    with open(csv_path, newline='') as handle:
        for row in csv.DictReader(handle):
            values[(row['section'], row['scope'], row['metric'])] = row['value']
    for section in SECTIONS:
        count = sum(1 for key in values if key[0] == section)
        check(count > 0, 'CSV has %s rows' % section, '%d rows' % count)

    result = json.load(open(os.path.join(run_dir, 'result.json')))
    params = result.get('parameters', {})
    raw = json.load(open(os.path.join(run_dir, 'iperf3-client.json')))
    iperf = summarize(raw, params.get('protocol', 'udp'))

    print('\n### iperf3 reproduction')
    check(close(values.get(('iperf3', 'run', 'offered_mbit')),
                iperf['offered_mbit']), 'offered Mbit/s matches raw JSON')
    check(close(values.get(('iperf3', 'run', 'received_mbit')),
                iperf['received_mbit']), 'received Mbit/s matches raw JSON')
    if params.get('protocol') == 'udp':
        check(close(values.get(('iperf3', 'run', 'jitter_ms')),
                    iperf['jitter_ms'], 1e-4), 'jitter matches raw JSON')
        check(int(float(values.get(('iperf3', 'run', 'lost_packets'))))
              == iperf['lost_packets'], 'lost packets match raw JSON')
        check(int(float(values.get(('iperf3', 'run', 'packets'))))
              == iperf['packets'], 'UDP datagram count matches raw JSON')
    else:
        check(int(float(values.get(('iperf3', 'run', 'retransmits'))))
              == iperf['retransmits'], 'retransmits match raw JSON')

    obs = result.get('observability')
    check(isinstance(obs, dict), 'record has observability block')
    if not isinstance(obs, dict):
        print('\n### verdict\nA9 FAIL')
        return 1

    print('\n### observation interval and normalisation')
    before_start = min(obs['flows_before']['started_epoch'],
                       obs['ports_before']['started_epoch'])
    before_end = max(obs['flows_before']['finished_epoch'],
                     obs['ports_before']['finished_epoch'])
    after_start = min(obs['flows_after']['started_epoch'],
                      obs['ports_after']['started_epoch'])
    after_end = max(obs['flows_after']['finished_epoch'],
                    obs['ports_after']['finished_epoch'])
    interval = ((after_start + after_end) / 2.0
                - (before_start + before_end) / 2.0)
    traffic = obs.get('traffic', {})
    traffic_interval = traffic['finished_epoch'] - traffic['started_epoch']
    check(abs(float(values.get(('timing', 'run', 'observation_interval_s')))
              - interval) < 0.01,
          'observation interval recomputed from snapshot timestamps',
          'csv=%s recomputed=%.3f' % (values.get(('timing', 'run', 'observation_interval_s')), interval))
    check(abs(traffic_interval - interval) > 0.01,
          'observation interval differs from iperf3 traffic window',
          'obs=%.3f traffic=%.3f' % (interval, traffic_interval))

    print('\n### flow counter reproduction')
    macs = result.get('macs', {})
    before = parse_flows(open(os.path.join(run_dir, obs['flows_before']['file'])).read())
    after = parse_flows(open(os.path.join(run_dir, obs['flows_after']['file'])).read())
    deltas = {}
    for switch, in_port, out_port in PATH:
        lo = find_unicast_flow(before.get(switch, []), macs.get('h1'),
                               macs.get('h4'), in_port, out_port)
        hi = find_unicast_flow(after.get(switch, []), macs.get('h1'),
                               macs.get('h4'), in_port, out_port)
        check(lo is not None and hi is not None,
              '%s learned flow present in both snapshots' % switch)
        if lo is None or hi is None:
            continue
        dpkts = hi['n_packets'] - lo['n_packets']
        dbytes = hi['n_bytes'] - lo['n_bytes']
        deltas[switch] = (dpkts, dbytes)
        check(int(float(values.get(('flow', switch, 'delta_packets'), -1))) == dpkts,
              '%s delta_packets matches fresh parse' % switch,
              'csv=%s raw=%d' % (values.get(('flow', switch, 'delta_packets')), dpkts))
        check(int(float(values.get(('flow', switch, 'delta_bytes'), -1))) == dbytes,
              '%s delta_bytes matches fresh parse' % switch,
              'csv=%s raw=%d' % (values.get(('flow', switch, 'delta_bytes')), dbytes))
        expected_norm = round(dbytes * 8.0 / interval / 1e6, 3)
        check(close(values.get(('flow', switch, 'normalized_mbit')),
                    expected_norm, 0.01),
              '%s normalized_mbit uses the observation interval' % switch,
              'csv=%s expected=%.3f' % (values.get(('flow', switch, 'normalized_mbit')), expected_norm))
    if len(deltas) == 3:
        check(len({value[0] for value in deltas.values()}) == 1,
              'flow packet delta equal on s1/s2/s3')
        check(len({value[1] for value in deltas.values()}) == 1,
              'flow byte delta equal on s1/s2/s3')
    check(values.get(('flow', 'all', 'identical_packet_delta')) == 'true',
          'CSV reports identical packet delta')

    print('\n### port counter reproduction')
    pbefore = parse_ports(open(os.path.join(run_dir, obs['ports_before']['file'])).read())
    pafter = parse_ports(open(os.path.join(run_dir, obs['ports_after']['file'])).read())
    for a_switch, a_port, b_switch, b_port in LINKS:
        scope = '%s-p%d <-> %s-p%d' % (a_switch, a_port, b_switch, b_port)
        lo_l = pbefore[a_switch][a_port]
        hi_l = pafter[a_switch][a_port]
        lo_r = pbefore[b_switch][b_port]
        hi_r = pafter[b_switch][b_port]
        tx_p = hi_l['tx_pkts'] - lo_l['tx_pkts']
        rx_p = hi_r['rx_pkts'] - lo_r['rx_pkts']
        tx_b = hi_l['tx_bytes'] - lo_l['tx_bytes']
        rx_b = hi_r['rx_bytes'] - lo_r['rx_bytes']
        check(int(float(values.get(('port_link', scope, 'tx_packets'), -1))) == tx_p,
              '%s tx_packets matches fresh parse' % scope)
        check(int(float(values.get(('port_link', scope, 'rx_packets'), -1))) == rx_p,
              '%s rx_packets matches fresh parse' % scope)
        check(int(float(values.get(('port_link', scope, 'tx_bytes'), -1))) == tx_b,
              '%s tx_bytes matches fresh parse' % scope)
        check(int(float(values.get(('port_link', scope, 'rx_bytes'), -1))) == rx_b,
              '%s rx_bytes matches fresh parse' % scope)

    print('\n### pcap and cross-layer separation')
    capture = obs.get('capture', {})
    pcap_path = os.path.join(run_dir, capture.get('pcap_file', 'capture.pcap'))
    expect = {
        'proto': 'udp',
        'src_ip': result['topology']['hosts']['h1'],
        'dst_ip': result['topology']['hosts']['h4'],
        'dst_port': int(params.get('port', 5201)),
    }
    pcap = parse_pcap(pcap_path, expect)
    check(int(float(values.get(('pcap', 'h1', 'captured_packets'), -1)))
          == pcap['count'], 'pcap captured_packets matches fresh parse')
    check(int(float(values.get(('pcap', 'h1', 'packets_limit'), -1)))
          == int(capture.get('packets_limit', 0)),
          'pcap packets_limit matches record')
    check(int(float(values.get(('pcap', 'h1', 'filter_matches'), -1)))
          == pcap['matching_filter'], 'pcap filter_matches matches fresh parse')
    expected_payload = str(params.get('udp_length_bytes', 1470))
    data_packets = int(pcap['payload_sizes'].get(expected_payload, 0))
    check(int(float(values.get(('pcap', 'h1', 'data_payload_packets'), -1)))
          == data_packets, 'pcap data payload packets matches fresh parse')
    if 's1' in deltas:
        flow_pkts, flow_bytes = deltas['s1']
        check(int(float(values.get(('cross_layer', 'run', 'aggregate_flow_packets'), -1)))
              == flow_pkts, 'cross-layer aggregate flow packets matches s1 delta')
        check(int(float(values.get(('cross_layer', 'run', 'flow_minus_udp_packets'), -1)))
              == flow_pkts - iperf['packets'],
              'cross-layer keeps aggregate flow and UDP counts separate',
              'flow=%d udp=%d' % (flow_pkts, iperf['packets']))
        check(flow_pkts != iperf['packets']
              or pcap['count'] != flow_pkts,
              'aggregate MAC-level counter is distinct from protocol-specific counts',
              'flow=%d udp=%d pcap=%d' % (flow_pkts, iperf['packets'], pcap['count']))

    print('\n### human report content')
    report = open(report_path).read()
    check('observation interval' in report.lower(),
          'report states the observation interval normalisation')
    check(str(iperf['received_mbit']) in report,
          'report carries the iperf3 received throughput')
    if deltas:
        check(str(deltas.get('s1', (0, 0))[0]) in report,
              'report carries the aggregate flow packet delta')
    check('aggregate' in report.lower() and 'protocol' in report.lower(),
          'report separates aggregate and protocol-specific views')

    print('\n### verdict')
    if FAILS == 0:
        print('A9 PASS')
        return 0
    print('A9 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    sys.exit(main())
