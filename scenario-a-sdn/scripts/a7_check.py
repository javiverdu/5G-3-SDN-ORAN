#!/usr/bin/python3
"""A7 gate — validate the controlled traffic experiment matrix.

Reads the manifest written by measurement/experiment.sh, opens each run's
result.json and raw iperf3 JSON, prints the offered/received/jitter/loss/
retransmits table and checks the reference shape:

  * all six runs present: TCP and UDP at 50 / 80 / 100 Mbit/s;
  * every run has the full experiment record and a 0 % learning ping;
  * UDP 50 and 80 Mbit/s are loss-free and close to the offered rate
    (reference shape ~49.7 and ~79.0-79.6 Mbit/s);
  * UDP 100 Mbit/s shows saturation (non-zero loss or clearly lower
    delivered throughput);
  * TCP runs record throughput and retransmits.

Exit code 0 only if every check passes.
"""

import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'measurement'))

from iperf_summary import summarize  # noqa: E402

EXPECTED = [('tcp', 50), ('tcp', 80), ('tcp', 100),
            ('udp', 50), ('udp', 80), ('udp', 100)]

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


def load_run(directory, key):
    issues = []
    paths = {
        'result': os.path.join(directory, 'result.json'),
        'client': os.path.join(directory, 'iperf3-client.json'),
        'server': os.path.join(directory, 'iperf3-server.txt'),
        'ping': os.path.join(directory, 'ping-learning.txt'),
        'summary': os.path.join(directory, 'summary.txt'),
    }
    for name, path in paths.items():
        if not os.path.isfile(path) or os.path.getsize(path) == 0:
            issues.append('missing/empty %s (%s)' % (name, path))
    if issues:
        return None, issues
    try:
        with open(paths['result']) as handle:
            result = json.load(handle)
        with open(paths['client']) as handle:
            raw = json.load(handle)
    except (ValueError, OSError) as exc:
        return None, ['unreadable JSON: %s' % exc]
    if raw.get('error'):
        issues.append('iperf3 error field: %r' % raw.get('error'))
    fresh = summarize(raw, key[0])
    stored = result.get('metrics', {})
    for field, value in fresh.items():
        if isinstance(value, float):
            same = abs(value - float(stored.get(field, -999))) < 1e-3
        else:
            same = value == stored.get(field)
        if not same:
            issues.append('result.json %s=%r disagrees with raw JSON %r'
                          % (field, stored.get(field), value))
    return result, issues


def main():
    if len(sys.argv) != 2:
        print('[a7] usage: a7_check.py MANIFEST')
        return 2
    with open(sys.argv[1]) as handle:
        dirs = [line.strip() for line in handle if line.strip()]

    runs = {}
    for directory in dirs:
        try:
            with open(os.path.join(directory, 'result.json')) as handle:
                probe = json.load(handle)
        except (OSError, ValueError) as exc:
            fail('unreadable result.json in %s: %s' % (directory, exc))
            continue
        params = probe.get('parameters', {})
        key = (params.get('protocol'), params.get('offered_mbit_target'))
        if key in runs:
            fail('duplicate run for %s %s Mbit/s' % key)
        runs[key] = directory

    print('### experiment matrix')
    for key in EXPECTED:
        check(key in runs, 'run present: %s %d Mbit/s' % key)
    extra = sorted(set(runs) - set(EXPECTED))
    check(not extra, 'no unexpected runs in manifest', str(extra))

    print('\n### per-run record and reference shape')
    print('%-5s %6s %9s %9s %9s %11s %11s %11s'
          % ('proto', 'target', 'offered', 'received', 'jitter_ms',
             'lost_pkts', 'lost_pct', 'retransmits'))
    for key in EXPECTED:
        if key not in runs:
            continue
        proto, rate = key
        directory = runs[key]
        result, issues = load_run(directory, key)
        check(not issues, '%s %d Mbit/s record is complete and self-consistent'
              % key, '; '.join(issues[:3]))
        if result is None:
            continue
        metrics = result.get('metrics', {})
        params = result.get('parameters', {})
        check(result.get('client_rc') == 0,
              '%s %d Mbit/s iperf3 client exited 0' % key,
              'rc=%r' % result.get('client_rc'))
        ping_loss = result.get('ping_learning', {}).get('loss_percent')
        check(ping_loss == 0.0, '%s %d Mbit/s learning ping 0 %% loss' % key,
              'loss=%r' % ping_loss)

        print('%-5s %6d %9.3f %9.3f %9s %11s %11s %11s'
              % (proto, rate,
                 metrics.get('offered_mbit') or 0.0,
                 metrics.get('received_mbit') or 0.0,
                 ('%.4f' % metrics['jitter_ms'])
                 if metrics.get('jitter_ms') is not None else '-',
                 metrics.get('lost_packets')
                 if metrics.get('lost_packets') is not None else '-',
                 ('%.3f' % metrics['lost_percent'])
                 if metrics.get('lost_percent') is not None else '-',
                 metrics.get('retransmits')
                 if metrics.get('retransmits') is not None else '-'))

        offered = metrics.get('offered_mbit') or 0.0
        received = metrics.get('received_mbit') or 0.0
        check(abs(offered - rate) <= 0.05 * rate,
              '%s %d Mbit/s offered rate within 5 %% of target' % key,
              'offered %.3f' % offered)

        if proto == 'udp':
            check(metrics.get('jitter_ms') is not None
                  and metrics.get('lost_packets') is not None
                  and metrics.get('lost_percent') is not None,
                  '%s %d Mbit/s records jitter and loss' % key)
            if rate == 50:
                check(45.0 <= received <= 51.0 and metrics.get('lost_packets') == 0,
                      'udp 50 Mbit/s: ~49.7 received and zero loss',
                      'received %.3f, lost %r' % (received, metrics.get('lost_packets')))
            elif rate == 80:
                check(72.0 <= received <= 81.5 and metrics.get('lost_packets') == 0,
                      'udp 80 Mbit/s: ~79 received and zero loss',
                      'received %.3f, lost %r' % (received, metrics.get('lost_packets')))
            elif rate == 100:
                saturated = ((metrics.get('lost_packets') or 0) > 0
                             or received < 0.95 * rate)
                check(saturated,
                      'udp 100 Mbit/s: saturation evidenced (loss or lower delivery)',
                      'received %.3f, lost %r' % (received, metrics.get('lost_packets')))
        else:
            check(metrics.get('retransmits') is not None,
                  '%s %d Mbit/s records retransmits' % key)
            check(received > 0, '%s %d Mbit/s delivered throughput recorded' % key,
                  'received %.3f' % received)
            check(received <= 110.0, '%s %d Mbit/s within the 100 Mbit/s link cap'
                  % key, 'received %.3f' % received)

    print('\n### verdict')
    if FAILS == 0:
        print('A7 PASS')
        return 0
    print('A7 FAIL (%d check(s) failed)' % FAILS)
    return 1


if __name__ == '__main__':
    sys.exit(main())
