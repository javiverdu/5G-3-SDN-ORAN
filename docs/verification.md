# Verification index

One row per gate. `Status` is one of **PASS**, **FAIL**, **PARTIAL**,
**PENDING**. A PASS requires an artifact path that exists in the repository (or
a command the reader can rerun with the same result). Nothing here is written
before it is observed.

## F — Foundations

| ID | Check | Command | Expected | Observed | Evidence | Status |
|---|---|---|---|---|---|---|
| F2 | Host capability baseline | `./scripts/host-baseline.sh` | versions, module, disk, ports recorded | CachyOS, kernel 7.3.6, 8 cores, 15 GiB, Docker 29.10.1, OVS module present but not loaded, Mininet/OVS tools/iperf3 missing, 27 GB free, ports 6633/36421/36422/38412 free | `results/f2-host-baseline.txt` | PASS |
| F3 | Scenario A host tools installed | `command -v mn ovs-vsctl iperf3` | all present, versions recorded | Mininet 2.3.1b4, OVS 4.0.0 with both daemons active and the module loaded, iperf3 3.22.1, tcpdump 4.99.7 | `results/f2-host-baseline.txt` (before) + A1 log (after) | PASS |
| F4 | Supplied-bundle check | inspect course material | bundle found or decision D5 confirmed | no bundle; user confirmed 2026-12-03 | `docs/plan.md` §2, AGENTS D5 | PASS |
| F5 | Upstream pins frozen | `docs/architecture.md` §3 versions table | every component pinned | docker_open5gs `1f3bcf73f9...` (2026-06-11), OCUDU `4baf426001...` (main 2026-12-21), srsRAN_4G `release_26_10` `a5ed6e78f1...`, FlexRIC `1f04cc558e...` (2023-12-07), OS-Ken 3.1.1; image revision labels set at B3–B5 build | `docs/architecture.md` §3 | PASS |

## A — Scenario A

