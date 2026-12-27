# TODO — Project 3

Legend: `[ ]` pending · `[~]` in progress · `[x]` done and evidenced.
Every `[x]` needs a row in `docs/verification.md` pointing at an artifact.

---

## F — Foundations

- [x] **F1** Repository, README, AGENTS.md, TODO, docs skeleton.
- [x] **F2** Host capability baseline: docker, compose, OVS module, kernel,
      CPUs/RAM, free disk, `gh` auth. Save to `results/f2-host-baseline.txt`.
      *Done:* `results/f2-host-baseline.txt` (Mininet/OVS tools/iperf3 missing,
      OVS module present but not loaded, 27 GB free).
- [x] **F3** Install and pin Scenario A host tools: `openvswitch`, `mininet`,
      `iperf3`, `tcpdump`, `iproute2`, `socat`. Record exact versions. (needs sudo)
      *Done:* Mininet 2.3.1b4, OVS 4.0.0 (ovsdb-server + ovs-vswitchd active,
      module loaded), iperf3 3.22.1, tcpdump 4.99.7.
- [x] **F4** Confirm whether a course "supplied bundle" exists (images
      `telecom-lab-*`, `gnb_zmq.yaml`, `ue_zmq.conf`, custom monitor xApp). If
      not, freeze decision D5 and build equivalents.
      *Done:* the user confirmed there is no bundle; D5 stands.
- [x] **F5** Freeze upstream pins: Open5GS commit, OCUDU commit, srsRAN_4G
      release, FlexRIC commit, OS-Ken version. Write them in
      `docs/architecture.md` and in each Dockerfile label.
      *Done:* `docs/architecture.md` §3 records docker_open5gs
      `1f3bcf73f9...`, OCUDU `4baf426001...` (main 2026-12-21), srsRAN_4G
      `release_26_10` (`a5ed6e78f1...`), FlexRIC `1f04cc558e...` (master
      2023-12-07), OS-Ken 3.1.1. Dockerfile `revision` labels are set when the
      three Scenario B images are built in B3–B5.

## A — Scenario A (BASIC): SDN deployment, measurement, observability

- [x] **A1** Host preparation and verification. Mininet creates a basic
      topology, OVS creates/removes bridges, controller port reachable.
      *Gate:* `mn --test pingall` 0 % loss, OVS clean afterwards.
      *Done:* `results/a1-environment.txt` (2/2, 0 % dropped).
- [x] **A2** Two-host OVS baseline without external controller; ping 0 % loss;
      cleanup leaves no bridges, no `mn` processes, no stale veths.
      *Done:* `results/a2-baseline.txt` (2/2, 0 controllers, clean teardown).
- [x] **A3** Reference topology `scenario-a-sdn/topology/scenario_a.py`:
      s1–s2–s3 linear, h1/h2 on s1, h3/h4 on s3, fixed IPs and DPIDs, TCLink
      **TBF** 100 Mbit/s / 1 ms / 0 % / 1000 packets.
      *Gate:* 6 links up, `tc qdisc` shows tbf+netem on every interface.
      *Done:* `results/a3-topology.txt` (A3 PASS, 79 checks on kernel
      `7.3.9-1-cachyos` (re-verified 2026-12-27; baseline was 7.3.8): 6 links,
      tbf rate 100Mbit + netem delay 1ms/limit 1000
      on both ends of every link, pingall 0 %, clean teardown).
- [x] **A4** OS-Ken `3.1.1` image `telecom-lab-osken:1.0`, container
      `scenario-a-osken` host network, listening on `6633`, learning-switch app
      loaded, no fatal errors. Controller starts **before** the switches.
      *Done:* `results/a4-controller.txt` (listening, BRICK, no Traceback).
- [x] **A5** OpenFlow 1.3 integration, fail-secure mode; three sessions, three
      DPIDs, protocol 1.3 shown by `ovs-vsctl`.
      *Done:* `results/a5-openflow.txt` (3 sessions, table-miss on all three).
