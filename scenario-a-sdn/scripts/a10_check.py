#!/usr/bin/python3
"""A10 gate — traffic classification and differentiated SDN policy.

Validates one classification experiment directory:

  * ground-truth classes (icmp, udp, tcp) exist and the controller's
    classification decisions match the generator configuration and headers;
  * per-flow controller state records hits, bytes, sizes, timing and duration;
  * policy decisions install one class rule per switch with the class-specific
    priority/cookie and the learned output port;
  * the initial flow table only has the table-miss rule and the final tables
    show the differentiated rules (priorities 15/20/30) with equal counters on
    s1/s2/s3; the UDP class rule counter is cross-checked with iperf3;
  * iperf3 throughput/loss/jitter/retransmits and the three bounded pcaps
    validate the measured effect and packet-level evidence.

Exit code 0 only if every check passes.
"""

import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'measurement'))

from iperf_summary import summarize       # noqa: E402
from pcap_summary import parse_pcap       # noqa: E402
from snapshot_parse import parse_flows    # noqa: E402

SWITCHES = ('s1', 's2', 's3')
EXPECTED_OUT = {'s1': 3, 's2': 2, 's3': 2}
DPID_SWITCH = {'0000000000000001': 's1',
               '0000000000000002': 's2',
               '0000000000000003': 's3'}
CLASSES = {
    'udp':  {'priority': 30, 'cookie': 0x554450, 'ip_proto': '17',
             'port_field': 'udp_dst'},
    'tcp':  {'priority': 20, 'cookie': 0x544350, 'ip_proto': '6',
             'port_field': 'tcp_dst'},
    'icmp': {'priority': 15, 'cookie': 0x49434d, 'ip_proto': '1',
             'port_field': None},
}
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


def tokens(text):
    return dict(re.findall(r'([A-Za-z0-9_-]+)=([^\s]+)', text))


def parse_records(lines, keyword):
    records = []
    marker = keyword + ' flow_id='
    for line in lines:
        idx = line.find(marker)
        if idx >= 0:
            records.append(tokens(line[idx + len(keyword):].strip()))
    return records


def proto_matches(value, expected):
    if value is None:
        return False
    text = str(value).lower()
    names = {'1': 'icmp', '6': 'tcp', '17': 'udp'}
    if text == names.get(str(expected)):
        return True
    return text in (str(expected), hex(int(expected)), '0x%x' % int(expected))


