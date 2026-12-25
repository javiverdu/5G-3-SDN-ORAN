#!/usr/bin/python3
"""A9 — reusable analyser for Scenario A experiment records.

Consumes one experiment directory produced by measurement/run_experiment.py:

    result.json          parameters, topology, timestamps, stored metrics
    iperf3-client.json   raw iperf3 -J output
    flows-before.txt     before OpenFlow dump-flows (s1/s2/s3)
    ports-before.txt     before OpenFlow dump-ports (s1/s2/s3)
    flows-after.txt      after OpenFlow dump-flows
    ports-after.txt      after OpenFlow dump-ports
    capture.pcap         bounded capture on h1 (optional, --observe runs)

and emits a tidy CSV plus a human-readable report. It normalises OpenFlow byte
deltas by the tightly timestamped observation interval (midpoint of the
before/after snapshot sets), never by the iperf3 application duration, and it
keeps the aggregate destination-MAC flow counters separate from the
protocol-specific UDP packet observations (the learned rule also matches the
iperf3 TCP control frames, and the pcap only contains the UDP flow).

Usage:
    analyze_experiment.py RUN_DIR [--csv PATH] [--report PATH]

Default outputs are analysis-metrics.csv and analysis-report.txt inside
RUN_DIR. Standard library only; the output is deterministic for a given record.
"""

import argparse
import csv
import json
import os
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from iperf_summary import summarize, target_settings   # noqa: E402
from pcap_summary import parse_pcap                     # noqa: E402
from snapshot_parse import (parse_flows, find_unicast_flow,
                            parse_ports)                   # noqa: E402

# Frozen Scenario A port map (scenario_a.py LINKS order / AGENTS.md):
#   s1: h1=1, h2=2, s2=3  |  s2: s1=1, s3=2  |  s3: h3=1, h4=2, s2=3
PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))
INTERSWITCH_LINKS = (('s1', 3, 's2', 1), ('s2', 2, 's3', 3))
CSV_FIELDS = ('section', 'scope', 'metric', 'value', 'unit', 'note')


def _row(rows, section, scope, metric, value, unit='', note=''):
    if isinstance(value, bool):
        value = 'true' if value else 'false'
    rows.append({'section': section, 'scope': scope, 'metric': metric,
                 'value': str(value), 'unit': unit, 'note': note})


def _read(run_dir, name):
    with open(os.path.join(run_dir, name)) as handle:
        return handle.read()


def _json(run_dir, name):
    with open(os.path.join(run_dir, name)) as handle:
        return json.load(handle)


def _iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(
        timespec='milliseconds')


def _timing(obs, rows):
    before_start = min(obs['flows_before']['started_epoch'],
                       obs['ports_before']['started_epoch'])
    before_end = max(obs['flows_before']['finished_epoch'],
                     obs['ports_before']['finished_epoch'])
    after_start = min(obs['flows_after']['started_epoch'],
                      obs['ports_after']['started_epoch'])
    after_end = max(obs['flows_after']['finished_epoch'],
                    obs['ports_after']['finished_epoch'])
    interval = (after_start + after_end) / 2.0 - (before_start + before_end) / 2.0
    traffic = obs.get('traffic') or {}
    traffic_interval = (traffic['finished_epoch'] - traffic['started_epoch']
                        if traffic else None)
    settle = obs.get('flow_settle') or {}
    _row(rows, 'timing', 'run', 'observation_interval_s', round(interval, 3),
         's', 'midpoints of the before/after flow+port snapshot sets; used for normalisation')
    if traffic_interval is not None:
        _row(rows, 'timing', 'run', 'traffic_interval_s',
             round(traffic_interval, 3), 's',
             'iperf3 client start/end; NOT used for counter normalisation')
    _row(rows, 'timing', 'run', 'observation_started_utc', _iso(before_start),
         '', 'first before snapshot')
    _row(rows, 'timing', 'run', 'traffic_started_utc',
         traffic.get('started_utc', ''), '', 'iperf3 client start')
    _row(rows, 'timing', 'run', 'traffic_finished_utc',
         traffic.get('finished_utc', ''), '', 'iperf3 client end')
    _row(rows, 'timing', 'run', 'observation_finished_utc', _iso(after_end),
         '', 'last after snapshot')
    if settle:
        _row(rows, 'timing', 'run', 'flow_settle_stable',
             bool(settle.get('stable')), '',
             'flow counters equal and stable on s1/s2/s3 before after snapshot')
        _row(rows, 'timing', 'run', 'flow_settle_waited_s',
             settle.get('waited_s', 0.0), 's',
             '%d poll(s)' % len(settle.get('history', [])))
    return {
        'before_start': before_start,
        'before_end': before_end,
        'after_start': after_start,
        'after_end': after_end,
        'observation_interval_s': interval,
        'traffic_interval_s': traffic_interval,
        'settle': settle,
    }


