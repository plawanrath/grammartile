# Architecture

## Block diagram

```
                  ┌──────────────────────────────┐
   SCK,MOSI,CS ──▶│  SPI slave + cmd decoder     │── ~250 gates
                  │  Cmds: RESET, LOAD_STATE,    │
                  │        ADVANCE, QUERY_ACCEPT,│
                  │        CHECKPOINT, RESTORE   │
                  └──────────────┬───────────────┘
                                 │ byte_in
                                 ▼
                  ┌──────────────────────────────┐
                  │  Char-class encoder          │── ~200 gates
                  │  256 → 5-bit (29 classes)    │
                  └──────────────┬───────────────┘
                                 ▼
   ┌──────────────────────────────────────────────────┐
   │  Bit-parallel Glushkov NFA (64 states)            │
   │  ┌──────────────┐    ┌─────────────────────┐     │
   │  │ State vector │───▶│  Transition matrix  │     │
   │  │   64 FFs     │◀───│  (next = OR of      │── ~700 gates
   │  └──────────────┘    │   curr & class)     │     │
   │  ┌──────────────┐    └─────────────────────┘     │
   │  │ Shadow vec   │ (CHECKPOINT / RESTORE)         │
   │  │   64 FFs     │                                │
   │  └──────────────┘                                 │
   └──────────────────────────────┬───────────────────┘
                                  │ edge action
                                  ▼
   ┌──────────────────────────────────────────────────┐
   │  Pushdown stack                                   │
   │  16 deep × 4 bits = 64 FFs + push/pop ctrl       │── ~300 gates
   │  Plus 64-FF shadow for CHECKPOINT / RESTORE      │
   │  Top-of-stack feeds back into transition logic   │
   └──────────────────────────────┬───────────────────┘
                                  ▼
                  ┌──────────────────────────────┐
                  │  Accept = NFA-accept-bit     │── ~50 gates
                  │         & stack-empty        │
                  └──────────────┬───────────────┘
                                 ▼ MISO
```

Approx. budget: ~1,500 gates of logic + ~270 FFs of state. Comfortably 2 tiles
on Sky130. We ask for **2×2 tiles** in `info.yaml` to give OpenLane routing
headroom and to leave room for the parallel-byte fast path on `uio`.

## Pin map (24 GPIO budget)

| Pin            | Direction | Use |
|----------------|-----------|-----|
| `clk`, `rst_n` | dedicated | 50 MHz from RP2040, async reset |
| `ui_in[0]`     | in        | SPI SCK |
| `ui_in[1]`     | in        | SPI MOSI |
| `ui_in[2]`     | in        | SPI CS_N (active low) |
| `ui_in[3]`     | in        | `mode_sel` (0 = SPI, 1 = parallel byte-in fast path) |
| `ui_in[4]`     | in        | `par_strobe` (parallel byte-in latch when `mode_sel=1`) |
| `ui_in[7:5]`   | in        | reserved (QSPI mode, V2) |
| `uo_out[0]`    | out       | SPI MISO |
| `uo_out[1]`    | out       | `accept` (combinational, low-latency) |
| `uo_out[2]`    | out       | `ready` |
| `uo_out[3]`    | out       | `error` |
| `uo_out[7:4]`  | out       | NFA state[3:0] (silicon bring-up debug) |
| `uio[7:0]`     | in (V1)   | parallel byte-in fast path; reserved for QSPI in V2 |

## Internal state

| Block         | State width                                      | Reset behaviour          |
|---------------|--------------------------------------------------|---------------------------|
| NFA active    | 64 FFs (one-hot)                                 | initial state = `64'b1` (S0_BETWEEN) |
| NFA shadow    | 64 FFs                                           | `64'b1`                   |
| Stack active  | 16 × 4 = 64 FFs + 5-bit pointer                  | empty (sp=0)              |
| Stack shadow  | 16 × 4 = 64 FFs + 5-bit pointer                  | empty (sp=0)              |
| SPI shift reg (in/out) | 2 × 8 bits                              | zero                      |
| SPI ctrl FSM  | 2 bits + 5-bit payload index                     | IDLE                      |
| Reset sync    | 2 FFs                                            | 0 (reset asserted)        |
| Error latch   | 1 FF                                             | 0                         |

## SPI command encoding

