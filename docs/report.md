# Project 3 — Technical Report

> Status: **complete**. Every result below is backed by evidence under
> `results/` (index in [`verification.md`](verification.md)). Nothing is copied
> from the brief's reference numbers; our measurements are reported as ours.

## Abstract

Project 3 extends the software-based telecommunications environment with two
programmable-networking domains: an SDN network built with Mininet, Open vSwitch
and OS-Ken (Scenario A), and an O-RAN RAN with Open5GS, OCUDU gNB, srsUE,
FlexRIC and three xApps (Scenario B). Both follow the same workflow:
**Deploy → Control → Measure → Observe → Analyze → Infer → Manage.** All gates
A1–A10 and B1–B10 pass on the lab host and have recorded evidence.

## 1. Introduction and objectives

- **Scenario A (BASIC):** build a reproducible three-switch OpenFlow 1.3
  network with TBF shaping, characterise TCP/UDP traffic, cross-check flow and
  port counters against bounded packet captures, automate the analysis, and
  classify flows to install differentiated SDN rules.
- **Scenario B (ADVANCED):** attach an O-RAN RAN (OCUDU gNB + srsUE over
  ZeroMQ, FlexRIC Near-RT RIC) to the 5G core, subscribe to E2SM-KPM, build a
  consolidated measurement export, run an Edge-AI xApp with a transparent rule
  baseline, and run a Resource-Management xApp in `DRY_RUN` mode with stability
  and cooldown logic, evaluated over repeated integrated runs.
- **Scope/non-goals:** single UE; no Non-RT RIC, SMO, A1 interface or
  Kubernetes; no multi-UE contention, fairness, slicing or inter-cell
  balancing; no control-plane action is executed (E2SM-RC Control Style 2 is
  present in FlexRIC but no exact RC action was validated against OCUDU, so it
  is explicitly kept unvalidated and never selected).

## 2. Background and relationship to previous projects

- Project 2's Open5GS 5G SA core concepts, subscriber and N6 data-network model
  are reused, together with a dedicated Project 3 compose profile.
- Project 2's flat `172.22.0.0/24` core network is **not** reused: the brief
  fixes split N2/N3/N4/N6 addressing. `core/` deploys the split profile with
  per-NF containers `p3-*`; SBI `10.20.4.0/24` is our documented choice.
- Scenario A is entirely new work: Mininet, OVS and OS-Ken do not appear in
  earlier projects.
- No instructor-supplied image bundle was present; all `telecom-lab-*` images
  and the pinned source builds are produced in this repository (decision D5).

## 3. Design

### 3.1 Scenario A

- **Topology:** hosts `h1,h2` on `s1`, `h3,h4` on `s3`, linear `s1–s2–s3`;
  hosts `10.0.0.1`–`10.0.0.4`, DPIDs `1/2/3`, OpenFlow 1.3, controller on TCP
  `6633`. Primary path `h1–s1–s2–s3–h4` uses s1 port 1→3, s2 1→2, s3 3→2.
- **Shaping:** `TCLink(use_tbf=True)`, 100 Mbit/s rate, 1 ms delay, 0 % loss,
  1000-packet queue. TBF root qdisc with netem child verified on both ends of
  all six links.
- **Controller:** OS-Ken 3.1.1 in `telecom-lab-osken:1.0`, container
  `scenario-a-osken`, host networking, `failMode='secure'`. Applications:
  learning switch (table-miss, packet-in, MAC learning, flood, flow install)
  and a classifier/policy app (per-flow state from sampled headers, priority
  and cookie per class).
- **Measurement:** per-run experiment directories with iperf3 JSON, flow/port
  snapshots before and after traffic, bounded pcap, and an automated analyser
  producing a 69-row CSV plus report.

### 3.2 Scenario B

