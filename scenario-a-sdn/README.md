# Scenario A — SDN deployment, measurement and observability

Status: **core complete** — A1–A10 verified with evidence under `results/`;
A11 (multi-path traffic engineering) is optional and not started. See
`../TODO.md`.

## Planned layout

```text
scenario-a-sdn/
├── topology/
│   └── scenario_a.py          # s1-s2-s3 + h1-h4, TBF TCLink, fixed DPIDs
├── controller/
│   ├── Dockerfile             # OS-Ken 3.1.1 -> telecom-lab-osken:1.0
│   └── l2_learning.py         # table-miss + MAC learning + flow install
├── measurement/
│   ├── snapshot.sh            # timestamped dump-flows / dump-ports
│   ├── analyze_experiment.py  # deltas, iperf3, pcap -> CSV + report
│   └── experiment.sh          # one controlled run, bounded pcap
├── experiments/               # per-run records (raw captures gitignored)
└── scripts/
    ├── up.sh                  # controller first, then topology
    ├── down.sh                # clean teardown, no stale bridges
    └── verify-aN.sh           # one gate script per phase
```

## Contracts

- Controller: container `scenario-a-osken`, image `telecom-lab-osken:1.0`,
  host networking, OpenFlow 1.3 on TCP `6633`, started **before** the switches.
- Switches: fail-secure, DPIDs 1/2/3, OpenFlow 1.3 explicitly set.
- Links: `TCLink(use_tbf=True, bw=100, delay='1ms', loss=0, max_queue_size=1000)`
  → TBF, 100 Mbit/s, 1 ms, 0 % loss, 1000 pkts.
- Reference path: `h1–s1–s2–s3–h4`; verify in flow tables, not in the script.
- One experiment = params + iperf3 JSON + before/after snapshots + pcap +
  analyser output, all in the same directory.

## Host note

Scenario A runs natively on the lab host (CachyOS). Mininet comes from AUR
(`2.3.1b4`), OVS is `4.0.0`, versus the reference Ubuntu 22.04 / Mininet 2.3.0 /
OVS 2.17.12. The deviation is recorded in the report; behaviour that depends on
the version is verified explicitly in A1–A3.