The SPI slave is mode-3 (CPOL=1, CPHA=1). Each transaction begins on the
falling edge of `CS_N` and ends on the rising edge. Multi-byte payloads are
streamed MSB-first.

| Opcode | Name           | Total bytes | Master sends           | Slave drives MISO          |
|--------|----------------|-------------|------------------------|----------------------------|
| `0x00` | `RESET`        | 1           | opcode                 | `0`                        |
| `0x01` | `LOAD_STATE`   | 18          | opcode + 17 payload    | `0`                        |
| `0x02` | `ADVANCE`      | 2           | opcode + 1 input byte  | `0`                        |
| `0x03` | `QUERY_ACCEPT` | 2           | opcode + 1 dummy       | `status_byte` during byte 1 |
| `0x04` | `CHECKPOINT`   | 1           | opcode                 | `0`                        |
| `0x05` | `RESTORE`      | 1           | opcode                 | `0`                        |

`status_byte = {6'b0, error, accept}`.

`LOAD_STATE` payload format (17 bytes, big-endian, MSB-first):

```
byte 0..7   : NFA state vector (64 bits)        -- byte 0 = NFA[63:56]
byte 8      : {3'b0, sp[4:0]}                   -- stack pointer 0..16
byte 9..16  : stack[63:0]                       -- 16 entries × 4 bits each;
                                                   entry 15 in MSBs of byte 9,
                                                   entry 0  in LSBs of byte 16.
```

## Per-candidate workflow (CHECKPOINT / RESTORE)

The intended host loop for testing many candidate byte sequences against a
single saved starting state:

```
1. RESET (or LOAD_STATE for resume)
2. For each evaluation round:
   a. ADVANCE through any newly-accepted prefix bytes
   b. CHECKPOINT          -- saves the prefix-end state
   c. For each candidate sequence:
        ADVANCE × N         -- stream candidate bytes
        QUERY_ACCEPT        -- read accept/reject
        RESTORE             -- back to prefix-end state
   d. (after the host picks the chosen sequence, ADVANCE its bytes
       through the active state so the prefix grows naturally)
```

`RESTORE` also clears the `error` latch, so a candidate that fails (e.g.
unbalanced bracket) doesn't poison the next candidate's evaluation.

## Reset behaviour

`rst_n` is async; sampled into a 2-FF synchronizer in `tt_um_grammartile.v`
and gated through every block. After deassert: NFA = S0, stack empty, SPI
state machine = IDLE, error = 0, both shadow registers initialised to S0 +
empty.

## Clocking

All sequential elements run on the `clk` input. SPI is over-sampled
(synchronizer + edge detector on SCK and CS_N), so SCK can be up to ~`clk/4`
without violating setup. With `clk = 50 MHz` that gives ~12.5 MHz SPI, which
is comfortably above what an RP2040 PIO SPI master can sustain.

## Why we picked these numbers

- **64-state one-hot NFA register**. Matches the design-target spec; gives
  headroom for the literal states (10 of them) plus the 17 structural states
  used for objects/arrays/strings/numbers, with ~36 bits left over for V2
  features such as `\uXXXX` precise hex validation.
- **16-deep × 4-bit stack**. Real-world JSON nesting depth is <10.
- **5-bit / 29-class character encoder**. Each literal letter
  (`t r u e f a l s n b`) gets its own class so `true`/`false`/`null` are
  recognised case-strict on chip; uppercase `E` is split from lowercase `e`
  so number exponents accept both but literal terminators only accept
  lowercase.
- **CHECKPOINT/RESTORE shadow registers** (64 + 64 + 5 FFs). Lets the host
  test many candidate tokens against a single saved prefix state with one
  SPI byte per restore instead of replaying a 17-byte `LOAD_STATE`.

## Known V1 limitations

- **Single grammar baked at synthesis.** The transition matrix is hard-coded
  in `nfa_engine.v`; swapping grammars requires a re-tapeout. V2 with
  writable transition RAM is +2–4 tiles.
- **`\uXXXX` is permissive.** V1 accepts any byte after `\\` (including any
  4 bytes after `\\u`) and returns to string content. A host that needs
  strict hex validation can post-check the 4 bytes itself.
- **Single-depth checkpoint.** Only one shadow slot per register file. If
  the host wants nested checkpoints it must `LOAD_STATE` between candidates.