- **Core (`core/`, compose project `project3-ric-lab`, 14 `p3-*` containers):**
  AMF `10.20.2.12`, gNB `10.20.2.11`; N3 gNB `10.20.3.11`, UPF `10.20.3.14`;
  N4 SMF `10.20.5.13`, UPF `10.20.5.14`; N6 UPF `10.20.6.14`, DN
  `10.20.6.20`; SBI `10.20.4.0/24` (NRF `.10`). Subscriber
  `001011234567895`, DNN `internet`. UE session pool `10.45.0.0/16`; address
  assigned by Open5GS (observed `10.45.0.2`, `10.45.0.4` and `10.45.0.6`;
  `10.45.0.5` is the brief reference). The pool is wired through the
  `UE_IPV4_INTERNET_APN_SUBNET`/`UE_IPV4_IMS_SUBNET` aliases used by the
  SMF/UPF templates.
- **RAN network:** `project3-ric-lab_ran-net`, `10.20.11.0/24`: gNB `.10`,
  srsUE `.20`, FlexRIC `.30`, xApps KPM reference `.31`, KPM custom `.32`,
  Edge-AI `.33`, Resource-Management `.34`. The gNB is multi-homed on N2/N3.
- **Radio:** band n3, DL ARFCN 368500, SSB 367930, 10 MHz / 52 PRB, SCS
  15 kHz, PCI 1, PLMN `00101`, TAC 1, ZeroMQ 11.52 Msps. srsUE runs in the
  `ue1` network namespace with `tun_srsue`.
- **RIC and service models:** FlexRIC Near-RT RIC (E2 SCTP 36421, E42 SCTP
  36422 — documented deviation from the reference TCP 36422), RAN functions
  KPM v3.00 (id 2) and RC v1.03 (id 3). KPM xApps use E2SM-KPM v3, Report
  Style 1 (E2-node), Action Format 1, Event Trigger Format 1, 1000 ms,
  `ngran_gNB_DU` (type 7), metrics `DRB.UEThpDl`, `DRB.UEThpUl`,
  `RRU.PrbTotDl`, `RRU.PrbTotUl`, `DRB.RlcSduDelayDl`.
- **xApps and data exchange:** KPM xApp (C, pinned FlexRIC tree) writes one
  consolidated CSV per run (units embedded in column names, `unavailable` for
  absent values) and switches CSV file dynamically from `/runs/run_control`
  while keeping one E42 subscription alive. Edge-AI (`edge_ai.py`, stdlib,
  `p3-edge-ai`) follows `kpm.csv` and writes `edge_ai.csv`. Resource-Management
  (`resource_mgmt.py`, stdlib, `p3-resource-mgmt`) follows `edge_ai.csv` and
  writes `rm_decisions.csv`. Both are application-level file exchanges under
  the shared `/runs` volume, with no shared memory.
- **Policy:** Edge-AI `rules-v1` uses W=5 moving averages and trends over
  throughput, PRB and DL RLC delay. RM `rm-rules-v1` uses a stability window of
  3 samples, 8 s cooldown, bounded `cap_mbps` in [1, 10], target validation,
  and only `DRY_RUN` is enabled. Every decision record says
  `control_request_sent=false` and that no control request or relay executed.

### 3.3 Reproducibility and deviations

- **Pins:** OCUDU `4baf4260014636f2b4adcca7eb0657cd890c0bd6`, srsRAN_4G
  `release_26_10` `a5ed6e78f10974a8dce820e8d60a6edf1f062c70`, FlexRIC
  `1f04cc558ebc8da9de6a620762bc02f5db4ecb4a`, docker_open5gs
  `1f3bcf73f926b5b7526ef3c41cd2b839c2b17ac3`, OS-Ken `3.1.1`. Images are tagged
  `telecom-lab-*:<version>` and built locally.
- **Lab host deviations:** CachyOS kernel `7.3.9-1-cachyos` (baseline 7.3.6,
  then 7.3.8; rebooted to 7.3.9 during acceptance), Mininet `2.3.1b4`,
  OVS `4.0.0`, native OVS kernel datapath, instead of the reference Ubuntu
  22.04 stack; the lab host has no `sudo`-less privileged execution, so
  Mininet/OVS gates are run by the user.
- **Project 2 isolation:** the Project 2 and Project 3 stacks share names,
  ports and subnets and are mutually exclusive; `core/scripts/up.sh` refuses to
  start while Project 2 networks exist. The Project 3 core restores ignored UDM
  keys from the read-only Project 2 tree, so `../5G-2-Security/scenario-b/upstream/`
  must stay present.
