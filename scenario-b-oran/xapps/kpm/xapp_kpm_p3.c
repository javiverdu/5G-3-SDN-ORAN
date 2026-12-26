/*
 * xapp_kpm_p3.c — Project 3 KPM xApp (E2SM-KPM v3, Report Style 1 / Format 1).
 *
 * Connects to the FlexRIC Near-RT RIC over E42 (port 36422, address from
 * flexric.conf NEAR_RIC_IP), subscribes to RAN function 2 (KPM) with:
 *   - Event Trigger Format 1, reporting period XAPP_PERIOD_MS
 *   - Action Definition Format 1 (Style 1, E2 Node level), granularity period
 *     XAPP_PERIOD_MS, NO_LABEL, metrics listed in XAPP_METRICS in order.
 * Decodes Indication Message Format 1 and prints one structured line per
 * measurement record. If the indication carries a populated measurement
 * information list, names are taken from it (name_source=indication);
 * otherwise names follow the verified subscription order
 * (name_source=subscription_order). Units are the ones declared by the gNB
 * metric definitions (OCUDU e2sm_kpm_metric_defs.h): DRB.UEThpDl/Ul kbps,
 * RRU.PrbTotDl/Ul %, DRB.RlcSduDelayDl 0.1ms.
 *
 * Environment:
 *   XAPP_METRICS       comma-separated metric names (default B6: DRB.UEThpDl,DRB.UEThpUl)
 *   XAPP_PERIOD_MS     report period and granularity in ms (default 1000)
 *   XAPP_RUN_ID        run identifier written to stdout/CSV (default "run")
 *   XAPP_CSV           optional CSV output path (appends, writes header once)
 *   XAPP_DURATION_S    optional duration in seconds; 0/missing = run forever
 *
 * Build: scenario-b-oran/xapps/build-xapps.sh (FlexRIC xApp API, pinned rev).
 */

#include "../../../../src/xApp/e42_xapp_api.h"
#include "../../../../src/util/time_now_us.h"

#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX_METRICS 8
#define MAX_METRIC_LEN 64

static pthread_mutex_t g_mtx = PTHREAD_MUTEX_INITIALIZER;
static char g_metrics[MAX_METRICS][MAX_METRIC_LEN];
static size_t g_nmetrics = 0;
static int g_period_ms = 1000;
static char g_run_id[64] = "run";
static char g_csv_path[256] = "";
static char g_csv_template[256] = "";
static char g_run_control[256] = "";
static FILE *g_csv = NULL;
static size_t g_seq = 0;
static volatile sig_atomic_t g_stop = 0;

static void on_sig(int sig)
{
  (void)sig;
  g_stop = 1;
}

/* Units declared in the pinned OCUDU metric definitions (3GPP TS 28.552). */
static const char* metric_unit(const char* name)
{
  if (strcmp(name, "DRB.UEThpDl") == 0 || strcmp(name, "DRB.UEThpUl") == 0) return "kbps";
  if (strcmp(name, "RRU.PrbTotDl") == 0 || strcmp(name, "RRU.PrbTotUl") == 0) return "%";
  if (strcmp(name, "DRB.RlcSduDelayDl") == 0) return "0.1ms";
  return "unknown";
}

static void write_csv_header(FILE* f)
{
  fprintf(f, "run_id,timestamp_unix_ms,seq,granularity_ms,names_source");
  for (size_t k = 0; k < g_nmetrics; k++) {
    fprintf(f, ",%s[%s]", g_metrics[k], metric_unit(g_metrics[k]));
  }
  fprintf(f, "\n");
  fflush(f);
}

static void open_csv_for_run_locked(void)
{
  if (g_csv_template[0] == '\0') return;
  snprintf(g_csv_path, sizeof(g_csv_path), g_csv_template, g_run_id);
  g_csv = fopen(g_csv_path, "a+");
  if (g_csv == NULL) {
    fprintf(stderr, "xapp_kpm_p3: cannot open CSV %s: %s\n", g_csv_path, strerror(errno));
    return;
  }
  fseek(g_csv, 0, SEEK_END);
  if (ftell(g_csv) == 0) write_csv_header(g_csv);
}

/* Dynamic per-run CSV selection: a control file (XAPP_RUN_CONTROL) holds the
 * current run id. When it changes, the xApp closes the previous CSV, resets
 * its sequence counter and opens XAPP_CSV_TEMPLATE with the new run id. This
 * keeps one xApp subscription alive across repeated experiments. */
