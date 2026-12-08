"""Preflight for Scenario A: the running kernel must have its module tree.

Mininet's TCLink applies TBF and netem with `tc`. If the running kernel has no
matching tree under /lib/modules (typical after a kernel upgrade before the
reboot), `tc` answers "Specified qdisc kind is unknown" on every interface and
the gate drowns in misleading qdisc failures. Detect that first.
"""

import os
import subprocess

#: Qdisc modules used by the reference shaping configuration.
SCHED_MODULES = ('sch_tbf', 'sch_netem')


def sched_module_problems():
    """Return a list of human-readable problems; empty means the host is ready."""
    release = os.uname().release
    tree = '/lib/modules/%s' % release
    problems = []
    if not os.path.isdir(tree):
        problems.append(
            'missing module tree %s for the running kernel %s: reboot into the '
            'installed kernel (a kernel upgrade removed the running tree)'
            % (tree, release))
    for module in SCHED_MODULES:
        result = subprocess.run(['modinfo', '-F', 'filename', module],
                                capture_output=True, text=True)
        if result.returncode != 0:
            detail = result.stderr.strip().splitlines()
            problems.append(
                'kernel module %s is not available for %s%s'
                % (module, release,
                   (' (%s)' % detail[0]) if detail else ''))
    return problems
