#!/usr/bin/python3
"""A6 — learning-switch behaviour end to end.

Proves, from the switches and the controller log, that:

  1. before any traffic the tables hold only the controller table-miss rule;
  2. the first h1 -> h4 contact is controller-assisted (packet-in, flood,
     MAC learning, flow installation);
  3. the learned path is exactly s1 1->3, s2 1->2, s3 3->2 for h4's MAC;
  4. a second identical ping produces **no** packet-in for that flow and only
     increases the flow counters: forwarding became switch-local;
  5. the whole topology is reachable (pingall 0 %).

Runs as root through verify-a6.sh.
"""

import os
import re
import subprocess
import sys
import time
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'topology'))

from mininet.link import TCLink                       # noqa: E402
from mininet.log import setLogLevel                   # noqa: E402
from mininet.net import Mininet                       # noqa: E402
from mininet.node import OVSSwitch, RemoteController  # noqa: E402

from scenario_a import ScenarioATopo                  # noqa: E402
from kernel_check import sched_module_problems        # noqa: E402

CONTROLLER = 'scenario-a-osken'
OF_PORT = 6633
PATH = (('s1', 1, 3), ('s2', 1, 2), ('s3', 3, 2))
SRC_HOST, DST_HOST = 'h1', 'h4'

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


def controller_log():
    result = subprocess.run(['docker', 'logs', CONTROLLER], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    return result.stdout


def dump(switch):
    # --no-names keeps in_port/actions numeric (e.g. in_port=1,
    # actions=output:3) so find_flow() can match what it expects.
    return switch.cmd('ovs-ofctl --no-names -O OpenFlow13 dump-flows %s'
                      % switch.name)


def find_flow(text, in_port, dst_mac, out_port):
    """Return the flow line matching in_port + dl_dst + actions=output:out_port."""
    for line in text.splitlines():
        if ('in_port=%d' % in_port) in line \
                and ('dl_dst=%s' % dst_mac) in line \
                and ('actions=output:%d' % out_port) in line:
            return line
    return None


def packet_count(line):
    match = re.search(r'n_packets=(\d+)', line or '')
    return int(match.group(1)) if match else -1


def main():
    setLogLevel('warning')

    print('### kernel preflight')
    problems = sched_module_problems()
    if problems:
        for problem in problems:
            fail(problem)
        print('\n### verdict')
        print('A6 FAIL (kernel/module preflight)')
        return 1
    ok('module tree present and sch_tbf/sch_netem available')

    state = subprocess.run(
        ['docker', 'inspect', '-f', '{{.State.Running}}', CONTROLLER],
        capture_output=True, text=True).stdout.strip()
    check(state == 'true', '%s is running' % CONTROLLER, 'state=%r' % state)
    if state != 'true':
        print('\n### verdict\nA6 FAIL (controller not running)')
        return 1
    before = controller_log()

    net = Mininet(
        topo=ScenarioATopo(),
        switch=partial(OVSSwitch, protocols='OpenFlow13', failMode='secure'),
        controller=partial(RemoteController, ip='127.0.0.1', port=OF_PORT),
        link=TCLink, build=False)
    net.build()
    net.start()

    try:
        check(net.waitConnected(timeout=20), 'all switches connected within 20 s')
        h1, h4 = net.get(SRC_HOST), net.get(DST_HOST)
        mac_h1, mac_h4 = h1.MAC(), h4.MAC()
        print('# h1 mac %s / h4 mac %s' % (mac_h1, mac_h4))

        print('\n### port map (evidence)')
        for name, _, _ in PATH:
            show = net.get(name).cmd('ovs-ofctl -O OpenFlow13 show %s' % name)
            print('$ ovs-ofctl -O OpenFlow13 show %s' % name)
            print(show.strip())

        print('\n### before traffic: only the table-miss rule')
        for name, _, _ in PATH:
            text = dump(net.get(name))
            check('priority=10' not in text,
                  '%s has no learned flows yet' % name, text.strip())

        print('\n### first contact h1 -> h4 (controller-assisted)')
        out = h1.cmd('ping -c 3 -W 1 10.0.0.4')
        last_line = [l for l in out.strip().splitlines() if 'packet loss' in l]
        check(bool(last_line) and ' 0% packet loss' in last_line[-1],
              'ping h1 -> h4 with 0 % loss',
              last_line[-1] if last_line else out.strip()[-200:])

        print('\n### learned path for h4 MAC (flow tables)')
        flows = {}
        for name, in_port, out_port in PATH:
            flows[name] = dump(net.get(name))
            line = find_flow(flows[name], in_port, mac_h4, out_port)
            check(line is not None,
                  '%s in_port=%d -> output:%d (dl_dst=%s)'
                  % (name, in_port, out_port, mac_h4), flows[name].strip())
            print('  %s' % (line or '(not found)'))

        s1_line = find_flow(flows['s1'], 1, mac_h4, 3)
        packets_before = packet_count(s1_line)

        print('\n### second identical ping: switch-local forwarding')
        time.sleep(0.5)
        log_mid = controller_log()
        h1.cmd('ping -c 3 -W 1 10.0.0.4')
        time.sleep(0.5)
        log_after = controller_log()
        window = (log_after[len(log_mid):]
                  if log_after.startswith(log_mid) else log_after)
        pattern = 'src=%s dst=%s' % (mac_h1, mac_h4)
        check(pattern not in window,
              'no packet-in for %s after the flow was learned' % pattern,
              window.strip()[-400:])
        print('# controller lines with h1 -> h4 packet-in in this window: %d'
              % window.count(pattern))

        s1_line_after = find_flow(dump(net.get('s1')), 1, mac_h4, 3)
        packets_after = packet_count(s1_line_after)
        check(packets_after >= packets_before + 3,
              's1 flow counter grew by >= 3 (%d -> %d)'
              % (packets_before, packets_after))

        print('\n### full reachability')
        loss = net.pingAll()
        check(loss == 0, 'pingall 0 % dropped', 'loss %.1f %%' % loss)
    finally:
        net.stop()

    print('\n### controller log evidence')
    after = controller_log()
    new = after[len(before):] if after.startswith(before) else after
    for dpid in ('0000000000000001', '0000000000000002', '0000000000000003'):
        check('switch connected dpid=%s' % dpid in new,
              'switch connected %s' % dpid)
    check('packet-in ' in new, 'packet-in events logged')
    learned = 'learned dpid=0000000000000003 %s -> port 2 (installed)' % mac_h4
    check(learned in new, 's3 learned h4 on port 2', 'not found in log')
    check('flow-mod ' in new, 'flow-mod events logged')
    check('Traceback' not in new and 'Exception occurred during handler' not in new,
          "no exception in this run's controller handlers")

    print('--- selected controller lines ---')
    shown = 0
    for line in new.splitlines():
        if any(tag in line for tag in ('switch connected', 'learned',
                                       'flood', 'flow-mod', 'packet-in')):
            print(line)
            shown += 1
            if shown >= 40:
                print('... (truncated)')
                break

    print('\n### verdict')
    if FAILS == 0:
        print('A6 PASS')
        return 0
    print('A6 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    import traceback

    if os.geteuid() != 0:
        sys.exit('[a6] must run as root: sudo %s' % sys.argv[0])
    try:
        status = main()
    except Exception:                      # noqa: BLE001 - gate must report
        traceback.print_exc()
        print('\n### verdict')
        print('A6 FAIL (unhandled exception)')
        status = 1
    sys.exit(status)
