#!/usr/bin/python3
"""A5 — OpenFlow 1.3 integration and switch-controller connectivity.

Starts the frozen topology with OVS switches in **secure** mode pointed at the
already-running OS-Ken container (127.0.0.1:6633), waits for the three OpenFlow
sessions, and verifies from OVS itself:

  * controller connected on s1/s2/s3,
  * fixed DPIDs,
  * fail_mode = secure (no autonomous fallback),
  * protocols = OpenFlow13,
  * the controller installed the table-miss entry on every switch,
  * the controller log shows the three switch connections with their DPIDs.

This gate does not test learning yet: that is A6. It proves the control plane is
established and stable before any traffic measurement.

Runs as root through verify-a5.sh.
"""

import os
import subprocess
import sys
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'topology'))

from mininet.link import TCLink                       # noqa: E402
from mininet.log import setLogLevel                   # noqa: E402
from mininet.net import Mininet                       # noqa: E402
from mininet.node import OVSSwitch, RemoteController  # noqa: E402

from scenario_a import SWITCHES, ScenarioATopo        # noqa: E402

CONTROLLER = 'scenario-a-osken'
OF_PORT = 6633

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


def docker_logs(name):
    result = subprocess.run(['docker', 'logs', name], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    return result.stdout


def main():
    setLogLevel('warning')

    print('### controller container')
    state = subprocess.run(
        ['docker', 'inspect', '-f', '{{.State.Running}}', CONTROLLER],
        capture_output=True, text=True).stdout.strip()
    check(state == 'true', '%s is running' % CONTROLLER, 'state=%r' % state)
    if state != 'true':
        print('\n### verdict\nA5 FAIL (controller not running)')
        return 1
    before = docker_logs(CONTROLLER)

    net = Mininet(
        topo=ScenarioATopo(),
        switch=partial(OVSSwitch, protocols='OpenFlow13', failMode='secure'),
        controller=partial(RemoteController, ip='127.0.0.1', port=OF_PORT),
        link=TCLink, build=False)
    net.build()
    net.start()

    try:
        print('\n### OpenFlow sessions')
        connected = net.waitConnected(timeout=20)
        check(connected, 'all switches connected within 20 s')

        for name, dpid in SWITCHES:
            switch = net.get(name)
            is_connected = switch.cmd(
                'ovs-vsctl get controller %s is_connected' % name).strip()
            check(is_connected == 'true', '%s controller is_connected' % name,
                  is_connected)

            got_dpid = switch.cmd(
                'ovs-vsctl get bridge %s datapath_id' % name).strip().strip('"')
            check(got_dpid == dpid, '%s DPID %s' % (name, dpid), got_dpid)

            fail_mode = switch.cmd(
                'ovs-vsctl get bridge %s fail_mode' % name).strip().strip('"')
            check(fail_mode == 'secure', '%s fail_mode secure' % name, fail_mode)

            protocols = switch.cmd(
                'ovs-vsctl get bridge %s protocols' % name).strip()
            check('OpenFlow13' in protocols, '%s protocols include OpenFlow13' % name,
                  protocols)

        print('\n### table-miss installed by the controller')
        for name, _ in SWITCHES:
            flows = net.get(name).cmd('ovs-ofctl -O OpenFlow13 dump-flows %s' % name)
            has_miss = 'priority=0' in flows and 'CONTROLLER' in flows.upper()
            check(has_miss, '%s has the controller table-miss entry' % name,
                  flows.strip().splitlines()[0] if flows.strip() else 'no flows')

        print('\n### flow table (evidence)')
        for name, _ in SWITCHES:
            print('$ ovs-ofctl -O OpenFlow13 dump-flows %s' % name)
            print(net.get(name).cmd(
                'ovs-ofctl -O OpenFlow13 dump-flows %s' % name).strip())
    finally:
        net.stop()

    print('\n### controller log for this run')
    after = docker_logs(CONTROLLER)
    new = after[len(before):] if after.startswith(before) else after
    for name, dpid in SWITCHES:
        check('switch connected dpid=%s' % dpid in new,
              'controller logged %s (%s)' % (dpid, name))
    check('Traceback' not in new and 'Exception occurred during handler' not in new,
          "no exception in this run's controller handlers")
    print('--- new controller log lines ---')
    # Summarise: packet-in/flood noise is expected from IPv6 link-local traffic;
    # the connection and flow-mod lines are the evidence.
    for line in new.splitlines():
        if any(tag in line for tag in ('switch connected', 'flow-mod',
                                       'Exception', 'Traceback')):
            print(line)

    print('\n### verdict')
    if FAILS == 0:
        print('A5 PASS')
        return 0
    print('A5 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    import traceback

    if os.geteuid() != 0:
        sys.exit('[a5] must run as root: sudo %s' % sys.argv[0])
    try:
        status = main()
    except Exception:                      # noqa: BLE001 - gate must report
        traceback.print_exc()
        print('\n### verdict')
        print('A5 FAIL (unhandled exception)')
        status = 1
    sys.exit(status)