def _flows(run_dir, result, obs, rows, interval):
    macs = result.get('macs', {})
    before = parse_flows(_read(run_dir, obs['flows_before']['file']))
    after = parse_flows(_read(run_dir, obs['flows_after']['file']))
    per_switch = {}
    for switch, in_port, out_port in PATH:
        lo = find_unicast_flow(before.get(switch, []), macs.get('h1'),
                               macs.get('h4'), in_port, out_port)
        hi = find_unicast_flow(after.get(switch, []), macs.get('h1'),
                               macs.get('h4'), in_port, out_port)
        if lo is None or hi is None:
            _row(rows, 'flow', switch, 'present', False, '',
                 'in_port=%d -> output:%d (%s -> %s)'
                 % (in_port, out_port, macs.get('h1'), macs.get('h4')))
            per_switch[switch] = None
            continue
        dpkts = hi['n_packets'] - lo['n_packets']
        dbytes = hi['n_bytes'] - lo['n_bytes']
        normalised = round(dbytes * 8.0 / interval / 1e6, 3) if interval > 0 else None
        note = 'learned rule in_port=%d -> output:%d' % (in_port, out_port)
        _row(rows, 'flow', switch, 'before_packets', lo['n_packets'], 'packets', note)
        _row(rows, 'flow', switch, 'after_packets', hi['n_packets'], 'packets', note)
        _row(rows, 'flow', switch, 'delta_packets', dpkts, 'packets', note)
        _row(rows, 'flow', switch, 'before_bytes', lo['n_bytes'], 'bytes', note)
        _row(rows, 'flow', switch, 'after_bytes', hi['n_bytes'], 'bytes', note)
        _row(rows, 'flow', switch, 'delta_bytes', dbytes, 'bytes', note)
        _row(rows, 'flow', switch, 'normalized_mbit', normalised, 'Mbit/s',
             'delta_bytes*8/observation_interval_s')
        per_switch[switch] = {
            'in_port': in_port, 'out_port': out_port,
            'before_packets': lo['n_packets'], 'after_packets': hi['n_packets'],
            'before_bytes': lo['n_bytes'], 'after_bytes': hi['n_bytes'],
            'delta_packets': dpkts, 'delta_bytes': dbytes,
            'normalized_mbit': normalised,
        }
    complete = all(value is not None for value in per_switch.values())
    if complete:
        pkts = {value['delta_packets'] for value in per_switch.values()}
        byts = {value['delta_bytes'] for value in per_switch.values()}
        same_pkts = len(pkts) == 1
        same_byts = len(byts) == 1
    else:
        same_pkts = same_byts = False
    _row(rows, 'flow', 'all', 'identical_packet_delta', same_pkts, '',
         's1/s2/s3 describe the same forwarding path')
    _row(rows, 'flow', 'all', 'identical_byte_delta', same_byts, '',
         's1/s2/s3 describe the same forwarding path')
    return per_switch, same_pkts and same_byts


