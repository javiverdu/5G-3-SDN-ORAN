"""Scenario A Phase 10 — learning switch with traffic classification and
differentiated SDN policy (OS-Ken 3.1.1, OpenFlow 1.3).

Builds on the validated Phase 6 learning switch (l2_learning.py):

* keeps the table-miss rule and MAC learning / flood / unicast fallback;
* maintains per-flow controller state for IPv4 flows keyed by
  (src, dst, ip_proto, sport, dport): packet-in hits, bytes, packet sizes,
  first/last timestamps and inter-arrival / duration samples;
* classifies each IPv4 flow with transparent rules:
      ip_proto 1  (ICMP)                -> class icmp
      ip_proto 6  (TCP) dport 5201      -> class tcp
      ip_proto 17 (UDP) dport 5201      -> class udp
      anything else                     -> class other
  The target port defaults to 5201 (iperf3) and can be overridden with the
  CLASSIFIER_TARGET_PORT environment variable;
* installs differentiated OpenFlow rules per class (policy table):
      udp   priority 30 cookie 0x554450 match IPv4, ip_proto 17, udp_dst
      tcp   priority 20 cookie 0x544350 match IPv4, ip_proto 6,  tcp_dst
      icmp  priority 15 cookie 0x49434d match IPv4, ip_proto 1
      other priority 10                MAC-level learning rule (ARP/other)
  Every class rule forwards to the learned output port of that datapath;
* logs structured decision records (classify / policy / flow-state) that the
  A10 gate parses as evidence.

Run with: osken-manager --ofp-tcp-listen-port 6633 classify_policy.py
"""

import os
import time

from os_ken.base import app_manager
from os_ken.controller import ofp_event
from os_ken.controller.handler import (CONFIG_DISPATCHER, MAIN_DISPATCHER,
                                       set_ev_cls)
from os_ken.lib.packet import ethernet, ipv4, packet, tcp, udp
from os_ken.ofproto import ofproto_v1_3

TABLE_MISS_PRIORITY = 0
OTHER_PRIORITY = 10
TARGET_PORT = int(os.environ.get('CLASSIFIER_TARGET_PORT', '5201'))
ETH_TYPE_LLDP = 0x88CC
ETH_TYPE_IPV4 = 0x0800
CLASS_POLICY = {
    'udp':  {'priority': 30, 'cookie': 0x554450, 'ip_proto': 17},
    'tcp':  {'priority': 20, 'cookie': 0x544350, 'ip_proto': 6},
    'icmp': {'priority': 15, 'cookie': 0x49434d, 'ip_proto': 1},
}


def classify(ip, dport):
    """Transparent rule classifier over the IPv4 header and L4 destination."""
    if ip is None:
        return 'other'
    if ip.proto == 1:
        return 'icmp'
    if ip.proto in (6, 17) and dport == TARGET_PORT:
        return 'tcp' if ip.proto == 6 else 'udp'
    return 'other'


