# Mixed-Precision Neural Weight Cache

## How it works

This project implements a mixed-precision neural weight cache using the GF180MCU Tiny Tapeout platform. The physically implemented design contains four direct-mapped cache lines, each storing 32 bits of packed neural weights, with six-bit tags, per-line precision metadata, and valid bits.

The cache supports signed INT2, INT4, and INT8 weights. A 32-bit line stores 16 INT2 weights, 8 INT4 weights, or 4 INT8 weights. This provides up to four times the effective weight capacity of uniform INT8 storage using the same data-bit capacity.

The controller uses five states: IDLE, REFILL, EXEC, TURN, and OUTPUT. Host commands are transferred using the official 8-bit Tiny Tapeout interface.

The command opcode occupies `ui_in[7:5]`:

| Opcode | Command |
|---|---|
| 000 | NOP |
| 001 | CONFIG |
| 010 | LOAD |
| 011 | EXEC |
| 100 | READ |
| 101 | CLEAR |
| 110 | DIAG |

The remaining command fields are precision mode (`ui_in[4:3]`), valid (`ui_in[2]`), last (`ui_in[1]`), and start (`ui_in[0]`). Input payload bytes use `uio_in`.

The `uo_out` status bits are:

| Bit | Meaning |
|---|---|
| 7 | Reserved |
| 6 | Data valid |
| 5 | Cache miss |
| 4 | Cache hit |
| 3 | Error |
| 2 | Done |
| 1 | Busy |
| 0 | Ready |

Output data is driven on `uio_out` during the OUTPUT state, when `uio_oe` is `0xFF`.

## How to test

Use the Cocotb testbench in the `test` directory. The verification covers cache hits and misses, conflicting tags, INT2/INT4/INT8 weight loading and extraction, reset and cache miss, cache clear, and command sequencing.

The evaluation includes a 16-configuration synthesis sweep varying cache-line count, line width, tag width, and associativity.

Directed performance tests measured 28 hits and 3 misses (90.32% hit rate). This is a directed-test result, not a measurement on an official workload trace.

## Evaluation summary

The uniform INT8 synthesis baseline contains 1,228 generic cells and stores 16 weights. The mixed-precision comparison contains 1,403 generic cells and supports up to 64 INT2 weights.

The physical run on the submitted RTL (GitHub Actions GDS run 47245338413, 20 ns clock target) reports 41,415 square micrometers of functional standard-cell area (A_logic: placed logic, timing buffers and clock cells, excluding tap, endcap and fill cells). The tile footprint is 55,712 square micrometers and the core is 51,967 square micrometers, giving a gross occupancy of 74.3% (A_logic / A_tile) and a core utilization of 79.7% (A_logic / A_core). Tap and endcap cells add 1,870 square micrometers and fill cells add 8,682 square micrometers. The design is not padded with unused cells. Detailed routing completed with zero routing DRC errors. Magic DRC and LVS report zero errors.

Setup timing is met at the typical corners (worst setup slack +6.05 ns at max_tt and +6.43 ns at nom_tt), which are the corners checked by the Tiny Tapeout flow setup-violation gate. At the slow corner (ss, 125 C, 3.0 V) worst setup slack is -3.26 ns with 309 violating endpoints, so setup timing is not closed at all corners. Worst hold slack is +0.46 ns with zero hold violations. The worst slow-corner path starts at rst_n and passes through the high-fanout reset buffer tree, which the flow implements with slow delay cells. Relaxing the clock to 40 ns did not improve the slow-corner result (-4.00 ns).

## External hardware

No external hardware is required for RTL simulation. The design uses the standard Tiny Tapeout digital interface.