- **Open5GS/OCUDU notes:** `cu_cp.inactivity_timer` is raised to 7200 s because
  the pinned srsUE build does not resume from idle; the `metrics:` block enables
  scheduler and RLC layers so E2SM-KPM reports RLC/scheduler measurements;
  Docker logging is capped to avoid filling the host disk.

## 4. Implementation

### 4.1 Scenario A foundations (A1–A6)

- A1 verified Mininet/OVS with 2/2 ping at 0 % loss and clean teardown.
- A2 baseline two-host topology without controller: 2/2 at 0 % loss, no
  residual bridges.
- A3 reference topology: 79 checks passed on the lab kernel; 4 hosts, 3
  switches, 6 links, DPIDs 1/2/3, TBF+netem on both ends of every link,
  pingall 0 % dropped, clean teardown.
- A4 OS-Ken image/container/listener on 6633 with `l2_learning.py`, no fatal
  errors.
- A5 OpenFlow 1.3: three sessions, DPIDs 1/2/3, `fail_mode=secure`, table-miss
  present on all switches.
- A6 learning-switch path verified in the actual flow tables: s1 1→3, s2 1→2,
  s3 3→2; 20 checks, no packet-in after learning, pingall 0 % loss.

### 4.2 Scenario A measurement, observability, analysis and policy (A7–A10)

- A7 runs TCP and UDP at 50/80/100 Mbit/s, recording offered/received,
  jitter, loss and retransmits; the saturated 100 Mbit/s UDP loss is kept as a
  characterisation result (the reference TBF configuration is not altered to
  hide it).
- A8 takes before/after flow and port snapshots, stabilises flow counters,
  captures a bounded pcap (25000 packets), and verifies cross-switch counter
  and port agreement.
- A9 is an idempotent automated analyser: byte-identical second run, 69-row
  CSV, normalisation by the real observation interval (10.951 s), separation of
  UDP datagrams (42522) from the aggregate MAC-level flow delta (42537, +15
  TCP control frames).
- A10 classifies icmp/tcp/udp against generator ground truth using sampled
  headers and per-flow state, installs differentiated rules on all three
  switches, and cross-checks rule counters with iperf3 datagram counts and
  bounded per-class pcaps.

### 4.3 Scenario B core, RAN, gNB and UE (B1–B5)

- B1 brings up the split-addressing core; fixed N2/N3/N4/N6/SBI addresses,
  subscriber/DNN in Mongo, SBI HTTP/2 NRF with 9 NF registrations, bound
  captures on all core interfaces, DN return route and iperf3 endpoint.
- B2 adds `ran-net` and the three RAN containers with gNB multi-homing and
  reachability to AMF/UPF.
- B3 brings up FlexRIC with KPM/RC service models, E2 Setup Request/Response
  from node 411 (`ngran_gNB_DU`), RAN function IDs 2 and 3, SCTP association
  ESTABLISHED (verified from `/proc/net/sctp`).
- B4 validates the OCUDU gNB: ZMQ/radio invariants, 52 CRB cell activated,
  F1 Setup, NG Setup to AMF, E2 Setup with RAN IDs 2 and 3, N3 GTP-U.
- B5 validates srsUE end to end: RA, RRC setup, Registration Accept, PDU
  session establishment with IPv4 from `10.45.0.0/16`, `tun_srsue` in netns
  `ue1` with default route via `10.45.0.1`, and 0 % loss UE↔DN both directions
  with bounded ICMP capture. Session-subnet template aliases and the default
  route in `ue1` were engineering fixes validated by this gate.

### 4.4 Scenario B xApps and integrated evaluation (B6–B10)

- B6 adds the KPM xApp at `.31`: E42 subscription, 1000 ms reporting,
  `DRB.UEThpDl`/`DRB.UEThpUl` in kbps, `name_source=indication`, observed
  reaction to UE traffic.
