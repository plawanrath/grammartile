# GrammarTile

**A byte-level pushdown-automaton coprocessor, taped out on Tiny Tapeout.**

GrammarTile is a small open-silicon accelerator for the inner per-byte kernel
of a byte-level NFA + bounded pushdown automaton. The host streams candidate
byte sequences over SPI; the chip emits a single accept/reject bit per
sequence after walking its NFA + stack one byte per clock.

V1 ships with a JSON grammar baked into the NFA transition matrix
(see [`docs/grammar-v1.md`](docs/grammar-v1.md)).

## Repository layout

```
.
├── info.yaml                  # Tiny Tapeout project metadata
├── README.md                  # this file
├── LICENSE                    # Apache 2.0
├── docs/
│   ├── info.md                # rendered on tinytapeout.com
│   ├── architecture.md        # block diagram and pin map
│   └── grammar-v1.md          # the JSON grammar baked into V1
├── src/
│   ├── tt_um_grammartile.v    # TT-compliant top wrapper
│   ├── spi_slave.v            # SPI mode-3 slave + command decoder
│   ├── char_class.v           # 256→5-bit character-class encoder
│   ├── nfa_engine.v           # bit-parallel Glushkov NFA (64 states)
│   └── pda_stack.v            # 16-deep × 4-bit pushdown stack
├── test/
│   ├── tb.v                   # Verilog testbench wrapper for cocotb
│   ├── test.py                # cocotb tests
│   ├── Makefile               # cocotb runner
│   └── requirements.txt
└── .github/workflows/
    ├── test.yaml              # cocotb CI
    ├── docs.yaml              # rendered-doc sanity check
    └── gds.yaml               # OpenLane GDS via TT GitHub Action
```

## Quickstart

```bash
# Run the cocotb tests against an Icarus Verilog simulator
cd test
pip install -r requirements.txt
make
```

GDS is built automatically by the `gds.yaml` workflow on every push using the
TinyTapeout `tt-gds-action`.

## Scope of V1

- Grammar is **baked at synthesis time** in `nfa_engine.v` + `char_class.v`.
  Swapping grammars requires a re-tapeout.
- Recognised language is JSON syntax: objects, arrays, strings, numbers,
  and the literals `true`, `false`, `null`. See `docs/grammar-v1.md`.
- The chip implements only the per-byte automaton step; the host is
  responsible for any framing or post-processing.
- `\uXXXX` unicode escapes are accepted permissively (any 4 bytes after `\u`).

## License

Apache 2.0 — see [LICENSE](LICENSE).