def main():
    if len(sys.argv) != 2:
        print('[a10] usage: a10_check.py RUN_DIR')
        return 2
    run_dir = sys.argv[1]
    required = ['result.json', 'controller-log.txt', 'flows-initial.txt',
                'flows-final.txt', 'iperf3-udp.json', 'iperf3-tcp.json',
                'iperf3-server-udp.txt', 'iperf3-server-tcp.txt',
                'ping-icmp.txt', 'icmp.pcap', 'udp.pcap', 'tcp.pcap']
    for name in required:
        path = os.path.join(run_dir, name)
        check(os.path.isfile(path) and os.path.getsize(path) > 0,
              '%s present' % name, path)
    if FAILS:
        print('\n### verdict\nA10 FAIL (missing files)')
        return 1

    result = json.load(open(os.path.join(run_dir, 'result.json')))
    params = result['parameters']
    macs = result.get('macs', {})
    check(macs == result.get('macs_after'),
          'host MACs stable across the classification run',
          '%r -> %r' % (macs, result.get('macs_after')))

    print('\n### controlled classes and controller decisions')
    log_lines = open(os.path.join(run_dir, 'controller-log.txt')).read().splitlines()
    classify = parse_records(log_lines, 'classify')
    policy = parse_records(log_lines, 'policy')
    states = parse_records(log_lines, 'flow-state')
    ground_truth = {entry['class']: entry for entry in result.get('ground_truth', [])}
    check(set(ground_truth) == {'icmp', 'tcp', 'udp'},
          'ground-truth classes are icmp/tcp/udp', str(sorted(ground_truth)))
    by_class = {}
    for decision in classify:
        by_class.setdefault(decision.get('class'), []).append(decision)
    check(len(classify) > 0, 'controller logged classification decisions',
          '%d' % len(classify))
    for cls in ('icmp', 'tcp', 'udp'):
        spec = CLASSES[cls]
        decisions = by_class.get(cls, [])
        check(len(decisions) >= 1, 'controller classified a %s flow' % cls,
              'decisions=%d' % len(decisions))
        for decision in decisions:
            check(proto_matches(decision.get('ip_proto'), spec['ip_proto']),
                  '%s decision carries ip_proto=%s' % (cls, spec['ip_proto']),
                  str(decision))
            check(decision.get('src') == '10.0.0.1'
                  and decision.get('dst') == '10.0.0.4',
                  '%s decision carries the h1->h4 endpoints' % cls)
            check(decision.get('eth_type') in ('0x0800', '0x800'),
                  '%s decision carries eth_type IPv4' % cls,
                  str(decision.get('eth_type')))
            check(int(decision.get('size', 0)) > 0,
                  '%s decision carries the sampled packet size' % cls)
            if spec['port_field']:
                check(decision.get('dport') == '5201',
                      '%s decision carries dport 5201' % cls,
                      str(decision.get('dport')))
        check(ground_truth.get(cls, {}).get('expected_ip_proto')
              == int(spec['ip_proto']),
              '%s classification matches the generator ground truth' % cls)
    wrong = [decision for decision in classify
             if decision.get('class') in CLASSES
             and not proto_matches(decision.get('ip_proto'),
                                   CLASSES[decision['class']]['ip_proto'])]
    check(not wrong, 'no decision contradicts its header evidence',
          str(wrong[:2]))

    print('\n### per-flow controller state')
    for cls in ('icmp', 'tcp', 'udp'):
        cls_states = [state for state in states if state.get('class') == cls]
        check(len(cls_states) >= 1, '%s has per-flow state records' % cls)
        check(any(int(state.get('hits', 0)) >= 1
                  and int(state.get('bytes', 0)) > 0 for state in cls_states),
              '%s state records hits and bytes' % cls)
        check(any(state.get('sizes') and 'duration_ms' in state
                  and 'last_interval_ms' in state for state in cls_states),
              '%s state records sizes, timing and duration' % cls)
        if cls_states:
            last = cls_states[-1]
            print('  %s: hits=%s bytes=%s sizes=%s duration_ms=%s'
                  % (cls, last.get('hits'), last.get('bytes'),
                     last.get('sizes'), last.get('duration_ms')))

    print('\n### policy decisions')
    for cls, spec in CLASSES.items():
        cls_policy = [entry for entry in policy if entry.get('class') == cls]
        dpids = {entry.get('dpid') for entry in cls_policy}
        check(dpids == set(DPID_SWITCH),
              '%s policy installed on all three switches' % cls, str(dpids))
        for entry in cls_policy:
            switch = DPID_SWITCH.get(entry.get('dpid'))
            check(int(entry.get('priority', -1)) == spec['priority'],
                  '%s policy priority %d' % (cls, spec['priority']),
                  str(entry.get('priority')))
            check(int(entry.get('cookie', '0'), 16) == spec['cookie'],
                  '%s policy cookie 0x%06x' % (cls, spec['cookie']),
                  str(entry.get('cookie')))
            if switch:
                check(entry.get('out_port') == str(EXPECTED_OUT[switch])
                      and entry.get('action') == 'output:%d' % EXPECTED_OUT[switch],
                      '%s policy forwards out port %d on %s'
                      % (cls, EXPECTED_OUT[switch], switch),
                      str(entry))

    print('\n### flow-table changes and differentiated rules')
    initial = parse_flows(open(os.path.join(run_dir, 'flows-initial.txt')).read())
    final = parse_flows(open(os.path.join(run_dir, 'flows-final.txt')).read())
    for switch in SWITCHES:
        non_miss = [entry for entry in initial.get(switch, [])
                    if (entry['priority'] or 0) > 0]
        check(not non_miss,
              '%s initial table holds only the table-miss rule' % switch,
              str([entry['line'] for entry in non_miss[:1]]))
    settle = result.get('flow_settle', {})
    check(settle.get('stable') is True,
          'class-rule counters stabilized across the switches',
          str((settle.get('history') or [{}])[-1]))
    rule_counters = {}
    for cls, spec in CLASSES.items():
        counters = {}
        for switch in SWITCHES:
            found = None
            for entry in final.get(switch, []):
                if (entry['priority'] == spec['priority']
                        and proto_matches(entry.get('ip_proto'), spec['ip_proto'])
                        and entry.get('ipv4_src') == '10.0.0.1'
                        and entry.get('ipv4_dst') == '10.0.0.4'
                        and entry.get('actions') == 'output:%d' % EXPECTED_OUT[switch]
                        and entry.get('cookie')
                        and int(entry['cookie'], 16) == spec['cookie']
                        and (spec['port_field'] is None
                             or entry.get(spec['port_field']) == '5201')):
                    found = entry
                    break
            check(found is not None,
                  '%s class rule priority %d on %s -> output:%d'
                  % (cls, spec['priority'], switch, EXPECTED_OUT[switch]))
            if found:
                check(found['n_packets'] > 0 and found['n_bytes'] > 0,
                      '%s rule on %s has positive counters' % (cls, switch),
                      '%d pkts' % found['n_packets'])
                counters[switch] = (found['n_packets'], found['n_bytes'])
        rule_counters[cls] = counters
        if len(counters) == 3:
            check(len({value[0] for value in counters.values()}) == 1,
                  '%s rule packet counters equal on s1/s2/s3' % cls,
                  str({key: value[0] for key, value in counters.items()}))
            check(len({value[1] for value in counters.values()}) == 1,
                  '%s rule byte counters equal on s1/s2/s3' % cls,
                  str({key: value[1] for key, value in counters.items()}))
            print('  %s rule counters (packets): %s'
                  % (cls, {key: value[0] for key, value in counters.items()}))
    priorities = sorted({entry['priority'] for switch in SWITCHES
                         for entry in final.get(switch, [])
                         if entry['priority'] and entry['priority'] > 0})
    check({15, 20, 30}.issubset(set(priorities)),
          'distinct class priorities 15/20/30 present in the tables',
          str(priorities))

    print('\n### iperf3 validation and measured evaluation')
    raw_udp = json.load(open(os.path.join(run_dir, 'iperf3-udp.json')))
    raw_tcp = json.load(open(os.path.join(run_dir, 'iperf3-tcp.json')))
    udp = summarize(raw_udp, 'udp')
    tcp = summarize(raw_tcp, 'tcp')
    stored_udp = result.get('iperf3', {}).get('udp', {})
    stored_tcp = result.get('iperf3', {}).get('tcp', {})
    check(abs(stored_udp.get('received_mbit', -1) - udp['received_mbit']) < 1e-6,
          'stored UDP metrics match the raw iperf3 JSON')
    check(abs(stored_tcp.get('received_mbit', -1) - tcp['received_mbit']) < 1e-6,
          'stored TCP metrics match the raw iperf3 JSON')
    udp_rate = params['udp_rate_mbit']
    tcp_rate = params['tcp_rate_mbit']
    check(0.90 * udp_rate <= udp['received_mbit'] <= 1.05 * udp_rate,
          'UDP throughput close to the offered rate',
          '%.3f vs %d' % (udp['received_mbit'], udp_rate))
    check(udp['jitter_ms'] is not None, 'UDP jitter recorded')
    check(udp['lost_percent'] is not None and udp['lost_percent'] <= 1.0,
          'UDP loss recorded and bounded', str(udp['lost_percent']))
    check(tcp['retransmits'] is not None, 'TCP retransmits recorded')
    check(0.80 * tcp_rate <= tcp['received_mbit'] <= 1.10 * tcp_rate,
          'TCP throughput close to the offered rate',
          '%.3f vs %d' % (tcp['received_mbit'], tcp_rate))
    print('# udp: offered %.3f Mbit/s, received %.3f Mbit/s, jitter %.4f ms, '
          'lost %s/%s (%.4f %%)'
          % (udp['offered_mbit'], udp['received_mbit'], udp['jitter_ms'],
             udp['lost_packets'], udp['packets'], udp['lost_percent']))
    print('# tcp: sent %.3f Mbit/s, received %.3f Mbit/s, retransmits %s'
          % (tcp['offered_mbit'], tcp['received_mbit'], tcp['retransmits']))
    udp_rule_pkts = rule_counters.get('udp', {}).get('s1', (None, None))[0]
    if udp_rule_pkts is not None and udp.get('packets'):
        tol = max(5, int(0.005 * udp['packets']))
        check(abs(udp_rule_pkts - udp['packets']) <= tol,
              'UDP class rule counter matches the iperf3 UDP datagram count',
              'rule %d vs iperf3 %d' % (udp_rule_pkts, udp['packets']))
        print('# cross-check: UDP class rule=%d packets vs iperf3=%d datagrams'
              % (udp_rule_pkts, udp['packets']))

    print('\n### packet-level evidence')
    icmp_cap = parse_pcap(
        os.path.join(run_dir, 'icmp.pcap'),
        {'proto': 'icmp', 'src_ip': '10.0.0.1', 'dst_ip': '10.0.0.4'})
    check(icmp_cap['count'] == params['icmp_count'] * 2,
          'ICMP capture bounded at %d request+reply packets' % (params['icmp_count'] * 2),
          'count=%d' % icmp_cap['count'])
    check(set(icmp_cap['protocols']) == {'icmp'},
          'ICMP capture contains only ICMP', str(icmp_cap['protocols']))
    check(icmp_cap['matching_filter'] == params['icmp_count'],
          'ICMP capture holds the h1->h4 echo requests',
          '%d/%d' % (icmp_cap['matching_filter'], icmp_cap['count']))
    udp_cap = parse_pcap(
        os.path.join(run_dir, 'udp.pcap'),
        {'proto': 'udp', 'src_ip': '10.0.0.1', 'dst_ip': '10.0.0.4',
         'dst_port': params['port']})
    check(udp_cap['count'] == params['pcap_limit'],
          'UDP capture bounded at %d packets' % params['pcap_limit'],
          'count=%d' % udp_cap['count'])
    check(udp_cap['count'] > 0 and udp_cap['matching_filter'] == udp_cap['count'],
          'UDP capture matches only the selected flow',
          '%d/%d' % (udp_cap['matching_filter'], udp_cap['count']))
    check(set(udp_cap['protocols']) == {'udp'}
          and set(udp_cap['dst_ports']) == {str(params['port'])},
          'UDP capture protocol/port verified',
          '%s %s' % (udp_cap['protocols'], udp_cap['dst_ports']))
    data_packets = int(udp_cap['payload_sizes'].get(
        str(params.get('udp_length_bytes', 1470)), 0))
    check(data_packets >= udp_cap['count'] - 5,
          'UDP capture payload is %s B apart from the iperf3 probe'
          % params.get('udp_length_bytes', 1470),
          str(udp_cap['payload_sizes']))
    tcp_cap = parse_pcap(
        os.path.join(run_dir, 'tcp.pcap'),
        {'proto': 'tcp', 'src_ip': '10.0.0.1', 'dst_ip': '10.0.0.4',
         'dst_port': params['port']})
    check(tcp_cap['count'] == params['tcp_pcap_limit'],
          'TCP capture bounded at %d packets' % params['tcp_pcap_limit'],
          'count=%d' % tcp_cap['count'])
    check(tcp_cap['count'] > 0 and tcp_cap['matching_filter'] == tcp_cap['count'],
          'TCP capture matches only the selected flow',
          '%d/%d' % (tcp_cap['matching_filter'], tcp_cap['count']))
    check(set(tcp_cap['protocols']) == {'tcp'}
          and set(tcp_cap['dst_ports']) == {str(params['port'])},
          'TCP capture protocol/port verified',
          '%s %s' % (tcp_cap['protocols'], tcp_cap['dst_ports']))
    print('# pcap icmp: %d pkts; udp: %d pkts (%.2f MiB); tcp: %d pkts (%.2f MiB)'
          % (icmp_cap['count'], udp_cap['count'],
             udp_cap['file_size_bytes'] / 1048576.0, tcp_cap['count'],
             tcp_cap['file_size_bytes'] / 1048576.0))

    print('\n### verdict')
    if FAILS == 0:
        print('A10 PASS')
        return 0
    print('A10 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    sys.exit(main())
