#!/usr/bin/python3
"""A10 — traffic classification and differentiated SDN policy experiment.

Runs three controlled ground-truth classes through the reference topology with
the classifier controller app (controller/classify_policy.py):

    icmp : ping -c 3 h1 -> h4
    udp  : iperf3 -u -b <rate>M -l 1470 -t <duration> h1 -> h4 (port 5201)
    tcp  : iperf3 -b <rate>M -t <duration> h1 -> h4 (port 5201)

It records the controller decision log, initial/final flow tables, bounded
pcaps for each class, iperf3 JSON results and per-class rule counters in one
experiment directory. Runs as root, normally through scripts/verify-a10.sh.
"""

import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import time
import traceback
from datetime import datetime, timezone
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'topology'))
sys.path.insert(0, HERE)

from mininet.link import TCLink                       # noqa: E402
from mininet.log import setLogLevel                   # noqa: E402
from mininet.net import Mininet                       # noqa: E402
from mininet.node import OVSSwitch, RemoteController  # noqa: E402

from scenario_a import HOSTS, LINK_OPTS, ScenarioATopo  # noqa: E402
from iperf_summary import summarize, target_settings     # noqa: E402
from pcap_summary import parse_pcap                      # noqa: E402
from snapshot_parse import parse_flows                    # noqa: E402
from run_experiment import (start_capture, stop_capture,  # noqa: E402
                            wait_for_listener, _capture_alive)

CONTROLLER = 'scenario-a-osken'
OF_PORT = 6633
SRC_HOST, DST_HOST = 'h1', 'h4'
SRC_IP, DST_IP = '10.0.0.1', '10.0.0.4'
PORT = 5201
SWITCHES = ('s1', 's2', 's3')
EXPECTED_PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))


def fail(msg, code=1):
    print('[exp] ERROR: %s' % msg, file=sys.stderr)
    sys.exit(code)


def docker_logs():
    result = subprocess.run(['docker', 'logs', CONTROLLER],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True)
    return result.stdout


def controller_cmd():
    result = subprocess.run(
        ['docker', 'inspect', '-f', '{{json .Config.Cmd}}', CONTROLLER],
        capture_output=True, text=True)
    return result.stdout.strip()


def dump_flows_all(net):
    chunks = []
    for switch in SWITCHES:
        out = net.get(switch).cmd(
            'ovs-ofctl --no-names -O OpenFlow13 dump-flows %s' % switch)
        chunks.append('=== %s ===\n%s\n' % (switch, out.strip()))
    return ''.join(chunks)


def class_counts(net):
    parsed = parse_flows(dump_flows_all(net))
    counts = {}
    for switch in SWITCHES:
        for priority in (30, 20, 15):
            value = None
            for entry in parsed.get(switch, []):
                if entry['priority'] == priority:
                    value = entry['n_packets']
                    break
            counts['%s:%d' % (switch, priority)] = value
    return counts


def settle_class_stats(net, max_wait=2.5, interval=0.15):
    """Wait until the class-rule counters are equal and stable on all switches."""
    started = time.time()
    deadline = started + max_wait
    history = []
    previous = None
    stable = False
    while True:
        counts = class_counts(net)
        history.append({'epoch': round(time.time(), 6), 'counts': counts})
        equal = (None not in counts.values() and all(
            len({counts['%s:%d' % (switch, priority)]
                 for switch in SWITCHES}) == 1
            for priority in (30, 20, 15)))
        if previous is not None and counts == previous and equal:
            stable = True
            break
        previous = counts
        if time.time() >= deadline:
            break
        time.sleep(interval)
    return {
        'stable': stable,
        'waited_s': round(time.time() - started, 3),
        'max_wait_s': max_wait,
        'poll_interval_s': interval,
        'history': history,
    }


def ping_loss_percent(text):
    match = re.search(r'(\d+(?:\.\d+)?)% packet loss', text)
    return float(match.group(1)) if match else None


def run_server(h4, logfile):
    if os.path.exists(logfile):
        os.remove(logfile)
    h4.cmd('iperf3 -s -1 -p %d --logfile %s >/dev/null 2>&1 &'
           % (PORT, shlex.quote(logfile)))
    if not wait_for_listener(h4, PORT):
        raise RuntimeError('iperf3 server did not listen on h4:%d' % PORT)


def stop_server(h4):
    time.sleep(0.4)
    h4.cmd("pkill -f %s || true"
           % shlex.quote('iperf3 -s -1 -p %d' % PORT))


def run_client(h1, client_args, json_path):
    if os.path.exists(json_path):
        os.remove(json_path)
    cmd = ['timeout', '60', 'iperf3'] + client_args + ['-J', '--logfile', json_path]
    cmdline = ' '.join(shlex.quote(part) for part in cmd)
    out = h1.cmd('%s >/dev/null 2>&1; echo IPERF_RC=$?' % cmdline)
    match = re.search(r'IPERF_RC=(\d+)', out)
    rc = int(match.group(1)) if match else -1
    if rc != 0:
        raise RuntimeError('iperf3 client exited %d: %s' % (rc, cmdline))
    for _ in range(25):
        if os.path.exists(json_path) and os.path.getsize(json_path) > 0:
            break
        time.sleep(0.2)
    with open(json_path) as handle:
        return json.load(handle), cmdline