- [x] **A6** Learning switch: table-miss rule, packet-in, MAC learning, flood,
      flow install. *Gate:* `pingall` 0 % loss; flow tables show the
      `h1–s1–s2–s3–h4` path with the expected port pairs; logs show
      connection/packet-in/learn/flow-mod events.
      *Done:* `results/a6-learning.txt` (A6 PASS: learned path s1 1→3, s2 1→2,
      s3 3→2, no packet-in after learning, flow counter grew, pingall 0 %).
- [x] **A7** Traffic characterisation: TCP and UDP `h1→h4` at 50 / 80 /
      100 Mbit/s. Record offered vs received, jitter, retransmits, loss.
      Reproduce the reference shape (~49.7 Mbit/s @50, ~79 Mbit/s @80,
      100 = saturation with loss). One directory per run.
      *Done:* `results/a7-traffic.txt` (A7 PASS, 6 run dirs under
      `scenario-a-sdn/experiments/`): UDP 49.958 @50 and 79.934 @80 with zero
      loss (jitter 0.0102/0.0070 ms), UDP 97.153 @100 with 1362/85043 (1.60 %)
      loss; TCP 49.974/79.938/95.378 with 0/0/26 retransmits (re-verified
      2026-12-27 on kernel 7.3.9).
- [x] **A8** Observability: stable MAC state, before/after flow and port
      snapshots, bounded pcap on h1 (UDP filter + packet limit), counter deltas
      per switch, adjacent-port consistency, PCAP metadata inspection.
      *Gate:* the three switches describe the same path and the inter-switch
      counters agree.
      *Done:* `results/a8-observability.txt` (A8 PASS): flow delta identical on
      s1/s2/s3 (+42537 packets, +64294809 bytes), inter-switch ports match
      exactly (s1 p3 TX = s2 p1 RX 42545; s2 p2 TX = s3 p3 RX 42551), bounded
      pcap 25000 packets (24999 x 1470 B data + 1 x 4 B iperf3 probe) over
      5.888 s; aggregate flow counter vs 42522 UDP datagrams differs by +15 TCP
      control frames; observation interval 10.951 s (snapshot midpoints;
      re-verified 2026-12-27).
- [x] **A9** `scenario-a-sdn/measurement/analyze_experiment.py`: consumes an
      experiment directory, parses before/after flow and port snapshots, iperf3
      JSON and pcap metadata; emits CSV + human report; normalises byte deltas
      by the tightly timestamped observation interval; separates aggregate
      destination-MAC counters from protocol-specific packets.
      *Done:* `results/a9-analysis.txt` + `results/a9-metrics.csv` (A9 PASS,
      idempotent): reproduces the A8 run from its files alone; observation
      interval 10.951 s used for normalisation (46.971 Mbit/s flow-level;
      naive iperf3-duration division 51.119 Mbit/s rejected); flow delta
      42537 pkts / 64294809 B identical on s1/s2/s3; ports 42545/42551 exact;
      pcap 25000; aggregate flow - UDP = +15 control frames kept separate.
- [x] **A10** Traffic classification and SDN policy: per-flow controller state
      (headers, transport, sizes, timing, duration, counters), classification
      of known ground-truth classes, differentiated flow rules, validation
      against the generator configuration and evaluation with throughput, loss,
      delay/jitter, flow-table changes and packet evidence.
      *Done:* `results/a10-classification.txt` (A10 PASS, run
      `20261227T135032_a10_classification`): controller classified icmp/tcp/udp
      matching ground truth; per-flow state (hits, bytes, sizes, timing,
      duration); policy rules on s1/s2/s3 — udp prio 30 cookie 0x554450
      (10206 pkts), tcp prio 20 cookie 0x544350 (10432), icmp prio 15 cookie
      0x49434d (2), counters equal across switches; UDP 19.973 Mbit/s received,
      jitter 0.0062 ms, 0/10206 lost; TCP 20.067 Mbit/s, 0 retransmits;
      bounded pcaps icmp 6 / udp 2000 / tcp 200 packets; initial tables only
      table-miss (re-verified 2026-12-27).
