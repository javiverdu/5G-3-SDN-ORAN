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
| F5 | Upstream pins frozen | `docs/architecture.md` versions table | every component pinned | only Project 2 commit and OS-Ken known | `docs/architecture.md` §3 | PENDING |

## A — Scenario A

| ID | Check | Command | Expected | Observed | Evidence | Status |
|---|---|---|---|---|---|---|
| A1 | Mininet + OVS functional | `sudo ./scenario-a-sdn/scripts/verify-a1.sh` | 0 % dropped, OVS sane | 2/2 at 0 % dropped in 5.17 s; both daemons active; openvswitch module loaded; bridge create/delete OK; no residual bridges, processes or interfaces | `results/a1-environment.txt` | PASS |
| A2 | Two-host baseline and clean teardown | `sudo ./scenario-a-sdn/scripts/verify-a2.sh` | ping 0 % loss, no bridges left | 2/2 at 0 % dropped in 0.105 s with `--controller none` (0 controllers started); clean teardown | `results/a2-baseline.txt` | PASS |
| A3 | Reference topology and shaping | `sudo ./scenario-a-sdn/scripts/verify-a3.sh` | 6 links, tbf+netem qdiscs everywhere | **re-run required**: the link creation order changed to reproduce the brief's port map (s3 3→2). The last run failed for an environment reason: the host booted kernel `7.3.7-2-cachyos` while `/lib/modules` only has `7.3.8-1`, so `sch_tbf`/`sch_netem` could not load. Previous PASS (old port order) is in git history | `results/a3-topology.txt` (FAIL, blocked by kernel/module mismatch) | PENDING |
| A4 | OS-Ken container and listener | `./scenario-a-sdn/scripts/verify-a4.sh` | listening, no fatal errors | image `telecom-lab-osken:1.0` (`sha256:f4f1490c5e5a`) with os-ken 3.1.1; container running with host networking; TCP 6633 listening; `l2_learning.py` loaded and instantiated (BRICK); no Traceback/CRITICAL/ERROR; known non-fatal eventlet RLock warning | `results/a4-controller.txt` | PASS |
| A5 | OpenFlow 1.3 sessions | `sudo ./scenario-a-sdn/scripts/verify-a5.sh` | 3 sessions, DPIDs 1/2/3, OF1.3 | 3 sessions connected within 20 s; `is_connected=true`, DPIDs 1/2/3, `fail_mode=secure`, `protocols` include OpenFlow13; controller table-miss present on all three; log shows the 3 connections with their DPIDs and no handler exception | `results/a5-openflow.txt` | PASS |
| A6 | Learning-switch behaviour | `pingall` + `ovs-ofctl dump-flows` + controller log | 0 % loss, table-miss + learned path rules | — | — | PENDING |
| A7 | Traffic characterisation | `scenario-a-sdn/measurement/experiment.sh 50 80 100` | offered vs received recorded, saturation documented | — | — | PENDING |
| A8 | Cross-layer observability | `scenario-a-sdn/scripts/verify-a8.sh` | equal deltas on s1/s2/s3, coherent ports, bounded pcap | — | — | PENDING |
| A9 | Automated analysis | `analyze_experiment.py <dir>` | CSV + report reproducing A8 numbers | — | — | PENDING |
| A10 | Classification and policy | `scenario-a-sdn/scripts/verify-a10.sh` | class → rule → measured effect | — | — | PENDING |

## B — Scenario B

| ID | Check | Command | Expected | Observed | Evidence | Status |
|---|---|---|---|---|---|---|
| B1 | Project 3 core operational | `core/scripts/verify-b1.sh` | AMF/SMF/UPF up, subscriber present, DN reachable | — | — | PENDING |
| B2 | RAN network and containers | `docker network inspect project3-ric-lab_ran-net` | addresses `.10/.20/.30`, gNB on N2/N3 | — | — | PENDING |
| B3 | FlexRIC E2 setup | RIC log + gNB log | Setup Request/Response, KPM id 2, RC id 3 | — | — | PENDING |
| B4 | OCUDU gNB | `docker logs` + `ss -sctp` | cell up, NG Setup, E2 setup | — | — | PENDING |
| B5 | srsUE end-to-end | `docker exec ... ip netns exec ue1 ...` | `10.45.0.5` on `tun_srsue`, DN reachable both ways | — | — | PENDING |
| B6 | KPM xApp | xApp console | indications every 1 s tracking traffic | — | — | PENDING |
| B7 | Extended KPM + export | run record | CSV with 5 metrics, units and order documented | — | — | PENDING |
| B8 | Edge-AI xApp | `xapps/edge_ai` output | structured state/score records from real data | — | — | PENDING |
| B9 | Resource-Management xApp | decision records | `DRY_RUN`, policy fields, stability logic | — | — | PENDING |
| B10 | Integrated experiments | run matrix | aligned KPM/AI/RM series with repetitions | — | — | PENDING |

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
