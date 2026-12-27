#!/usr/bin/env bash
# =============================================================================
# Static project checks — no lab containers, Docker or sudo required.
#
# Runs bash/Python syntax checks, xApp self-tests, evidence/verdict checks,
# evidence-path resolution in docs/verification.md, JSON/CSV validity, and
# cross-file consistency of the B10 evidence and TODO state.
# =============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
PY=/usr/bin/python3
[[ -x "$PY" ]] || PY=python3

echo "[check] bash syntax"
if git rev-parse --git-dir >/dev/null 2>&1; then
    mapfile -t FILES < <(git ls-files '*.sh')
else
    mapfile -t FILES < <(find . -name '*.sh' -not -path './.git/*' | sort)
fi
for f in "${FILES[@]}"; do
    bash -n "$f"
done
echo "[check]   ${#FILES[@]} shell scripts OK"

echo "[check] Python syntax"
"$PY" - <<'PY'
import ast, subprocess
files = subprocess.check_output(['git', 'ls-files', '*.py'], text=True).split()
for f in files:
    ast.parse(open(f).read(), filename=f)
print(f"[check]   {len(files)} Python files OK")
PY

echo "[check] xApp self-tests"
"$PY" scenario-b-oran/xapps/resource_mgmt/test_rm_rules.py
"$PY" scenario-b-oran/xapps/edge_ai/test_edge_rules.py

echo "[check] evidence, docs and cross-file consistency"
"$PY" - <<'PY'
import collections, csv, glob, json, os, re, sys

bad = []

def require(cond, msg):
    if not cond:
        bad.append(msg)

# every gate result ends in PASS
for p in sorted(glob.glob('results/a*.txt') + glob.glob('results/b*.txt')):
    text = open(p, errors='ignore').read()
    require(re.search(r'(A\d+|B\d+) PASS', text) is not None, f'{p}: no PASS verdict')
require(re.search(r'B10 PASS', open('results/b10-integrated.txt').read()) is not None, 'b10-integrated: no B10 PASS')

# JSON / CSV validity
for p in sorted(glob.glob('results/*.json')):
    try:
        json.load(open(p))
    except Exception as e:
        bad.append(f'{p}: invalid JSON: {e}')
for p in sorted(glob.glob('results/*.csv')):
    with open(p, newline='') as fh:
        rows = list(csv.reader(fh))
    require(len(rows) > 1, f'{p}: empty CSV')

# verification.md: all rows PASS and backticked evidence paths exist
ver = open('docs/verification.md').read()
require('| PENDING |' not in ver and '| PARTIAL |' not in ver and '| FAIL |' not in ver,
        'verification.md still has non-PASS rows')
for m in re.finditer(r'`([^`]+)`', ver):
    tok = m.group(1).strip()
    if tok.startswith(('results/', 'docs/', 'scenario-', 'core/', 'scripts/', 'README', 'TODO', 'AGENTS')):
        if '*' in tok:
            require(bool(glob.glob(tok)), f'verification.md: missing glob {tok}')
        elif '<' in tok:
            pass
        elif not os.path.exists(tok):
            bad.append(f'verification.md: missing path {tok}')

# TODO: only optional items may remain unchecked
for line in open('TODO.md'):
    if line.startswith('- [ ]'):
        require('optional' in line.lower(), f'TODO unchecked non-optional: {line.strip()}')
    require(not line.startswith('- [~]'), f'TODO in-progress item: {line.strip()}')

# B7/B8/B9 row-count and exchange alignment
b7 = list(csv.DictReader(open('results/b7-kpm.csv')))
require(b7 and b7[0]['names_source'] == 'indication', 'b7: names_source')
b8e = list(csv.DictReader(open('results/b8-edge-ai.csv')))
b8k = list(csv.DictReader(open('results/b8-kpm.csv')))
require(len(b8e) == len(b8k) and len(b8e) > 10, 'b8: edge/kpm row mismatch')
b9 = [list(csv.DictReader(open(f'results/b9-{x}.csv'))) for x in ('kpm', 'edge-ai', 'rm-decisions')]
require(len(set(len(x) for x in b9)) == 1 and len(b9[0]) > 10, 'b9: kpm/edge/rm row mismatch')
rm9 = b9[2]
require(all(r['mode'] == 'DRY_RUN' and r['control_request_sent'] == 'false' for r in rm9),
        'b9: DRY_RUN invariant broken')
require(all(r['selected_action'] != 'E2SM_RC_STYLE2_QOS' for r in rm9),
        'b9: unvalidated RC action selected')

# B10: summary JSON and derived classification CSV agree; base id is cited in docs
summary = json.load(open('results/b10-summary.json'))
require(len(summary['runs']) == 6, 'b10: expected 6 runs')
rem = list(csv.DictReader(open('results/b10-rm-decisions.csv'))) if os.path.exists('results/b10-rm-decisions.csv') else []
class_rows = list(csv.DictReader(open('results/b10-classification.csv')))
agg = collections.defaultdict(lambda: [0, 0])
for r in class_rows:
    agg[(r['segment'], r['expected'])][0] += int(r['matched'])
    agg[(r['segment'], r['expected'])][1] += int(r['rows'])
for segment, label in (('baseline', 'IDLE'), ('normal', 'ELEVATED_OR_HIGH'),
                       ('high', 'HIGH_LOAD'), ('recovery', 'NON_HIGH')):
    m = summary['classification']['metrics'][label]
    require(tuple(agg.get((segment, label), [0, 0])) == (m['matched'], m['samples']),
            f'b10: CSV/summary mismatch for {label}')
require(all(int(r['matched']) == int(r['rows']) for r in class_rows if r['segment'] == 'recovery'),
        'b10: recovery match rule wrong')
require(summary['base_id'] in open('docs/report.md').read(), 'b10: new base id not in report')
require(summary['base_id'] in open('TODO.md').read(), 'b10: new base id not in TODO')
for d in sorted(glob.glob('results/b10/*')):
    if os.path.isdir(d):
        meta = json.load(open(os.path.join(d, 'meta.json')))
        k = list(csv.DictReader(open(os.path.join(d, 'kpm.csv'))))
        e = list(csv.DictReader(open(os.path.join(d, 'edge_ai.csv'))))
        rm = list(csv.DictReader(open(os.path.join(d, 'rm_decisions.csv'))))
        require(len(k) == len(e) == len(rm) and meta['run_id'] == os.path.basename(d),
                f'{d}: run alignment/meta mismatch')

if bad:
    print('CONSISTENCY FAIL:')
    for b in bad:
        print(' -', b)
    sys.exit(1)
print('[check]   evidence/docs consistency OK')
PY

echo "[check] ALL STATIC CHECKS PASSED"