def _ports(run_dir, obs, rows):
    before = parse_ports(_read(run_dir, obs['ports_before']['file']))
    after = parse_ports(_read(run_dir, obs['ports_after']['file']))

    def delta(switch, port):
        lo = before.get(switch, {}).get(port)
        hi = after.get(switch, {}).get(port)
        if not lo or not hi:
            return None
        return {key: hi[key] - lo[key]
                for key in ('rx_pkts', 'rx_bytes', 'tx_pkts', 'tx_bytes')}

    links = []
    for a_switch, a_port, b_switch, b_port in INTERSWITCH_LINKS:
        left = delta(a_switch, a_port)
        right = delta(b_switch, b_port)
        scope = '%s-p%d <-> %s-p%d' % (a_switch, a_port, b_switch, b_port)
        if left is None or right is None:
            _row(rows, 'port_link', scope, 'present', False, '', 'port stats missing')
            links.append({'scope': scope, 'consistent': False})
            continue
        pdiff = left['tx_pkts'] - right['rx_pkts']
        bdiff = left['tx_bytes'] - right['rx_bytes']
        ptol = max(5, int(0.005 * max(1, left['tx_pkts'])))
        btol = max(1000, int(0.005 * max(1, left['tx_bytes'])))
        consistent = abs(pdiff) <= ptol and abs(bdiff) <= btol
        _row(rows, 'port_link', scope, 'tx_packets', left['tx_pkts'], 'packets', 'left TX delta')
        _row(rows, 'port_link', scope, 'rx_packets', right['rx_pkts'], 'packets', 'right RX delta')
        _row(rows, 'port_link', scope, 'packet_diff', pdiff, 'packets', 'left TX - right RX')
        _row(rows, 'port_link', scope, 'tx_bytes', left['tx_bytes'], 'bytes', 'left TX delta')
        _row(rows, 'port_link', scope, 'rx_bytes', right['rx_bytes'], 'bytes', 'right RX delta')
        _row(rows, 'port_link', scope, 'byte_diff', bdiff, 'bytes', 'left TX - right RX')
        _row(rows, 'port_link', scope, 'consistent', consistent, '',
             'tolerance max(5 pkts, 0.5 %) / max(1000 B, 0.5 %)')
        links.append({
            'scope': scope, 'tx_packets': left['tx_pkts'],
            'rx_packets': right['rx_pkts'], 'packet_diff': pdiff,
            'tx_bytes': left['tx_bytes'], 'rx_bytes': right['rx_bytes'],
            'byte_diff': bdiff, 'consistent': consistent,
        })
    return links


def _pcap(run_dir, result, obs, rows):
    capture = obs.get('capture') or {}
    params = result.get('parameters', {})
    hosts = result.get('topology', {}).get('hosts', {})
    path = os.path.join(run_dir, capture.get('pcap_file', 'capture.pcap'))
    if not os.path.isfile(path):
        _row(rows, 'pcap', 'h1', 'present', False, '', path)
        return None
    expect = {
        'proto': 'udp',
        'src_ip': hosts.get('h1'),
        'dst_ip': hosts.get('h4'),
        'dst_port': int(params.get('port', 5201)),
    }
    summary = parse_pcap(path, expect)
    expected_payload = str(params.get('udp_length_bytes', 1470))
    payload_sizes = summary.get('payload_sizes', {})
    data_packets = int(payload_sizes.get(expected_payload, 0))
    control = {key: value for key, value in payload_sizes.items()
               if key != expected_payload}
    control_packets = sum(int(value) for value in control.values())
    summary['data_payload_packets'] = data_packets
    summary['control_datagrams'] = control
    summary['control_packets'] = control_packets
    summary['expected_payload'] = expected_payload
    _row(rows, 'pcap', 'h1', 'captured_packets', summary['count'], 'packets',
         'bounded capture on h1-eth0')
    _row(rows, 'pcap', 'h1', 'packets_limit', capture.get('packets_limit'),
         'packets', 'tcpdump -c limit from result.json')
    _row(rows, 'pcap', 'h1', 'file_size_bytes', summary['file_size_bytes'], 'bytes', '')
    _row(rows, 'pcap', 'h1', 'span_s', summary['duration_s'], 's',
         'first to last captured packet')
    _row(rows, 'pcap', 'h1', 'data_payload_packets', data_packets, 'packets',
         'UDP payload %s bytes' % expected_payload)
    _row(rows, 'pcap', 'h1', 'control_datagrams', control_packets, 'packets',
         'small non-data UDP datagrams: %s' % control)
    _row(rows, 'pcap', 'h1', 'filter_matches', summary['matching_filter'], 'packets',
         'filter: %s' % capture.get('filter', ''))
    _row(rows, 'pcap', 'h1', 'first_ts_utc',
         _iso(summary['first_ts']) if summary['first_ts'] else '', '', '')
    _row(rows, 'pcap', 'h1', 'last_ts_utc',
         _iso(summary['last_ts']) if summary['last_ts'] else '', '', '')
    return summary


