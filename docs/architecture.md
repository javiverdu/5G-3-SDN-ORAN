# Architecture — Project 3

## 1. Scenario A — SDN deployment, measurement and observability

### Topology

```text
         10.0.0.1   10.0.0.2                10.0.0.3   10.0.0.4
            h1         h2                      h3         h4
             |          |                       |          |
        port1|     port2|                  port1|     port2|
            +----------+                        +----------+
            |    s1    |                        |    s3    |
            +----------+                        +----------+
                 |  port3                    port3 |
                 |                                |
                 +------------ s2 ----------------+
                        (linear: s1 - s2 - s3;
                         s2: port1 = s1, port2 = s3)
```

- Hosts: `10.0.0.1`–`10.0.0.4` in `10.0.0.0/24`.
- Switches: DPIDs `0000000000000001` (s1), `...0002` (s2), `...0003` (s3).
- Every link: Mininet `TCLink` with **TBF** shaper, 100 Mbit/s, 1 ms delay,
  0 % configured loss, 1000-packet queue.
- Controller: OS-Ken `3.1.1` in container `scenario-a-osken` (host networking),
  OpenFlow 1.3 over TCP `6633`.
- Primary measured path: `h1–s1–s2–s3–h4` → s1 `1→3`, s2 `1→2`, s3 `3→2`.

### Why TBF and not HTB

The reference implementation replaced Mininet's default HTB with TBF because
HTB produced source-side packet loss under controlled UDP workloads. The
shaping configuration is part of the experiment contract: it is **not** tuned
per run, and the saturated 100 Mbit/s UDP case is reported as a stress result.

### Control-plane behaviour (learning switch)

1. Install a low-priority table-miss rule.
2. On packet-in: learn `src MAC → ingress port`.
3. Unknown destination → flood.
4. Known destination → install a higher-priority unicast rule.
5. Subsequent packets are forwarded by the switch, not the controller.

Verification is from `ovs-ofctl dump-flows`, never from the topology drawing.

### Traffic classification and SDN policy (Phase 10)

`scenario-a-sdn/controller/classify_policy.py` extends the learning switch with
per-flow state and a transparent rule classifier. The controller is started
with `up-controller.sh --app classify_policy.py`; the pinned image is unchanged
(the controller directory is bind-mounted read-only at `/app`).

| Class | Match | OpenFlow rule | Priority | Cookie |
|---|---|---|---|---|
| udp | `ip_proto 17`, `udp_dst 5201` | IPv4 + ports → learned port | 30 | `0x554450` |
| tcp | `ip_proto 6`, `tcp_dst 5201` | IPv4 + ports → learned port | 20 | `0x544350` |
| icmp | `ip_proto 1` | IPv4 pair → learned port | 15 | `0x49434d` |
| other / ARP | MAC learning fallback | `in_port` + MAC pair → learned port | 10 | `0x0` |

Every decision is logged as structured `classify`, `flow-state` and `policy`
records, and the A10 gate validates it against the generator ground truth
(`ping`, `iperf3 -u`, `iperf3`) and the resulting flow tables and pcaps.

### Measurement model

```text
iperf3 (offered)                      tc qdisc (shaping)
     |                                      |
     v                                      v
  h1 ---- s1 ---- s2 ---- s3 ---- h4     tcpdump on h1 (bounded)
          |        |        |
          +-- flow counters + port counters (before / after snapshots)
```

- Packet-level: pcap with an explicit UDP filter and a finite packet limit.
- Switch-level: `dump-flows` and `dump-ports` snapshots **before** and
  **after**, tightly timestamped.
- Cross-layer: counter deltas on the learned rule must be equal on s1/s2/s3;
  inter-switch TX/RX counters must agree across each link.
- Normalisation: byte deltas are divided by the **snapshot interval**, not by
  the iperf3 test duration.

## 2. Scenario B — O-RAN intelligent RAN

### Component and interface map

