# Scenario B xApps

The pinned FlexRIC commit (`1f04cc558ebc8da9de6a620762bc02f5db4ecb4a`) ships the
monitor examples `xapp_kpm_moni` (Style 4 / Format 3) and
`xapp_gtp_mac_rlc_pdcp_moni`, but not the `xapp_oran_moni` name used in the
brief. The KPM monitoring xApp is therefore implemented here as
`xapp_kpm_p3.c`, compiled against the same pinned FlexRIC xApp API and
deployed on the frozen RAN addressing (`10.20.11.31` for the initial KPM xApp;
`10.20.11.32` reserved for the extended custom KPM xApp; `.33` Edge-AI,
`.34` Resource-Management).

## Build

```bash
./scenario-b-oran/xapps/build-xapps.sh
```

The script fetches the pinned FlexRIC tarball into a temporary directory under
`/tmp` (tmpfs), builds `xapp_kpm_p3` in a throwaway Ubuntu 24.04 container with
clang (KPM v3.00, E2AP v3.01, `-DUNIT_TEST=FALSE`), and copies the binary to
`xapps/build/` (git-ignored). It needs no FlexRIC source tree pre-installed.

## KPM xApp (`xapp_kpm_p3`)

- E42 endpoint: `NEAR_RIC_IP = 10.20.11.30`, port 36422 (from
  `../configs/flexric.conf`; the pinned FlexRIC binds E42 with SCTP).
- Subscription: RAN function id 2, **E2SM-KPM v3**, Report Style 1 (E2 node
  measurement), **Action Definition Format 1**, **Event Trigger Format 1**,
  period `XAPP_PERIOD_MS` (1000 ms in B6/B7), `ngran_gNB_DU` (`ngran_node_t`
  7), metrics in the exact order of `XAPP_METRICS`, label `NO_LABEL`.
- Indication: expects **Indication Message Format 1**. If the indication
  carries a populated `meas_info_lst`, names come from it
  (`name_source=indication`, observed with the pinned OCUDU build); if it were
  empty, names follow the verified subscription order
  (`name_source=subscription_order`), never guessed.
- Units printed are the OCUDU metric-definition units
  (`e2sm_kpm_metric_defs.h`): `DRB.UEThpDl`/`DRB.UEThpUl` in `kbps`,
  `RRU.PrbTotDl`/`RRU.PrbTotUl` in `%`, `DRB.RlcSduDelayDl` in `0.1 ms`.
- Environment: `XAPP_METRICS` (comma list), `XAPP_PERIOD_MS`, `XAPP_RUN_ID`,
  `XAPP_CSV` (optional consolidated CSV, one row per indication),
  `XAPP_CSV_TEMPLATE` (e.g. `/runs/%s/kpm.csv`), `XAPP_RUN_CONTROL` (path of a
  file holding the current run id), `XAPP_DURATION_S` (0 = run until stopped).
  When the template/control pair is set the xApp stays subscribed and switches
  CSV file (and resets its seq counter) whenever the control file changes; this
  keeps one E42 subscription alive across repeated experiments. The custom KPM
  xApp (`p3-xapp-kpm-custom`, `10.20.11.32`) runs continuously and the
  experiment gates write the run id to `/runs/run_control`.
- Output: structured `KPM_IND` lines on stdout (one per measurement record)
  and, when `XAPP_CSV` is set, a CSV with columns
  `run_id,timestamp_unix_ms,seq,granularity_ms,names_source,<metric>[<unit>]...`.
  Values not provided by the indication are written as `unavailable` (never
  guessed). The CSV has no UE column because Style 1 / Format 1 is an E2-node
  measurement; run metadata (gNB node id, cell context, traffic conditions)
  is recorded alongside it by the experiment gate, not inferred by the xApp.

## Edge-AI xApp (B8)

`edge_ai/edge_ai.py` (stdlib only, `python:3.11-slim` container `p3-edge-ai`
at `10.20.11.33`) consumes the KPM CSV as an append-only application-level
exchange:

