# Plan — Project 3

## 1. What the brief asks

Two scenarios, one engineering workflow
(**Deploy → Control → Measure → Observe → Analyze → Infer → Manage**), one
repository, one concise technical report (Markdown or PDF) with findings,
deliverables and experimental results.

- **Scenario A (BASIC)** — programmable IP network with Mininet, Open vSwitch
  and an external OS-Ken controller; OpenFlow 1.3 forwarding, traffic shaping,
  packet capture, flow and port measurements, traffic observability, and a
  traffic-classification/policy extension.
- **Scenario B (ADVANCED)** — O-RAN RAN built on the Project 2 5G SA core:
  OCUDU gNB, srsUE over ZeroMQ, FlexRIC Near-RT RIC, KPM monitoring xApp,
  Edge-AI xApp, Resource-Management xApp (observe-only).

Both must end in **evidence**, not in claims: captures, snapshots, CSV/JSON
records, logs and reproducible commands.

## 2. Reuse check (verified, not assumed)

| Claim | Verdict | Evidence |
|---|---|---|
| Scenario B reuses the Project 2 Open5GS core and N6 endpoint | **True** | Brief, Scenario B overview and Phase 1: "Scenario 2 reuses the existing Project 2 Open5GS core network and data-network endpoint"; same AMF/SMF/UPF/N6 role split. |
| Scenario B reuses the Project 2 *addressing* | **False in our lab** | Brief fixes N2 `10.20.2.0/24`, N3 `10.20.3.0/24`, N4 `10.20.5.0/24`, N6 `10.20.6.0/24`. The Project 2 deployment runs a single flat core `172.22.0.0/24` with the N6 network `dn-net 10.20.6.0/24`. |
| Scenario A builds on Project 1/2 | **False** | Mininet, OVS and OS-Ken do not appear in either previous project. |
| The course supplies ready images and configs | **Not in our material** | The brief references `telecom-lab-osken:1.0`, `telecom-lab-flexric:1.0`, `gnb_zmq.yaml`, `ue_zmq.conf` and a custom monitoring xApp as "supplied", but the course folder contains only the PDF and a submission note. Equivalents must be built. |
| The required KPM metrics exist in OCUDU | **True** | OCUDU documents `DRB.UEThpDl`, `DRB.UEThpUl`, `RRU.PrbTotDl`, `RRU.PrbTotUl`, `DRB.RlcSduDelayDl` in its supported E2SM-KPM metric set (27 metrics, KPM v3.00). |
| E2SM-RC is fully usable | **Partially** | OCUDU supports **Control Service Style 2 only**. The optional RC extension must validate the exact action before claiming it. |

Consequence: **Scenario B is a re-host of the same core software on the brief's
split addressing**, not a reuse of the running Project 2 stack. That is the
single largest planning decision (D2).

## 3. Milestones and order

Risk is front-loaded: the heavy image builds and the O-RAN integration are the
parts that can fail for reasons outside our control. Scenario A is independent
and cheap to validate first, then runs in parallel with the long builds.

| Milestone | Content | Exit criterion |
|---|---|---|
| **M0 — Foundations** | F1–F5 | host baseline recorded, pins frozen, toolchain installed |
| **M1 — SDN base** | A1–A6 | `pingall` 0 % loss, flow tables show the learned path, controller logs clean |
| **M2 — SDN evidence** | A7–A9 | one complete experiment record + automated report; counters agree across s1/s2/s3 |
| **M3 — SDN policy** | A10 | classification validated against ground truth, differentiated rules visible in flow tables |
| **M4 — RAN up** | B1–B5 | UE gets an address from `10.45.0.0/16` (reference `10.45.0.5`) and reaches `10.20.6.20`; E2 setup complete; KPM/RC functions registered |
| **M5 — Monitoring** | B6–B7 | KPM indications react to traffic; per-run CSV with documented semantics |
| **M6 — Intelligence** | B8–B9 | Edge-AI states and RM decisions produced from real records, in DRY_RUN |
| **M7 — Evaluation** | B10 | aligned KPM/AI/RM series across load levels, with repetitions |
| **M8 — Delivery** | C1–C5 | report, evidence index, clean-checkout acceptance |

Suggested sequencing inside a week: start the OCUDU/srsUE/FlexRIC image builds
in the background as soon as F5 is frozen, while doing A1–A6.

## 4. Phase detail and gates

### Scenario A