```text
                       +---------------------------+
                       |  Open5GS 5G core (P3)     |
                       |  AMF 10.20.2.12           |
                       |  SMF 10.20.5.13           |
                       |  UPF 10.20.3.14/.14 (N4)  |
                       +------+------------+-------+
                              | N2         | N3
                              | NGAP       | GTP-U
                       +------+------------+-------+
                       |   OCUDU gNB (CU-CP/CU-UP/DU)|
                       |   RAN 10.20.11.10          |
                       +------+------------+-------+
                              | E2         | ZeroMQ (radio)
                              | SCTP 36421 | 11.52 Msps
                       +------+----+   +---+----------------+
                       | FlexRIC   |   | srsUE             |
                       | 10.20.11.30|  | 10.20.11.20       |
                       +------+----+   +---+---------------+
                              | E42 SCTP 36422     | tun_srsue (ue1 netns)
                              |                    | 10.45.0.x (from pool)
              +---------------+--------------+     |
              | KPM .31  custom KPM .32      |     |
              | Edge-AI .33  Resource-Mgmt .34|    |
              +------------------------------+     |
                                                   v
                                    UPF → N6 10.20.6.14 → DN 10.20.6.20
```

### Addressing plan (from the brief)

| Network | Subnet | Main components |
|---|---|---|
| N2 | `10.20.2.0/24` | gNB `10.20.2.11`, AMF `10.20.2.12` |
| N3 | `10.20.3.0/24` | gNB `10.20.3.11`, UPF `10.20.3.14` |
| N4 | `10.20.5.0/24` | SMF `10.20.5.13`, UPF `10.20.5.14` |
| SBI | `10.20.4.0/24` *(our choice, D4)* | NRF, SCP, AUSF, UDM, UDR, PCF, BSF, NSSF |
| N6 / DN | `10.20.6.0/24` | UPF `10.20.6.14`, data endpoint `10.20.6.20` |
| RAN | `10.20.11.0/24` | gNB `.10`, srsUE `.20`, FlexRIC `.30`, xApps `.31`–`.34` |
| UE pool | `10.45.0.0/16` | UE address assigned by Open5GS from the pool (reference `10.45.0.5`; B5 observed `10.45.0.2`; `.2/.4/.6` observed across runs) |

Docker network name for the RAN: `project3-ric-lab_ran-net`. Compose project
name: `project3-ric-lab`.

Project 3 core profile addresses (B1, implemented in `core/`): AMF `10.20.2.12`
(N2) + `10.20.4.18` (SBI); SMF `10.20.5.13` (N4 PFCP) + `10.20.4.19` (SBI);
UPF `10.20.5.14` (N4 PFCP), `10.20.3.14` (N3 GTP-U), `10.20.6.14` (N6); data
endpoint `10.20.6.20` (iperf3 server); SBI peers mongo `.21`, NRF `.10`, SCP
`.11`, AUSF `.12`, UDM `.13`, UDR `.14`, PCF `.15`, BSF `.16`, NSSF `.17`, AMF
`.18`, SMF `.19`, WebUI `.20`.

Transport note (B3): the pinned FlexRIC (`1f04cc5`) binds E42 port `36422`
with SCTP (`SOCK_SEQPACKET`/`IPPROTO_SCTP` in `endpoint_iapp.c`), not TCP as
previously written in AGENTS.md. E2 remains SCTP `36421`; verified with `ss` in
`results/b3-flexric.txt`.

### Radio and E2 configuration

| Parameter | Value |
|---|---|
| Band / ARFCN | n3 / DL `368500` |
| Channel bandwidth | 10 MHz |
| Subcarrier spacing | 15 kHz |
| PCI / PLMN / TAC | 1 / `00101` / 1 |
| ZMQ base sample rate | 11.52 Msamples/s |
| gNB E2 | `enable_du_e2: true`, KPM + RC, RIC `10.20.11.30:36421`, bind `10.20.11.10` |
| DU metrics | RLC + scheduler enabled, report period 1000 ms |
| Service models | E2SM-KPM v3.00 (report styles 1–5, 255; min period 1 s), E2SM-RC v1.03 (**Control Style 2 only**) |

