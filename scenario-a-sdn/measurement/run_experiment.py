#!/usr/bin/python3
"""A7 — one controlled traffic experiment between h1 and h4.

Builds the frozen Scenario A topology with the OS-Ken controller in secure
OpenFlow 1.3 mode, establishes the learned path h1-s1-s2-s3-h4 with a short
ping, runs one iperf3 test (TCP or UDP) at the requested offered rate and
writes a self-contained experiment directory:

    result.json          parameters, topology contract, observed metrics
    iperf3-client.json   raw iperf3 -J output
    iperf3-server.txt    server-side log
    ping-learning.txt    ping that populated the learning-switch flows
    summary.txt          human-readable one-run summary

Runs as root (Mininet requirement), normally through measurement/experiment.sh.

Exit codes: 0 ok, 2 preconditions, 1 experiment failure.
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
from snapshot_parse import parse_flows, find_unicast_flow  # noqa: E402

CONTROLLER = 'scenario-a-osken'
OF_PORT = 6633
SRC_HOST, DST_HOST = 'h1', 'h4'
SRC_IP, DST_IP = '10.0.0.1', '10.0.0.4'
SWITCHES = ('s1', 's2', 's3')
EXPECTED_PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))


def iso_utc(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(
        timespec='milliseconds')


def take_snapshot(net, kind, outdir, label):
    """Dump flows or ports from all three switches into one labelled file."""
    path = os.path.join(outdir, '%s-%s.txt' % (kind, label))
    started = time.time()
    chunks = []
    for name in SWITCHES:
        out = net.get(name).cmd(
            'ovs-ofctl --no-names -O OpenFlow13 dump-%s %s' % (kind, name))
        chunks.append('=== %s ===\n%s\n' % (name, out.strip()))
    finished = time.time()
    with open(path, 'w') as handle:
        handle.write(''.join(chunks))
    return {
        'file': os.path.basename(path),
        'started_epoch': round(started, 6),
        'finished_epoch': round(finished, 6),
        'started_utc': iso_utc(started),
        'finished_utc': iso_utc(finished),
    }


def _capture_alive(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    try:
        with open('/proc/%d/stat' % pid) as handle:
            return handle.read().split()[2] != 'Z'
    except OSError:
        return False


def start_capture(host, outdir, limit, filter_expr, prefix='capture', timeout=5.0):
    """Start a bounded tcpdump on the host interface (A8/A10 observability)."""
    pcap = os.path.join(outdir, '%s.pcap' % prefix)
    log = os.path.join(outdir, '%s-tcpdump.log' % prefix)
    pidfile = os.path.join(outdir, '%s.pid' % prefix)
    for path in (pcap, log, pidfile):
        if os.path.exists(path):
            os.remove(path)
    iface = host.defaultIntf().name
    started = time.time()
    host.cmd('tcpdump -i %s --immediate-mode -U -n -c %d -w %s %s > %s 2>&1 & echo $! > %s'
             % (iface, limit, shlex.quote(pcap), shlex.quote(filter_expr),
                shlex.quote(log), shlex.quote(pidfile)))
    deadline = time.time() + timeout
    while time.time() < deadline:
        if os.path.exists(pidfile):
            raw = open(pidfile).read().strip()
            log_text = open(log).read() if os.path.exists(log) else ''
            if (raw.isdigit() and os.path.exists(pcap)
                    and os.path.getsize(pcap) >= 24
                    and 'listening on' in log_text):
                # tcpdump prints "listening on" once the filter is installed;
                # a short margin avoids losing the first generated packets.
                time.sleep(0.2)
                return {
                    'interface': iface,
                    'pcap_file': os.path.basename(pcap),
                    'log_file': os.path.basename(log),
                    'pid': int(raw),
                    'packets_limit': limit,
                    'filter': filter_expr,
                    'started_epoch': round(started, 6),
                    'started_utc': iso_utc(started),
                    'finished_epoch': None,
                    'finished_utc': None,
                }
        time.sleep(0.1)
    detail = open(log).read() if os.path.exists(log) else ''
    raise RuntimeError('tcpdump did not start on %s: %s' % (iface, detail))


def stop_capture(info, wait=3.0):
    """Ask tcpdump to flush and exit; SIGKILL only if it refuses."""
    pid = info.get('pid')
    if pid and _capture_alive(pid):
        try:
            os.kill(pid, 2)     # SIGINT: tcpdump flushes the last block
        except OSError:
            pass
        deadline = time.time() + wait
        while time.time() < deadline and _capture_alive(pid):
            time.sleep(0.1)
        if _capture_alive(pid):
            try:
                os.kill(pid, 9)
            except OSError:
                pass
    finished = time.time()
    info['finished_epoch'] = round(finished, 6)
    info['finished_utc'] = iso_utc(finished)


def read_flow_counts(net, src_mac, dst_mac):
    counts = {}
    for switch, in_port, out_port in EXPECTED_PATH:
        out = net.get(switch).cmd(
            'ovs-ofctl --no-names -O OpenFlow13 dump-flows %s' % switch)
        entries = parse_flows('=== %s ===\n%s\n' % (switch, out)).get(switch, [])
        entry = find_unicast_flow(entries, src_mac, dst_mac, in_port, out_port)
        counts[switch] = entry['n_packets'] if entry else None
    return counts


def settle_flow_stats(net, src_mac, dst_mac, max_wait=2.0, interval=0.15):
    """Wait until the OVS userspace flow counters catch up with the datapath.

    On this host `dump-flows` can lag the datapath by a few tens of ms right
    after traffic stops (while `dump-ports` is already fresh), so the three
    switches briefly disagree on the last packets in flight. Poll, bounded,
    until two consecutive reads are identical and equal on all three switches
    before taking the after snapshot; the full poll history is kept.
    """
    started = time.time()
    deadline = started + max_wait
    history = []
    previous = None
    stable = False
    while True:
        counts = read_flow_counts(net, src_mac, dst_mac)
        history.append({'epoch': round(time.time(), 6), 'counts': counts})
        values = list(counts.values())
        if (previous is not None and counts == previous
                and None not in values and len(set(values)) == 1):
            stable = True
            break
        previous = counts
        if time.time() >= deadline:
            break
        time.sleep(interval)
    finished = time.time()
    return {
        'stable': stable,
        'waited_s': round(finished - started, 3),
        'max_wait_s': max_wait,
        'poll_interval_s': interval,
        'history': history,
    }


def fail(msg, code=1):
    print('[exp] ERROR: %s' % msg, file=sys.stderr)
    sys.exit(code)


def controller_running():
    result = subprocess.run(
        ['docker', 'inspect', '-f', '{{.State.Running}}', CONTROLLER],
        capture_output=True, text=True)
    return result.stdout.strip() == 'true'


def ping_loss_percent(text):
    match = re.search(r'(\d+(?:\.\d+)?)% packet loss', text)
    return float(match.group(1)) if match else None


def wait_for_listener(host, port, timeout=10.0):
    deadline = time.time() + timeout
    pattern = re.compile(r':%d\b' % port)
    hex_port = '%04X' % port
    proc_pattern = re.compile(r':%s\s+[0-9A-F]+:[0-9A-F]+\s+0A\b' % hex_port, re.I)
    while time.time() < deadline:
        out = host.cmd('ss -ltn 2>/dev/null; cat /proc/net/tcp /proc/net/tcp6 2>/dev/null')
        if pattern.search(out) or proc_pattern.search(out):
            return True
        time.sleep(0.2)
    return False


def main():
    parser = argparse.ArgumentParser(description='Scenario A single traffic run')
    parser.add_argument('--proto', choices=('tcp', 'udp'), required=True)
    parser.add_argument('--rate', type=int, required=True,
                        help='offered rate in Mbit/s')
    parser.add_argument('--duration', type=int, default=10)
    parser.add_argument('--udp-length', type=int, default=1470,
                        help='UDP payload bytes per datagram (IPv4: 1470 fits 1500 MTU)')
    parser.add_argument('--port', type=int, default=5201)
    parser.add_argument('--observe', action='store_true',
                        help='add before/after flow+port snapshots and a bounded pcap (A8)')
    parser.add_argument('--pcap-limit', type=int, default=25000,
                        help='finite packet limit for the bounded capture')
    parser.add_argument('--pcap-filter', default=None,
                        help='override the tcpdump filter (default: the UDP flow)')
    parser.add_argument('--out', required=True)
    args = parser.parse_args()

    if os.geteuid() != 0:
        fail('must run as root: sudo %s' % sys.argv[0], 2)
    if not controller_running():
        fail('%s is not running; start it with scenario-a-sdn/scripts/up-controller.sh'
             % CONTROLLER, 2)
    if args.observe and args.proto != 'udp':
        fail('--observe is defined for the UDP reference flow (A8)', 2)
    if os.path.exists(args.out) and os.listdir(args.out):
        fail('output directory already has files: %s' % args.out)

    os.makedirs(args.out, exist_ok=True)
    client_json = os.path.join(args.out, 'iperf3-client.json')
    server_log = os.path.join(args.out, 'iperf3-server.txt')
    ping_log = os.path.join(args.out, 'ping-learning.txt')
    iperf_version = subprocess.run(['iperf3', '--version'], capture_output=True,
                                   text=True).stdout.splitlines()[0].strip()

    setLogLevel('warning')
    capture_info = None
    observability = None
    net = Mininet(
        topo=ScenarioATopo(),
        switch=partial(OVSSwitch, protocols='OpenFlow13', failMode='secure'),
        controller=partial(RemoteController, ip='127.0.0.1', port=OF_PORT),
        link=TCLink, build=False)
    try:
        net.build()
        net.start()
        if not net.waitConnected(timeout=20):
            raise RuntimeError('switches did not connect to the controller in 20 s')

        h1, h4 = net.get(SRC_HOST), net.get(DST_HOST)
        macs = {'h1': h1.MAC(), 'h4': h4.MAC()}

        # Populate the learning-switch path; without it the first data packets
        # would be flooded and the measurement would include discovery.
        ping_out = h1.cmd('ping -c 3 -W 1 %s' % DST_IP)
        with open(ping_log, 'w') as handle:
            handle.write(ping_out)
        loss = ping_loss_percent(ping_out)
        if loss is None:
            raise RuntimeError('ping to %s produced no loss line' % DST_IP)
        if loss != 0:
            raise RuntimeError('learning ping lost %.1f %%' % loss)
        time.sleep(0.3)

        if args.observe:
            observability = {}
            observability['flows_before'] = take_snapshot(
                net, 'flows', args.out, 'before')
            observability['ports_before'] = take_snapshot(
                net, 'ports', args.out, 'before')

        server_cmd = 'iperf3 -s -1 -p %d --logfile %s >/dev/null 2>&1 &' % (
            args.port, shlex.quote(server_log))
        h4.cmd(server_cmd)
        if not wait_for_listener(h4, args.port):
            raise RuntimeError('iperf3 server did not listen on h4:%d' % args.port)

        if args.observe:
            filter_expr = args.pcap_filter or (
                'udp and src host %s and dst host %s and dst port %d'
                % (SRC_IP, DST_IP, args.port))
            capture_info = start_capture(h1, args.out, args.pcap_limit,
                                         filter_expr)

        client = ['timeout', str(args.duration + 30), 'iperf3',
                  '-c', DST_IP, '-p', str(args.port),
                  '-t', str(args.duration), '-b', '%dM' % args.rate]
        if args.proto == 'udp':
            client += ['-u', '-l', str(args.udp_length)]
        client += ['-J', '--logfile', client_json]
        cmdline = ' '.join(shlex.quote(part) for part in client)
        traffic_started = time.time()
        out = h1.cmd('%s >/dev/null 2>&1; echo IPERF_RC=$?' % cmdline)
        traffic_finished = time.time()
        match = re.search(r'IPERF_RC=(\d+)', out)
        client_rc = int(match.group(1)) if match else -1
        traffic = {
            'started_epoch': round(traffic_started, 6),
            'finished_epoch': round(traffic_finished, 6),
            'started_utc': iso_utc(traffic_started),
            'finished_utc': iso_utc(traffic_finished),
        }

        # Record the post-traffic state after flow stats have caught up.
        if args.observe:
            if capture_info is not None:
                stop_capture(capture_info)
            observability['flow_settle'] = settle_flow_stats(
                net, macs['h1'], macs['h4'])
            observability['flows_after'] = take_snapshot(
                net, 'flows', args.out, 'after')
            observability['ports_after'] = take_snapshot(
                net, 'ports', args.out, 'after')
            observability['macs_after'] = {'h1': h1.MAC(), 'h4': h4.MAC()}
            observability['traffic'] = traffic

        # Let the server flush its log and exit (-1 after one test).
        for _ in range(25):
            if os.path.exists(client_json) and os.path.getsize(client_json) > 0:
                break
            time.sleep(0.2)
        time.sleep(0.5)
        h4.cmd("pkill -f %s || true"
               % shlex.quote('iperf3 -s -1 -p %d' % args.port))

        if client_rc != 0:
            raise RuntimeError('iperf3 client exited with %d' % client_rc)
        if not os.path.exists(client_json):
            raise RuntimeError('iperf3 client JSON missing: %s' % client_json)

        with open(client_json) as handle:
            data = json.load(handle)
        metrics = summarize(data, args.proto)
        settings = target_settings(data)

        files = {
            'iperf3_client_json': 'iperf3-client.json',
            'iperf3_server_log': 'iperf3-server.txt',
            'ping_log': 'ping-learning.txt',
        }
        if observability is not None:
            for label in ('flows_before', 'ports_before',
                          'flows_after', 'ports_after'):
                files[label] = observability[label]['file']
            files['capture_pcap'] = capture_info['pcap_file']
            files['tcpdump_log'] = capture_info['log_file']
            b_start = min(observability['flows_before']['started_epoch'],
                          observability['ports_before']['started_epoch'])
            b_end = max(observability['flows_before']['finished_epoch'],
                        observability['ports_before']['finished_epoch'])
            a_start = min(observability['flows_after']['started_epoch'],
                          observability['ports_after']['started_epoch'])
            a_end = max(observability['flows_after']['finished_epoch'],
                        observability['ports_after']['finished_epoch'])
            observability['capture'] = capture_info
            observability['observation_started_epoch'] = round(b_start, 6)
            observability['observation_finished_epoch'] = round(a_end, 6)
            observability['observation_interval_s'] = round(
                (a_start + a_end) / 2.0 - (b_start + b_end) / 2.0, 6)

        result = {
            'run_id': os.path.basename(os.path.abspath(args.out)),
            'generated_utc': datetime.now(timezone.utc).isoformat(timespec='seconds'),
            'parameters': {
                'protocol': args.proto,
                'offered_mbit_target': args.rate,
                'duration_s': args.duration,
                'port': args.port,
                'udp_length_bytes': args.udp_length if args.proto == 'udp' else None,
                'iperf3_version': iperf_version,
                'client_command': cmdline,
                'iperf3_test_start': settings,
            },
            'topology': {
                'controller': CONTROLLER,
                'of_port': OF_PORT,
                'dpid_switches': ['0000000000000001', '0000000000000002', '0000000000000003'],
                'hosts': dict((name, ip.split('/')[0]) for name, ip in HOSTS),
                'link_opts': LINK_OPTS,
                'expected_path': [list(step) for step in EXPECTED_PATH],
            },
            'macs': macs,
            'ping_learning': {'loss_percent': loss, 'file': 'ping-learning.txt'},
            'client_rc': client_rc,
            'metrics': metrics,
            'observability': observability,
            'files': files,
        }
        with open(os.path.join(args.out, 'result.json'), 'w') as handle:
            json.dump(result, handle, indent=2, sort_keys=True)
            handle.write('\n')

        if args.proto == 'udp':
            detail = ('offered %.3f Mbit/s, received %.3f Mbit/s, jitter %.3f ms, '
                      'lost %s/%s (%.4f %%)'
                      % (metrics['offered_mbit'], metrics['received_mbit'],
                         metrics['jitter_ms'], metrics['lost_packets'],
                         metrics['packets'], metrics['lost_percent']))
        else:
            detail = ('sent %.3f Mbit/s, received %.3f Mbit/s, retransmits %s'
                      % (metrics['offered_mbit'], metrics['received_mbit'],
                         metrics['retransmits']))
        with open(os.path.join(args.out, 'summary.txt'), 'w') as handle:
            handle.write(
                'run_id: %s\nprotocol: %s\ntarget: %d Mbit/s for %d s\n'
                'iperf3: %s\nh1 mac: %s -> h4 mac: %s\nlearning ping loss: %.1f %%\n%s\n'
                % (result['run_id'], args.proto, args.rate, args.duration,
                   iperf_version, macs['h1'], macs['h4'], loss, detail))
            if observability is not None:
                handle.write(
                    'snapshots: before flows/ports %s / %s; after %s / %s\n'
                    'observation interval: %.3f s (midpoints of flow+port snapshots)\n'
                    'bounded pcap: %s (%d packets max, filter: %s)\n'
                    % (observability['flows_before']['started_utc'],
                       observability['ports_before']['started_utc'],
                       observability['flows_after']['started_utc'],
                       observability['ports_after']['started_utc'],
                       observability['observation_interval_s'],
                       capture_info['pcap_file'], capture_info['packets_limit'],
                       capture_info['filter']))
        print('[exp] %s %d Mbit/s: %s' % (args.proto, args.rate, detail))
        return 0
    except Exception:                       # noqa: BLE001 - gate reports failure
        traceback.print_exc()
        return 1
    finally:
        try:
            if capture_info is not None and capture_info.get('finished_epoch') is None:
                stop_capture(capture_info)
        except Exception:                   # noqa: BLE001 - teardown best effort
            traceback.print_exc()
        try:
            net.stop()
        except Exception:                   # noqa: BLE001 - teardown best effort
            traceback.print_exc()


if __name__ == '__main__':
    sys.exit(main())
