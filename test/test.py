# SPDX-License-Identifier: Apache-2.0
"""
Cocotb tests for tt_um_grammartile.

Two interface modes are exercised:
  - parallel byte-in fast path (mode_sel=1, par_strobe pulse, byte on uio_in),
    used for the bulk of the functional tests.
  - SPI mode-3 slave (mode_sel=0), used for SPI command-set coverage,
    including LOAD_STATE / CHECKPOINT / RESTORE which are SPI-only.

The grammar baked into V1 is JSON: objects, arrays, strings, numbers, and
the literals true/false/null (case-strict — "True" is rejected).
"""

from __future__ import annotations

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles


# ─── ui_in pin layout ─────────────────────────────────────────────
def _pack_ui(sck=1, mosi=0, cs_n=1, mode_sel=0, par_strobe=0):
    return (
        (sck & 1)
        | ((mosi & 1) << 1)
        | ((cs_n & 1) << 2)
        | ((mode_sel & 1) << 3)
        | ((par_strobe & 1) << 4)
    )


# ─── uo_out pin layout ────────────────────────────────────────────
def _accept(dut):
    return (int(dut.uo_out.value) >> 1) & 1


def _error(dut):
    return (int(dut.uo_out.value) >> 3) & 1


def _miso(dut):
    return int(dut.uo_out.value) & 1


# ─── Drive helpers ────────────────────────────────────────────────
async def reset(dut):
    """Reset the DUT and idle in SPI mode with all inputs benign."""
    dut.ena.value = 1
    dut.ui_in.value = _pack_ui()
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 8)
    dut.rst_n.value = 1
    # 2-FF reset synchronizer takes 2 cycles to deassert internally.
    await ClockCycles(dut.clk, 8)


async def par_advance(dut, byte_val: int):
    """One byte through the parallel fast path: stable byte, then strobe rise."""
    dut.uio_in.value = byte_val & 0xFF
    dut.ui_in.value = _pack_ui(mode_sel=1, par_strobe=0)
    await ClockCycles(dut.clk, 1)
    dut.ui_in.value = _pack_ui(mode_sel=1, par_strobe=1)
    await ClockCycles(dut.clk, 1)
    dut.ui_in.value = _pack_ui(mode_sel=1, par_strobe=0)
    await ClockCycles(dut.clk, 2)


async def feed(dut, s: str):
    for b in s.encode("utf-8"):
        await par_advance(dut, b)


# ─── Functional tests via parallel byte-in ────────────────────────
@cocotb.test()
async def test_empty_object(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "{")
    assert _accept(dut) == 0
    assert _error(dut) == 0
    await feed(dut, "}")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_empty_array(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "[]")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_simple_object(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, '{"a":1}')
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_nested_array(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "[1,[2,[3]]]")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_object_with_string_value(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, '{"key":"value"}')
    assert _accept(dut) == 1


@cocotb.test()
async def test_string_with_escape(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, r'"a\"b"')
    assert _accept(dut) == 1


@cocotb.test()
async def test_number_with_exp(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "-1.5e+10")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_number_uppercase_exp(dut):
    """Number exponent accepts BOTH lowercase 'e' and uppercase 'E'."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "1.5E10")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_zero_alone(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "0")
    assert _accept(dut) == 1


@cocotb.test()
async def test_literal_true(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "true")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_literal_false(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "false")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_literal_null(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "null")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_literal_case_strict(dut):
    """`truE` (uppercase final E) is invalid JSON; chip must reject."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "truE")
    assert _error(dut) == 1
    assert _accept(dut) == 0