- [ ] **A11** *(optional)* Multi-path traffic engineering with an explicit
      second inter-switch path and path selection by class/load.

## B — Scenario B (ADVANCED): O-RAN intelligent RAN

- [x] **B1** Project 3 core profile under `core/`: Open5GS with split
      N2/N3/N4/SBI/N6 networks and the brief's addresses; AMF/SMF/UPF up;
      subscriber for srsUE provisioned; DNN `internet`; DN endpoint
      `10.20.6.20` serving iperf3. *Gate:* N2/N3/N4/N6 path verified from a
      test UE or from the core side, with captures.
      *Done:* `results/b1-core.txt` (B1 PASS): 14 containers up (p3-*);
      fixed addresses on 5 networks (10.20.2/3/4/5/6.0/24); subscriber
      001011234567895 with APN internet in Mongo; AMF NGAP 10.20.2.12:38412,
      AMF/SMF SBI 7777, SMF/UPF PFCP 8805, UPF GTP-U 10.20.3.14:2152,
      ogstun 10.45.0.1/16; NRF HTTP/2 reachable from AMF/SMF and 9 NF
      registrations; bounded ICMP captures on N2/N3/N4/N6; DN return route
      via 10.20.6.14 and iperf3 10.20.6.20 reachable from UPF. Project 2
      stack was stopped for the mutual-exclusion rule (restore with its
      `host-up.sh`).
- [x] **B2** RAN network `project3-ric-lab_ran-net` `10.20.11.0/24` and the
      three foundational containers; gNB multi-homed `.10` + N2 `.11` +
      N3 `.11`; xApp addresses `.31`–`.34` reserved. *Gate:* interfaces and
      addresses verified; gNB reaches AMF/UPF.
      *Done:* `results/b2-ran-network.txt` (B2 PASS): ran-net 10.20.11.0/24
      with p3-gnb `.10` (plus N2 `.11`, N3 `.11`), p3-srsue `.20`,
      p3-flexric `.30`; `.31`–`.34` unassigned at B2 time (later assigned to
      the xApps in B7–B10); gNB reaches AMF 10.20.2.12 and
      UPF 10.20.3.14 with bounded ICMP captures; ran-net reachability ok.
      Images `telecom-lab-{flexric,srsue,ocudu}:1.0` built from the F5 pins
      (labels verified; FlexRIC E2AP_V3+KPM_V3_00 built with clang, srsUE ZMQ,
      OCUDU gnb ZMQ/E2). In B2 the containers ran idle (`sleep infinity`);
      B3/B4 now run `nearRT-RIC` and `gnb`.
- [x] **B3** FlexRIC Near-RT RIC `telecom-lab-flexric:1.0`: `/usr/local/lib/flexric`,
      `10.20.11.30`, E2 `36421`/SCTP, E42 `36422`, KPM + RC service models
      loaded, RAN function IDs 2 and 3.
      *Gate:* E2 Setup Request → Response, both RAN functions registered.
      *Done:* `results/b3-flexric.txt` (B3 PASS, 21 checks): nearRT-RIC on
      10.20.11.30; E2 SCTP 10.20.11.30:36421 and E42 10.20.11.30:36422
      listeners (E42 is SCTP in this FlexRIC snapshot, documented in AGENTS and
      architecture); KPM v3.00 loaded as SM id 2, RC v1.03 as SM id 3; RIC
      received E2 Setup Request from gNB node 411 (`ngran_gNB_DU`), gNB got
      `E2setupResponse` and both sides registered RAN function IDs 2 (KPM) and
      3 (RC); SCTP association ESTAB 10.20.11.10↔10.20.11.30. The E2 Setup
      exchange uses the gNB E2 agent from B4, brought up in the same compose.
