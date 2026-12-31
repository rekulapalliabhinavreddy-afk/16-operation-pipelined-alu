# Architecture

## Pipeline timing

Each stage ends in a register. An operation sampled on edge N appears on the outputs after edge N+2, so downstream logic samples it on edge N+3.

| Edge | Stage 1 holds | Stage 2 holds | Outputs hold |
|---|---|---|---|
| N | op 0 | | |
| N+1 | op 1 | op 0 | |
| N+2 | op 2 | op 1 | op 0 |
| N+3 | op 3 | op 2 | op 1 |

- **Latency:** 3 cycles, identical for all operations.
- **Throughput:** 1 operation per cycle.
- **Hazards:** none. Operations are independent and there is no stall input.

`valid` passes through the same number of registers as the data, so alignment is structural. Data registers also advance during idle cycles; only `out_valid` says whether an output is meaningful.

## Shared adder

Stage 1 converts four operations into one form, `a + addend + cin`:

| Operation | `addend` | `cin` |
|---|---|---|
| ADD | `b` | 0 |
| SUB | `~b` | 1 |
| INC | `00` | 1 |
| DEC | `FF` | 0 |

Subtraction uses two's complement: `a - b = a + ~b + 1`. The adder's carry out is then the inverse of borrow, so SUB and DEC invert it before it reaches the `carry` flag.

Signed overflow occurs when both adder inputs share a sign and the sum does not. Checking the *converted* addend lets the same logic serve all four operations.

## Divider

Restoring division, unrolled into eight combinational steps. Each step:

1. Shifts the next dividend bit into the partial remainder.
2. Compares it with the divisor.
3. If it is at least as large, subtracts and sets that quotient bit.

With a zero divisor every comparison succeeds and nothing is subtracted, so the quotient is naturally `FF` and the remainder is `a`. RISC-V defines unsigned division by zero in the same way. `div_by_zero` flags the case.

## Design decisions

- **Decode in stage 1.** Selecting the addend and unit early keeps that logic out of the execute stage.
- **Zero flag in stage 3.** It depends on the final result, so computing it after the stage 2 register avoids extending the slowest path.
- **Fixed latency.** Division takes as long as AND. This keeps control simple at the cost of clock rate.
- **Synchronous, active-low reset.** Clears every pipeline register, so no operation survives a reset.