@cocotb.test()
async def test_literal_partial_rejected(dut):
    """Partial literal `tr` should not yet accept; following 'x' rejects."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "tr")
    assert _accept(dut) == 0
    await feed(dut, "x")
    assert _error(dut) == 1


@cocotb.test()
async def test_object_with_literals(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, '{"a":true,"b":false,"c":null}')
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_array_with_literals(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "[true,false,null]")
    assert _accept(dut) == 1
    assert _error(dut) == 0


@cocotb.test()
async def test_invalid_mismatched_bracket(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "{")
    await feed(dut, "]")
    assert _error(dut) == 1
    assert _accept(dut) == 0


@cocotb.test()
async def test_invalid_top_level_comma(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "1")
    assert _accept(dut) == 1
    await feed(dut, ",")
    assert _error(dut) == 1


@cocotb.test()
async def test_reset_clears_error(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "{]")
    assert _error(dut) == 1

    await reset(dut)
    assert _error(dut) == 0
    await feed(dut, "[]")
    assert _accept(dut) == 1


@cocotb.test()
async def test_whitespace_tolerated(dut):
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, '  { "a" : true ,  "b" :   [ null , 3 ] }  ')
    assert _accept(dut) == 1


@cocotb.test()
async def test_deeply_nested(dut):
    """Stack of depth 8 — comfortably inside the 16-deep cap."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await feed(dut, "[[[[[[[[1]]]]]]]]")
    assert _accept(dut) == 1
    assert _error(dut) == 0