- B7 extends to five metrics at `.32` with a consolidated per-run CSV and run
  metadata; gNB admitted all five metrics in subscription order; `unavailable`
  marks fields absent from an indication; Style 1 reports carry no UE id.
- B8 adds Edge-AI at `.33` with the documented CSV exchange, W=5 moving
  averages/trends and the rules-v1 baseline; thresholds calibrated from
  controlled iperf3 runs.
- B9 adds Resource-Management at `.34` with `rm-rules-v1`, stability/cooldown,
  bounded parameters, two application actions, unvalidated RC catalog entry,
  and 26 policy self-test assertions.
- B10 runs 3 DL and 3 UL repetitions over idle → 5 → 12 → 18 → 5 Mbps → idle
  and evaluates alignment, classification, decision consistency and radio
  performance separately.

## 5. Experimental results

### 5.1 SDN traffic characterisation (A7)

| Proto | Target (Mbit/s) | Offered (Mbit/s) | Received (Mbit/s) | Jitter (ms) | Loss | Retransmits |
|---|---:|---:|---:|---:|---:|---:|
| TCP | 50 | 50.014 | 49.974 | — | — | 0 |
| TCP | 80 | 80.002 | 79.938 | — | — | 0 |
| TCP | 100 | 100.026 | 95.378 | — | — | 26 |
| UDP | 50 | 49.999 | 49.958 | 0.0102 | 0/42522 | — |
| UDP | 80 | 79.999 | 79.934 | 0.0070 | 0/68030 | — |
| UDP | 100 | 99.999 | 97.153 | 0.0082 | 1362/85043 (1.6015 %) | — |

Below the 100 Mbit/s cap, delivery is within ~0.1 % of offered with zero
UDP loss and zero TCP retransmits. At 100 Mbit/s offered, UDP loses 1.60 % and
TCP retransmits 26 segments, showing the TBF saturation characteristic rather
than a configuration defect. Evidence: `results/a7-traffic.txt`.

### 5.2 Cross-layer observability (A8/A9)

- Bounded pcap: 25000 packets, 36.43 MiB, span 5.888 s; 24999 data frames of
  1470-byte UDP payload plus one 4-byte iperf3 probe; all frames match the
  selected h1→h4 UDP flow.
- Flow counter deltas are identical on s1, s2 and s3: +42537 packets,
  +64294809 bytes after counter stabilisation.
- Inter-switch ports agree exactly: s1 port 3 TX ↔ s2 port 1 RX (+42545
  packets), s2 port 2 TX ↔ s3 port 3 RX (+42551 packets) — the small difference
  from the flow delta includes TCP control traffic.
- Observation interval (snapshot midpoints) is 10.951 s versus the 10.062 s
  iperf3 test duration; using the real interval gives 46.971 Mbit/s flow-level
  rate, while naive division by the iperf3 duration would give 51.119 Mbit/s
  and is rejected by the analyser.
- A9 reproduces all these numbers idempotently from stored files:
  `results/a9-analysis.txt`, `results/a9-metrics.csv`.

### 5.3 Traffic classification and differentiated policy (A10)

| Class | Rule priority | Cookie | Rule packets (s1/s2/s3) | Measured end-to-end effect |
|---|---:|---|---:|---|
| UDP | 30 | `0x554450` | 10206 / 10206 / 10206 | 20.000 offered → 19.973 Mbit/s, jitter 0.0062 ms, 0/10206 lost |
| TCP | 20 | `0x544350` | 10432 / 10432 / 10432 | 20.094 sent → 20.067 Mbit/s, 0 retransmits |
| ICMP | 15 | `0x49434d` | 2 / 2 / 2 | ping loss 0.0 % |

The controller logged classifications consistent with the generator ground
truth (ip_proto 17/6/1, IPv4, endpoints, dport 5201, sampled sizes) and
per-flow state (hits/bytes/sizes/timing/duration). Initial tables held only
table-miss rules; final tables carry three distinct priorities on all switches,
with equal counters across switches. Bounded pcaps: icmp 6 packets, udp 2000,
tcp 200. The effect demonstrated is differentiated forwarding policy with
distinct priorities/cookies, not rate shaping; no throughput improvement from
policy is claimed. Evidence: `results/a10-classification.txt`.

