# core/ — Project 3 Open5GS core profile

Status: **not started** (phase B1).

## Why this exists

Scenario B reuses the Project 2 **5G SA core software** but not its network
layout. The Project 2 deployment runs a single flat core network
(`172.22.0.0/24`) for N2, N3, N4 and SBI, while the Project 3 brief fixes
separate networks and addresses:

| Network | Subnet | Components |
|---|---|---|
| N2 | `10.20.2.0/24` | AMF `.12` |
| N3 | `10.20.3.0/24` | UPF `.14` |
| N4 | `10.20.5.0/24` | SMF `.13`, UPF `.14` |
| SBI | `10.20.4.0/24` | control-plane NFs (our choice, D4) |
| N6 | `10.20.6.0/24` | UPF `.14`, data endpoint `.20` |

## Provenance

- Image: `docker_open5gs` as used by Project 2, built from the pinned upstream
  commit recorded in `docs/architecture.md`.
- Configuration: derived from the Project 2 files in
  `5G-2-Security/scenario-b/upstream/{amf,smf,upf,...}` with the addresses and
  network bindings replaced by the table above.
- Subscriber and DNN: same credentials and `internet` APN as Project 2, so the
  srsUE configuration matches the provisioned subscriber.

## Constraints

- Compose project name `project3-ric-lab`; container names must not collide
  with the Project 2 containers (`amf`, `smf`, `upf`, `mongo`, ...).
- The two cores cannot run at the same time on this host: overlapping subnets
  and container names. `core/scripts/up.sh` must refuse to start while the
  Project 2 core is up.
- The data endpoint at `10.20.6.20` must serve iperf3 for the Scenario B
  traffic experiments.
