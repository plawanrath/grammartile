# Makefile for the cocotb regression.
# See https://docs.cocotb.org/en/stable/quickstart.html for more info.

SIM ?= icarus
FST ?= -fst                      # FST waveform format (smaller than VCD)
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src

PROJECT_SOURCES = \
    tt_um_grammartile.v \
    spi_slave.v \
    char_class.v \
    nfa_engine.v \
    pda_stack.v

ifneq ($(GATES),yes)

# RTL simulation
SIM_BUILD       = sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate-level simulation (driven by the TT GDS action)
SIM_BUILD       = sim_build/gl
COMPILE_ARGS   += -DGL_TEST
COMPILE_ARGS   += -DFUNCTIONAL
COMPILE_ARGS   += -DUSE_POWER_PINS
COMPILE_ARGS   += -DSIM
COMPILE_ARGS   += -DUNIT_DELAY=\#1
VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v
VERILOG_SOURCES += $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v

# Copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Allow sharing config between design and testbench via `include`
COMPILE_ARGS    += -I$(SRC_DIR)

# Testbench wrapper
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL         = tb

# List of test modules (no .py suffix), comma-separated
COCOTB_TEST_MODULES = test

include $(shell cocotb-config --makefiles)/Makefile.sim
