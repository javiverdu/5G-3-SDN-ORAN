# 5G-3-SDN-ORAN

**Project 3 — Software-Defined Telecommunication Networks**

Two programmable-networking scenarios built with the same Docker-based,
evidence-driven workflow:

```text
Deploy → Control → Measure → Observe → Analyze → Infer → Manage
```

| Scenario | Level | What it demonstrates |
|---|---|---|
| **A — SDN deployment, measurement and observability** | BASIC | Mininet + Open vSwitch + OS-Ken (OpenFlow 1.3), TBF traffic shaping, controlled TCP/UDP traffic, bounded captures, flow/port counters, automated analysis, traffic classification and differentiated SDN policy |
| **B — O-RAN intelligent RAN monitoring and resource management** | ADVANCED | Open5GS 5G SA core (split addressing), OCUDU gNB + srsUE over ZeroMQ, FlexRIC Near-RT RIC, KPM xApp, Edge-AI xApp, Resource-Management xApp (`DRY_RUN`) |

## Status

| Track | Status |
|---|---|
| **F — foundations** | Complete: repository, host baseline, upstream pins frozen |
| **A — SDN (BASIC)** | Complete: A1–A10 verified (A11 multi-path optional, not started) |
| **B — O-RAN (ADVANCED)** | Complete: B1–B10 verified (core, RAN, FlexRIC, gNB, srsUE end-to-end, KPM xApp, extended KPM CSV export, Edge-AI rule baseline, Resource-Management DRY_RUN, integrated experiments) |
| **C — deliverables** | Complete: report and verification; defence material external; final acceptance B1–B10 from clean checkout and A3/A5–A10 rerun PASS (C5 complete) |

Live checklist: [`TODO.md`](TODO.md) · Gates and evidence:
[`docs/verification.md`](docs/verification.md) · Plan:
[`docs/plan.md`](docs/plan.md) · Architecture:
[`docs/architecture.md`](docs/architecture.md).

## Quick start

### Scenario A (verified)

```bash
# 1. Start the OS-Ken controller (image telecom-lab-osken:1.0, host network, TCP 6633)
scenario-a-sdn/scripts/up-controller.sh

# 2. Run the gates (root needed for Mininet/OVS; A4 and A9 do not need it)
sudo scenario-a-sdn/scripts/verify-a3.sh    # topology + TBF shaping
sudo scenario-a-sdn/scripts/verify-a5.sh    # OpenFlow 1.3 sessions
sudo scenario-a-sdn/scripts/verify-a6.sh    # learning switch and path
sudo scenario-a-sdn/scripts/verify-a7.sh    # TCP/UDP 50-80-100 Mbit/s matrix
sudo scenario-a-sdn/scripts/verify-a8.sh    # observability: snapshots + pcap
./scenario-a-sdn/scripts/verify-a9.sh       # automated analysis (CSV + report)
sudo scenario-a-sdn/scripts/verify-a10.sh   # classification + SDN policy

# Single controlled run (any rate/protocol)
sudo scenario-a-sdn/measurement/experiment.sh --proto udp --duration 10 50

# Analyse any experiment directory
scenario-a-sdn/measurement/analyze_experiment.py \
    scenario-a-sdn/experiments/<run_id>
```

Each gate writes its evidence to `results/`; per-run records live in
`scenario-a-sdn/experiments/` (raw pcaps are gitignored).

### Scenario B (B1–B10 verified)

```bash
# Project 3 core profile (14 containers, project3-ric-lab, split 10.20.x nets)
./core/scripts/up.sh
./core/scripts/verify-b1.sh

# Build the pinned-FlexRIC xApps (binary under scenario-b-oran/xapps/build/)
./scenario-b-oran/xapps/build-xapps.sh

# RAN network, FlexRIC RIC, OCUDU gNB, srsUE, KPM xApp (needs the core up)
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

The core profile is mutually exclusive with the Project 2 lab stack on this
host (overlapping subnets such as `10.20.6.0/24`). Stop Project 2 before
starting it; `core/scripts/up.sh` refuses otherwise. B2 adds the RAN network
and the base containers; B3–B10 bring up FlexRIC, the OCUDU gNB, srsUE and the three xApps (KPM `.31`/`.32`, Edge-AI `.33`, Resource-Management `.34`).
`scenario-b-oran/scripts/down.sh` includes the `xapps` compose profile so those
gate-started containers and the RAN network are removed cleanly. See
[`scenario-b-oran/README.md`](scenario-b-oran/README.md) and the technical
report [`docs/report.md`](docs/report.md).

## Static checks (no lab required)

```bash
./scripts/check-project.sh
```

Runs shell/Python syntax checks, the Resource-Management (26 assertions) and
Edge-AI rules-v1 (23 assertions) self-tests, verifies every gate result ends in
PASS, resolves the evidence paths in `docs/verification.md`, validates JSON/CSV
files, checks TODO state, and cross-checks B7–B10 row alignment plus B10
summary/CSV agreement. The same script runs in GitHub Actions
(`.github/workflows/static-checks.yml`).

## Repository layout

```text
5G-3-SDN-ORAN/
├── AGENTS.md                 # design invariants and frozen values
├── TODO.md                   # phase checklist with acceptance criteria
├── docs/                     # requirements, plan, architecture, verification, report
├── scenario-a-sdn/
│   ├── topology/             # frozen 3-switch/4-host Mininet topology
│   ├── controller/           # OS-Ken learning switch + classifier/policy app
│   ├── measurement/          # experiment runner, parsers, analyser, classifier run
│   ├── scripts/              # gates verify-a1..a10, controller launcher
│   └── experiments/          # per-run records (gitignored raw data)
├── scenario-b-oran/          # RAN compose, configs, images, xApps, gates
│   ├── compose/ configs/     # p3-flexric, p3-gnb, p3-srsue, p3-xapps, ...
│   ├── images/ xapps/        # pinned image builds; KPM/Edge-AI/RM sources
│   ├── scripts/              # up/down, verify-b2..verify-b10
│   └── runs/                 # gitignored per-run KPM/Edge-AI/RM CSVs
├── core/                     # Project 3 Open5GS core profile (B1)
│   ├── docker-compose.yaml
│   ├── config/               # per-NF templates + core.env
│   └── scripts/              # up.sh, down.sh, verify-b1.sh
├── scripts/                  # host baseline helper
└── results/                  # tracked evidence summaries (one per gate)
```

## Relationship to Project 1 and Project 2

- **Scenario A** is new work: Mininet, Open vSwitch and OS-Ken do not appear in
  the previous projects.
- **Scenario B** reuses the Project 2 Open5GS software and N6 model but **not**
  its flat `172.22.0.0/24` core network: the brief fixes split N2/N3/N4/N6
  addressing, so `core/` deploys a dedicated Project 3 profile. Project 2 is a
  read-only reference and is never modified from this repository.

## Evidence rules

- Every claim in `docs/` is backed by a file under `results/` or a command the
  reader can rerun.
- Deterministic measurements are kept separate from model-based inference, and
  validated capabilities separate from experimental extensions.
- Raw captures (`*.pcap`), runtime records, keys and `env` files are never
  committed; no measurement, version or output here is invented.
