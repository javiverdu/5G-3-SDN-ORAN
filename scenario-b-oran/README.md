# Scenario B — O-RAN intelligent RAN monitoring and resource management

Status: **B1–B10 verified** (core in `../core/`, RAN network, FlexRIC Near-RT
RIC, OCUDU gNB, srsUE end-to-end, initial KPM xApp, extended KPM CSV export,
Edge-AI rule baseline, Resource-Management DRY_RUN, integrated experiments).
C deliverables are complete (report, verification index, external defence
material, acceptance); see `../TODO.md`.

## What exists now

```text
scenario-b-oran/
├── compose/
│   └── docker-compose.oran.yaml   # project3-ric-lab: RIC + gNB + srsUE + KPM xApp
├── configs/
│   ├── flexric.conf               # NEAR_RIC_IP 10.20.11.30, E2 36421 / E42 36422
│   ├── gnb_zmq.yaml               # OCUDU gNB ZMQ/n3/E2 + RLC/sched metrics
│   └── ue_zmq.conf                # srsUE ZMQ/00101/tun_srsue in netns ue1
├── images/
│   ├── ocudu/Dockerfile           # pinned ocudu/ocudu, gnb target, ZMQ/E2
│   ├── srsue/Dockerfile           # pinned srsRAN_4G release_26_10, ZMQ
│   └── flexric/Dockerfile         # E2AP_V3 + KPM_V3_00, clang build
├── xapps/
│   ├── build-xapps.sh             # compiles pinned-FlexRIC xApps (tmpfs build)
│   ├── kpm/xapp_kpm_p3.c          # KPM v3 Style 1 / Format 1 xApp (E42 36422)
│   ├── edge_ai/edge_ai.py         # Edge-AI CSV consumer, rules-v1
│   ├── resource_mgmt/             # rm-rules-v1 DRY_RUN policy + self-tests
│   └── README.md                  # build, env, units, OCUDU notes
├── runs/                          # git-ignored per-run CSVs/JSON (B7–B10)
└── scripts/
    ├── up.sh                      # core must be up; starts RIC, gNB, sUE, xApp
    ├── down.sh
    ├── verify-b2.sh               # B2 gate (network + containers)
    ├── verify-b3.sh               # B3 gate (FlexRIC / E2 setup)
    ├── verify-b4.sh               # B4 gate (OCUDU gNB)
    ├── verify-b5.sh               # B5 gate (srsUE end-to-end)
    ├── verify-b6.sh               # B6 gate (KPM xApp cadence + traffic reaction)
    ├── verify-b7.sh               # B7 gate (5-metric KPM CSV export)
    ├── verify-b8.sh               # B8 gate (Edge-AI over KPM CSV exchange)
    ├── verify-b9.sh               # B9 gate (RM DRY_RUN over Edge-AI chain)
    └── verify-b10.sh              # B10 gate (6-run integrated evaluation)
```

Containers (compose project `project3-ric-lab`): `p3-flexric` (nearRT-RIC),
`p3-gnb` (OCUDU gNB), `p3-srsue` (srsUE + netns `ue1`), `p3-xapp-kpm` (KPM
xApp at `10.20.11.31`, forwarding `DRB.UEThpDl` and `DRB.UEThpUl`), plus the
`xapps`-profile `p3-xapp-kpm-custom` at `10.20.11.32` (five-metric KPM CSV,
persistent subscription with per-run CSV switching via `/runs/run_control`),
`p3-edge-ai` at `10.20.11.33` (rules-v1 over `/runs/<run>/kpm.csv`) and
`p3-resource-mgmt` at `10.20.11.34` (`rm-rules-v1`, DRY_RUN over
`/runs/<run>/edge_ai.csv`).

## Network and addressing (frozen)

| Item | Value |
|---|---|
| RAN network | `project3-ric-lab_ran-net` `10.20.11.0/24` |
| gNB | `10.20.11.10`, plus N2 `10.20.2.11` and N3 `10.20.3.11` (external nets from `core/`) |
| srsUE | `10.20.11.20` |
| FlexRIC | `10.20.11.30` |
| xApps | KPM `.31`, custom KPM `.32`, Edge-AI `.33`, Resource-Mgmt `.34` (assigned in B7–B10; reserved in B2) |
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

- C deliverables done: technical report `docs/report.md`, verification index,
  external defence guide, and final acceptance recorded in
  `results/c5-acceptance.txt`.
- B10 done: 6 integrated runs (3 DL + 3 UL repetitions) over
  idle/5/12/18/5/idle; classification and decision consistency evaluated
  separately from radio metrics; `results/b10-integrated.txt` PASS,
  `results/b10-summary.json`, per-run records `results/b10/<run_id>/`.
- B9 done: Resource-Management (`p3-resource-mgmt`, `.34`) follows
  `/runs/<run>/edge_ai.csv` and writes `rm_decisions.csv` in DRY_RUN;
  results `results/b9-resource-mgmt.txt`, `results/b9-rm-decisions.csv`.
- B8 done: Edge-AI (`p3-edge-ai`, `.33`) follows `/runs/<run>/kpm.csv` and
  writes `/runs/<run>/edge_ai.csv`; results `results/b8-edge-ai.txt`,
  `results/b8-edge-ai.csv`, `results/b8-kpm.csv`, `results/b8-run-meta.json`.
- B3/B4 done: nearRT-RIC with KPM v3.00 (id 2) + RC v1.03 (id 3), E2 Setup
  with the OCUDU gNB (node 411, `ngran_gNB_DU`), cell up and NG Setup with the
  AMF (`results/b3-flexric.txt`, `results/b4-gnb.txt`).
- B6 done: `xapp_kpm_p3` subscribes Style 1 / Action Format 1, 1000 ms,
  `DRB.UEThpDl` + `DRB.UEThpUl` (`ngran_gNB_DU`) and receives Format 1
  indications at ~1.08 s median with `name_source=indication`; values react
  to UE↔DN traffic (`results/b6-kpm.txt`).