| ID | Check | Command | Expected | Observed | Evidence | Status |
|---|---|---|---|---|---|---|
| A1 | Mininet + OVS functional | `sudo ./scenario-a-sdn/scripts/verify-a1.sh` | 0 % dropped, OVS sane | 2/2 at 0 % dropped in 5.17 s; both daemons active; openvswitch module loaded; bridge create/delete OK; no residual bridges, processes or interfaces | `results/a1-environment.txt` | PASS |
| A2 | Two-host baseline and clean teardown | `sudo ./scenario-a-sdn/scripts/verify-a2.sh` | ping 0 % loss, no bridges left | 2/2 at 0 % dropped in 0.105 s with `--controller none` (0 controllers started); clean teardown | `results/a2-baseline.txt` | PASS |
| A3 | Reference topology and shaping | `sudo ./scenario-a-sdn/scripts/verify-a3.sh` | 6 links, tbf+netem qdiscs everywhere | A3 PASS (79 checks) on kernel `7.3.8-1-cachyos`: module tree present; 4 hosts/3 switches/6 links; DPIDs 1/2/3; TBF root qdisc rate 100Mbit with netem child delay 1 ms / limit 1000 on both ends of every link; pingall 0 % dropped; clean teardown | `results/a3-topology.txt` | PASS |
| A4 | OS-Ken container and listener | `./scenario-a-sdn/scripts/verify-a4.sh` | listening, no fatal errors | image `telecom-lab-osken:1.0` (`sha256:c378db305ec2`) with os-ken 3.1.1; container running with host networking; TCP 6633 listening; `l2_learning.py` loaded and instantiated (BRICK); no Traceback/CRITICAL/ERROR; known non-fatal eventlet RLock warning | `results/a4-controller.txt` | PASS |
| A5 | OpenFlow 1.3 sessions | `sudo ./scenario-a-sdn/scripts/verify-a5.sh` | 3 sessions, DPIDs 1/2/3, OF1.3 | 3 sessions connected within 20 s; `is_connected=true`, DPIDs 1/2/3, `fail_mode=secure`, `protocols` include OpenFlow13; controller table-miss present on all three; log shows the 3 connections with their DPIDs and no handler exception | `results/a5-openflow.txt` | PASS |
| A6 | Learning-switch behaviour | `sudo ./scenario-a-sdn/scripts/verify-a6.sh` | 0 % loss, table-miss + learned path rules | A6 PASS (20 checks): learned path s1 `1→3`, s2 `1→2`, s3 `3→2` for h4's MAC; no packet-in for that flow after learning (switch-local forwarding, s1 counter 1→5); ping h1→h4 and pingall 0 % loss; controller logged the three switches, packet-in, learn, flow-mod, no exceptions | `results/a6-learning.txt` | PASS |
| A7 | Traffic characterisation | `sudo ./scenario-a-sdn/scripts/verify-a7.sh` | offered vs received recorded, saturation documented | A7 PASS (6 runs, one directory each): UDP 50 offered 50.000 -> received 49.958 Mbit/s, jitter 0.0107 ms, 0/42522 lost; UDP 80 -> 79.934, jitter 0.0080 ms, 0/68030 lost; UDP 100 -> 97.151, jitter 0.0086 ms, 1362/85043 lost (1.6015 %). TCP 50/80/100 received 49.972/79.935/95.400 Mbit/s, retransmits 0/0/39 | `results/a7-traffic.txt` + `scenario-a-sdn/experiments/20261225T1820*_*` | PASS |
| A8 | Cross-layer observability | `sudo ./scenario-a-sdn/scripts/verify-a8.sh` | equal deltas on s1/s2/s3, coherent ports, bounded pcap | A8 PASS: flow delta identical on s1/s2/s3 (+42537 packets, +64294811 bytes) after flow stats stabilized (0.664 s, 5 polls); inter-switch ports exact match (s1 p3 TX = s2 p1 RX 42542 pkts/64295351 B; s2 p2 TX = s3 p3 RX 42545 pkts/64295751 B); pcap bounded at 25000 packets (36.43 MiB, 5.888 s, 24999 x 1470 B + 1 x 4 B iperf3 probe); aggregate flow 42537 vs 42522 UDP datagrams (+15 iperf3 TCP control frames); observation interval 10.963 s vs 10.068 s iperf3 test | `results/a8-observability.txt` + `scenario-a-sdn/experiments/20261225T184026_udp_50mbit/` | PASS |
| A9 | Automated analysis | `./scenario-a-sdn/scripts/verify-a9.sh` | CSV + report reproducing A8 numbers | A9 PASS (idempotent, second run byte-identical): report + 69-row CSV reproduce the A8 run from its files; observation interval 10.963 s used for normalisation (46.917 Mbit/s flow-level vs 51.091 Mbit/s naive iperf3-duration division, rejected); flow delta 42537 pkts / 64294811 B identical s1/s2/s3; ports 42542 vs 42545 consistent; pcap 25000; aggregate flow vs UDP 42522 separated (+15 TCP control frames) | `results/a9-analysis.txt` + `results/a9-metrics.csv` | PASS |
| A10 | Classification and policy | `sudo ./scenario-a-sdn/scripts/verify-a10.sh` | class → rule → measured effect | A10 PASS: controller classified icmp/tcp/udp matching the generator ground truth with per-flow state (hits/bytes/sizes/timing/duration); differentiated rules on s1/s2/s3 — udp prio 30 cookie 0x554450 (10205 pkts), tcp prio 20 cookie 0x544350 (10422), icmp prio 15 cookie 0x49434d (2), counters equal across switches; UDP 19.974 Mbit/s received, jitter 0.0076 ms, 0/10205 lost; TCP 20.067 Mbit/s, 0 retransmits; bounded pcaps icmp 6 / udp 2000 / tcp 200; initial tables only table-miss | `results/a10-classification.txt` + `scenario-a-sdn/experiments/20261225T190521_a10_classification/` | PASS |

## B — Scenario B

