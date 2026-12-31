# 16-Operation Pipelined ALU

An 8-bit ALU with 16 operations, status flags and a three-stage pipeline that accepts a new operation every clock cycle. Synthesizable Verilog-2005 RTL with a self-checking SystemVerilog testbench.

**Keywords:** ALU, pipelining, datapath, resource sharing, restoring division, status flags, scoreboard, SystemVerilog Assertions, Verilog, FPGA

## Problem statement

An ALU that decodes, executes and drives outputs in one cycle has a long critical path. Pipelining shortens it, but only works if operands, control and valid signals stay aligned through every stage, and if special cases such as division by zero are well defined.

## Objectives

- Support 16 arithmetic, logic and shift operations
- Sustain one operation per cycle with a fixed three-cycle latency
- Keep `valid`, results and flags aligned, including across idle cycles and reset
- Share one adder across four operations
- Verify every operation against a reference model

## Architecture

```mermaid
flowchart LR
    IN[a, b, opcode<br/>in_valid] --> D[Decode]
    D --> R1[/Stage 1<br/>registers/]
    R1 --> ADD[Shared adder]
    R1 --> MUL[Multiplier]
    R1 --> DIV[Divider]
    R1 --> LOG[Logic unit]
    R1 --> SH[Shifter]
    ADD --> MX{Result mux}
    MUL --> MX
    DIV --> MX
    LOG --> MX
    SH --> MX
    MX --> R2[/Stage 2<br/>registers/]
    R2 --> Z[Zero detect]
    Z --> R3[/Stage 3<br/>output registers/]
    R3 --> OUT[result, flags<br/>out_valid]
```

| Stage | Work |
|---|---|
| 1 | Register operands, decode the opcode |
| 2 | Execute the operation, compute carry, overflow, negative and divide-by-zero |
| 3 | Compute the zero flag, register all outputs |

See [docs/architecture.md](docs/architecture.md) for timing and design decisions.

### Operations

| Opcode | Operation | Result |
|---|---|---|
| `0` | ADD | `a + b` |
| `1` | SUB | `a - b` |
| `2` | MUL | `a * b`, unsigned, 16 bits |
| `3` | DIV | `{remainder, quotient}`, unsigned |
| `4` | AND | `a & b` |
| `5` | OR | `a \| b` |
| `6` | XOR | `a ^ b` |
| `7` | NOT | `~a` |
| `8` | NAND | `~(a & b)` |
| `9` | NOR | `~(a \| b)` |
| `A` | XNOR | `~(a ^ b)` |
| `B` | SLL | `a << b[2:0]` |
| `C` | SRL | `a >> b[2:0]` |
| `D` | SRA | `a >>> b[2:0]`, sign-extending |
| `E` | INC | `a + 1` |
| `F` | DEC | `a - 1` |

`result` is 16 bits. Except for MUL and DIV, the upper byte is zero.

### Flags

| Flag | Meaning |
|---|---|
| `zero` | `result[7:0]` is zero; for MUL, the whole product is zero |
| `negative` | `result[7]`; 0 for the unsigned MUL and DIV |
| `carry` | Carry out for ADD and INC, borrow for SUB and DEC |
| `overflow` | Signed overflow for ADD, SUB, INC and DEC |
| `div_by_zero` | DIV with `b = 0`; quotient is `FF` and remainder is `a` |

## RTL modules

| File | Role |
|---|---|
| `rtl/pipelined_alu.v` | Complete ALU: decode, execute, output stages |

```text
rtl/      synthesizable Verilog
tb/       self-checking SystemVerilog testbench
sim/      ModelSim / QuestaSim script
scripts/  Vivado synthesis script and clock constraint
docs/     architecture notes
```

## Simulation

Run from the repository root unless noted. Add `+DUMP` to the simulator command for a VCD.

**ModelSim / QuestaSim**

```sh
cd sim
vsim -c -do "do run.do; quit -f"
```

**Vivado simulator (xsim)**

```sh
xvlog rtl/pipelined_alu.v
xvlog -sv tb/tb_pipelined_alu.sv
xelab tb_pipelined_alu -s sim
xsim sim -R
```

**Icarus Verilog 12**

```sh
iverilog -g2012 -o sim.vvp rtl/*.v tb/tb_pipelined_alu.sv
vvp sim.vvp
```

**Verilator 5** (also runs the SVA assertions)

```sh
verilator --binary --timing --assert -Wno-fatal rtl/*.v tb/tb_pipelined_alu.sv --top-module tb_pipelined_alu
./obj_dir/Vtb_pipelined_alu
```

**Exhaustive mode**: append `+EXHAUSTIVE` to test every opcode and operand combination (2^20 vectors), for example `vvp sim.vvp +EXHAUSTIVE`.

Concurrent assertions are skipped under Icarus, which does not support them. The scoreboard still checks results, flags and latency there.

A successful run ends with `TEST PASSED`; any mismatch prints `ERROR` lines and `TEST FAILED`.

## Verification scenarios

| Scenario | What it checks |
|---|---|
| Known answers | At least one hand-computed result per operation |
| Corner cross | All 16 operations with every pair of 10 corner values, back to back |
| Random with bubbles | 5000 random operations with random idle cycles |
| Reset in flight | One, two or three operations in the pipeline are flushed |
| Exhaustive (optional) | All 2^20 opcode and operand combinations |

The scoreboard compares the result, all five flags and the exact latency of every operation. Assertions check valid alignment, reset behaviour, the divide-by-zero result and absence of unknowns.

## Results status

| Item | Status |
|---|---|
| Simulation, Icarus Verilog 12.0 | Passes, including exhaustive mode |
| Simulation with SVA, Verilator 5.020 | Passes, including exhaustive mode |
| Lint, `verilator -Wall` | Clean |
| Synthesizability, Yosys 0.33 `synth_xilinx` | Elaborates and maps; no latches |
| ModelSim / QuestaSim / xsim | Commands provided, not yet run |
| Vivado utilisation, timing, power | **Not reported.** Run `scripts/synth.tcl` to generate them |
| Hardware validation | Not performed |

This repository is a self-contained implementation. It includes no figures from earlier versions of the project. Any previously reported numbers added later should be labelled with their tool, version, part and date, and kept separate from results reproduced with this code.

## FPGA implementation

`scripts/synth.tcl` runs out-of-context synthesis, placement and routing of `pipelined_alu`:

```sh
vivado -mode batch -source scripts/synth.tcl
```

Reports are written to `vivado_out/`. The default part is an Artix-7 `xc7a35tcpg236-1`; pass another with `-tclargs <part>`. `scripts/clock.xdc` sets a 100 MHz *target*.

The combinational divider in stage 2 chains eight compare-and-subtract steps, so it is the expected critical path. If timing fails, pipeline the divider first.

## Limitations and future improvements

- Pipeline the divider, or move it to a multi-cycle unit with a ready signal, to raise the clock rate.
- Add a `ready` input so that downstream logic can stall the pipeline.
- Parameterize the operand width.
- Add signed multiply and divide.
- Gate unused execution units to reduce switching power.
- Collect functional coverage with a covergroup.

## License

MIT. See [LICENSE](LICENSE).