class ClassifierPolicySwitch(app_manager.OSKenApp):
    """MAC learning switch + per-flow classifier + differentiated policy."""

    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.mac_to_port = {}
        self.flows = {}

    # -- helpers ---------------------------------------------------------

    def add_flow(self, datapath, priority, match, actions, cookie=0):
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser
        inst = [parser.OFPInstructionActions(ofproto.OFPIT_APPLY_ACTIONS,
                                             actions)]
        mod = parser.OFPFlowMod(datapath=datapath, priority=priority,
                                match=match, instructions=inst, cookie=cookie)
        datapath.send_msg(mod)

    def class_match(self, parser, cls, ip, dport):
        if cls == 'udp':
            return parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ip_proto=17,
                                   ipv4_src=ip.src, ipv4_dst=ip.dst,
                                   udp_dst=dport)
        if cls == 'tcp':
            return parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ip_proto=6,
                                   ipv4_src=ip.src, ipv4_dst=ip.dst,
                                   tcp_dst=dport)
        if cls == 'icmp':
            return parser.OFPMatch(eth_type=ETH_TYPE_IPV4, ip_proto=1,
                                   ipv4_src=ip.src, ipv4_dst=ip.dst)
        return None

    @staticmethod
    def flow_id(ip, sport, dport, eth):
        if ip is None:
            return 'eth:%s>%s:0x%04x' % (eth.src, eth.dst, eth.ethertype)
        return '%s:%s->%s:%s/%d' % (
            ip.src, sport if sport is not None else '-',
            ip.dst, dport if dport is not None else '-', ip.proto)

    def update_state(self, fid, cls, ip, sport, dport, msg, now):
        state = self.flows.get(fid)
        if state is None:
            state = {
                'class': cls, 'ip_proto': ip.proto, 'src': ip.src,
                'dst': ip.dst, 'sport': sport, 'dport': dport,
                'hits': 0, 'bytes': 0, 'sizes': [], 'first': now,
                'last': None, 'intervals': [],
            }
            self.flows[fid] = state
        interval = 0.0 if state['last'] is None else now - state['last']
        if state['hits'] > 0:
            state['intervals'].append(interval)
        state['last'] = now
        state['hits'] += 1
        state['bytes'] += len(msg.data)
        if len(msg.data) not in state['sizes']:
            state['sizes'].append(len(msg.data))
        return state

    def log_state(self, fid, state, dpid, in_port):
        duration_ms = (state['last'] - state['first']) * 1000.0
        interval_ms = (state['intervals'][-1] * 1000.0
                       if state['intervals'] else 0.0)
        self.logger.info(
            "flow-state flow_id=%s class=%s hits=%d bytes=%d sizes=%s "
            "last_interval_ms=%.3f duration_ms=%.3f dpid=%016x in_port=%s",
            fid, state['class'], state['hits'], state['bytes'],
            ':'.join(str(size) for size in state['sizes']), interval_ms,
            duration_ms, dpid, in_port)

    # -- OpenFlow events -------------------------------------------------

    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def switch_features_handler(self, ev):
        datapath = ev.msg.datapath
        ofproto = datapath.ofproto
        parser = datapath.ofproto_parser
        self.logger.info(
            "switch connected dpid=%016x n_buffers=%d n_tables=%d auxiliary_id=%d",
            datapath.id, ev.msg.n_buffers, ev.msg.n_tables, ev.msg.auxiliary_id)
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
        if eth is None or eth.ethertype == ETH_TYPE_LLDP:
            return
        dpid = datapath.id
        self.mac_to_port.setdefault(dpid, {})
        self.mac_to_port[dpid][eth.src] = in_port

        ip = (pkt.get_protocol(ipv4.ipv4)
              if eth.ethertype == ETH_TYPE_IPV4 else None)
        sport = dport = None
        if ip is not None:
            if ip.proto == 6:
                seg = pkt.get_protocol(tcp.tcp)
                if seg is not None:
                    sport, dport = seg.src_port, seg.dst_port
            elif ip.proto == 17:
                seg = pkt.get_protocol(udp.udp)
                if seg is not None:
                    sport, dport = seg.src_port, seg.dst_port

        cls = classify(ip, dport)
        fid = self.flow_id(ip, sport, dport, eth)
        if ip is not None:
            now = time.time()
            state = self.update_state(fid, cls, ip, sport, dport, msg, now)
            self.log_state(fid, state, dpid, in_port)
            if state['hits'] == 1:
                self.logger.info(
                    "classify flow_id=%s class=%s eth_type=0x%04x ip_proto=%d "
                    "src=%s dst=%s sport=%s dport=%s size=%d",
                    fid, cls, eth.ethertype, ip.proto, ip.src, ip.dst,
                    sport if sport is not None else '-',
                    dport if dport is not None else '-', len(msg.data))

        if eth.dst in self.mac_to_port[dpid]:
            out_port = self.mac_to_port[dpid][eth.dst]
            actions = [parser.OFPActionOutput(out_port)]
            if ip is not None and cls in CLASS_POLICY:
                policy = CLASS_POLICY[cls]
                match = self.class_match(parser, cls, ip, dport)
                self.add_flow(datapath, policy['priority'], match, actions,
                              cookie=policy['cookie'])
                self.logger.info(
                    "policy flow_id=%s class=%s priority=%d cookie=0x%06x "
                    "dpid=%016x in_port=%s out_port=%s action=output:%s",
                    fid, cls, policy['priority'], policy['cookie'], dpid,
                    in_port, out_port, out_port)
            elif ip is None or cls == 'other':
                match = parser.OFPMatch(in_port=in_port, eth_dst=eth.dst,
                                        eth_src=eth.src)
                self.add_flow(datapath, OTHER_PRIORITY, match, actions)
                self.logger.info(
                    "learn dpid=%016x in_port=%s out_port=%s src=%s dst=%s",
                    dpid, in_port, out_port, eth.src, eth.dst)
        else:
            actions = [parser.OFPActionOutput(ofproto.OFPP_FLOOD)]

        data = msg.data if msg.buffer_id == ofproto.OFP_NO_BUFFER else None
        out = parser.OFPPacketOut(datapath=datapath, buffer_id=msg.buffer_id,
                                  in_port=in_port, actions=actions, data=data)
        datapath.send_msg(out)
