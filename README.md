# 5G-3-SDN-ORAN

**Project 3 — Software-Defined Telecommunication Networks**

Two programmable-networking scenarios built on the same Docker-based,
reproducible engineering workflow:

| Scenario | Level | What it demonstrates |
|---|---|---|
| **A — SDN deployment, measurement and observability** | BASIC | Mininet + Open vSwitch + external OS-Ken controller, OpenFlow 1.3 learning switch, TBF traffic shaping, iperf3/pcap/flow-and-port measurements, traffic classification and SDN policy |
| **B — O-RAN intelligent RAN monitoring and resource management** | ADVANCED | OCUDU gNB + srsUE over ZeroMQ, Open5GS 5G SA core, FlexRIC Near-RT RIC, KPM monitoring xApp, Edge-AI xApp, Resource-Management xApp (dry-run) |

The end-to-end chain the project must prove:

```text
Deploy -> Control -> Measure -> Observe -> Analyze -> Infer -> Manage
```

## Relationship to the previous projects

- **Scenario B reuses the Project 2 5G Standalone core** (Open5GS: AMF, SMF, UPF,
  MongoDB, SBI) and the N6 data-network model. The Project 3 brief calls this
  reuse explicitly ("Scenario 2 reuses the existing Project 2 Open5GS core
  network and data-network endpoint"). The build here keeps the same Open5GS
  images and subscriber/DNN configuration, but deploys a **separate Project 3
  core profile** on the brief's split N2/N3/N4/N6 addressing, because the
  Project 2 deployment uses a single flat core network (`172.22.0.0/24`) and
  cannot satisfy the Project 3 address plan.
- **Scenario A does not build on Project 1 or Project 2.** Mininet, Open vSwitch
  and OS-Ken are new in Project 3.
- The inherited base lives under [`core/`](core/) and is documented with its
  provenance. Project 2 is not modified.

## Status

| Track | Phases | Status |
|---|---|---|
| F — foundations | repository, plan, host capability check | in progress |
| A — SDN (BASIC) | A1–A10 | not started |
| B — O-RAN (ADVANCED) | B1–B10 | not started |
| C — deliverables | report, evidence index, reproducibility | not started |

Live checklist: [`TODO.md`](TODO.md). Phase plan and gates:
[`docs/plan.md`](docs/plan.md).

## Structure

```text
5G-3-SDN-ORAN/
├── README.md               # this file
├── AGENTS.md               # design invariants that survive compaction
├── TODO.md                 # full task list, phase by phase
├── docs/
│   ├── requirements.md     # condensed requirements (our words, not the brief text)
│   ├── plan.md             # phase plan, gates, schedule, risks, decisions
│   ├── architecture.md     # topologies, addressing, interfaces, versions
│   ├── verification.md     # per-phase check -> command -> expected -> evidence
│   └── report.md           # technical report (deliverable), grows per phase
├── core/                   # Project 3 Open5GS core profile (from the Project 2 base)
├── scenario-a-sdn/         # Mininet topology, OS-Ken controller, measurement tooling
├── scenario-b-oran/        # OCUDU, srsUE, FlexRIC, compose, xApps
├── scripts/                # host preparation and shared verification helpers
└── results/                # tracked summaries; raw captures stay out of Git
```

## How to run (grows as phases land)

Nothing runs yet. The intended entry points are:

```bash
# Scenario A
scenario-a-sdn/scripts/up.sh          # controller container + Mininet topology
scenario-a-sdn/scripts/experiment.sh  # controlled traffic + snapshots + pcap

# Scenario B
core/scripts/up.sh                    # Project 3 core profile
scenario-b-oran/scripts/up.sh         # RIC, gNB, sUE, then xApps
```

Both stacks are **mutually exclusive on the lab host**: they claim the same
container names, ports and subnets. A guard script refuses to start one while
the other is running.

## Evidence rules

Every claim in `docs/` must be backed by a file under `results/` or by a command
the reader can rerun. Raw captures, keys and `env` files are never committed.
No measurement, version or output in this repository is invented.
