"""Scenario A learning switch for OS-Ken 3.1.1 (OpenFlow 1.3).

Behaviour required by the brief (Phase 6):

1. Install a table-miss rule that sends unmatched packets to the controller.
2. On packet-in, learn ``src MAC -> ingress port`` per datapath.
3. Unknown destination: flood.
4. Known destination: install a higher-priority unicast flow and forward.

The forwarding path used by the measurement phases is h1-s1-s2-s3-h4. This
application does not hard-code it: the path is whatever MAC learning produces,
and it must be verified from the flow tables, never assumed.

Run with:  osken-manager --ofp-tcp-listen-port 6633 l2_learning.py
"""

from os_ken.base import app_manager
from os_ken.controller import ofp_event
from os_ken.controller.handler import (CONFIG_DISPATCHER, MAIN_DISPATCHER,
                                       set_ev_cls)
from os_ken.lib.packet import ethernet, packet
from os_ken.ofproto import ofproto_v1_3

#: Priority of the controller-directed table-miss entry.
TABLE_MISS_PRIORITY = 0
#: Priority of learned unicast entries (above the table-miss rule).
LEARNED_PRIORITY = 10
#: LLDP frames are control traffic; do not learn or forward them.
ETH_TYPE_LLDP = 0x88CC


class ScenarioALearningSwitch(app_manager.OSKenApp):
    """MAC-learning switch with explicit table-miss and per-flow logging."""

    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        # dpid -> {mac -> port}
        self.mac_to_port = {}

    # -- helpers ---------------------------------------------------------

    def add_flow(self, datapath, priority, match, actions, buffer_id=None):
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser
        inst = [parser.OFPInstructionActions(ofproto.OFPIT_APPLY_ACTIONS,
                                             actions)]
        if buffer_id is not None:
            mod = parser.OFPFlowMod(datapath=datapath, buffer_id=buffer_id,
                                    priority=priority, match=match,
                                    instructions=inst)
        else:
            mod = parser.OFPFlowMod(datapath=datapath, priority=priority,
                                    match=match, instructions=inst)
        datapath.send_msg(mod)
        self.logger.info(
            "flow-mod dpid=%016x priority=%d match=%s actions=%s buffer=%s",
            datapath.id, priority, match, actions,
            buffer_id if buffer_id is not None else 'none')

    # -- OpenFlow events -------------------------------------------------

    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def switch_features_handler(self, ev):
        datapath = ev.msg.datapath
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser

        # OpenFlow 1.3 carries no port list in the features reply (ports arrive
        # in a separate OFPPortDescStatsReply), so log only the fields the reply
        # actually has. Log the connection first: it is the evidence A5 looks
        # for even if a later step fails.
        self.logger.info(
            "switch connected dpid=%016x n_buffers=%d n_tables=%d auxiliary_id=%d",
            datapath.id, ev.msg.n_buffers, ev.msg.n_tables, ev.msg.auxiliary_id)

        # Table-miss: unmatched traffic goes to the controller, no buffering
        # so the controller always receives the full frame.
        match = parser.OFPMatch()
        actions = [parser.OFPActionOutput(ofproto.OFPP_CONTROLLER,
                                         ofproto.OFPCML_NO_BUFFER)]
        self.add_flow(datapath, TABLE_MISS_PRIORITY, match, actions)

    @set_ev_cls(ofp_event.EventOFPPacketIn, MAIN_DISPATCHER)
    def packet_in_handler(self, ev):
        msg = ev.msg
        datapath = msg.datapath
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser
        in_port = msg.match['in_port']

        pkt = packet.Packet(msg.data)
        eth = pkt.get_protocol(ethernet.ethernet)
        if eth is None:
            return
        if eth.ethertype == ETH_TYPE_LLDP:
            return

        dpid = datapath.id
        self.mac_to_port.setdefault(dpid, {})

        # Learn before deciding, so a host that only receives is also known.
        self.mac_to_port[dpid][eth.src] = in_port
        self.logger.info("packet-in dpid=%016x in_port=%s src=%s dst=%s",
                         dpid, in_port, eth.src, eth.dst)

        if eth.dst in self.mac_to_port[dpid]:
            out_port = self.mac_to_port[dpid][eth.dst]
            actions = [parser.OFPActionOutput(out_port)]
            match = parser.OFPMatch(in_port=in_port, eth_dst=eth.dst,
                                    eth_src=eth.src)
            self.add_flow(datapath, LEARNED_PRIORITY, match, actions,
                          buffer_id=msg.buffer_id)
            self.logger.info("learned dpid=%016x %s -> port %s (installed)",
                             dpid, eth.dst, out_port)
            if msg.buffer_id != ofproto.OFP_NO_BUFFER:
                # The flow entry will emit the buffered packet.
                return
        else:
            out_port = ofproto.OFPP_FLOOD
            actions = [parser.OFPActionOutput(out_port)]
            self.logger.info("flood dpid=%016x dst=%s unknown, in_port=%s",
                             dpid, eth.dst, in_port)

        data = msg.data if msg.buffer_id == ofproto.OFP_NO_BUFFER else None
        out = parser.OFPPacketOut(datapath=datapath,
                                  buffer_id=msg.buffer_id,
                                  in_port=in_port, actions=actions, data=data)
        datapath.send_msg(out)
