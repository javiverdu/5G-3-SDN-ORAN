#!/usr/bin/python3
"""A3 — verify the reference Scenario A topology and its traffic shaping.

Runs as root (Mininet requirement), normally through verify-a3.sh:

    sudo ./scenario-a-sdn/scripts/verify-a3.sh

It builds the frozen topology with OVS in standalone mode (no external
controller yet), proves the six links and the fixed DPIDs, proves that every
link carries a TBF qdisc with a netem child matching the reference values, and
proves basic forwarding with pingall. Then it tears the topology down and
checks that nothing is left behind.

Exit code 0 only if every check passes.
"""

import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'topology'))

from mininet.log import setLogLevel          # noqa: E402
from mininet.link import TCLink              # noqa: E402
from mininet.net import Mininet              # noqa: E402
from mininet.node import OVSBridge           # noqa: E402

from scenario_a import HOSTS, LINK_OPTS, LINKS, SWITCHES, ScenarioATopo  # noqa: E402
from kernel_check import sched_module_problems                      # noqa: E402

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


def qdisc(interface):
    return interface.node.cmd('tc qdisc show dev %s' % interface.name).strip()


def main():
    setLogLevel('warning')

    print('### kernel preflight')
    problems = sched_module_problems()
    if problems:
        for problem in problems:
            fail(problem)
        print('\n### verdict')
        print('A3 FAIL (kernel/module preflight)')
        return 1
    ok('module tree present and sch_tbf/sch_netem available')

    net = Mininet(topo=ScenarioATopo(), switch=OVSBridge, controller=None,
                  link=TCLink, build=False)
    net.build()
    net.start()

    try:
        print('### topology')
        check(len(net.hosts) == 4, 'four hosts', '%d found' % len(net.hosts))
        check(len(net.switches) == 3, 'three switches', '%d found' % len(net.switches))
        check(len(net.links) == 6, 'six links', '%d found' % len(net.links))
        check(len(net.controllers) == 0, 'no controller (standalone baseline)',
              '%d controller(s)' % len(net.controllers))

        print('\n### host addressing')
        for name, cidr in HOSTS:
            want = cidr.split('/')[0]
            got = net.get(name).IP()
            check(got == want, '%s ip %s' % (name, want), 'got %s' % got)

        print('\n### switch DPIDs and port counts')
        expected_ports = {'s1': 3, 's2': 2, 's3': 3}
        for name, dpid in SWITCHES:
            raw = net.get(name).cmd('ovs-vsctl get bridge %s datapath_id' % name)
            got = raw.strip().strip('"')
            check(got == dpid, '%s dpid %s' % (name, dpid), 'got %r' % got)
            ports = [p for p in net.get(name).cmd(
                'ovs-vsctl list-ports %s' % name).split() if p]
            check(len(ports) == expected_ports[name],
                  '%s has %d ports' % (name, expected_ports[name]),
                  'got %d (%s)' % (len(ports), ' '.join(ports)))

        print('\n### link pairs')
        pairs = {frozenset((l.intf1.node.name, l.intf2.node.name))
                 for l in net.links}
        want_pairs = {frozenset(pair) for pair in LINKS}
        check(pairs == want_pairs, 'link pairs match the brief',
              'got %s' % sorted(tuple(sorted(p)) for p in pairs))

        print('\n### traffic shaping (every interface, both link ends)')
        print('# contract: %r' % (LINK_OPTS,))
        for link in net.links:
            for intf in (link.intf1, link.intf2):
                text = qdisc(intf)
                tag = '%s/%s' % (intf.node.name, intf.name)
                check('tbf' in text, '%s has a TBF root qdisc' % tag, text)
                check(re.search(r'rate 100Mbit\b', text) is not None,
                      '%s rate 100 Mbit/s' % tag, text)
                check('netem' in text, '%s has a netem child' % tag, text)
                check(re.search(r'delay 1(\.0)?ms\b', text) is not None,
                      '%s delay 1 ms' % tag, text)
                check(re.search(r'limit 1000\b', text) is not None,
                      '%s queue limit 1000 packets' % tag, text)

        print('\n### reference qdisc (evidence)')
        for dev in ('s1-eth1', 's1-eth3'):
            print('$ tc qdisc show dev %s' % dev)
            print(net.get('s1').cmd('tc qdisc show dev %s' % dev).strip())

        print('\n### forwarding (standalone OVS, no controller)')
        loss = net.pingAll()
        check(loss == 0, 'pingall 0 % dropped', 'loss %.1f %%' % loss)
    finally:
        net.stop()

    print('\n### teardown')
    bridges = subprocess.run(['ovs-vsctl', 'list-br'], capture_output=True,
                             text=True).stdout.split()
    check(not bridges, 'no OVS bridges left', ' '.join(bridges))
    leftover = [line.split(': ')[1].split('@')[0]
                for line in subprocess.run(['ip', '-o', 'link', 'show'],
                                           capture_output=True, text=True).stdout.splitlines()
                if re.match(r'^\d+: (s\d+|h\d+)(-eth\d+)?', line)]
    check(not leftover, 'no leftover Mininet interfaces', ' '.join(leftover))

    print('\n### verdict')
    if FAILS == 0:
        print('A3 PASS')
        return 0
    print('A3 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    import traceback

    if os.geteuid() != 0:
        sys.exit('[a3] must run as root: sudo %s' % sys.argv[0])
    try:
        status = main()
    except Exception:                      # noqa: BLE001 - gate must report
        traceback.print_exc()
        print('\n### verdict')
        print('A3 FAIL (unhandled exception)')
        status = 1
    sys.exit(status)