- [x] **B4** OCUDU gNB `telecom-lab-ocudu:1.0` with `gnb_zmq.yaml`: N2/N3
      preserved, `e2.enable_du_e2`, KPM + RC enabled, RIC `10.20.11.30:36421`,
      bind `10.20.11.10`, RLC + scheduler metrics, DU period 1000 ms, radio
      n3/368500/10 MHz/SCS15/PCI 1/PLMN 00101/TAC 1.
      *Gate:* cell up, NG Setup with AMF, E2 setup with RIC.
      *Done:* `results/b4-gnb.txt` (B4 PASS, 37 checks): config invariants
      (ZMQ 11.52 Msps, n3, ARFCN 368500, 10 MHz, SCS 15, PCI 1, PLMN 00101,
      TAC 1, N2 bind 10.20.2.11, N3 bind 10.20.3.11, DU E2 + KPM + RC, RIC
      10.20.11.30:36421, E2 bind 10.20.11.10); cell up (52 CRBs, scheduling and
      MAC cell activated, DU-High started, F1 Setup ok); NG Setup
      10.20.2.11→10.20.2.12:38412 successful, AMF counts 1 gNB; E2 Setup
      successful with RAN function IDs 2 and 3; N3 GTP-U socket
      10.20.3.11:2152. RLC/scheduler metric names and the 1000 ms DU period are
      exercised by the KPM subscriptions in B6/B7.
- [x] **B5** srsUE `telecom-lab-srsue:1.0` with `ue_zmq.conf`: ZMQ,
      `base_srate 11.52e6`, n3, USIM matching Open5GS, DNN `internet`, IPv4.
      *Gate:* random access, RRC, registration, PDU session, address from
      `10.45.0.0/16` on `tun_srsue` inside the `ue1` namespace (brief reference
      UE `10.45.0.5`), DN reachability both directions.
      *Done:* `results/b5-srsue.txt` (B5 PASS, 46 checks): config invariants
      (ZMQ 11.52 Msps, n3, 368500, SSB 367930, 52 PRB, SCS 15, USIM
      001011234567895, APN internet/IPv4, netns ue1, tun_srsue); cell search
      PCI 1, RA completed, RRCSetup/RRCSetupComplete, Registration Accept,
      PDU Session Establishment successful (Open5GS assigned 10.45.0.2 from
      the pool; the address is dynamic, .2/.4/.6 observed across runs);
      tun_srsue 10.45.0.2/16 inside ue1 with default via 10.45.0.1;
      SMF/UPF session record for the UE IPv4; gateway ping 0% loss; UE<->DN
      10.20.6.20 ICMP 0% loss both directions with bounded capture on p3-dn.
      Also fixed the core template alias bug that left the SMF/UPF session
      subnet empty (`UE_IPV4_INTERNET_APN_SUBNET`/`UE_IPV4_IMS_SUBNET` added to
      `core.env`; B1 gate now checks the rendered session subnets).
- [x] **B6** KPM xApp initial (`xapp_oran_moni`): E42 `10.20.11.30:36422`,
      E2SM-KPM v3, 1000 ms, Format 1, `ngran_gNB_DU`, `DRB.UEThpDl` +
      `DRB.UEThpUl`. *Gate:* indications arrive every second and react to UE
      traffic.
      *Done:* `results/b6-kpm.txt` (B6 PASS): custom `xapp_kpm_p3` (the pinned
      FlexRIC commit lacks `xapp_oran_moni`) at `10.20.11.31`, E42 36422,
      KPM Style 1 / Action Format 1 / Indication Format 1, 1000 ms, E2 node
      `ngran_gNB_DU`, metrics `DRB.UEThpDl` + `DRB.UEThpUl` (kbps);
      `name_source=indication` (populated measurement list); 29 indications in
      the window, intervals 1063–1067 ms (median 1065.0 ms); baseline 0 kbps and
      burst peaks 1449.2 kbps UL / 1436.8 kbps DL during ping bursts (UE↔DN).
      gNB config: `enable_rlc` + `enable_sched`, `du_report_period: 1000`;
      `inactivity_timer: 7200` for the pinned srsUE idle-resume limitation.