| ID | Check | Command | Expected | Observed | Evidence | Status |
|---|---|---|---|---|---|---|
| B1 | Project 3 core operational | `./core/scripts/verify-b1.sh` | AMF/SMF/UPF up, subscriber present, DN reachable | B1 PASS: 14 p3-* containers up; fixed split addresses on 10.20.2/3/4/5/6.0/24; subscriber 001011234567895 + internet APN in Mongo; AMF NGAP 10.20.2.12:38412 (SCTP), AMF/SMF SBI 7777, SMF/UPF PFCP 8805, UPF GTP-U 10.20.3.14:2152, ogstun 10.45.0.1/16; NRF HTTP/2 reachable from AMF/SMF + 9 NF registrations; bounded ICMP captures on N2/N3/N4/N6; DN return route via 10.20.6.14; iperf3 10.20.6.20 reachable from UPF | `results/b1-core.txt` | PASS |
| B2 | RAN network and containers | `./scenario-b-oran/scripts/verify-b2.sh` | addresses `.10/.20/.30`, gNB on N2/N3, gNB reaches AMF/UPF | B2 PASS: ran-net 10.20.11.0/24; p3-gnb 10.20.11.10 + 10.20.2.11 + 10.20.3.11, p3-srsue 10.20.11.20, p3-flexric 10.20.11.30; .31–.34 unassigned; gNB ICMP capture + 0% loss to AMF 10.20.2.12 and UPF 10.20.3.14; ran-net reachability ok | `results/b2-ran-network.txt` | PASS |
| B3 | FlexRIC E2 setup | `./scenario-b-oran/scripts/verify-b3.sh` | RIC up, KPM/RC loaded, Setup Request/Response, RAN funcs 2 and 3 | B3 PASS (21 checks): nearRT-RIC 10.20.11.30; E2 SCTP 36421 + E42 36422 (SCTP, documented deviation); KPM v3.00 SM id 2, RC v1.03 SM id 3; E2 SETUP-REQUEST from node 411 ngran_gNB_DU → E2setupResponse; RIC accepted RAN function IDs 2 (KPM) and 3 (RC); SCTP association ESTAB gNB↔RIC | `results/b3-flexric.txt` | PASS |
| B4 | OCUDU gNB | `./scenario-b-oran/scripts/verify-b4.sh` | cell up, NG Setup, E2 Setup | B4 PASS (37 checks): gnb_zmq.yaml invariants (ZMQ 11.52, n3/368500/10 MHz/SCS15/PCI1/PLMN00101/TAC1); cell 52 CRB activated, DU-High started, F1 Setup; NG Setup 10.20.2.11→10.20.2.12:38412 ok, AMF gNB count 1; E2 Setup ok with RAN IDs 2 and 3; N3 GTP-U 10.20.3.11:2152 | `results/b4-gnb.txt` | PASS |
| B5 | srsUE end-to-end | `./scenario-b-oran/scripts/verify-b5.sh` | RA, RRC, registration, PDU session, tun_srsue in ue1, DN reachable both ways | B5 PASS (46 checks): ZMQ 11.52 Msps/n3/368500/SSB 367930/52 PRB/SCS15, USIM matches subscriber; RA completed, RRC setup, Registration Accept, PDU session ok with IPv4 10.45.0.4 assigned from 10.45.0.0/16; tun_srsue 10.45.0.4/16 in netns ue1 + default via 10.45.0.1; SMF/UPF session record; gateway/UE<->DN 10.20.6.20 ping 0% loss both directions + bounded ICMP capture | `results/b5-srsue.txt` | PASS |
| B6 | KPM xApp initial | `./scenario-b-oran/scripts/verify-b6.sh` | indications every ~1 s, DRB.UEThpDl/Ul, react to UE traffic | B6 PASS: `xapp_kpm_p3` at 10.20.11.31, E42 36422, KPM Style 1/Action Format 1/Indication Format 1, 1000 ms, ngran_gNB_DU, DRB.UEThpDl+DRB.UEThpUl kbps, `name_source=indication`; 24 indications, intervals 1039–1130 ms (median 1078); baseline 0 kbps → burst peaks 1561 kbps UL / 1494 kbps DL (UE↔DN ping bursts) | `results/b6-kpm.txt` | PASS |
| B7 | Extended KPM + CSV export | `./scenario-b-oran/scripts/verify-b7.sh` | 5 metrics supported/populated, units/order documented, one CSV per run | B7 PASS: xApp 10.20.11.32, KPM Style 1 / Format 1, 1000 ms; gNB admitted DRB.UEThpDl, DRB.UEThpUl, RRU.PrbTotDl, RRU.PrbTotUl, DRB.RlcSduDelayDl; CSV `results/b7-kpm.csv` 43 rows, `names_source=indication`, intervals 1063–1069 ms (median 1065.5); DL/UL thp up to 1839 kbps, PRB 0–5 %, RLC delay 8.4–13.9 in 0.1 ms units (unavailable when idle); metadata `results/b7-run-meta.json`; no UE id in Style 1 report documented | `results/b7-kpm-extended.txt`, `results/b7-kpm.csv`, `results/b7-run-meta.json` | PASS |
| B8 | Edge-AI xApp + rule baseline | `./scenario-b-oran/scripts/verify-b8.sh` | edge xApp consumes KPM CSV, aligns records, emits states/score/model version | B8 PASS: `p3-edge-ai` 10.20.11.33 follows `/runs/<run>/kpm.csv` → `edge_ai.csv`; 85/85 rows aligned (cadence 1063–1076 ms, analysis latency 3–686 ms); states `{IDLE:13, NORMAL:33, ELEVATED:13, HIGH_LOAD:26}`; ramp DL/UL 5/12/18 Mbps validated with iperf3; thresholds calibrated and documented in `edge_ai.py`; rule-based only (no ML claim) | `results/b8-edge-ai.txt`, `results/b8-edge-ai.csv`, `results/b8-kpm.csv`, `results/b8-run-meta.json` | PASS |
| B9 | Resource-Management xApp | `./scenario-b-oran/scripts/verify-b9.sh` | `DRY_RUN`, policy fields, stability/cooldown, explicit no control request | B9 PASS: `p3-resource-mgmt` 10.20.11.34, policy rm-rules-v1, stability 3, cooldown 8 s; self-tests 26 assertions; 76/76/76 rows KPM/Edge-AI/RM; decisions NO_ACTION 36, ACTION_REJECTED 35 (stability 6, cooldown 29), ACTION_SELECTED 5 (NOTIFY_OPERATOR 2, APP_RATE_REDUCTION 3); all records DRY_RUN, control_request_sent=false, no control request sent; RC action catalog explicitly unvalidated and never selected | `results/b9-resource-mgmt.txt`, `results/b9-rm-decisions.csv`, `results/b9-kpm.csv`, `results/b9-edge-ai.csv`, `results/b9-run-meta.json` | PASS |
| B10 | Integrated experiments | `./scenario-b-oran/scripts/verify-b10.sh` | aligned KPM/AI/RM series with repetitions, increase/decrease, evaluation | B10 PASS: 6 runs (3 DL + 3 UL reps, 48–50 aligned rows each) over idle/5/12/18/5/idle; classification steady-window matches IDLE 42/42, NORMAL 36/36, elevated-or-high 19/19, HIGH_LOAD 26/26, recovery non-high 24/24, within-one-level 123/123; RM 6/6 runs with actions (NOTIFY_OPERATOR 6, APP_RATE_REDUCTION 9), stability/cooldown respected, all DRY_RUN control_request_sent=false; radio DL low→high 4448.5→11312.4 kbps (17→40 % PRB), UL 4508.5→17534.3 kbps (15→51 % PRB), no improvement claimed; limitations in summary | `results/b10-integrated.txt`, `results/b10-summary.json`, `results/b10-classification.csv`, `results/b10-radio.csv`, `results/b10/<run_id>/` | PASS |

## C — Deliverables

| ID | Check | Expected | Status |
|---|---|---|---|
| C1 | README reproduces both scenarios | clean-host runbook | PENDING |
| C2 | `docs/report.md` complete | design + results + limits + deviations | PENDING |
| C3 | This index complete | no PENDING rows for delivered phases | PENDING |
| C4 | Defence material outside repo | `SEGUIMIENTO.md`, `DEFENSA.md` gitignored | PENDING |
| C5 | Clean-checkout acceptance | both stacks from scratch | PENDING |

## Notes on F2

- `openvswitch` module exists in `/lib/modules/7.3.6-1-cachyos/` but is not
  loaded. Loading it needs root; it will be loaded by the OVS service or by the
  first `ovs-vsctl` bridge creation (F3).
- `mn`, `ovs-vsctl` and `iperf3` are missing; that is the expected starting
  point for F3.
- The host `python3` resolves to the agent's virtual environment (3.14). Lab
  scripts must not rely on it: use `/usr/bin/python3` (stdlib only) or the
  pinned Python inside the containers.
- 27 GB free on `/`; `docker system df` reports 6.5 GB reclaimable. Image
  builds must be planned against this budget.
