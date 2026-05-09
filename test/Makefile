# Makefile to run the cocotb testbench.
# See https://docs.cocotb.org/en/stable/quickstart.html for details.

# Default simulator (Icarus Verilog is what the TT GHA uses)
SIM ?= icarus
TOPLEVEL_LANG ?= verilog

# Sources for normal RTL simulation
ifneq ($(GATES),yes)

VERILOG_SOURCES += $(PWD)/../src/tt_um_grammartile.v
VERILOG_SOURCES += $(PWD)/../src/spi_slave.v
VERILOG_SOURCES += $(PWD)/../src/char_class.v
VERILOG_SOURCES += $(PWD)/../src/nfa_engine.v
VERILOG_SOURCES += $(PWD)/../src/pda_stack.v

# Gate-level simulation: read the synthesized netlist + sky130 cells.
else

SIM_BUILD       = sim_build/gl
COMPILE_ARGS   += -DGL_TEST
COMPILE_ARGS   += -DFUNCTIONAL
COMPILE_ARGS   += -DUSE_POWER_PINS
COMPILE_ARGS   += -DSIM
COMPILE_ARGS   += -DUNIT_DELAY=\#1

VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v
VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v

# Copied in by the TT GDS action
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v
endif

# Testbench wrapper
VERILOG_SOURCES += $(PWD)/tb.v

TOPLEVEL = tb
MODULE   = test

include $(shell cocotb-config --makefiles)/Makefile.sim
