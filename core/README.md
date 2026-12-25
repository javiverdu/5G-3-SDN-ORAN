# core/ — Project 3 Open5GS core profile

Status: **B1 verified** — Open5GS 5G SA core on the brief's split networks;
gate evidence in `results/b1-core.txt` (phase B1).

## Why this exists

Scenario B reuses the Project 2 **5G SA core software** but not its network
layout. The Project 2 deployment runs a single flat core network
(`172.22.0.0/24`) for N2, N3, N4 and SBI, while the Project 3 brief fixes
separate networks and addresses:

| Network | Subnet | Components |
|---|---|---|
| N2 | `10.20.2.0/24` | AMF `.12` (gNB `.11` reserved for B2/B4) |
| N3 | `10.20.3.0/24` | UPF `.14` (gNB `.11` reserved) |
| N4 | `10.20.5.0/24` | SMF `.13`, UPF `.14` |
| SBI | `10.20.4.0/24` *(our choice, D4)* | mongo `.21`, NRF `.10`, SCP `.11`, AUSF `.12`, UDM `.13`, UDR `.14`, PCF `.15`, BSF `.16`, NSSF `.17`, AMF `.18`, SMF `.19`, WebUI `.20` |
| N6 / DN | `10.20.6.0/24` | UPF `.14`, data endpoint `.20` (iperf3 server) |

The AMF is multi-homed (N2 + SBI), the SMF is multi-homed (N4 + SBI) and the
UPF is tri-homed (N4 PFCP, N3 GTP-U, N6 user plane). The UE pool `10.45.0.0/16`
is terminated on `ogstun` (10.45.0.1/16) inside the UPF; N6 is un-NATed.

## Layout

```text
core/
├── docker-compose.yaml        # project3-ric-lab: 14 services, 5 networks
├── config/
│   ├── core.env               # frozen values + subscriber (public lab values)
│   ├── amf/ smf/ upf/         # P3-specific split-address templates + init
│   └── nrf/ scp/ ausf/ udr/ udm/ pcf/ bsf/ nssf/ webui/   # from Project 2
└── scripts/
    ├── up.sh                  # guard vs Project 2, start, wait, provision
    ├── down.sh                # stop (keeps MongoDB volume) [-v wipes it]
    └── verify-b1.sh           # B1 gate -> results/b1-core.txt
```

## Provenance

- Image: `docker_open5gs` (Project 2 image, `herlesupreeth/docker_open5gs`
  commit `1f3bcf73f926b5b7526ef3c41cd2b839c2b17ac3`).
- Configs: single-address NFs copied from
  `5G-2-Security/scenario-b/upstream/<nf>/`; `amf`, `smf`, `upf` templates and
  init scripts adapted here to the split addressing (AMF N2/SBI, SMF N4/SBI,
  UPF N4/N3/N6).
- Subscriber: same public lab values as Project 2 (`001011234567895`, APN
  `internet`), provisioned by `up.sh` through `open5gs-dbctl`.
- UDM home-network test keys (`curve25519-1.key`, `secp256r1-2.key`) are
  Open5GS sample files ignored by Git (`*.key`); `up.sh` restores them from the
  Project 2 upstream copy if they are absent from the checkout.

## Running

```bash
./core/scripts/up.sh          # refuses while the Project 2 stack is up
./core/scripts/verify-b1.sh   # B1 gate
./core/scripts/down.sh        # stop, keep subscriber volume
```

The two lab stacks are mutually exclusive on this host (overlapping subnets,
notably `10.20.6.0/24`, and container names). Stop Project 2 first: from the
Project 2 repository run `./host-down.sh` and bring down the N6 override
(`docker compose -f scenario-b/upstream/sa-deploy.yaml -f
scenario-b/n6/docker-compose.n6.yaml down`), then remove any leftover P2
networks. Restore Project 2 later with `./host-up.sh`.