- [x] **B7** Extended KPM + export: add `RRU.PrbTotDl`, `RRU.PrbTotUl`,
      `DRB.RlcSduDelayDl`; one consolidated CSV/JSON per run with run id,
      timestamp, interval, values, units, cell/UE ids; document the
      subscription-order mapping and any unavailable field.
      *Done:* `results/b7-kpm-extended.txt` (B7 PASS): custom KPM xApp at
      `10.20.11.32`, same KPM Style 1 / Action Format 1 / Indication Format 1
      at 1000 ms; gNB admitted all five metrics in subscription order
      `DRB.UEThpDl, DRB.UEThpUl, RRU.PrbTotDl, RRU.PrbTotUl, DRB.RlcSduDelayDl`;
      consolidated CSV `results/b7-kpm.csv` (37 rows, header with units,
      `names_source=indication`, intervals 1063–1072 ms, median 1064.0 ms);
      values during UE bursts: DL/UL throughput up to 2404 kbps, PRB DL/UL up
      to 7 %, RLC SDU delay 9.8–19.7 in 0.1 ms units (23/37 numeric rows;
      populated only when traffic exists; `unavailable` when idle); metadata `results/b7-run-meta.json`
      records run id, traffic windows, gNB/cell context (source: gNB config) and
      notes that Style 1 E2-node reports carry no UE identifier.
- [x] **B8** Edge-AI xApp: documented data exchange (file/REST/queue), cleaning
      and alignment, moving averages/trends, transparent rule-based baseline
      with justified thresholds, optional lightweight model with a
      time-based split, structured output with state, score, model version.
      *Done:* `results/b8-edge-ai.txt` (B8 PASS): `p3-edge-ai` at
      `10.20.11.33` consumes `/runs/<run_id>/kpm.csv` as an append-only file
      exchange and writes `/runs/<run_id>/edge_ai.csv`; `edge_ai.py` validates
      header, deduplicates seq, skips incomplete lines and missing
      throughput/PRB rows, computes W=5 moving averages and linear trends, and
      applies `rules-v1` (IDLE <150 kbps & PRB 0; NORMAL <20 % PRB and
      <20 ms; ELEVATED >=20 % PRB or >=20 ms; HIGH_LOAD >=40 % PRB or
      >=50 ms; throughput alone never classifies load). Controlled ramp with
      iperf3 UDP: baseline IDLE 10 rows; DL 5 Mbps NORMAL 7; DL 12 Mbps
      ELEVATED/HIGH 5 plus NORMAL 4; DL 18 Mbps HIGH 11; UL 5 Mbps NORMAL 7;
      UL 12 Mbps ELEVATED 5; UL 18 Mbps HIGH 4; tail returns to IDLE.
      87 KPM rows aligned 1:1 (seq 1–87, intervals 1063–1073 ms, analysis
      latency 10–433 ms; states IDLE 15, NORMAL 33, ELEVATED 13, HIGH_LOAD
      26). CSV
      `results/b8-edge-ai.csv`, KPM copy `results/b8-kpm.csv`, metadata
      `results/b8-run-meta.json`. Optional ML model not added (rule baseline
      only; documented). `telecom-lab-srsue:1.0` rebuilt with the `iperf3`
      runtime package (same pinned srsRAN revision) for controlled traffic.
- [x] **B9** Resource-Management xApp: `DRY_RUN`, observe-only, policy over
      load + PRB + delay, stability window/cooldown, structured decision
      records with policy version and explicit "no control request sent".
      *Done:* `results/b9-resource-mgmt.txt` (B9 PASS): `p3-resource-mgmt` at
      `10.20.11.34` consumes `/runs/<run_id>/edge_ai.csv` and writes
      `/runs/<run_id>/rm_decisions.csv`; policy `rm-rules-v1`, stability 3
      samples, cooldown 8 s; self-tests 26 assertions; live ramp 76 KPM /
      76 Edge-AI / 76 RM rows: `NO_ACTION` 37, `ACTION_REJECTED` 34
      (stability 6, cooldown 28), `ACTION_SELECTED` 5 (`NOTIFY_OPERATOR` 2,
      `APP_RATE_REDUCTION` 3); every record `mode=DRY_RUN`,
      `control_request_sent=false`, execution `no control request sent`;
      bounded `cap_mbps` in [1, 10]; target validated with UE IP; E2SM-RC
      action catalog entry explicitly unvalidated and never selected.
      CSV `results/b9-rm-decisions.csv`, supporting `results/b9-kpm.csv`,
      `results/b9-edge-ai.csv`, `results/b9-run-meta.json`.
