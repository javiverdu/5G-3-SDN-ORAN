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
- [ ] **F5** Freeze upstream pins: Open5GS commit, OCUDU commit, srsRAN_4G
      release, FlexRIC commit, OS-Ken version. Write them in
      `docs/architecture.md` and in each Dockerfile label.

## A — Scenario A (BASIC): SDN deployment, measurement, observability

- [x] **A1** Host preparation and verification. Mininet creates a basic
      topology, OVS creates/removes bridges, controller port reachable.
      *Gate:* `mn --test pingall` 0 % loss, OVS clean afterwards.
      *Done:* `results/a1-environment.txt` (2/2, 0 % dropped).
- [x] **A2** Two-host OVS baseline without external controller; ping 0 % loss;
      cleanup leaves no bridges, no `mn` processes, no stale veths.
      *Done:* `results/a2-baseline.txt` (2/2, 0 controllers, clean teardown).
- [ ] **A3** Reference topology `scenario-a-sdn/topology/scenario_a.py`:
      s1–s2–s3 linear, h1/h2 on s1, h3/h4 on s3, fixed IPs and DPIDs, TCLink
      **TBF** 100 Mbit/s / 1 ms / 0 % / 1000 packets.
      *Gate:* 6 links up, `tc qdisc` shows tbf+netem on every interface.
      *Blocked:* passed on the old link order; the port map was reordered to match
      the brief (s3 3→2) and the re-run needs a reboot into kernel `7.3.8-1`
      (the running `7.3.7-2` has no module tree, so `sch_tbf` cannot load).
- [x] **A4** OS-Ken `3.1.1` image `telecom-lab-osken:1.0`, container
      `scenario-a-osken` host network, listening on `6633`, learning-switch app
      loaded, no fatal errors. Controller starts **before** the switches.
      *Done:* `results/a4-controller.txt` (listening, BRICK, no Traceback).
- [x] **A5** OpenFlow 1.3 integration, fail-secure mode; three sessions, three
      DPIDs, protocol 1.3 shown by `ovs-vsctl`.
      *Done:* `results/a5-openflow.txt` (3 sessions, table-miss on all three).
- [ ] **A6** Learning switch: table-miss rule, packet-in, MAC learning, flood,
      flow install. *Gate:* `pingall` 0 % loss; flow tables show the
      `h1–s1–s2–s3–h4` path with the expected port pairs; logs show
      connection/packet-in/learn/flow-mod events.
- [ ] **A7** Traffic characterisation: TCP and UDP `h1→h4` at 50 / 80 /
      100 Mbit/s. Record offered vs received, jitter, retransmits, loss.
      Reproduce the reference shape (~49.7 Mbit/s @50, ~79 Mbit/s @80,
      100 = saturation with loss). One directory per run.
- [ ] **A8** Observability: stable MAC state, before/after flow and port
      snapshots, bounded pcap on h1 (UDP filter + packet limit), counter deltas
      per switch, adjacent-port consistency, PCAP metadata inspection.
      *Gate:* the three switches describe the same path and the inter-switch
      counters agree.
- [ ] **A9** `scenario-a-sdn/measurement/analyze_experiment.py`: consumes an
      experiment directory, parses before/after flow and port snapshots, iperf3
      JSON and pcap metadata; emits CSV + human report; normalises byte deltas
      by the tightly timestamped observation interval; separates aggregate
      destination-MAC counters from protocol-specific packets.
- [ ] **A10** Traffic classification and SDN policy: per-flow controller state
      (headers, transport, sizes, timing, duration, counters), classification
      of known ground-truth classes, differentiated flow rules, validation
      against the generator configuration and evaluation with throughput, loss,
      delay/jitter, flow-table changes and packet evidence.
- [ ] **A11** *(optional)* Multi-path traffic engineering with an explicit
      second inter-switch path and path selection by class/load.

## B — Scenario B (ADVANCED): O-RAN intelligent RAN

- [ ] **B1** Project 3 core profile under `core/`: Open5GS with split
      N2/N3/N4/SBI/N6 networks and the brief's addresses; AMF/SMF/UPF up;
      subscriber for srsUE provisioned; DNN `internet`; DN endpoint
      `10.20.6.20` serving iperf3. *Gate:* N2/N3/N4/N6 path verified from a
      test UE or from the core side, with captures.