| Phase | Deliverable | Verification gate |
|---|---|---|
| A1 | host prepared, versions recorded | Mininet basic topology runs; OVS bridges create/remove |
| A2 | 2-host baseline, no controller | ping 0 % loss; clean teardown |
| A3 | `scenario_a.py` reference topology | 6 links, TBF+netem qdiscs on all interfaces |
| A4 | `telecom-lab-osken:1.0`, container up | listening on 6633, app log without fatal errors |
| A5 | OF1.3 sessions | 3 switches, 3 DPIDs, protocol 1.3, fail-secure |
| A6 | learning switch validated | `pingall` 0 %; path rules s1 1→3, s2 1→2, s3 3→2 |
| A7 | traffic matrix 50/80/100 | offered vs received recorded, saturation documented |
| A8 | full experiment record | flow/port deltas consistent, bounded pcap, path coherent |
| A9 | analyser + CSV | rerun reproduces the numbers from the record alone |
| A10 | classifier + policy | decision + rule + measured effect demonstrated |

### Scenario B

| Phase | Deliverable | Verification gate |
|---|---|---|
| B1 | P3 core profile | 5GC up, subscriber provisioned, DN endpoint reachable |
| B2 | RAN network + 3 containers | addresses/interfaces correct, gNB ↔ AMF/UPF reachable |
| B3 | FlexRIC | E2 Setup Request/Response, KPM id 2 + RC id 3 |
| B4 | OCUDU gNB | cell up, NG Setup, E2 setup, DU metrics enabled |
| B5 | srsUE | registration + PDU session + bidirectional DN traffic |
| B6 | KPM xApp | indications at 1 s, values track traffic |
| B7 | extended KPM + export | consolidated CSV per run, units and order documented |
| B8 | Edge-AI | structured states/scores from real records |
| B9 | Resource-Mgmt | DRY_RUN decision records, stability logic |
| B10 | integrated runs | aligned series, repetitions, limitations stated |

## 5. Risks and mitigations

| # | Risk | Impact | Mitigation |
|---|---|---|---|
| R1 | "Supplied" images/configs are not available | must build OS-Ken, FlexRIC, OCUDU, srsUE ourselves | pin sources, build minimal images, document substitutions; start builds early |
| R2 | Project 2 core uses `172.22.0.0/24`, brief fixes `10.20.x` | cannot reuse the running core as-is | dedicated `project3-ric-lab` core profile (D2); never run both stacks at once |
| R3 | 27 GB free disk, OCUDU build is heavy | build fails mid-way | prune unused images first, build with `--no-cache` only when needed, keep one tag per component |
| R4 | Mininet on CachyOS (AUR 2.3.1b4, OVS 4.0.0) vs Ubuntu 22.04 reference | unexpected qdisc/OVS behaviour | validate A1/A2 before writing topology code; fallback: Ubuntu 22.04 privileged container |
| R5 | FlexRIC mirror is a 2024 snapshot (KPM v3, RC v1.03, E2AP v3.01) | interop failure with current OCUDU E2AP v3 | verify E2 setup in B3/B4 before writing xApps; fallback: ORAN SC RIC only if FlexRIC cannot be fixed |
| R6 | SCTP/E2 and ZMQ across Docker networks | connection failures that look like RAN failures | bind addresses explicitly, verify with `ss`/`tcpdump` at each hop |
| R7 | Single UE | no real contention, no fairness/slice results | state it as a limitation; optional multi-UE extension |
| R8 | Port/name collisions with Project 2 (`amf`, `smf`, `upf`, `dn-net`) | both stacks half-running | compose project name `project3-ric-lab`, distinct container names, guard script |
| R9 | Reference numbers in the brief come from another host | our results differ | report our own measurements; quote the reference only as a shape, never as our result |

## 6. Decisions log

| # | Decision | Reason | Reversible? |
|---|---|---|---|
| D1 | New repository `5G-3-SDN-ORAN`, not a fork of Project 2 | Project 2 tree carries its own reports/CI; P3 needs a different core profile | yes (fork later keeps history) |
| D2 | Build a Project 3 core profile on the brief's split networks | brief fixes `10.20.x`; running core is `172.22.0.0/24` | yes, but the address plan is graded |
| D3 | Scenario A natively on the host, Mininet 2.3.1b4 + OVS 4.0.0 | kernel module present; avoids a VM; version deltas are documented | yes (Ubuntu container fallback) |
| D4 | SBI subnet `10.20.4.0/24` | brief requires SBI but gives no subnet | yes |
| D5 | Build all four `telecom-lab-*` images locally | no supplied bundle in the course material | yes if a bundle appears |
| D6 | Both scenarios in one repo, separate top-level trees | one submission, one report, clear ownership of files | yes |
| D7 | Scenario A executed first; B starts only when A is green | the user's instruction; keeps risk contained and guarantees a complete BASIC deliverable | yes |

## 7. What "finished" means

- Every phase gate has an artifact under `results/` and a row in
  `docs/verification.md`.
- `docs/report.md` separates **deterministic measurements** from **model-based
  inference**, and **validated capabilities** from **experimental extensions**.
- A reader can rebuild both scenarios from the README on a clean host.