### 5.4 O-RAN KPM measurements (B6/B7)

- B6: 29 parsed KPM indications, cadence 1063–1067 ms (median 1065.0 ms);
  baseline 0 kbps, ping bursts peak 1449.2 kbps UL / 1436.8 kbps DL; values
  tagged `name_source=indication`.
- B7: 37 rows, cadence 1063–1072 ms (median 1064.0 ms), five metrics in
  subscription order, gNB admitted all five, values during bursts up to
  2404 kbps DL/UL, PRB DL/UL up to 7 %, RLC SDU delay 9.8–19.7 in 0.1 ms units
  (23/37 numeric rows); idle periods produce `unavailable` for delay. Units are embedded in CSV
  column names; metadata (`results/b7-run-meta.json`) records the run, traffic
  windows and gNB/cell context; Style 1 reports are E2-node level and contain
  no UE identifier.
- Reports arrive with ~1.06–1.08 s jitter at a 1000 ms periodicity; gates use
  observed windows/tolerances and timestamp-aligned rows. Evidence:
  `results/b6-kpm.txt`, `results/b7-kpm-extended.txt`, `results/b7-kpm.csv`.

### 5.5 Edge-AI analysis and Resource-Management decisions (B8/B9)

**Threshold calibration (controlled iperf3 observations on the pinned lab):**

| Condition | Observed PRB | Observed DL RLC delay (0.1 ms) | Edge-AI state (`rules-v1`) |
|---|---:|---:|---|
| Idle | 0 % | unavailable | IDLE (<150 kbps and PRB 0) |
| Ping ~1.4 Mbps | 3–5 % | 11–14 | NORMAL |
| DL 5 Mbps | 17 % | ~10 | NORMAL |
| UL 5 Mbps | 15 % (UL) | unavailable (DL metric) | NORMAL |
| DL 12 Mbps | 40 % | rising 93 → 1160 (9.3 → 116 ms) | ELEVATED/HIGH |
| UL 12 Mbps | 34 % (UL) | unavailable | ELEVATED |
| DL 18 Mbps | 40 % | up to 16000 (1600 ms queue) | HIGH_LOAD |
| UL 18 Mbps | 51 % (UL) | unavailable | HIGH_LOAD |

Rules: IDLE < 150 kbps and PRB 0; HIGH_LOAD if PRB ≥ 40 % or delay ≥ 50 ms;
ELEVATED if PRB ≥ 20 % or delay ≥ 20 ms; otherwise NORMAL. Throughput alone
never classifies load. `load_score` is a transparent PRB index, not a
probability; `condition_persistence` is the fraction of the window matching the
current rule.

- **B8** (87 rows, 1:1 KPM/Edge-AI alignment, cadence 1063–1073 ms, analysis
  latency 10–433 ms): states `{IDLE:15, NORMAL:33, ELEVATED:13,
  HIGH_LOAD:26}` over the DL/UL 5/12/18 Mbps ramp. No optional ML model is
  implemented; the report makes no ML-accuracy claim. Evidence:
  `results/b8-edge-ai.txt`, `results/b8-edge-ai.csv`.
- **B9** (76 KPM / 76 Edge-AI / 76 RM rows): decisions `NO_ACTION` 37,
  `ACTION_REJECTED` 34 (stability 6, cooldown 28), `ACTION_SELECTED` 5
  (`NOTIFY_OPERATOR` 2, `APP_RATE_REDUCTION` 3). Every record has
  `mode=DRY_RUN`, `control_request_sent=false`, execution text stating no
  control request sent; `cap_mbps` stays within [1, 10]; targets validate
  against the UE IP; the RC action catalog entry is marked unvalidated and was
  never selected. Self-tests: 26 assertions passed. Evidence:
  `results/b9-resource-mgmt.txt`, `results/b9-rm-decisions.csv`.

### 5.6 Integrated evaluation (B10)

Six runs (3 DL + 3 UL repetitions, base id `20261227T154059Z_b10`), 48–52
aligned KPM/Edge-AI/RM rows per run, over baseline idle → low 5 → normal 12 →
high 18 → decrease 5 Mbps → idle; all phases achieved ≥50 % of offered traffic
(5/12/18 Mbps). Per-run records are under `results/b10/<run_id>/`.