- [x] **B10** Integrated experiments: baseline / low / normal / high, ramp-up
      and ramp-down, repetitions; align KPM, AI and RM records by timestamp;
      evaluate classification and decision consistency separately from radio
      performance; document single-UE limitations.
      *Done:* `results/b10-integrated.txt` (B10 PASS): 6 runs (3 DL + 3 UL
      repetitions, base id `20261227T154059Z_b10`) of 48–52 aligned rows each
      over baseline idle → low 5 → normal 12 → high 18 → decrease 5 Mbps →
      idle; every phase has KPM rows and ≥50 % offered traffic achieved.
      Classification (steady windows): baseline IDLE 44/44; low+decrease
      NORMAL 36/36; normal 12 Mbps elevated-or-high 20/20; high HIGH_LOAD
      24/25 (one ELEVATED; accuracy 0.96); recovery non-high 24/24; graded
      within-one-level 125/125.
      RM: 6/6 runs selected actions in DRY_RUN (`NOTIFY_OPERATOR` 8,
      `APP_RATE_REDUCTION` 7), cooldown 8 s and stability 3 respected;
      rejections stability 12 / cooldown 92; every record
      `control_request_sent=false`. Radio (mean across 3 reps, KPM): DL low
      4319.5 kbps/17 % PRB → high 11205.5 kbps/40 % PRB/max delay 16051.0
      (0.1 ms); UL low 4222.8 kbps/15 % PRB → high 16662.2 kbps/51 % PRB;
      no radio improvement is claimed because RM is DRY_RUN observe-only.
      Per-run CSVs under `results/b10/<run_id>/`, aggregates
      `results/b10-classification.csv`, `results/b10-radio.csv`,
      `results/b10-summary.json` (limitations documented: single UE, node-level
      KPM without UE id, DL-only RLC delay, rule-only Edge-AI, DRY_RUN only,
      unvalidated E2SM-RC action, 12 Mbps DL boundary near capacity, ~1.06–1.08 s
      KPM jitter).
- [ ] **B11** *(optional)* E2SM-RC control action, Control Service Style 2,
      validated against the deployed versions, with before/after measurement
      evidence.

## C — Deliverables

- [x] **C1** `README.md` documents deploy → control → measure → observe →
      analyse → infer → manage with reproducibility steps.
- [x] **C2** `docs/report.md` technical report: design, results, evaluation,
      limitations, deviations from the reference implementation.
- [x] **C3** `docs/verification.md` complete evidence index (every phase).
- [x] **C4** Defence material (script, demo plan, captures) kept **outside** the
      repository and gitignored (`../5G-3-SDN-ORAN-defensa/GUION-DEFENSA.md`).
- [x] **C5** Final acceptance run from a clean checkout on the lab host.
      *Done:* clean clone at `cca191b` built xApps from pinned source, brought
      up core and RAN from scratch and passed **B1–B10**
      (`results/c5-acceptance.txt`,
      `results/c5-acceptance-b10-integrated.txt`,
      `results/c5-acceptance-b10-summary.json`). After kernel 7.3.9 reboot the
      Scenario A gates were rerun by the user on 2026-12-27: A3, A5–A10 all
      PASS; A4 re-verified PASS after the `ss` fallback fix; A1/A2 remain
      recorded PASS.

---

## Sequencing (confirmed 2026-12-03)

- No supplied bundle: all `telecom-lab-*` images and configs are built here.
- Scenario A first; Scenario B starts only when Scenario A is green.
- Repository name confirmed: `5G-3-SDN-ORAN`.

## Open questions

1. Is a live demo required, or only the repository and the report?
