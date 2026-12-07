"""Scenario A reference topology (Project 3, Phase A3).

Fixed by the brief and frozen in AGENTS.md:

    h1 10.0.0.1 --+
    h2 10.0.0.2 --+-- s1 -- s2 -- s3 --+-- h3 10.0.0.3
                                        +-- h4 10.0.0.4

    DPIDs 0000000000000001 / ...0002 / ...0003
    Every link: TCLink with TBF, 100 Mbit/s, 1 ms, 0 % loss, 1000-packet queue.

`use_tbf=True` selects the Token Bucket Filter. Mininet's default is HTB, which
the reference implementation rejected because it caused source-side packet loss
under controlled UDP workloads. The shaping is part of the experiment contract
and must not be tuned per run.

Usable both from the Mininet CLI and from Python:

    mn --custom scenario_a.py --topo scenarioa --link tc
    from scenario_a import ScenarioATopo
"""

from mininet.topo import Topo

# --- frozen reference values -------------------------------------------------

HOSTS = (
    ('h1', '10.0.0.1/24'),
    ('h2', '10.0.0.2/24'),
    ('h3', '10.0.0.3/24'),
    ('h4', '10.0.0.4/24'),
)

SWITCHES = (
    ('s1', '0000000000000001'),
    ('s2', '0000000000000002'),
    ('s3', '0000000000000003'),
)

#: TCLink parameters applied to both ends of every link.
LINK_OPTS = dict(
    bw=100,               # Mbit/s
    delay='1ms',
    loss=0,               # percent
    max_queue_size=1000,  # packets (netem limit)
    use_tbf=True,         # TBF, not HTB
)

#: (node1, node2) in creation order. The order is deliberate: it fixes the
#: switch port map so the measured path matches the brief —
#:   s1: h1=1, h2=2, s2=3     (h1 -> s2 is 1 -> 3)
#:   s2: s1=1, s3=2           (s1 -> s3 is 1 -> 2)
#:   s3: h3=1, h4=2, s2=3     (s2 -> h4 is 3 -> 2)
#: Changing the order changes the port numbers and breaks that comparison.
LINKS = (
    ('h1', 's1'),
    ('h2', 's1'),
    ('s1', 's2'),
    ('h3', 's3'),
    ('h4', 's3'),
    ('s2', 's3'),
)


class ScenarioATopo(Topo):
    """Three-switch linear topology with four hosts and fixed DPIDs."""

    def build(self):
        switches = {name: self.addSwitch(name, dpid=dpid)
                    for name, dpid in SWITCHES}
        hosts = {name: self.addHost(name, ip=ip) for name, ip in HOSTS}

        for a, b in LINKS:
            node_a = hosts.get(a) or switches[a]
            node_b = hosts.get(b) or switches[b]
            self.addLink(node_a, node_b, **LINK_OPTS)


#: Entry point for `mn --custom ... --topo scenarioa`.
topos = {'scenarioa': ScenarioATopo}
