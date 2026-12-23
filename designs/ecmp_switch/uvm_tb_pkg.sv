`ifndef NI
`define NI 2
`endif
`ifndef NE
`define NE 4
`endif
`ifndef AW
`define AW 9
`endif

interface stream_if (input logic clk, input logic rst);
  logic valid, ready, last;
  logic [7:0] data;
  logic [31:0] sent, bad, full;  // the input's counters
endinterface

interface control_if (input logic clk);
  logic rst = 1;
endinterface

// UVM testbench for ecmp_switch: every packet in is checked, on its way out or in the drop counters, against SPEC.md.
package uvm_tb_pkg;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import "DPI-C" function int route(input byte unsigned pkt[], input int len, input int outputs, output int out);

  localparam int NI = `NI, NE = `NE, DEPTH = 2 ** `AW;
  localparam int TRUNCATED = 0, VLAN = 1, IPV4 = 2, CSUM_OK = 3, L4 = 4, FRAGMENT = 6;  // route() flag bits

  typedef byte unsigned bytes_t[];
  typedef enum {TCP, UDP, OTHER_IP, NOT_IP} proto_e;
  typedef enum {WHOLE, FIRST, LATER} frag_e;
  typedef enum {GOOD, BAD_CSUM, BAD_VERSION, BAD_IHL, CUT} damage_e;
  typedef enum {START, SENT, BAD, FULL, FLUSH} event_e;

  // Stimulus: one packet, from a small pool of flows.
  class packet extends uvm_sequence_item;
    `uvm_object_utils(packet)
    rand int unsigned flow, payload, gap;
    rand proto_e proto;
    rand frag_e frag;
    rand damage_e damage;
    rand bit vlan;
    rand bit [3:0] ihl;
    int unsigned max_payload = 60;

    constraint c_flow {flow < 64;}
    constraint c_proto {proto dist {TCP := 4, UDP := 4, OTHER_IP := 1, NOT_IP := 1};}
    constraint c_frag {frag dist {WHOLE := 6, FIRST := 1, LATER := 1};}
    constraint c_damage {damage dist {GOOD := 12, BAD_CSUM := 1, BAD_VERSION := 1, BAD_IHL := 1, CUT := 2};}
    constraint c_ihl {ihl dist {5 := 6, [6 : 15] :/ 2};}
    constraint c_payload {payload <= max_payload;}
    constraint c_gap {gap dist {0 := 8, [1 : 30] :/ 1};}

    function new(string name = "packet");
      super.new(name);
    endfunction

    // The flow number fixes the addresses and ports, so packets of one flow really are one flow.
    virtual function bytes_t build();
      byte unsigned p[$], ip[$];
      int unsigned sum = 0;
      int hl = 4 * ihl;
      p = '{8'h02, 0, 0, 0, 1, 8'(flow >> 3), 8'h02, 0, 0, 0, 2, 8'(flow)};
      if (vlan) p = {p, 8'h81, 8'h00, 8'($urandom), 8'($urandom)};
      if (proto == NOT_IP) p = {p, 8'h08, 8'h06};
      else begin
        p  = {p, 8'h08, 8'h00};
        ip = '{8'(8'h40 | ihl), 0, 0, 0, 8'($urandom), 8'($urandom), 0, 0, 64,
               proto == TCP ? 8'd6 : proto == UDP ? 8'd17 : 8'd1, 0, 0,
               10, 0, 0, 8'(flow), 10, 1, 0, 8'(flow >> 2)};
        while (ip.size() < hl) ip.push_back(8'($urandom));
        if (frag == FIRST) ip[6] = 8'h20;
        if (frag == LATER) ip[7] = 8'($urandom_range(255, 1));
        if (damage == BAD_VERSION) ip[0] = {4'd6, ihl};
        if (damage == BAD_IHL) ip[0] = 8'h43;
        for (int i = 0; i < ip.size(); i += 2) sum += 32'({ip[i], ip[i+1]});
        sum = (sum & 32'hffff) + (sum >> 16);
        sum = (sum & 32'hffff) + (sum >> 16);
        {ip[10], ip[11]} = ~16'(sum) ^ (damage == BAD_CSUM ? 16'h0100 : 16'h0);
        p = {p, ip, 8'h40, 8'(flow), 8'h00, 8'h50};  // ports, or 4 bytes of payload
      end
      repeat (payload) p.push_back(8'($urandom));
      if (damage == CUT) begin
        int keep = $urandom_range(p.size() < 80 ? p.size() : 80, 1);
        while (p.size() > keep) void'(p.pop_back());
      end
      build = new[p.size()];
      foreach (p[i]) build[i] = p[i];
    endfunction
  endclass

  // What a monitor saw: a whole packet and what became of it, or that one started, or a reset.
  class observed extends uvm_object;
    `uvm_object_utils(observed)
    event_e what;
    int port;
    byte unsigned data[$];
    function new(string name = "observed");
      super.new(name);
    endfunction
  endclass

  class source_driver extends uvm_driver #(packet);
    `uvm_component_utils(source_driver)
    virtual stream_if vif;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    task run_phase(uvm_phase phase);
      bytes_t p;
      vif.valid <= 0;
      forever begin
        seq_item_port.get_next_item(req);
        p = req.build();
        repeat (req.gap) @(posedge vif.clk);
        while (vif.rst) @(posedge vif.clk);
        foreach (p[i]) begin
          vif.valid <= 1;
          vif.data  <= p[i];
          vif.last  <= i == p.size() - 1;
          do @(posedge vif.clk); while (!vif.ready && !vif.rst);
          vif.valid <= 0;
          if (vif.rst) break;  // the rest of this packet is lost
        end
        seq_item_port.item_done();
      end
    endtask
  endclass

  // Collects packets as the switch takes them, and reads their fate from the counters.
  class source_monitor extends uvm_monitor;
    `uvm_component_utils(source_monitor)
    virtual stream_if vif;
    uvm_analysis_port #(observed) ap;
    int port;
    function new(string name, uvm_component parent);
      super.new(name, parent);
      ap = new("ap", this);
    endfunction

    function void publish(event_e what, ref byte unsigned data[$]);
      observed o = observed::type_id::create("o");
      o.what = what;
      o.port = port;
      o.data = data;
      ap.write(o);
    endfunction

    task run_phase(uvm_phase phase);
      byte unsigned data[$], ended[$];
      bit [31:0] sent = 0, bad = 0, full = 0;
      int since = 0;  // cycles since a packet ended, 0 when none is waiting for its fate
      forever begin
        @(posedge vif.clk);
        if (vif.rst) begin
          data = {};
          {sent, bad, full} = '0;
          since = 0;
          publish(FLUSH, data);
          while (vif.rst) @(posedge vif.clk);
        end
        if (since != 0) begin
          since++;
          if (since <= 4 && vif.ready) `uvm_error("READY", "ready too early after a packet")
        end
        if (since == 5) begin
          event_e fate = vif.sent != sent ? SENT : vif.bad != bad ? BAD : FULL;
          case (fate)
            SENT: sent++;
            BAD: bad++;
            default: full++;
          endcase
          publish(fate, ended);
          since = 0;
        end
        if ({vif.sent, vif.bad, vif.full} != {sent, bad, full}) begin
          `uvm_error("COUNT", $sformatf("counters %0d %0d %0d, expected %0d %0d %0d", vif.sent, vif.bad, vif.full, sent, bad, full))
          {sent, bad, full} = {vif.sent, vif.bad, vif.full};
        end
        if (since == 0 && !vif.ready) `uvm_error("READY", "input stalled in a packet")
        if (vif.valid && vif.ready) begin
          if (data.size() == 0) publish(START, data);
          data.push_back(vif.data);
          if (vif.last) begin
            ended = data;
            data  = {};
            since = 1;
          end
        end
      end
    endtask
  endclass

  // Takes beats at a rate the test can change at any time.
  class sink_driver extends uvm_component;
    `uvm_component_utils(sink_driver)
    virtual stream_if vif;
    int percent = 100;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    task run_phase(uvm_phase phase);
      forever begin
        vif.ready <= $urandom_range(99) < percent;
        @(posedge vif.clk);
      end
    endtask
  endclass

  class sink_monitor extends uvm_monitor;
    `uvm_component_utils(sink_monitor)
    virtual stream_if vif;
    uvm_analysis_port #(observed) ap;
    int port;
    function new(string name, uvm_component parent);
      super.new(name, parent);
      ap = new("ap", this);
    endfunction
    task run_phase(uvm_phase phase);
      byte unsigned data[$];
      forever begin
        @(posedge vif.clk);
        if (vif.rst) data = {};
        else if (vif.valid && vif.ready) begin
          data.push_back(vif.data);
          if (vif.last) begin
            observed o = observed::type_id::create("o");
            o.what = SENT;
            o.port = port;
            o.data = data;
            ap.write(o);
            data = {};
          end
        end
      end
    endtask
  endclass

  `uvm_analysis_imp_decl(_in)
  `uvm_analysis_imp_decl(_out)

  class scoreboard extends uvm_component;
    `uvm_component_utils(scoreboard)
    uvm_analysis_imp_in #(observed, scoreboard) in;
    uvm_analysis_imp_out #(observed, scoreboard) out;
    observed waiting[NE][NI][$];  // sent, not yet seen on the output
    int stored[NE][NI];  // bytes of those packets
    int at_start[NI][NE];  // the same, when the packet now arriving started
    int n_in = 0, n_out = 0, per_output[NE];

    // Coverage is sampled from what was observed, not from what was asked for.
    int size, port_out, port_in, flags;
    event_e fate;
    string text;
    covergroup cg;
      option.per_instance = 1;
      input_port: coverpoint port_in {bins port[] = {[0 : NI - 1]};}
      output_port: coverpoint port_out iff (fate == SENT) {bins port[] = {[0 : NE - 1]};}
      length: coverpoint size {
        bins one = {1}; bins header = {[2 : 13]}; bins below_64 = {[14 : 63]};
        bins up_to_a_queue = {[64 : DEPTH - 1]}; bins exactly_a_queue = {DEPTH}; bins oversize = {[DEPTH + 1 : 100000]};
      }
      vlan: coverpoint flags[VLAN];
      kind: coverpoint {flags[TRUNCATED], flags[IPV4], flags[L4], flags[FRAGMENT]} {
        bins truncated = {4'b1000, 4'b1100, 4'b1101}; bins not_ipv4 = {4'b0000}; bins tcp_udp = {4'b0110};
        bins first_fragment = {4'b0111}; bins later_fragment = {4'b0101}; bins other_ipv4 = {4'b0100};
      }
      checksum: coverpoint flags[CSUM_OK] iff (flags[IPV4]);
      fate: coverpoint fate {bins sent = {SENT}; bins bad = {BAD}; bins full = {FULL};}
      fate_by_input: cross fate, input_port;
    endgroup

    function new(string name, uvm_component parent);
      super.new(name, parent);
      in = new("in", this);
      out = new("out", this);
      cg = new;
    endfunction

    function void write_in(observed o);
      bytes_t p;
      int i = o.port, e;
      case (o.what)
        FLUSH: begin
          foreach (waiting[a, b]) begin
            waiting[a][b] = {};
            stored[a][b] = 0;
          end
          return;
        end
        START: begin
          for (int a = 0; a < NE; a++) at_start[i][a] = stored[a][i];
          return;
        end
        default: ;
      endcase
      n_in++;
      p = new[o.data.size()];
      foreach (p[k]) p[k] = o.data[k];
      flags = route(p, p.size(), NE, e);
      if ((e < 0) != (o.what == BAD)) `uvm_error("DROP", $sformatf("input %0d: %s, model says %0d", i, o.what.name(), e))
      // A packet may only be called too big if its queue could have filled up.
      if (o.what == FULL && e >= 0 && at_start[i][e] + p.size() <= DEPTH)
        `uvm_error("DROP", $sformatf("%0d bytes dropped with at most %0d of %0d in the queue", p.size(), at_start[i][e], DEPTH))
      if (o.what == SENT && p.size() > DEPTH) `uvm_error("DROP", "a packet larger than the queue was sent")
      if (o.what == SENT && e >= 0) begin
        waiting[e][i].push_back(o);
        stored[e][i] += p.size();
      end
      size = p.size();
      port_in = i;
      port_out = e;
      fate = o.what;
      cg.sample();
    endfunction

    // The packet must be the oldest one some input has waiting for this output.
    function void write_out(observed o);
      int e = o.port;
      n_out++;
      per_output[e]++;
      for (int i = 0; i < NI; i++)
        if (waiting[e][i].size() != 0 && waiting[e][i][0].data == o.data) begin
          void'(waiting[e][i].pop_front());
          stored[e][i] -= o.data.size();
          return;
        end
      `uvm_error("ORDER", $sformatf("output %0d: a %0d-byte packet that is not next from any input", e, o.data.size()))
    endfunction

    function int outstanding(int e);
      outstanding = 0;
      for (int i = 0; i < NI; i++) outstanding += waiting[e][i].size();
    endfunction

    function void check_phase(uvm_phase phase);
      for (int e = 0; e < NE; e++)
        if (outstanding(e) != 0) `uvm_error("LOST", $sformatf("output %0d never sent %0d packets", e, outstanding(e)))
    endfunction

    function void report_phase(uvm_phase phase);
      `uvm_info("DONE", $sformatf("%0d packets in, %0d out, coverage %0.1f%%", n_in, n_out, cg.get_inst_coverage()), UVM_LOW)
    endfunction
  endclass

  class env extends uvm_env;
    `uvm_component_utils(env)
    uvm_sequencer #(packet) sequencer[NI];
    source_driver driver[NI];
    source_monitor in_monitor[NI];
    sink_driver sink[NE];
    sink_monitor out_monitor[NE];
    scoreboard sb;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
      sb = scoreboard::type_id::create("sb", this);
      for (int i = 0; i < NI; i++) begin
        sequencer[i] = uvm_sequencer#(packet)::type_id::create($sformatf("sequencer%0d", i), this);
        driver[i] = source_driver::type_id::create($sformatf("driver%0d", i), this);
        in_monitor[i] = source_monitor::type_id::create($sformatf("in_monitor%0d", i), this);
        in_monitor[i].port = i;
      end
      for (int e = 0; e < NE; e++) begin
        sink[e] = sink_driver::type_id::create($sformatf("sink%0d", e), this);
        out_monitor[e] = sink_monitor::type_id::create($sformatf("out_monitor%0d", e), this);
        out_monitor[e].port = e;
      end
    endfunction

    function void connect_phase(uvm_phase phase);
      for (int i = 0; i < NI; i++) begin
        if (!uvm_config_db#(virtual stream_if)::get(this, "", $sformatf("in%0d", i), driver[i].vif)) `uvm_fatal("VIF", "no input")
        in_monitor[i].vif = driver[i].vif;
        driver[i].seq_item_port.connect(sequencer[i].seq_item_export);
        in_monitor[i].ap.connect(sb.in);
      end
      for (int e = 0; e < NE; e++) begin
        if (!uvm_config_db#(virtual stream_if)::get(this, "", $sformatf("out%0d", e), sink[e].vif)) `uvm_fatal("VIF", "no output")
        out_monitor[e].vif = sink[e].vif;
        out_monitor[e].ap.connect(sb.out);
      end
    endfunction
  endclass

  class packets extends uvm_sequence #(packet);
    `uvm_object_utils(packets)
    int unsigned count = 300, max_payload = 60;
    function new(string name = "packets");
      super.new(name);
    endfunction
    task body();
      repeat (count) begin
        req = packet::type_id::create("req");
        req.max_payload = max_payload;
        start_item(req);
        if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
        finish_item(req);
      end
    endtask
  endclass

  class base_test extends uvm_test;
    `uvm_component_utils(base_test)
    env e;
    virtual control_if ctl;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    function void build_phase(uvm_phase phase);
      e = env::type_id::create("e", this);
      if (!uvm_config_db#(virtual control_if)::get(this, "", "ctl", ctl)) `uvm_fatal("VIF", "no control")
    endfunction

    task sinks(int percent);
      foreach (e.sink[k]) e.sink[k].percent = percent;
    endtask

    // Random packets on every input at once.
    task traffic(int count, int max_payload);
      for (int i = 0; i < NI; i++) begin
        automatic int port = i;
        fork
          begin
            packets seq = packets::type_id::create("seq");
            seq.count = count;
            seq.max_payload = max_payload;
            seq.start(e.sequencer[port]);
          end
        join_none
      end
      wait fork;
    endtask

    task drain();
      sinks(100);
      repeat (4 * NI * DEPTH) @(posedge ctl.clk);
    endtask

    virtual task main();
    endtask

    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      repeat (3) @(posedge ctl.clk);
      ctl.rst <= 0;
      main();
      drain();
      phase.drop_objection(this);
    endtask
  endclass

  // Light load, congestion, big packets, one output stuck, then resets in the middle of it all.
  class traffic_test extends base_test;
    `uvm_component_utils(traffic_test)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    // A raw packet of a given size, for the exact limits.
    task sized(int port, int bytes);
      packet p = packet::type_id::create("p");
      packets seq = packets::type_id::create("seq");
      p.proto = NOT_IP;
      p.damage = GOOD;
      p.payload = bytes - 14;
      seq.set_sequencer(e.sequencer[port]);
      seq.start_item(p, -1, e.sequencer[port]);
      seq.finish_item(p);
    endtask

    task main();
      int stuck = NE - 1;
      traffic(300, 60);
      sinks(30);
      traffic(300, 60);
      sinks(60);
      traffic(150, DEPTH + 40);
      drain();

      // Exactly a queue's worth fits; one byte more never does.
      for (int i = 0; i < NI; i++) begin
        sized(i, DEPTH);
        drain();
        sized(i, DEPTH + 1);
      end

      // A stuck output must not hold up the others.
      if (NE > 1) begin
        e.sink[stuck].percent = 0;
        traffic(200, 60);
        repeat (2 * NI * DEPTH) @(posedge ctl.clk);
        for (int k = 0; k < NE; k++)
          if (k != stuck && e.sb.outstanding(k) != 0) `uvm_error("STUCK", $sformatf("output %0d is held up", k))
        drain();
      end

      // Resets at random times; traffic after each must be unaffected by what was cut.
      repeat (20) begin
        sinks($urandom_range(100, 20));
        fork
          traffic(8, 60);
          begin
            repeat ($urandom_range(400, 20)) @(posedge ctl.clk);
            ctl.rst <= 1;
            @(posedge ctl.clk);
            ctl.rst <= 0;
          end
        join
      end
    endtask

    function void check_phase(uvm_phase phase);
      if (e.sb.cg.get_inst_coverage() < 100) `uvm_error("COVERAGE", "a bin was never hit")
    endfunction
  endclass

  // One small UDP packet per flow; flows differ only in the source port, as from one busy host.
  class flow_packet extends packet;
    `uvm_object_utils(flow_packet)
    bit [15:0] src_port;
    function new(string name = "flow_packet");
      super.new(name);
    endfunction
    function bytes_t build();
      proto = UDP;
      ihl = 5;
      build = super.build();
      {build[34], build[35]} = src_port;
    endfunction
  endclass

  class flows extends uvm_sequence #(packet);
    `uvm_object_utils(flows)
    function new(string name = "flows");
      super.new(name);
    endfunction
    task body();
      for (int k = 0; k < 250 * NE; k++) begin
        flow_packet p = flow_packet::type_id::create("p");
        p.src_port = 16'(49152 + k);
        start_item(p);
        finish_item(p);
      end
    endtask
  endclass

  // Every output must get its share of the flows, within 10%.
  class hash_test extends base_test;
    `uvm_component_utils(hash_test)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    task main();
      flows seq = flows::type_id::create("seq");
      seq.start(e.sequencer[0]);
    endtask
    function void check_phase(uvm_phase phase);
      super.check_phase(phase);
      foreach (e.sb.per_output[k]) begin
        `uvm_info("SHARE", $sformatf("output %0d: %0d of %0d flows", k, e.sb.per_output[k], 250 * NE), UVM_LOW)
        if (e.sb.per_output[k] < 225 || e.sb.per_output[k] > 275) `uvm_error("SHARE", "uneven")
      end
    endfunction
  endclass
endpackage