**Classification (steady windows after 5 s):**

| Segment / expected | Matched / rows | Accuracy |
|---|---:|---:|
| Baseline IDLE | 44 / 44 | 1.000 |
| Low + decrease NORMAL | 36 / 36 | 1.000 |
| Normal 12 Mbps elevated-or-high | 20 / 20 | 1.000 |
| High 18 Mbps HIGH_LOAD | 24 / 25 | 0.960 |
| Recovery tail non-high | 24 / 24 | 1.000 |
| Graded within-one-level | 125 / 125 | 1.000 |

Confusion for the 12 Mbps phase splits between ELEVATED (12) and HIGH_LOAD
(8), reflecting that DL 12 Mbps sits near the observed cell capacity (~12.8
Mbps at 40 % PRB) with growing queue delay; the evaluation treats either as
"elevated-or-high" and documents the boundary. In the 18 Mbps phase one of 25
steady-window samples was ELEVATED instead of HIGH_LOAD (adjacent level), so
within-one-level stays 1.000.

**Decision consistency:** 6/6 runs selected actions; total `NOTIFY_OPERATOR` 8
and `APP_RATE_REDUCTION` 7; stability window (3) and cooldown (8 s) were
respected; every selected action matches its deterministic state mapping
(ELEVATED → NOTIFY_OPERATOR, HIGH_LOAD → APP_RATE_REDUCTION); all records
remain `DRY_RUN` with `control_request_sent=false`.

**Radio performance (KPM mean across 3 repetitions, observational):**

| Direction | Phase | Achieved offered (Mbit/s) | KPM throughput (kbps) | Max PRB (%) | Max DL RLC delay (0.1 ms) |
|---|---|---:|---:|---:|---:|
| DL | low 5 | 5.00 | 4319.5 | 17 | 10.0 |
| DL | normal 12 | 12.00 | 10654.4 | 40 | 1530.7 |
| DL | high 18 | 18.00 | 11205.5 | 40 | 16051.0 |
| DL | decrease 5 | 5.00 | 4520.1 | 17 | 15307.2 |
| UL | low 5 | 4.96 | 4222.8 (UL) | 15 (UL) | 12.7 |
| UL | normal 12 | 11.93 | 10829.0 (UL) | 36 (UL) | 13.6 |
| UL | high 18 | 17.87 | 16662.2 (UL) | 51 (UL) | 16.1 |
| UL | decrease 5 | 4.97 | 4912.7 (UL) | 15 (UL) | 17.5 |

The high phase shows higher RAN load than low in both directions (DL
throughput 4319.5 → 11205.5 kbps and PRB 17 → 40 %; UL 4222.8 → 16662.2 kbps
and PRB 15 → 51 %). DL delay explodes at high offered load because the cell
saturates and the RLC queue grows; the residual queued data also explains the
high max delay observed at the start of the DL decrease window (15307.2 in
0.1 ms units) while throughput/PRB already dropped. Because RM is `DRY_RUN`
observe-only, no control action was executed and **no throughput/latency
improvement is claimed**. Aggregates: `results/b10-integrated.txt`,
`results/b10-summary.json`, `results/b10-classification.csv`,
`results/b10-radio.csv`.

## 6. Discussion

- **Deterministic measurement vs inference:** KPM values, flow/port counters,
  captures and iperf3 outputs are direct measurements. Edge-AI states and RM
  actions are deterministic rule-based inferences over those measurements;
  they are evaluated against controlled traffic segments, not presented as
  probabilistic predictions. No ML model is claimed.
- **High throughput is not congestion:** the 12–18 Mbps DL cases keep
  throughput near the cell ceiling while PRB and RLC delay reveal queue
  buildup; the rules use PRB and delay in addition to throughput.
- **Cross-layer agreement:** Scenario A demonstrates snapshot/counter/pcap
  agreement and interval-correct rate normalization; Scenario B demonstrates
  end-to-end alignment of KPM, Edge-AI and RM records by sequence and
  timestamp, with explicit missing-value handling (`unavailable`).
