# Requirements — condensed

Our own condensation of the Project 3 brief, for planning and agent use. The
PDF in `../5G-3 Project/` remains the source of truth; this file is not a
substitute and must not be quoted as the brief.

## Global

- Reproducible, Docker-based engineering.
- Evidence chain: controlled activity → telemetry → observation → analysis/
  inference → validated decision.
- Report in Markdown or PDF in the GitHub repository.
- Distinguish deterministic measurement from model-based inference, and
  validated capability from experimental extension.

## Scenario A (BASIC) — required results

| Area | Requirement |
|---|---|
| Environment | Mininet, OVS, Docker, Python, iperf3, tcpdump installed and verified |
| Baseline | two-host OVS topology without controller, zero-loss ping, clean teardown |
| Topology | 3 switches linear, 4 hosts, fixed IPs/DPIDs, TBF 100 Mbit/s / 1 ms / 0 % / 1000 pkts |
| Controller | Dockerized OS-Ken 3.1.1, container `scenario-a-osken`, host network, TCP 6633 |
| OpenFlow | 1.3, fail-secure, three sessions, expected DPIDs |
| Learning switch | table-miss, packet-in, MAC learning, flood, flow install, full reachability |
| Traffic | TCP + UDP 50 / 80 / 100 Mbit/s, throughput/jitter/retransmits/loss recorded |
| Observability | bounded pcap, before/after flow and port snapshots, counter deltas, cross-check across switches |
| Automation | reusable analyser producing CSV + human report; timestamped observation intervals |
| Classification | ground-truth classes, header/timing/counter features, differentiated rules, experimental validation |
| Optional | multi-path traffic engineering |

## Scenario B (ADVANCED) — required results

| Area | Requirement |
|---|---|
| Core | Project 2 Open5GS core operational: AMF, SMF, UPF, SBI, N6, subscriber, DNN `internet` |
| RAN network | `project3-ric-lab_ran-net` `10.20.11.0/24`, gNB `.10`, sUE `.20`, FlexRIC `.30`, xApps `.31`–`.34` |
| RIC | FlexRIC with KPM (id 2) and RC (id 3), E2 `36421`/SCTP, E42 `36422` |
| gNB | OCUDU, N2/N3 preserved, E2 agent, KPM + RC, RLC/scheduler metrics, 1000 ms |
| UE | srsUE over ZMQ at 11.52 Msps, registration, PDU session, address from `10.45.0.0/16` (brief reference `10.45.0.5`), DN reachability |
| KPM xApp | subscription (KPM v3, Format 1, 1000 ms, `ngran_gNB_DU`) + indications, throughput metrics |
| Extended KPM | add PRB DL/UL and RLC SDU delay DL; consolidated CSV/JSON per run; units and order documented |
| Edge-AI | documented data exchange, preprocessing, features, transparent rule baseline, optional lightweight model, structured outputs |
| Resource-Mgmt | observe-only `DRY_RUN`, policy beyond throughput alone, stability logic, structured decision records |
| Integrated | baseline/low/normal/high traffic, increase and decrease, repetitions, aligned KPM/AI/RM records, limitations stated |
| Optional | E2SM-RC control action, only if the deployed versions support the exact action |

## Mandatory vs optional

- Mandatory: everything above except the two rows explicitly marked optional.
- The Resource-Management xApp is mandatory **as a dry-run** application. It must
  not require a successful RC control action.
- Single-UE scope is accepted. Multi-UE contention, fairness, slicing and
  inter-cell balancing are out of scope unless added as extensions.
