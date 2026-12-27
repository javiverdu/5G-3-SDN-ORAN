# AGENTS.md — 5G-3-SDN-ORAN (Project 3)

**Read this before changing anything.** It encodes the design that must survive
compaction and new sessions. Precedence: **the brief (PDF) > this file > any
chat summary**. When you learn something that contradicts this file, fix this
file in the same change.

---

## 1. What this repository is

- Course **Project 3: Software-Defined Telecommunication Networks**, two
  scenarios in one repository.
- Requirements source: `../5G-3 Project/Project 3_Software-Defined
  Telecommunication Networks.pdf` (outside the repo). The condensed,
  agent-readable version is `docs/requirements.md`. Do not copy the brief text
  into the repository.
- **Scenario A (BASIC)** is new work: Mininet + Open vSwitch + Dockerized OS-Ken
  controller, learning switch, TBF shaping, measurements, classification.
- **Scenario B (ADVANCED)** reuses the **Project 2 Open5GS core** and N6 data
  network, and adds OCUDU gNB, srsUE, FlexRIC and three xApps.
- Project 2 lives at `/home/x0riso/Documentos/VSCODE/5G-2-Security` and is
  **read-only reference** for this project. Never edit it from here.

Working mnemonic: **Deploy → Control → Measure → Observe → Analyze → Infer → Manage.**

## 2. Architecture contract

**Scenario A** — linear three-switch network:

```text
h1,h2 -- s1 -- s2 -- s3 -- h3,h4          hosts 10.0.0.1-4, 10.0.0.0/24
         |     |      |                   DPIDs 1,2,3
         +-- OpenFlow 1.3, TCP 6633 -- OS-Ken (container scenario-a-osken)
```

Primary measurement path: `h1–s1–s2–s3–h4`, with s1 port 1→3, s2 1→2, s3 3→2.

**Scenario B** — O-RAN RAN attached to the 5G core:

```text
srsUE --ZeroMQ-- OCUDU gNB --N2/N3-- Open5GS (AMF/UPF) --N6-- data endpoint
                       |
                       +--E2 (SCTP 36421)-- FlexRIC Near-RT RIC --E42 (36422)-- xApps
                                                                      KPM -> Edge-AI -> Resource-Mgmt
```

The gNB is multi-homed: RAN network `.10`, N2 `.11`, N3 `.11`.

## 3. Frozen values

Change these only by updating the brief table **and** every doc that repeats
them.

| Item | Value |
|---|---|
| Scenario A hosts | `10.0.0.1`–`10.0.0.4` on `10.0.0.0/24` |
| Scenario A switches | DPIDs `0000000000000001/2/3`, OpenFlow 1.3, controller TCP `6633` |
| Scenario A links | TCLink, **TBF**, 100 Mbit/s, 1 ms, 0 % loss, 1000-packet queue |
| OS-Ken | `3.1.1`, image `telecom-lab-osken:1.0`, container `scenario-a-osken`, host networking |
| Core N2 | `10.20.2.0/24` — gNB `.11`, AMF `.12` |
| Core N3 | `10.20.3.0/24` — gNB `.11`, UPF `.14` |
| Core N4 | `10.20.5.0/24` — SMF `.13`, UPF `.14` |
| Core N6 / DN | `10.20.6.0/24` — UPF `.14`, data endpoint `.20` |
| Core SBI | **not fixed by the brief**; `10.20.4.0/24` proposed (decision D4) |
| RAN network | `project3-ric-lab_ran-net`, `10.20.11.0/24` |
| RAN nodes | gNB `.10`, srsUE `.20`, FlexRIC `.30` |
| xApp addresses | KPM `.31`, custom KPM `.32`, Edge-AI `.33`, Resource-Mgmt `.34` |
| UE pool | `10.45.0.0/16`; reference UE `10.45.0.5` |
| E2 / E42 | E2 SCTP `36421` (gNB↔RIC); E42 `36422` (xApp↔RIC; the pinned FlexRIC binds it with SCTP, see B3) |
| RAN function IDs | KPM `2`, RC `3` |
| Radio | n3, DL ARFCN `368500`, 10 MHz, SCS 15 kHz, PCI 1, PLMN `00101`, TAC 1 |
| KPM | E2SM-KPM v3, Format 1, 1000 ms, RAN type `ngran_gNB_DU` |

## 4. Order of work — phase gates are hard

```text
F (foundations)
  → A1 host prep → A2 baseline → A3 topology → A4 OS-Ken → A5 OF1.3
  → A6 learning switch → A7 traffic characterisation → A8 observability
  → A9 automated analysis → A10 classification + policy
  → B1 core → B2 RAN network/containers → B3 FlexRIC → B4 OCUDU → B5 srsUE
  → B6 KPM xApp → B7 extended KPM + export → B8 Edge-AI → B9 Resource-Mgmt
  → B10 integrated experiments → C report and evidence index
```

- Do not start a phase before the previous gate is green and its evidence is
  under `results/`.
- Scenario A and Scenario B are independent after F; B may start in parallel
  only if A1–A3 (host prep + baseline topology) are already green.
- Never modify the reference TBF configuration to hide the saturated 100 Mbit/s
  UDP loss. That loss is a characterisation result, not a defect.