- **Dry-run safety:** every RM decision is a recommendation; the audit fields
  make the absence of a control request explicit and testable.

## 7. Limitations

- Single UE / single PDU session: no multi-UE contention, fairness, slicing or
  inter-cell balancing.
- KPM Style 1 / Format 1 is E2-node level and carries no UE identifier; UE
  context comes from run metadata, not from the KPM record.
- `DRB.RlcSduDelayDl` is downlink-only and `unavailable` with no DL traffic;
  pure-UL classification relies on PRB.
- Edge-AI is `rules-v1` only; the optional lightweight ML classifier was not
  implemented.
- Resource-Management is `DRY_RUN` only; E2SM-RC Control Style 2 actions were
  not validated or executed (B11 optional, not attempted).
- Lab host version deviations (CachyOS, Mininet 2.3.1b4, OVS 4.0.0) and the
  SCTP E42 port 36422 deviation; no supplied images.
- KPM report cadence jitter ~1.06–1.08 s at 1000 ms.
- DL 12 Mbps is near cell capacity, so ELEVATED/HIGH_LOAD boundary labels are
  both accepted for that offered load.

## 8. Conclusions

Scenario A delivers a verified programmable SDN network with reproducible
shaping characterization, cross-layer observability, automated analysis and
differentiated classification-based policy. Scenario B delivers a verified
O-RAN stack on the split-addressing 5G core: E2 setup, KPM monitoring with
five metrics and consolidated CSV export, a transparent Edge-AI rule baseline,
and a `DRY_RUN` Resource-Management xApp with stability/cooldown and explicit
no-control semantics, evaluated across six aligned integrated runs. Every
claimed capability is traceable to a passing gate and an artifact under
`results/`; limitations and deviations are stated explicitly.

## Appendix A — Reproducibility commands

Scenario A (root needed for Mininet/OVS gates):

```bash
scenario-a-sdn/scripts/up-controller.sh
sudo scenario-a-sdn/scripts/verify-a3.sh
sudo scenario-a-sdn/scripts/verify-a5.sh
sudo scenario-a-sdn/scripts/verify-a6.sh
sudo scenario-a-sdn/scripts/verify-a7.sh
sudo scenario-a-sdn/scripts/verify-a8.sh
./scenario-a-sdn/scripts/verify-a9.sh
sudo scenario-a-sdn/scripts/verify-a10.sh
```

Scenario B (Project 2 stack stopped; core then RAN):

```bash
./core/scripts/up.sh
./core/scripts/verify-b1.sh
./scenario-b-oran/xapps/build-xapps.sh
./scenario-b-oran/scripts/up.sh
./scenario-b-oran/scripts/verify-b2.sh
./scenario-b-oran/scripts/verify-b3.sh
./scenario-b-oran/scripts/verify-b4.sh
./scenario-b-oran/scripts/verify-b5.sh
./scenario-b-oran/scripts/verify-b6.sh
./scenario-b-oran/scripts/verify-b7.sh
./scenario-b-oran/scripts/verify-b8.sh
./scenario-b-oran/scripts/verify-b9.sh
./scenario-b-oran/scripts/verify-b10.sh
./scenario-b-oran/scripts/down.sh
./core/scripts/down.sh
```

Notes: Scenario A gates that need Mininet/OVS run with `sudo`; A4 and A9 do
not. Scenario B gates are rerunnable while the core and RAN are up;
`verify-b10.sh` takes about six minutes.

## Appendix B — Evidence index

See [`verification.md`](verification.md) for the gate-by-gate table with
commands, observed results and artifact paths. Key artifacts:
`results/a7-traffic.txt`, `results/a8-observability.txt`,
`results/a9-analysis.txt`, `results/a10-classification.txt`,
`results/b1-core.txt`–`results/b10-integrated.txt`,
`results/b7-kpm.csv`, `results/b8-edge-ai.csv`,
`results/b9-rm-decisions.csv`, `results/b10-summary.json`, and per-run records
under `results/b10/<run_id>/`.