- Attributes (CSV): `run_id,analysis_timestamp_unix_ms,source_timestamp_unix_ms,source_seq,model_version,state,load_score,condition_persistence,dl_thp_kbps,ul_thp_kbps,dl_prb_pct,ul_prb_pct,rlc_delay_01ms,ma5_dl_thp_kbps,ma5_ul_thp_kbps,ma5_dl_prb_pct,ma5_ul_prb_pct,ma5_rlc_delay_01ms,trend_dl_thp_kbps_per_s,trend_ul_thp_kbps_per_s,trend_dl_prb_pct_per_s,trend_rlc_delay_01ms_per_s,rule_reason`.
- Preprocessing: validates the KPM header, skips duplicates (seq), waits for
  complete lines, requires numeric throughput/PRB (skips invalid rows),
  treats `DRB.RlcSduDelayDl=unavailable` as missing (never as a value); aligns
  by `timestamp_unix_ms`.
- Features: W=5 moving averages and per-second linear trends; `load_score` is
  the moving-average PRB maximum normalised to 50 % (index, not a
  probability); `condition_persistence` is the fraction of window rows whose
  instantaneous rule matches the current state.
- States (`rules-v1`): IDLE if DL/UL moving throughput < 150 kbps and PRB 0;
  HIGH_LOAD if PRB >= 40 % or DL RLC delay >= 50 ms; ELEVATED if PRB >= 20 %
  or delay >= 20 ms; otherwise NORMAL. Throughput alone never classifies load.
  Thresholds were calibrated from controlled iperf3 runs (5/12/18 Mbps DL/UL);
  the observations are in `edge_ai.py` and `results/b8-edge-ai.txt`.
- Output: one analysis row per valid KPM record (~1 s) at
  `/runs/<run_id>/edge_ai.csv`; `model_version=rules-v1`. No optional ML model
  is implemented; no confidence is claimed.

## Resource-Management xApp (B9)

`resource_mgmt/resource_mgmt.py` (stdlib only, `python:3.11-slim` container
`p3-resource-mgmt` at `10.20.11.34`) consumes `/runs/<run_id>/edge_ai.csv`
and writes `/runs/<run_id>/rm_decisions.csv` (one record per Edge-AI row):

- Policy `rm-rules-v1`, mode `DRY_RUN` only (observe-only). Every record has
  `control_request_sent=false` and execution text `dry_run: ... no control
  request sent; no relay executed`.
- Stability window 3 samples (~3 s) and cooldown 8 s: candidates are recorded
  as `ACTION_REJECTED` with `rejected_action` and reason
  `stability_not_met`/`cooldown_active` instead of being selected early.
- Actions: `NO_ACTION` for IDLE/NORMAL; sustained `ELEVATED` selects
  `NOTIFY_OPERATOR` (application advisory); sustained `HIGH_LOAD` selects
  `APP_RATE_REDUCTION` with a bounded `cap_mbps` in [1, 10] Mbps
  (50 % of the recent moving-average throughput), target
  `application:ue-data-flow@<ue_ip>` validated against an IPv4 address from
  `meta.json`. No control-plane action is sent.
- `E2SM_RC_STYLE2_QOS` is present in the action catalog but marked
  `validated=false` (no exact E2SM-RC Control Style 2 action was validated
  against OCUDU); the policy never selects it and `ACTIVE_RC` mode is
  rejected. Making it selectable is the optional B11 extension.
- Self-tests: `resource_mgmt/test_rm_rules.py` (26 assertions covering
  stability, cooldown, bounds, target/mode/RC validation).

## OCUDU configuration notes

- `metrics.layers.enable_sched` and `metrics.layers.enable_rlc` with
  `metrics.periodicity.du_report_period: 1000` keep the scheduler and RLC
  measurement layers active; without `enable_rlc` the DU reports no RLC
  metrics and throughput measurements stay at zero.
- `cu_cp.inactivity_timer: 7200` keeps the UE RRC-connected during experiment
  series: the default 120 s releases the UE to idle, and this pinned srsUE
  build does not resume from idle via Service Request.
- Docker logging for the Scenario B services is capped
  (`json-file`, 20 MB × 2) because FlexRIC can log repeated timeout lines.