### Service-model / xApp responsibilities

| xApp | Input | Output | Control |
|---|---|---|---|
| KPM monitoring (`.31`, `.32`) | E2SM-KPM indications | per-run CSV (units in header) + run metadata | none |
| Edge-AI (`.33`) | KPM CSV (file exchange) | state, load score/features, model version (`rules-v1`) | none |
| Resource-Management (`.34`) | Edge-AI records (file exchange) | structured decision record, recommended action | `DRY_RUN` only (mandatory) |

Data exchange between xApps is **application-level** (append-only CSV files on
the shared `/runs` volume) with a documented format, location and timestamp
convention. The Edge-AI xApp does not share memory with the KPM xApp.

## 3. Versions

### Reference implementation (from the brief)

| Component | Version |
|---|---|
| Ubuntu | 22.04.5 LTS |
| Mininet | 2.3.0 |
| Open vSwitch | 2.17.12 |
| Docker | 27.3.1 |
| Python | 3.11.5 |
| OS-Ken | 3.1.1 (image `telecom-lab-osken:1.0`) |
| Open5GS | Project 2 deployment |
| FlexRIC | image `telecom-lab-flexric:1.0` |

### Lab implementation (verified)

| Component | Version / pin | Notes |
|---|---|---|
| Host | CachyOS, kernel `7.3.9-1-cachyos` (baseline 7.3.6; rebooted to 7.3.9 during acceptance), 8 cores, 15 GiB RAM | not Ubuntu 22.04 → deviation recorded |
| Docker | `29.10.1` | |
| Open vSwitch | `4.0.0` (system, ovsdb-server + ovs-vswitchd active) | replaces 2.17.12 |
| Mininet | `2.3.1b4` (AUR) | replaces 2.3.0 |
| iperf3 | `3.22.1` | |
| tcpdump | `4.99.7` | |
| Python | `3.14.9` for Mininet; `3.11` pinned in containers | host Python is not used for lab analysis |
| OS-Ken | `3.1.1` (PyPI) | image built here |
| Open5GS | `herlesupreeth/docker_open5gs` commit `1f3bcf73f926b5b7526ef3c41cd2b839c2b17ac3` (2026-06-11) | image `docker_open5gs`, new split network profile |
| OCUDU | `ocudu/ocudu` main commit `4baf4260014636f2b4adcca7eb0657cd890c0bd6` (2026-12-21) | ZMQ + E2 build |
| srsRAN_4G (srsUE) | `srsran/srsRAN_4G` release `release_26_10` = `a5ed6e78f10974a8dce820e8d60a6edf1f062c70` (2026-11-06) | ZMQ build |
| FlexRIC | `openaicellular/flexric` master commit `1f04cc558ebc8da9de6a620762bc02f5db4ecb4a` (2023-12-07) | KPM v3, RC v1.03, E2AP v3.01 |
| OS-Ken | `os-ken==3.1.1` (PyPI) | image `telecom-lab-osken:1.0` built here |

Pins frozen in F5; each of the three `telecom-lab-*` Scenario B image
Dockerfiles carries the matching `org.opencontainers.image.revision` label.

## 4. Repository mapping

| Brief area | Repository path |
|---|---|
| Scenario A topology, controller, measurement | `scenario-a-sdn/` |
| Scenario B compose, configs, images, xApps | `scenario-b-oran/` |
| Project 3 core profile (Open5GS) | `core/` |
| Phase plan, gates, risks, decisions | `docs/plan.md` |
| Evidence index | `docs/verification.md` |
| Technical report | `docs/report.md` |
| Raw experiment output | `results/` (captures gitignored) |