static void maybe_switch_run(void)
{
  if (g_run_control[0] == '\0') return;
  FILE* cf = fopen(g_run_control, "r");
  if (cf == NULL) return;
  char buf[64] = {0};
  if (fgets(buf, sizeof(buf), cf) == NULL) { fclose(cf); return; }
  fclose(cf);
  /* trim whitespace/newlines */
  char* s = buf;
  while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
  size_t len = strlen(s);
  while (len > 0 && (s[len - 1] == ' ' || s[len - 1] == '\t' || s[len - 1] == '\r' || s[len - 1] == '\n')) s[--len] = '\0';
  if (len == 0 || strcmp(s, g_run_id) == 0) return;

  pthread_mutex_lock(&g_mtx);
  if (g_csv != NULL) { fclose(g_csv); g_csv = NULL; }
  snprintf(g_run_id, sizeof(g_run_id), "%s", s);
  g_seq = 0;
  g_csv_path[0] = '\0';
  if (strcmp(s, "idle") != 0 && strcmp(s, "none") != 0) {
    open_csv_for_run_locked();
  }
  printf("XAPP_KPM_P3 switched_run=%s csv=%s\n", g_run_id, g_csv_path[0] ? g_csv_path : "-");
  fflush(stdout);
  pthread_mutex_unlock(&g_mtx);
}

static void load_config(void)
{
  const char* m = getenv("XAPP_METRICS");
  if (m == NULL || *m == '\0') m = "DRB.UEThpDl,DRB.UEThpUl";

  char buf[512];
  snprintf(buf, sizeof(buf), "%s", m);
  char* saveptr = NULL;
  char* tok = strtok_r(buf, ",", &saveptr);
  while (tok != NULL && g_nmetrics < MAX_METRICS) {
    while (*tok == ' ' || *tok == '\t') tok++;
    size_t len = strlen(tok);
    while (len > 0 && (tok[len - 1] == ' ' || tok[len - 1] == '\t')) tok[--len] = '\0';
    if (len > 0) {
      snprintf(g_metrics[g_nmetrics], MAX_METRIC_LEN, "%s", tok);
      g_nmetrics++;
    }
    tok = strtok_r(NULL, ",", &saveptr);
  }
  if (g_nmetrics == 0) {
    fprintf(stderr, "xapp_kpm_p3: XAPP_METRICS selected no metric\n");
    exit(1);
  }

  const char* period = getenv("XAPP_PERIOD_MS");
  if (period != NULL && *period != '\0') g_period_ms = atoi(period);
  if (g_period_ms <= 0) g_period_ms = 1000;

  const char* run = getenv("XAPP_RUN_ID");
  if (run != NULL && *run != '\0') snprintf(g_run_id, sizeof(g_run_id), "%s", run);

  const char* tmpl = getenv("XAPP_CSV_TEMPLATE");
  if (tmpl != NULL && *tmpl != '\0') snprintf(g_csv_template, sizeof(g_csv_template), "%s", tmpl);
  const char* ctl = getenv("XAPP_RUN_CONTROL");
  if (ctl != NULL && *ctl != '\0') snprintf(g_run_control, sizeof(g_run_control), "%s", ctl);

  if (g_csv_template[0] != '\0') {
    /* CSV files are opened dynamically from the run control file. */
    return;
  }

  const char* csv = getenv("XAPP_CSV");
  if (csv != NULL && *csv != '\0') {
    snprintf(g_csv_path, sizeof(g_csv_path), "%s", csv);
    g_csv = fopen(g_csv_path, "a+");
    if (g_csv == NULL) {
      fprintf(stderr, "xapp_kpm_p3: cannot open CSV %s: %s\n", g_csv_path, strerror(errno));
      exit(1);
    }
    fseek(g_csv, 0, SEEK_END);
    if (ftell(g_csv) == 0) write_csv_header(g_csv);
  }
}