- [ ] **B2** RAN network `project3-ric-lab_ran-net` `10.20.11.0/24` and the
      three foundational containers; gNB multi-homed `.10` + N2 `.11` +
      N3 `.11`; xApp addresses `.31`–`.34` reserved. *Gate:* interfaces and
      addresses verified; gNB reaches AMF/UPF.
- [ ] **B3** FlexRIC Near-RT RIC `telecom-lab-flexric:1.0`: `/usr/local/lib/flexric`,
      `10.20.11.30`, E2 `36421`/SCTP, E42 `36422`, KPM + RC service models
      loaded, RAN function IDs 2 and 3.
      *Gate:* E2 Setup Request → Response, both RAN functions registered.
- [ ] **B4** OCUDU gNB `telecom-lab-ocudu:1.0` with `gnb_zmq.yaml`: N2/N3
      preserved, `e2.enable_du_e2`, KPM + RC enabled, RIC `10.20.11.30:36421`,
      bind `10.20.11.10`, RLC + scheduler metrics, DU period 1000 ms, radio
      n3/368500/10 MHz/SCS15/PCI 1/PLMN 00101/TAC 1.
      *Gate:* cell up, NG Setup with AMF, E2 setup with RIC.
- [ ] **B5** srsUE `telecom-lab-srsue:1.0` with `ue_zmq.conf`: ZMQ,
      `base_srate 11.52e6`, n3, USIM matching Open5GS, DNN `internet`, IPv4.
      *Gate:* random access, RRC, registration, PDU session, `10.45.0.5` on
      `tun_srsue` inside the `ue1` namespace, DN reachability both directions.
- [ ] **B6** KPM xApp initial (`xapp_oran_moni`): E42 `10.20.11.30:36422`,
      E2SM-KPM v3, 1000 ms, Format 1, `ngran_gNB_DU`, `DRB.UEThpDl` +
      `DRB.UEThpUl`. *Gate:* indications arrive every second and react to UE
      traffic.
- [ ] **B7** Extended KPM + export: add `RRU.PrbTotDl`, `RRU.PrbTotUl`,
      `DRB.RlcSduDelayDl`; one consolidated CSV/JSON per run with run id,
      timestamp, interval, values, units, cell/UE ids; document the
      subscription-order mapping and any unavailable field.
- [ ] **B8** Edge-AI xApp: documented data exchange (file/REST/queue), cleaning
      and alignment, moving averages/trends, transparent rule-based baseline
      with justified thresholds, optional lightweight model with a
      time-based split, structured output with state, score, model version.
- [ ] **B9** Resource-Management xApp: `DRY_RUN`, observe-only, policy over
      load + PRB + delay, stability window/cooldown, structured decision
      records with policy version and explicit "no control request sent".
- [ ] **B10** Integrated experiments: baseline / low / normal / high, ramp-up
      and ramp-down, repetitions; align KPM, AI and RM records by timestamp;
      evaluate classification and decision consistency separately from radio
      performance; document single-UE limitations.
- [ ] **B11** *(optional)* E2SM-RC control action, Control Service Style 2,
      validated against the deployed versions, with before/after measurement
      evidence.

## C — Deliverables

- [ ] **C1** `README.md` documents deploy → control → measure → observe →
      analyse → infer → manage with reproducibility steps.
- [ ] **C2** `docs/report.md` technical report: design, results, evaluation,
      limitations, deviations from the reference implementation.
- [ ] **C3** `docs/verification.md` complete evidence index (every phase).
- [ ] **C4** Defence material (script, demo plan, captures) kept **outside** the
      repository and gitignored.
- [ ] **C5** Final acceptance run from a clean checkout on the lab host.

---

## Sequencing (confirmed 2026-12-03)

- No supplied bundle: all `telecom-lab-*` images and configs are built here.
- Scenario A first; Scenario B starts only when Scenario A is green.
- Repository name confirmed: `5G-3-SDN-ORAN`.

## Open questions

1. Is a live demo required, or only the repository and the report?