def main():
    parser = argparse.ArgumentParser(description='A10 classification experiment')
    parser.add_argument('--out', required=True)
    parser.add_argument('--duration', type=int, default=6)
    parser.add_argument('--udp-rate', type=int, default=20)
    parser.add_argument('--tcp-rate', type=int, default=20)
    parser.add_argument('--icmp-count', type=int, default=3)
    parser.add_argument('--pcap-limit', type=int, default=2000)
    parser.add_argument('--tcp-pcap-limit', type=int, default=200)
    args = parser.parse_args()

    if os.geteuid() != 0:
        fail('must run as root: sudo %s' % sys.argv[0], 2)
    if 'classify_policy.py' not in controller_cmd():
        fail('controller is not running classify_policy.py; start it with '
             'scenario-a-sdn/scripts/up-controller.sh --app classify_policy.py', 2)
    if os.path.exists(args.out) and os.listdir(args.out):
        fail('output directory already has files: %s' % args.out)
    os.makedirs(args.out, exist_ok=True)

    before_log = docker_logs()
    active_captures = []
    net = None
    try:
        setLogLevel('warning')
        net = Mininet(
            topo=ScenarioATopo(),
            switch=partial(OVSSwitch, protocols='OpenFlow13', failMode='secure'),
            controller=partial(RemoteController, ip='127.0.0.1', port=OF_PORT),
            link=TCLink, build=False)
        net.build()
        net.start()
        if not net.waitConnected(timeout=20):
            raise RuntimeError('switches did not connect in 20 s')
        h1, h4 = net.get(SRC_HOST), net.get(DST_HOST)
        macs = {'h1': h1.MAC(), 'h4': h4.MAC()}

        initial_flows = dump_flows_all(net)
        with open(os.path.join(args.out, 'flows-initial.txt'), 'w') as handle:
            handle.write(initial_flows)

        # --- class icmp: ping h1 -> h4 ---------------------------------
        capture = start_capture(h1, args.out, args.icmp_count * 2,
                                'icmp and host %s' % DST_IP, prefix='icmp')
        active_captures.append(capture)
        ping_out = h1.cmd('ping -c %d -W 1 %s' % (args.icmp_count, DST_IP))
        # tcpdump exits on its -c limit; wait for it to drain the last packets.
        deadline = time.time() + 2.0
        while time.time() < deadline and _capture_alive(capture['pid']):
            time.sleep(0.1)
        time.sleep(0.1)
        stop_capture(capture)
        active_captures.remove(capture)
        with open(os.path.join(args.out, 'ping-icmp.txt'), 'w') as handle:
            handle.write(ping_out)
        loss = ping_loss_percent(ping_out)
        if loss is None or loss != 0:
            raise RuntimeError('ICMP ping failed (loss=%r)' % loss)
        time.sleep(0.3)

        # --- class tcp: iperf3 TCP h1 -> h4 ----------------------------
        capture = start_capture(
            h1, args.out, args.tcp_pcap_limit,
            'tcp and dst host %s and dst port %d' % (DST_IP, PORT), prefix='tcp')
        active_captures.append(capture)
        run_server(h4, os.path.join(args.out, 'iperf3-server-tcp.txt'))
        tcp_raw, tcp_cmd = run_client(
            h1, ['-c', DST_IP, '-p', str(PORT), '-b', '%dM' % args.tcp_rate,
                 '-t', str(args.duration)],
            os.path.join(args.out, 'iperf3-tcp.json'))
        stop_capture(capture)
        active_captures.remove(capture)
        stop_server(h4)
        tcp_metrics = summarize(tcp_raw, 'tcp')

        # --- class udp: iperf3 UDP h1 -> h4 ----------------------------
        capture = start_capture(
            h1, args.out, args.pcap_limit,
            'udp and dst host %s and dst port %d' % (DST_IP, PORT), prefix='udp')
        active_captures.append(capture)
        run_server(h4, os.path.join(args.out, 'iperf3-server-udp.txt'))
        udp_raw, udp_cmd = run_client(
            h1, ['-c', DST_IP, '-p', str(PORT), '-u', '-b', '%dM' % args.udp_rate,
                 '-l', '1470', '-t', str(args.duration)],
            os.path.join(args.out, 'iperf3-udp.json'))
        stop_capture(capture)
        active_captures.remove(capture)
        stop_server(h4)
        udp_metrics = summarize(udp_raw, 'udp')

        # Let OVS flow stats catch up, then record the final flow tables.
        settle = settle_class_stats(net)
        final_flows = dump_flows_all(net)
        with open(os.path.join(args.out, 'flows-final.txt'), 'w') as handle:
            handle.write(final_flows)
        macs_after = {'h1': h1.MAC(), 'h4': h4.MAC()}
    except Exception:                       # noqa: BLE001 - gate reports failure
        traceback.print_exc()
        return 1
    finally:
        for capture in list(active_captures):
            try:
                stop_capture(capture)
            except Exception:               # noqa: BLE001 - teardown best effort
                traceback.print_exc()
        if net is not None:
            try:
                net.stop()
            except Exception:               # noqa: BLE001 - teardown best effort
                traceback.print_exc()

    after_log = docker_logs()
    new_log = after_log[len(before_log):] if after_log.startswith(before_log) else after_log
    with open(os.path.join(args.out, 'controller-log.txt'), 'w') as handle:
        handle.write(new_log)

    def pcap_info(name, expect):
        path = os.path.join(args.out, name)
        if not os.path.isfile(path):
            raise RuntimeError('missing capture %s' % path)
        summary = parse_pcap(path, expect)
        summary.pop('path', None)
        summary['file'] = name
        return summary

    captures = {
        'icmp': pcap_info('icmp.pcap', {'proto': 'icmp', 'src_ip': SRC_IP,
                                        'dst_ip': DST_IP}),
        'udp': pcap_info('udp.pcap', {'proto': 'udp', 'src_ip': SRC_IP,
                                      'dst_ip': DST_IP, 'dst_port': PORT}),
        'tcp': pcap_info('tcp.pcap', {'proto': 'tcp', 'src_ip': SRC_IP,
                                      'dst_ip': DST_IP, 'dst_port': PORT}),
    }

    parsed_final = parse_flows(final_flows)
    class_rules = {}
    for switch in SWITCHES:
        class_rules[switch] = [
            {key: entry.get(key) for key in
             ('priority', 'cookie', 'eth_type', 'ip_proto', 'ipv4_src',
              'ipv4_dst', 'tcp_dst', 'udp_dst', 'in_port', 'n_packets',
              'n_bytes', 'actions')}
            for entry in parsed_final.get(switch, [])
            if entry['priority'] in (30, 20, 15)]

    result = {
        'run_id': os.path.basename(os.path.abspath(args.out)),
        'generated_utc': datetime.now(timezone.utc).isoformat(timespec='seconds'),
        'parameters': {
            'duration_s': args.duration,
            'udp_rate_mbit': args.udp_rate,
            'tcp_rate_mbit': args.tcp_rate,
            'icmp_count': args.icmp_count,
            'pcap_limit': args.pcap_limit,
            'tcp_pcap_limit': args.tcp_pcap_limit,
            'port': PORT,
            'udp_length_bytes': 1470,
        },
        'topology': {
            'controller': CONTROLLER,
            'controller_app': 'classify_policy.py',
            'of_port': OF_PORT,
            'hosts': dict((name, ip.split('/')[0]) for name, ip in HOSTS),
            'link_opts': LINK_OPTS,
            'expected_path': [list(step) for step in EXPECTED_PATH],
        },
        'macs': macs,
        'macs_after': macs_after,
        'ground_truth': [
            {'class': 'icmp', 'expected_ip_proto': 1,
             'generator': 'ping -c %d %s' % (args.icmp_count, DST_IP)},
            {'class': 'udp', 'expected_ip_proto': 17, 'expected_dport': PORT,
             'generator': 'iperf3 -u -b %dM -l 1470 -t %d'
                          % (args.udp_rate, args.duration)},
            {'class': 'tcp', 'expected_ip_proto': 6, 'expected_dport': PORT,
             'generator': 'iperf3 -b %dM -t %d'
                          % (args.tcp_rate, args.duration)},
        ],
        'ping': {'loss_percent': loss},
        'iperf3': {'udp': udp_metrics, 'tcp': tcp_metrics},
        'iperf3_commands': {'udp': udp_cmd, 'tcp': tcp_cmd},
        'captures': captures,
        'class_rules': class_rules,
        'flow_settle': settle,
        'files': {
            'controller_log': 'controller-log.txt',
            'flows_initial': 'flows-initial.txt',
            'flows_final': 'flows-final.txt',
            'ping_log': 'ping-icmp.txt',
            'iperf3_udp_json': 'iperf3-udp.json',
            'iperf3_tcp_json': 'iperf3-tcp.json',
            'pcap_icmp': 'icmp.pcap',
            'pcap_udp': 'udp.pcap',
            'pcap_tcp': 'tcp.pcap',
        },
    }
    with open(os.path.join(args.out, 'result.json'), 'w') as handle:
        json.dump(result, handle, indent=2, sort_keys=True)
        handle.write('\n')

    print('[exp] classification run: icmp ping loss %.1f %%; udp received %.3f '
          'Mbit/s (%s/%s lost); tcp received %.3f Mbit/s (%s retransmits)'
          % (loss, udp_metrics['received_mbit'], udp_metrics['lost_packets'],
             udp_metrics['packets'], tcp_metrics['received_mbit'],
             tcp_metrics['retransmits']))
    print('[exp] class rules: %s'
          % json.dumps(dict((sw, [(r['priority'], r['ip_proto'], r['n_packets'])
                                  for r in rules])
                            for sw, rules in class_rules.items())))
    return 0


if __name__ == '__main__':
    sys.exit(main())