static void kpm_ind_cb(sm_ag_if_rd_t const* rd)
{
  if (rd == NULL || rd->type != INDICATION_MSG_AGENT_IF_ANS_V0) return;
  if (rd->ind.type != KPM_STATS_V3_0) return;

  kpm_ind_data_t const* ind = &rd->ind.kpm.ind;
  int64_t now_us = time_now_us();
  maybe_switch_run();

  if (ind->msg.type != FORMAT_1_INDICATION_MESSAGE) {
    pthread_mutex_lock(&g_mtx);
    printf("KPM_IND run=%s unsupported_format=%d\n", g_run_id, (int)ind->msg.type);
    fflush(stdout);
    pthread_mutex_unlock(&g_mtx);
    return;
  }

  kpm_ind_msg_format_1_t const* msg = &ind->msg.frm_1;
  size_t minfo_n = (msg->meas_info_lst != NULL) ? msg->meas_info_lst_len : 0;
  const char* names_source = (minfo_n > 0) ? "indication" : "subscription_order";
  uint32_t gran_ms = (msg->gran_period_ms != NULL) ? *msg->gran_period_ms : (uint32_t)g_period_ms;
  uint64_t collect_start = ind->hdr.kpm_ric_ind_hdr_format_1.collectStartTime;

  for (size_t d = 0; d < msg->meas_data_lst_len; d++) {
    meas_data_lst_t const* md = &msg->meas_data_lst[d];
    char vals[MAX_METRICS][32];
    for (size_t k = 0; k < MAX_METRICS; k++) snprintf(vals[k], sizeof(vals[k]), "unavailable");

    pthread_mutex_lock(&g_mtx);
    g_seq++;
    size_t seq = g_seq;
    pthread_mutex_unlock(&g_mtx);

    for (size_t z = 0; z < md->meas_record_len; z++) {
      char name[MAX_METRIC_LEN];
      bool name_from_info = false;
      if (z < minfo_n && msg->meas_info_lst[z].meas_type.type == NAME_MEAS_TYPE) {
        size_t len = msg->meas_info_lst[z].meas_type.name.len;
        if (len >= MAX_METRIC_LEN) len = MAX_METRIC_LEN - 1;
        memcpy(name, msg->meas_info_lst[z].meas_type.name.buf, len);
        name[len] = '\0';
        name_from_info = true;
      } else if (z < g_nmetrics) {
        snprintf(name, sizeof(name), "%s", g_metrics[z]);
      } else {
        snprintf(name, sizeof(name), "unknown_%zu", z);
      }

      char vstr[32];
      meas_record_lst_t const* rec = &md->meas_record_lst[z];
      switch (rec->value) {
        case REAL_MEAS_VALUE:
          snprintf(vstr, sizeof(vstr), "%.3f", rec->real_val);
          break;
        case INTEGER_MEAS_VALUE:
          snprintf(vstr, sizeof(vstr), "%u", rec->int_val);
          break;
        case NO_VALUE_MEAS_VALUE:
        default:
          snprintf(vstr, sizeof(vstr), "unavailable");
          break;
      }

      int target = -1;
      if (name_from_info) {
        for (size_t k = 0; k < g_nmetrics; k++) {
          if (strcmp(name, g_metrics[k]) == 0) { target = (int)k; break; }
        }
      } else if (z < g_nmetrics) {
        target = (int)z;
      }
      if (target >= 0) snprintf(vals[target], sizeof(vals[target]), "%s", vstr);

      pthread_mutex_lock(&g_mtx);
      printf("KPM_IND run=%s seq=%zu z=%zu ts_unix_ms=%" PRId64 " gran_ms=%u metric=%s value=%s unit=%s name_source=%s hdr_collect_start=%" PRIu64 "\n",
             g_run_id, seq, z, now_us / 1000, gran_ms, name, vstr, metric_unit(name),
             name_from_info ? "indication" : names_source, collect_start);
      fflush(stdout);
      pthread_mutex_unlock(&g_mtx);
    }

    if (g_csv != NULL) {
      pthread_mutex_lock(&g_mtx);
      fprintf(g_csv, "%s,%" PRId64 ",%zu,%u,%s", g_run_id, now_us / 1000, seq, gran_ms, names_source);
      for (size_t k = 0; k < g_nmetrics; k++) fprintf(g_csv, ",%s", vals[k]);
      fprintf(g_csv, "\n");
      fflush(g_csv);
      pthread_mutex_unlock(&g_mtx);
    }
  }
}