def analyze(run_dir):
    """Return (model, rows) for one experiment directory."""
    result = _json(run_dir, 'result.json')
    params = result.get('parameters', {})
    proto = params.get('protocol', 'udp')
    raw = _json(run_dir, 'iperf3-client.json')
    iperf = summarize(raw, proto)
    test_start = target_settings(raw)
    obs = result.get('observability')
    rows = []
    model = {
        'run_id': result.get('run_id', os.path.basename(os.path.abspath(run_dir))),
        'dir': os.path.abspath(run_dir),
        'result': result,
        'params': params,
        'iperf': iperf,
        'iperf_test_start': test_start,
        'observability': obs,
        'timing': None,
        'flows': None,
        'flow_consistent': None,
        'ports': [],
        'pcap': None,
        'cross_layer': None,
    }

    _row(rows, 'iperf3', 'run', 'protocol', proto, '', 'result.json parameters')
    _row(rows, 'iperf3', 'run', 'target_mbit', params.get('offered_mbit_target'),
         'Mbit/s', 'offered rate requested from iperf3')
    _row(rows, 'iperf3', 'run', 'duration_target_s', params.get('duration_s'),
         's', 'iperf3 -t value')
    _row(rows, 'iperf3', 'run', 'offered_mbit', iperf['offered_mbit'], 'Mbit/s',
         'sender-side bits_per_second')
    _row(rows, 'iperf3', 'run', 'received_mbit', iperf['received_mbit'], 'Mbit/s',
         'receiver-side bits_per_second')
    _row(rows, 'iperf3', 'run', 'duration_s', iperf['duration_s'], 's',
         'receiver-measured test window')
    if proto == 'udp':
        _row(rows, 'iperf3', 'run', 'jitter_ms', iperf['jitter_ms'], 'ms',
             'receiver-side UDP jitter')
        _row(rows, 'iperf3', 'run', 'lost_packets', iperf['lost_packets'],
             'packets', 'receiver-side UDP loss')
        _row(rows, 'iperf3', 'run', 'lost_percent', iperf['lost_percent'], '%',
             'receiver-side UDP loss')
        _row(rows, 'iperf3', 'run', 'packets', iperf['packets'], 'packets',
             'receiver-side UDP datagrams')
    else:
        _row(rows, 'iperf3', 'run', 'retransmits', iperf['retransmits'],
             'packets', 'sender-side TCP retransmits')

    if isinstance(obs, dict):
        timing = _timing(obs, rows)
        model['timing'] = timing
        interval = timing['observation_interval_s']
        model['flows'], model['flow_consistent'] = _flows(
            run_dir, result, obs, rows, interval)
        model['ports'] = _ports(run_dir, obs, rows)
        model['pcap'] = _pcap(run_dir, result, obs, rows)

        flow_s1 = (model['flows'] or {}).get('s1')
        pcap = model['pcap']
        cross = {
            'aggregate_flow_packets': flow_s1['delta_packets'] if flow_s1 else None,
            'aggregate_flow_bytes': flow_s1['delta_bytes'] if flow_s1 else None,
            'protocol_udp_packets': iperf.get('packets') if proto == 'udp' else None,
            'pcap_data_packets': pcap['data_payload_packets'] if pcap else None,
        }
        if cross['aggregate_flow_packets'] is not None \
                and cross['protocol_udp_packets'] is not None:
            cross['flow_minus_udp_packets'] = (
                cross['aggregate_flow_packets'] - cross['protocol_udp_packets'])
            _row(rows, 'cross_layer', 'run', 'aggregate_flow_packets',
                 cross['aggregate_flow_packets'], 'packets',
                 'MAC-level learned rule on s1 (all h1->h4 frames)')
            _row(rows, 'cross_layer', 'run', 'aggregate_flow_bytes',
                 cross['aggregate_flow_bytes'], 'bytes',
                 'MAC-level learned rule on s1')
            _row(rows, 'cross_layer', 'run', 'protocol_udp_packets',
                 cross['protocol_udp_packets'], 'packets',
                 'receiver-side UDP datagrams from iperf3 JSON')
            _row(rows, 'cross_layer', 'run', 'flow_minus_udp_packets',
                 cross['flow_minus_udp_packets'], 'packets',
                 'aggregate rule also counts iperf3 TCP control frames')
            if cross['pcap_data_packets'] is not None:
                _row(rows, 'cross_layer', 'run', 'pcap_data_packets',
                     cross['pcap_data_packets'], 'packets',
                     'protocol-specific UDP data packets in the bounded pcap')
        model['cross_layer'] = cross
    else:
        _row(rows, 'timing', 'run', 'observability_available', False, '',
             'run recorded without --observe (no snapshots or pcap)')
    return model, rows