# ─── SPI bit-bang helper ──────────────────────────────────────────
async def _spi_xfer(dut, sck_period_cycles: int, mosi_bytes: bytes, n_reply_bytes: int = 0) -> bytes:
    """
    Bit-bang SPI mode-3 (CPOL=1, CPHA=1) through ui_in[0:2] / uo_out[0].

    sck_period_cycles is one full SPI clock period in *core clock cycles*.
    """
    half = max(2, sck_period_cycles // 2)
    total = list(mosi_bytes) + [0x00] * n_reply_bytes
    reply = []

    dut.ui_in.value = _pack_ui(sck=1, mosi=0, cs_n=1)
    await ClockCycles(dut.clk, half)
    dut.ui_in.value = _pack_ui(sck=1, mosi=0, cs_n=0)
    await ClockCycles(dut.clk, half)

    for byte_val in total:
        rx = 0
        for bit in range(7, -1, -1):
            mosi_bit = (byte_val >> bit) & 1
            dut.ui_in.value = _pack_ui(sck=0, mosi=mosi_bit, cs_n=0)
            await ClockCycles(dut.clk, half)
            rx = (rx << 1) | _miso(dut)
            dut.ui_in.value = _pack_ui(sck=1, mosi=mosi_bit, cs_n=0)
            await ClockCycles(dut.clk, half)
        reply.append(rx)

    dut.ui_in.value = _pack_ui(sck=1, mosi=0, cs_n=1)
    await ClockCycles(dut.clk, half + 4)
    return bytes(reply)


# Opcode constants
OP_RESET      = 0x00
OP_LOAD       = 0x01
OP_ADV        = 0x02
OP_QUERY      = 0x03
OP_CHECKPOINT = 0x04
OP_RESTORE    = 0x05

SCK_PERIOD = 16  # core-clock cycles per SPI clock period


async def spi_reset(dut):
    await _spi_xfer(dut, SCK_PERIOD, bytes([OP_RESET]))


async def spi_advance(dut, byte_val: int):
    await _spi_xfer(dut, SCK_PERIOD, bytes([OP_ADV, byte_val & 0xFF]))


async def spi_checkpoint(dut):
    await _spi_xfer(dut, SCK_PERIOD, bytes([OP_CHECKPOINT]))


async def spi_restore(dut):
    await _spi_xfer(dut, SCK_PERIOD, bytes([OP_RESTORE]))


async def spi_query(dut) -> int:
    reply = await _spi_xfer(dut, SCK_PERIOD, bytes([OP_QUERY, 0x00]))
    return reply[1]


async def spi_load_state(dut, nfa: int, sp: int, stack: int):
    """LOAD_STATE: 17-byte payload."""
    payload = []
    for shift in range(56, -8, -8):
        payload.append((nfa >> shift) & 0xFF)
    payload.append(sp & 0x1F)
    for shift in range(56, -8, -8):
        payload.append((stack >> shift) & 0xFF)
    assert len(payload) == 17
    await _spi_xfer(dut, SCK_PERIOD, bytes([OP_LOAD] + payload))


async def spi_feed(dut, s: str):
    for b in s.encode("utf-8"):
        await spi_advance(dut, b)


# ─── SPI tests ────────────────────────────────────────────────────
@cocotb.test()
async def test_spi_smoke(dut):
    """RESET → ADVANCE bytes → QUERY_ACCEPT round trip over SPI."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await spi_reset(dut)
    await spi_feed(dut, "{}")
    status = await spi_query(dut)
    assert (status & 0x01) == 1, f"accept bit should be 1, got 0x{status:02x}"
    assert (status & 0x02) == 0, f"error bit should be 0, got 0x{status:02x}"
    assert _accept(dut) == 1


@cocotb.test()
async def test_spi_literal_via_spi(dut):
    """Drive `null` over SPI and confirm accept."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await spi_reset(dut)
    await spi_feed(dut, "null")
    status = await spi_query(dut)
    assert (status & 0x01) == 1


@cocotb.test()
async def test_spi_checkpoint_restore(dut):
    """
    Per-candidate workflow: load prefix state, CHECKPOINT, run candidate A,
    accept, RESTORE, run candidate B, accept.
    """
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await spi_reset(dut)

    # Set up state to "{\"a\":" -- chip is ready to accept any value next
    await spi_feed(dut, '{"a":')
    assert _accept(dut) == 0  # mid-parse, no value yet
    assert _error(dut) == 0

    # CHECKPOINT the prefix-end state
    await spi_checkpoint(dut)

    # Candidate A: 1}
    await spi_feed(dut, "1}")
    status_a = await spi_query(dut)
    assert (status_a & 0x01) == 1, f"candidate A should accept, status=0x{status_a:02x}"
    assert (status_a & 0x02) == 0

    # RESTORE to the checkpointed prefix-end state
    await spi_restore(dut)

    # Candidate B: "hi"}
    await spi_feed(dut, '"hi"}')
    status_b = await spi_query(dut)
    assert (status_b & 0x01) == 1, f"candidate B should accept, status=0x{status_b:02x}"
    assert (status_b & 0x02) == 0

    # And once more: candidate C: true}
    await spi_restore(dut)
    await spi_feed(dut, "true}")
    status_c = await spi_query(dut)
    assert (status_c & 0x01) == 1, f"candidate C should accept, status=0x{status_c:02x}"


@cocotb.test()
async def test_spi_restore_clears_invalid(dut):
    """A failed candidate latches error; RESTORE returns to a clean state."""
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await spi_reset(dut)

    await spi_feed(dut, '{"a":')
    await spi_checkpoint(dut)

    # Candidate that rejects: ']' (RBRACK in object context)
    await spi_feed(dut, "]")
    assert _error(dut) == 1

    # RESTORE should clear error and put us back at the checkpoint
    await spi_restore(dut)
    assert _error(dut) == 0

    # Now a valid candidate should still accept
    await spi_feed(dut, "1}")
    status = await spi_query(dut)
    assert (status & 0x01) == 1
    assert (status & 0x02) == 0


@cocotb.test()
async def test_spi_load_state(dut):
    """
    LOAD_STATE writes the NFA register, sp, and stack directly.
    We load `state = S63 (accept), stack empty` and confirm accept goes high.
    """
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await reset(dut)
    await spi_reset(dut)

    # state[63] = 1 means S63_ACCEPT active. With sp=0 / stack=0, accept is high.
    await spi_load_state(dut, nfa=(1 << 63), sp=0, stack=0)
    await ClockCycles(dut.clk, 4)
    assert _accept(dut) == 1, f"after LOAD_STATE(S63, sp=0), accept should be 1; uo_out=0x{int(dut.uo_out.value):02x}"
    assert _error(dut) == 0
