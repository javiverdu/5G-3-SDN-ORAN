# Scenario B — O-RAN intelligent RAN monitoring and resource management

Status: **not started** (planned in `../TODO.md`, phases B1–B10).

## Planned layout

```text
scenario-b-oran/
├── compose/
│   └── docker-compose.oran.yaml   # project3-ric-lab: ran-net + gNB + sUE + RIC
├── configs/
│   ├── gnb_zmq.yaml               # OCUDU: N2/N3 + E2 + ZMQ + DU metrics
│   ├── ue_zmq.conf                # srsUE: ZMQ 11.52 Msps, n3, DNN internet
│   └── flexric.conf               # E2 36421, E42 36422, SM dir
├── images/
│   ├── ocudu/Dockerfile           # ENABLE_ZEROMQ + ENABLE_EXPORT
│   ├── srsue/Dockerfile
│   └── flexric/Dockerfile         # KPM_V3_00, RC, E2AP_V3
├── xapps/
│   ├── kpm/                       # subscription + CSV export
│   ├── edge_ai/                   # features + rule baseline + optional model
│   └── resource_mgmt/             # DRY_RUN policy + decision records
└── scripts/
    ├── up.sh                      # RIC -> gNB -> sUE -> verify
    ├── down.sh
    └── verify-bN.sh
```

## Contracts

- Compose project `project3-ric-lab`; RAN network
  `project3-ric-lab_ran-net` `10.20.11.0/24`.
- Fixed addresses: gNB `.10`, sUE `.20`, FlexRIC `.30`, KPM `.31`,
  custom KPM `.32`, Edge-AI `.33`, Resource-Mgmt `.34`.
- gNB multi-homed on the Project 3 N2 (`10.20.2.11`) and N3 (`10.20.3.11`).
- FlexRIC: KPM RAN function id 2, RC id 3; E2 SCTP `36421`, E42 TCP `36422`.
- KPM: v3.00, Format 1, 1000 ms, `ngran_gNB_DU`.
- Resource-Management: `DRY_RUN` only; a decision record never implies a
  control action.
- The Project 2 stack must be stopped before this one starts (same names, ports
  and subnets).

## Open items before coding

- Freeze OCUDU / srsRAN_4G / FlexRIC commits (F5).
- Confirm the E2 configuration keys against the pinned OCUDU commit, not against
  the online documentation.
- Confirm that FlexRIC builds E2SM-KPM v3 and RC with the E2AP version that
  OCUDU advertises.
