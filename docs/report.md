# Project 3 — Technical Report

> **Status: skeleton.** This report is filled phase by phase from evidence under
> `results/`. No result is written here before it has been measured. The
> reference numbers in the brief come from a different host; our numbers are
> reported as ours and compared by shape, never copied.

## Abstract

Project 3 extends the software-based telecommunications environment with two
programmable-networking domains: an SDN network built with Mininet, Open vSwitch
and OS-Ken (Scenario A), and an O-RAN RAN with OCUDU, srsUE, Open5GS and FlexRIC
(Scenario B). Both follow the same workflow:
**Deploy → Control → Measure → Observe → Analyze → Infer → Manage.**

## 1. Introduction and objectives

- Objective of Scenario A: build a reproducible programmable IP network and a
  measurement/observability workflow that supports traffic classification and
  policy.
- Objective of Scenario B: extend the Project 2 5G SA network with a Near-RT RIC
  and three progressively capable xApps.
- Scope and non-goals (single UE, no Non-RT RIC, no SMO, no A1, no Kubernetes).

## 2. Background and relationship to previous projects

- Inherited assets: Project 2 Open5GS core, N6 data-network model, subscriber
  and DNN configuration.
- What is new: Mininet/OVS/OS-Ken (Scenario A) and OCUDU/srsUE/FlexRIC
  (Scenario B).
- What is *not* reused: the Project 2 flat core addressing (see §3.2).

## 3. Design

### 3.1 Scenario A

- Topology, DPIDs, addressing, TBF shaping, controller placement.
- Learning-switch algorithm and why the control plane is external.

### 3.2 Scenario B

- Component map and interfaces (N2, N3, N6, E2, E42, ZeroMQ).
- Addressing plan and the deviation from the Project 2 deployment.
- Service models and RAN function IDs.

### 3.3 Reproducibility

- Pinned versions, image build strategy, compose project isolation, guard
  against running both stacks simultaneously.

## 4. Implementation

### 4.1 Scenario A phases A1–A6

*(fill from `docs/verification.md` once green)*

### 4.2 Scenario A phases A7–A10

*(fill)*

### 4.3 Scenario B phases B1–B5

*(fill)*

### 4.4 Scenario B phases B6–B9

*(fill)*

## 5. Experimental results

### 5.1 SDN traffic characterisation

- TCP and UDP at 50/80/100 Mbit/s: offered vs received, jitter, retransmits,
  loss. One table per run set, with run ids.

### 5.2 Cross-layer correlation

- Flow-counter deltas per switch, port-counter agreement, pcap metadata,
  observation interval and normalisation.

### 5.3 Traffic classification and policy

- Classes, features, decision, installed rules, measured effect.

### 5.4 O-RAN KPM measurements

- Metric semantics, units, per-run records, response to load changes.

### 5.5 Edge-AI analysis and resource-management decisions

- Rule baseline thresholds and their justification.
- Optional model: version, features, split strategy, results.
- Decision records and stability.

### 5.6 Integrated evaluation

- Load matrix, repetitions, alignment of KPM/AI/RM records, consistency.

## 6. Discussion

- Deterministic measurement vs model-based inference.
- What the single-UE setup can and cannot demonstrate.
- Reference-vs-lab version deviations and their expected effect.

## 7. Limitations

- Single UE: no contention, fairness, slicing or inter-cell balancing.
- Dry-run resource management: recommendations only.
- E2SM-RC: Control Style 2 only; any control experiment is an extension.
- Host differences vs the reference implementation.

## 8. Conclusions

*(fill)*

## Appendix A — Reproducibility commands

*(fill: exact command per phase, in order)*

## Appendix B — Evidence index

See [`verification.md`](verification.md).