def write_csv(path, rows):
    with open(path, 'w', newline='') as handle:
        writer = csv.DictWriter(handle, fieldnames=CSV_FIELDS,
                                lineterminator='\n')
        writer.writeheader()
        for row in rows:
            writer.writerow(row)


def _fmt(value, digits=3):
    if value is None:
        return 'n/a'
    return ('%.' + str(digits) + 'f') % float(value)


def write_report(path, model):
    iperf = model['iperf']
    params = model['params']
    lines = []
    lines.append('Scenario A experiment analysis')
    lines.append('run_id: %s' % model['run_id'])
    lines.append('record: %s' % model['dir'])
    lines.append('protocol: %s | target: %s Mbit/s | duration: %s s | port: %s | udp payload: %s B'
                 % (params.get('protocol'), params.get('offered_mbit_target'),
                    params.get('duration_s'), params.get('port'),
                    params.get('udp_length_bytes')))
    lines.append('iperf3: %s' % params.get('iperf3_version'))
    lines.append('')
    lines.append('1. iperf3 receiver results')
    lines.append('   offered:  %s Mbit/s (sender)' % _fmt(iperf['offered_mbit']))
    lines.append('   received: %s Mbit/s (receiver)' % _fmt(iperf['received_mbit']))
    if iperf['protocol'] == 'udp':
        lines.append('   jitter:   %s ms' % _fmt(iperf['jitter_ms'], 4))
        lines.append('   lost:     %s / %s datagrams (%s %%)'
                     % (iperf['lost_packets'], iperf['packets'],
                        _fmt(iperf['lost_percent'], 4)))
    else:
        lines.append('   retransmits: %s' % iperf['retransmits'])
    lines.append('   duration: %s s (receiver window)' % _fmt(iperf['duration_s']))
    lines.append('')

    timing = model['timing']
    if not timing:
        lines.append('2. OpenFlow snapshots and pcap: not recorded for this run '
                     '(no --observe block).')
        with open(path, 'w') as handle:
            handle.write('\n'.join(lines) + '\n')
        return

    settle = timing['settle'] or {}
    traffic_meta = model['observability'].get('traffic', {})
    lines.append('2. Snapshot timing and normalisation')
    lines.append('   before snapshots: %s -> %s'
                 % (_iso(timing['before_start']), _iso(timing['before_end'])))
    lines.append('   traffic window:   %s -> %s (duration %s s)'
                 % (traffic_meta.get('started_utc', 'n/a'),
                    traffic_meta.get('finished_utc', 'n/a'),
                    _fmt(timing['traffic_interval_s'])))
    lines.append('   after snapshots:  %s -> %s'
                 % (_iso(timing['after_start']), _iso(timing['after_end'])))
    lines.append('   observation interval: %s s (midpoints of snapshot sets)'
                 % _fmt(timing['observation_interval_s']))
    if settle:
        lines.append('   flow-stats settle: stable=%s, waited %s s over %d poll(s)'
                     % (settle.get('stable'), _fmt(settle.get('waited_s')),
                        len(settle.get('history', []))))
    lines.append('   NOTE: OpenFlow byte deltas are normalised by the observation')
    lines.append('   interval, never by the iperf3 application duration.')
    lines.append('')

    lines.append('3. OpenFlow flow counters - aggregate destination-MAC rule (h1 -> h4)')
    lines.append('   switch path  before_pkts  after_pkts  delta_pkts  before_bytes  after_bytes  delta_bytes  norm_Mbit/s')
    flows = model['flows'] or {}
    for switch, _, _ in PATH:
        entry = flows.get(switch)
        if not entry:
            lines.append('   %-6s missing' % switch)
            continue
        lines.append('   %-6s %d->%d  %11d  %10d  %10d  %12d  %11d  %11d  %11s'
                     % (switch, entry['in_port'], entry['out_port'],
                        entry['before_packets'], entry['after_packets'],
                        entry['delta_packets'], entry['before_bytes'],
                        entry['after_bytes'], entry['delta_bytes'],
                        _fmt(entry['normalized_mbit'])))
    lines.append('   identical packet delta on s1/s2/s3: %s'
                 % model['flow_consistent'])
    s1 = flows.get('s1')
    if s1 and timing['traffic_interval_s']:
        naive = s1['delta_bytes'] * 8.0 / timing['traffic_interval_s'] / 1e6
        lines.append('   (naive bytes*8/iperf3-traffic-window would give %s Mbit/s'
                     ' - deliberately not used)' % _fmt(naive))
    lines.append('')

    lines.append('4. Inter-switch port counters')
    lines.append('   link                        tx_pkts  rx_pkts  diff  tx_bytes    rx_bytes    diff  consistent')
    for link in model['ports']:
        if 'tx_packets' not in link:
            lines.append('   %-26s missing' % link['scope'])
            continue
        lines.append('   %-26s %7d  %7d  %+4d  %10d  %10d  %+6d  %s'
                     % (link['scope'], link['tx_packets'], link['rx_packets'],
                        link['packet_diff'], link['tx_bytes'], link['rx_bytes'],
                        link['byte_diff'], link['consistent']))
    lines.append('')

    pcap = model['pcap']
    lines.append('5. Bounded pcap on h1')
    if not pcap:
        lines.append('   pcap missing')
    else:
        lines.append('   captured: %d packets (limit %s), %.2f MiB'
                     % (pcap['count'], (model['observability'].get('capture') or {}).get('packets_limit'),
                        pcap['file_size_bytes'] / 1048576.0))
        lines.append('   span: %s s (%s -> %s)'
                     % (_fmt(pcap['duration_s']),
                        _iso(pcap['first_ts']) if pcap['first_ts'] else 'n/a',
                        _iso(pcap['last_ts']) if pcap['last_ts'] else 'n/a'))
        lines.append('   frame sizes: %s' % pcap['sizes'])
        lines.append('   payload sizes: %s (data %s B: %d; small control: %s)'
                     % (pcap['payload_sizes'], pcap['expected_payload'],
                        pcap['data_payload_packets'], pcap['control_datagrams']))
        lines.append('   filter matches: %d / %d packets'
                     % (pcap['matching_filter'], pcap['count']))
    lines.append('')

    cross = model['cross_layer'] or {}
    lines.append('6. Cross-layer separation (aggregate vs protocol-specific)')
    lines.append('   aggregate destination-MAC flow delta (s1): %s packets / %s bytes'
                 % (cross.get('aggregate_flow_packets'),
                    cross.get('aggregate_flow_bytes')))
    lines.append('   protocol-specific UDP datagrams (iperf3 receiver): %s'
                 % cross.get('protocol_udp_packets'))
    lines.append('   aggregate minus UDP: %+d packets (iperf3 TCP control frames'
                 ' share the MAC-level rule)' % cross.get('flow_minus_udp_packets', 0))
    lines.append('   pcap UDP data packets: %s (capture bounded at %s packets)'
                 % (cross.get('pcap_data_packets'),
                    pcap['count'] if pcap else 'n/a'))
    lines.append('   NOTE: the aggregate flow counter is NOT the UDP stream count;')
    lines.append('   the pcap is filtered to UDP only. Keep the two views separate.')
    lines.append('')

    with open(path, 'w') as handle:
        handle.write('\n'.join(lines))


def main():
    parser = argparse.ArgumentParser(
        description='Analyse one Scenario A experiment directory')
    parser.add_argument('run_dir')
    parser.add_argument('--csv', default=None)
    parser.add_argument('--report', default=None)
    args = parser.parse_args()

    if not os.path.isfile(os.path.join(args.run_dir, 'result.json')):
        print('[a9] not an experiment directory (no result.json): %s' % args.run_dir,
              file=sys.stderr)
        return 2
    csv_path = args.csv or os.path.join(args.run_dir, 'analysis-metrics.csv')
    report_path = args.report or os.path.join(args.run_dir, 'analysis-report.txt')
    model, rows = analyze(args.run_dir)
    write_csv(csv_path, rows)
    write_report(report_path, model)
    print('[a9] wrote %s' % csv_path)
    print('[a9] wrote %s' % report_path)
    return 0


if __name__ == '__main__':
    sys.exit(main())