## 5. Evidence rules (the brief's attention traps)

| Trap | Required behaviour |
|---|---|
| Topology implies forwarding | Verify the path in the OpenFlow flow tables, not in the Mininet drawing. |
| `docker ps` proves the RAN | Verify NG Setup, E2 Setup Request/Response, RRC/registration and PDU session from inside the UE. |
| SCTP association = E2 setup | Show E2 Setup Request, E2 Setup Response and registered RAN functions. |
| Subscription = measurement | Show RIC Indication messages and values that react to traffic. |
| High throughput = congestion | Interpret throughput together with PRB utilisation, delay and the offered rate. |
| KPM list order = metric names | When the indication carries no populated measurement list, map values by the verified subscription order and document it. |
| RC function advertised = every action works | Only Control Service Style 2 is supported by OCUDU; validate the exact action before claiming it. |
| Dry-run = executed control | `DRY_RUN` outputs are recommendations; never claim throughput/latency improvements from them. |
| Application test duration = observation interval | Use tightly timestamped snapshots and normalise byte deltas by the real interval. |

## 6. Conventions

**Layout.** Scenario A work in `scenario-a-sdn/`, Scenario B work in
`scenario-b-oran/`, the inherited core profile in `core/`. Do not scatter files
across tracks.

**Scripts.** Bash, `#!/usr/bin/env bash`, `set -euo pipefail`, idempotent,
`[tag]` prefixes, effect first then verify. Never hide a failure with `|| true`
unless the failure is explicitly tolerated.

**Docs.** English in the repository, Spanish with the user. Every success claim
needs an artifact under `results/` or a rerunnable command. Never invent
measurements, screenshots, versions or outputs.

**Git.** Conventional, descriptive messages. Never rewrite published history.
Do not commit unless the user asks.

**Images.** Tag with `telecom-lab-*:<version>` and pin the upstream commit in
the image label and in `docs/architecture.md`.

## 7. Environment facts

- Development host: CachyOS, kernel `7.3.9-1-cachyos` (baseline was
  `7.3.6-1-cachyos`; rebooted to 7.3.9 during acceptance so `/lib/modules`
  matches the running kernel), 8 cores, 15 GiB RAM.
- Docker `29.10.1` is native on the host; the Project 2 stack runs here too, so
  ports/subnets collide by design. The two stacks are mutually exclusive.
- `sudo` requires an interactive password: the agent cannot run privileged
  steps. The user runs them.
- Disk: ~76 GB free on `/` after the Project 2 cleanup (was ~27 GB during the
  initial baseline). Image builds must still be staged and old images pruned
  deliberately.
- `openvswitch` kernel module is loadable and the `sch_tbf`/`sch_netem` modules
  are required for Scenario A shaping; kernel upgrades can remove the module
  tree of the running kernel, so reboot/check `/lib/modules/$(uname -r)` before
  Mininet/TBF gates. Mininet `2.3.1b4`, OVS `4.0.0`, iperf3 `3.22.1` and
  tcpdump `4.99.7` are installed.
- `ss` needs kernel `sock_diag`; gates and helpers fall back to
  `/proc/net/{tcp,tcp6,udp,sctp}` when it is unavailable.
- `gh` is authenticated as `javiverdu`; this repository is public.

## 8. Decisions taken (do not reopen without cause)

1. **Separate repository, not a fork.** Project 2 `origin` stays untouched; the
   inherited base is copied with provenance. Reason: the Project 2 tree carries
   its own reports and CI, and Project 3 replaces the core network profile.
2. **Project 3 core profile instead of the Project 2 flat core.** The brief
   fixes split N2/N3/N4/N6 addressing that the Project 2 deployment does not
   have. Same Open5GS images, new compose/network profile under `core/`.
3. **Scenario A runs natively on the host**, with Mininet `2.3.1b4` (AUR) and
   OVS `4.0.0`, not on the reference Ubuntu 22.04 stack. Version deltas are
   recorded in the report. Fallback if Mininet breaks on this host: privileged
   Ubuntu 22.04 container with host networking.
4. **SBI subnet `10.20.4.0/24`** is our choice; the brief does not specify it.
5. **No supplied images.** `telecom-lab-osken:1.0`, `telecom-lab-flexric:1.0`,
   `telecom-lab-ocudu:1.0` and `telecom-lab-srsue:1.0` are built here from
   pinned sources; the brief's "supplied" bundle is not present in the course
   material we have. Confirmed by the user on 2026-12-03.
6. **Scenario A first, Scenario B after A is green.** The two tracks stay
   independent until A1–A10 have evidence; B is not started speculatively.
7. **Scenario A runs natively with TBF via `TCLink(use_tbf=True)`.** Mininet's
   `use_tbf` flag selects the Token Bucket Filter; the default HTB path is not
   used, matching the brief's reference behaviour.

## 9. Definition of done (per phase)

- [ ] Config/code committed under the documented path.
- [ ] A verification command or script returns success; output saved under
      `results/`.
- [ ] `docs/verification.md` row updated with command, observed result, evidence
      path.
- [ ] `.gitignore` still excludes captures, keys and `env`.
- [ ] No claim without an artifact or a rerunnable command.