int main(int argc, char** argv)
{
  signal(SIGINT, on_sig);
  signal(SIGTERM, on_sig);

  load_config();
  maybe_switch_run();
  printf("XAPP_KPM_P3 start run=%s period_ms=%d nmetrics=%zu csv=%s template=%s control=%s\n",
         g_run_id, g_period_ms, g_nmetrics, g_csv_path[0] ? g_csv_path : "-",
         g_csv_template[0] ? g_csv_template : "-", g_run_control[0] ? g_run_control : "-");
  for (size_t k = 0; k < g_nmetrics; k++) {
    printf("XAPP_KPM_P3 metric_order[%zu]=%s unit=%s\n", k, g_metrics[k], metric_unit(g_metrics[k]));
  }
  fflush(stdout);

  fr_args_t args = init_fr_args(argc, argv);
  init_xapp_api(&args);
  sleep(1);

  e2_node_arr_t nodes = e2_nodes_xapp_api();
  printf("XAPP_KPM_P3 connected_e2_nodes=%u\n", nodes.len);
  if (nodes.len == 0) {
    fprintf(stderr, "XAPP_KPM_P3 no E2 node connected\n");
    free_e2_node_arr(&nodes);
    while (try_stop_xapp_api() == false) usleep(1000);
    return 1;
  }

  int target = -1;
  for (int i = 0; i < nodes.len; i++) {
    e2_node_connected_t* n = &nodes.n[i];
    printf("XAPP_KPM_P3 node[%d] type=%d len_rf=%zu\n", i, (int)n->id.type, n->len_rf);
    for (size_t j = 0; j < n->len_rf; j++) {
      printf("XAPP_KPM_P3 node[%d] ran_func_id=%d\n", i, n->ack_rf[j].id);
      if (n->ack_rf[j].id == 2 && target < 0) target = i;
    }
  }
  if (target < 0) {
    fprintf(stderr, "XAPP_KPM_P3 no node advertises RAN function id 2 (KPM)\n");
    free_e2_node_arr(&nodes);
    while (try_stop_xapp_api() == false) usleep(1000);
    return 1;
  }

  kpm_sub_data_t kpm_sub = {0};
  kpm_sub.ev_trg_def.type = FORMAT_1_RIC_EVENT_TRIGGER;
  kpm_sub.ev_trg_def.kpm_ric_event_trigger_format_1.report_period_ms = (uint32_t)g_period_ms;
  kpm_sub.sz_ad = 1;
  kpm_sub.ad = calloc(1, sizeof(kpm_act_def_t));
  assert(kpm_sub.ad != NULL);
  kpm_sub.ad[0].type = FORMAT_1_ACTION_DEFINITION;
  kpm_act_def_format_1_t* ad = &kpm_sub.ad[0].frm_1;
  ad->gran_period_ms = (uint32_t)g_period_ms;
  ad->meas_info_lst_len = g_nmetrics;
  ad->meas_info_lst = calloc(g_nmetrics, sizeof(meas_info_format_1_lst_t));
  assert(ad->meas_info_lst != NULL);
  for (size_t k = 0; k < g_nmetrics; k++) {
    meas_info_format_1_lst_t* mi = &ad->meas_info_lst[k];
    mi->meas_type.type = NAME_MEAS_TYPE;
    mi->meas_type.name = cp_str_to_ba(g_metrics[k]);
    mi->label_info_lst_len = 1;
    mi->label_info_lst = calloc(1, sizeof(label_info_lst_t));
    assert(mi->label_info_lst != NULL);
    mi->label_info_lst[0].noLabel = calloc(1, sizeof(enum_value_e));
    assert(mi->label_info_lst[0].noLabel != NULL);
    *mi->label_info_lst[0].noLabel = TRUE_ENUM_VALUE;
  }

  printf("XAPP_KPM_P3 subscribe ran_func=2 style=1 action_format=1 ev_trigger_format=1 period_ms=%d\n",
         g_period_ms);
  fflush(stdout);
  sm_ans_xapp_t ans = report_sm_xapp_api(&nodes.n[target].id, 2, &kpm_sub, kpm_ind_cb);
  if (ans.success != true) {
    fprintf(stderr, "XAPP_KPM_P3 subscription rejected\n");
    free_kpm_sub_data(&kpm_sub);
    free_e2_node_arr(&nodes);
    while (try_stop_xapp_api() == false) usleep(1000);
    return 1;
  }
  printf("XAPP_KPM_P3 subscription_success=1 target_node=%d\n", target);
  fflush(stdout);

  const char* dur = getenv("XAPP_DURATION_S");
  int duration = (dur != NULL && *dur != '\0') ? atoi(dur) : 0;
  int waited = 0;
  while (!g_stop && (duration <= 0 || waited < duration)) {
    sleep(1);
    waited++;
  }

  printf("XAPP_KPM_P3 indications_received=%zu\n", g_seq);
  fflush(stdout);
  rm_report_sm_xapp_api(ans.u.handle);
  free_kpm_sub_data(&kpm_sub);
  free_e2_node_arr(&nodes);
  while (try_stop_xapp_api() == false) usleep(1000);
  if (g_csv != NULL) fclose(g_csv);
  printf("XAPP_KPM_P3 stop\n");
  return 0;
}
