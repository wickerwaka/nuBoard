`timescale 1ns/1ps

// V35 front end definitions: bus-cycle kinds and widths, the EU request types, the structure
// constants, and the signal bundles between the sequencer, queue, loader and bus unit that
// decide the front end's pace.
package v35_front_pkg;

    // ------------------------------------------------------------ bus cycle kinds and widths
    localparam logic [2:0] K_NONE = 3'd0;
    localparam logic [2:0] K_FETCH = 3'd1;
    localparam logic [2:0] K_READ = 3'd2;
    localparam logic [2:0] K_WRITE = 3'd3;
    localparam logic [2:0] K_IO_READ = 3'd4;
    localparam logic [2:0] K_IO_WRITE = 3'd5;
    localparam logic [2:0] K_REFRESH = 3'd6;
    localparam logic [1:0] BW_WORD = 2'd0;
    localparam logic [1:0] BW_LO = 2'd1;
    localparam logic [1:0] BW_HI = 2'd2;

    function automatic logic k_io(input logic [2:0] k);
        k_io = k == K_IO_READ || k == K_IO_WRITE;
    endfunction
    function automatic logic k_read(input logic [2:0] k);
        k_read = k == K_FETCH || k == K_READ || k == K_IO_READ;
    endfunction

    // ------------------------------------------------------------ the EU request port
    // req_cyc's pin-level cycle types (the bus unit decodes the SFR page from the address)
    localparam logic [1:0] RQ_MEMR = 2'd0;
    localparam logic [1:0] RQ_MEMW = 2'd1;
    localparam logic [1:0] RQ_IOR = 2'd2;
    localparam logic [1:0] RQ_IOW = 2'd3;

    // ------------------------------------------------------------ fixed structure
    localparam int QUEUE_BYTES = 6;             // prefetch queue depth
    localparam int BUS_BASE = 3;                // a bus cycle's base length: B1 B2 B3
    // WTC's field for I/O cycles (field 7); a memory cycle uses its address block's field
    localparam int WTC_IO_LSB = 14;
    // the loader's tag stored beside each queue byte (opaque to the queue)
    localparam int QTAG_W = 6;

    // ------------------------------------------------------------ the pace's ports
    // The bus unit owns the front end's pace: the sequencer presents the next word's kind, the
    // queue its count's compares, the loader the instruction stream's facts; the bus unit returns
    // one registered hold (ph_nx).
    // The next word's kind: the dispatch word, a FLUSH word, the bus-wait bits (rlx: rl == RL_X;
    // bi; bi alone is B, rlx alone S, both Y) and alt, the wait's second kind (the word's vk bit
    // on a word that reads no SR_VEC: with bi alone C, the commit word; with rlx and bi V, the
    // late request word)
    typedef struct packed {
        logic       disp, flush, rlx, bi, alt;
    } v35_wk_t;
    // The queue's count (bytes fetched and not released) against its thresholds, for one clock:
    // at most 4 / 5 (c4, c5) and, with the running fetch's bytes, at most 5 (cf), each with the
    // stream not waiting for a flush's target; below 3 / 2 (lt3, lt2); b4: a word delivered with
    // the count at most 4
    typedef struct packed {
        logic       c4, c5, cf, b4, lt3, lt2;
    } v35_lvc_t;
    // tick B: the next clock's compares before its releases, for both cases of its delivery
    // (a: a fetched word delivered, n: none); the bus unit selects by its own dlv_fetch_nx
    typedef struct packed {
        v35_lvc_t   a, n;
    } v35_lvn_t;
    // tick A: this clock's count after its releases at most 4 (c4), with the word in flight at
    // most 5 (cf); r5: at most 5 with a fetched word delivered now, not discarded and not
    // suspended (the back-to-back continuation the bus unit allows or bars); nrl: no byte
    // released now
    typedef struct packed {
        logic       c4, cf, r5, nrl;
    } v35_lvq_t;
    // The instruction stream's facts for the next clock's boundary (the loader's, tick B): the
    // opcode register's instruction short of its lead (ld) or at its lead's end (le); its opcode
    // waits for three bytes behind it (m3: a ModR/M opcode other than FE / F7); HALT released and
    // not yet run (hp); the word releases a staged HALT (hc, unread: the bus unit stops on hp)
    typedef struct packed {
        logic       ld, le, m3, hp, hc;
    } v35_sf_t;

    // ------------------------------------------------------------ the timer grid
    // G_REL: the phase of the free-running divide-by-six (`gph`, counting ce_a from reset; in
    // v35_bus and an equal copy in v35_timer) at which a timer register's byte cycle's wait ends
    // (v35_bus tm_hold). v35_timer's count edges are relative to the same phase.
    localparam logic [2:0] G_REL = 3'd3;


endpackage
