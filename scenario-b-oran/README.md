# Scenario B — O-RAN intelligent RAN monitoring and resource management

Status: **B1–B5 verified** (core in `../core/`, RAN network, FlexRIC Near-RT
RIC, OCUDU gNB and srsUE end-to-end). B6–B10 pending; see `../TODO.md`.

## What exists now

```text
scenario-b-oran/
├── compose/
│   └── docker-compose.oran.yaml   # project3-ric-lab: ran-net + gNB + sUE + RIC
├── images/
│   ├── ocudu/Dockerfile           # pinned ocudu/ocudu, gnb target, ZMQ/E2
│   ├── srsue/Dockerfile           # pinned srsRAN_4G release_26_10, ZMQ
│   └── flexric/Dockerfile         # E2AP_V3 + KPM_V3_00, clang build
└── scripts/
    ├── up.sh                      # core must be up; starts RIC, gNB, sUE
    ├── down.sh
    ├── verify-b2.sh               # B2 gate (network + containers)
    ├── verify-b3.sh               # B3 gate (FlexRIC / E2 setup)
    └── verify-b4.sh               # B4 gate (OCUDU gNB)
```

Containers (compose project `project3-ric-lab`): `p3-gnb` (OCUDU gNB with
`configs/gnb_zmq.yaml`), `p3-flexric` (nearRT-RIC with `configs/flexric.conf`),
`p3-srsue` (still idle until B5).

## Network and addressing (frozen)

| Item | Value |
|---|---|
| RAN network | `project3-ric-lab_ran-net` `10.20.11.0/24` |
| gNB | `10.20.11.10`, plus N2 `10.20.2.11` and N3 `10.20.3.11` (external nets from `core/`) |
| srsUE | `10.20.11.20` |
| FlexRIC | `10.20.11.30` |
| xApps | KPM `.31`, custom KPM `.32`, Edge-AI `.33`, Resource-Mgmt `.34` (reserved, unassigned in B2) |
| E2 / E42 | SCTP `36421` (gNB↔RIC) / `36422` (xApp↔RIC; SCTP in the pinned FlexRIC) |
| Images | `telecom-lab-{flexric,srsue,ocudu}:1.0`, revision labels match F5 pins |

## Contracts

- Compose project `project3-ric-lab`; `n2-net` and `n3-net` are external
  networks owned by `../core/docker-compose.yaml`. The core must be up.
- The Project 2 stack must be stopped before this one starts (same subnets).
- FlexRIC: KPM RAN function id 2, RC id 3; E2 SCTP `36421`, E42 `36422`
  (SCTP in this FlexRIC snapshot; see `../AGENTS.md` and B3 note).
- KPM: v3.00, Format 1, 1000 ms, `ngran_gNB_DU`.
- Resource-Management: `DRY_RUN` only; a decision record never implies a
  control action.

## Next phases

- B5 srsUE (`ue_zmq.conf`): RRC, registration, PDU session, `10.45.0.5` on
  `tun_srsue` inside the `ue1` namespace, DN reachability.
- B6–B9 xApps (KPM, extended KPM + export, Edge-AI, Resource-Mgmt).
- B3/B4 done: nearRT-RIC with KPM v3.00 (id 2) + RC v1.03 (id 3), E2 Setup
  with the OCUDU gNB (node 411, `ngran_gNB_DU`), cell up and NG Setup with the
  AMF (`results/b3-flexric.txt`, `results/b4-gnb.txt`).
