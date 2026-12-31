# Makefile — custom ISA CPU emulator & assembler

CC      := cc
CFLAGS  := -std=c11 -Wall -Wextra -Werror -Iinclude -g
BUILD   := build

CORE_SRC := src/memory.c src/cpu.c src/isa.c src/device.c
ASM_SRC  := src/lexer.c src/parser.c src/encoder.c src/isa.c
CC_SRC   := src/clexer.c src/cparser.c src/cgen.c
RTL_SRC  := rtl/alu.v rtl/mac4.v rtl/regfile.v rtl/pred_table.v rtl/cache_tags.v rtl/cpu_single.v rtl/cpu_pipe.v
CORE_OBJ := $(patsubst src/%.c,$(BUILD)/core/%.o,$(CORE_SRC))
# cpu_pipe's PREDICTOR values for pipe's --predictor names
PREDICTORS       := static 1bit 2bit gshare tournament tournament3
PRED_static      := 1
PRED_1bit        := 2
PRED_2bit        := 3
PRED_gshare      := 4
PRED_tournament  := 5
PRED_tournament3 := 6
PRED_VVP   := $(PREDICTORS:%=$(BUILD)/cpu_pipe_%.vvp)
PRED_FWD   := $(PREDICTORS:%=$(BUILD)/cosim_pipe_%)
PRED_NOFWD := $(PREDICTORS:%=$(BUILD)/cosim_pipe_%_nofwd)
PRED_HIST2 := $(BUILD)/cosim_pipe_gshare_ghist2 $(BUILD)/cosim_pipe_tournament_ghist2 \
              $(BUILD)/cosim_pipe_tournament3_ghist2
RTL_VVP  := $(BUILD)/cpu_single.vvp $(BUILD)/cpu_pipe.vvp $(BUILD)/cpu_pipe_nofwd.vvp $(PRED_VVP) \
            $(BUILD)/cpu_pipe_cache.vvp
# Pipelines with caches, as tests/rtl_cosim.sh gives them to pipe: predictor,
# forwarding, --l1i and --l1d SIZE:ASSOC:BLOCK, --repl, --miss-penalty.
CACHE_COSIM := $(BUILD)/cosim_cache1 $(BUILD)/cosim_cache2 $(BUILD)/cosim_cache3 $(BUILD)/cosim_cache4
cache1   := -GICACHE_SIZE=1024 -GICACHE_ASSOC=4 -GICACHE_BLOCK=32 \
            -GDCACHE_SIZE=1024 -GDCACHE_ASSOC=4 -GDCACHE_BLOCK=32 -GMISS_PENALTY=10
cache2   := -GPREDICTOR=3 -GFORWARD=0 -GICACHE_SIZE=256 -GICACHE_ASSOC=2 -GICACHE_BLOCK=16 \
            -GDCACHE_SIZE=128 -GDCACHE_ASSOC=2 -GDCACHE_BLOCK=8 -GCACHE_FIFO=1 -GMISS_PENALTY=2
cache3   := -GPREDICTOR=6 -GICACHE_SIZE=128 -GICACHE_ASSOC=4 -GICACHE_BLOCK=8 \
            -GDCACHE_SIZE=256 -GDCACHE_ASSOC=8 -GDCACHE_BLOCK=16 -GMISS_PENALTY=3
cache4   := -GPREDICTOR=4 -GICACHE_SIZE=64 -GICACHE_ASSOC=1 -GICACHE_BLOCK=8 \
            -GDCACHE_SIZE=64 -GDCACHE_ASSOC=4 -GDCACHE_BLOCK=16 -GCACHE_FIFO=1 -GMISS_PENALTY=5
COSIM    := $(BUILD)/cosim $(BUILD)/cosim_pipe $(BUILD)/cosim_pipe_nofwd $(PRED_FWD) $(PRED_NOFWD) \
            $(PRED_HIST2) $(CACHE_COSIM)
SOC_SRC  := rtl/uart_tx.v rtl/uart_rx.v rtl/soc.v
FPGA_SRC := rtl/alu.v rtl/mac4.v rtl/regfile.v rtl/pred_table.v rtl/cache_tags.v rtl/cpu_pipe.v $(SOC_SRC)

# Boards for fpga and board-test. BTN_IDLE is the level of the released button.
BOARD ?= tangnano20k
DEVICE_tangnano20k := GW2AR-LV18QN88C8/I7
FAMILY_tangnano20k := GW2A-18C
FREQ_tangnano20k   := 6.75
CLKS_tangnano20k   := 59
BTN_tangnano20k    := 0
DEVICE_tangnano9k  := GW1NR-LV9QN88PC6/I5
FAMILY_tangnano9k  := GW1N-9C
FREQ_tangnano9k    := 3.375
CLKS_tangnano9k    := 29
BTN_tangnano9k     := 1

.PHONY: all test rtl-test rtl-lint rtl-cosim soc-test board-test fpga clean

all: $(BUILD)/emu $(BUILD)/asm $(BUILD)/disasm $(BUILD)/pipe $(BUILD)/dbg $(BUILD)/mcc \
     $(BUILD)/bin2hex

$(BUILD)/emu: src/main_emu.c $(CORE_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/dbg: src/main_dbg.c $(CORE_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/mcc: src/main_cc.c $(CC_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/asm: src/main_asm.c $(ASM_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/disasm: src/disasm.c src/isa.c | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/pipe: src/main_pipe.c src/pipe_sim.c src/bpred.c src/cache.c $(CORE_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/bin2hex: src/bin2hex.c src/memory.c | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD):
	mkdir -p $(BUILD)

test: $(BUILD)/test_cpu_core $(BUILD)/test_assembler $(BUILD)/test_integration \
      $(BUILD)/test_pipe $(BUILD)/test_compiler \
      $(BUILD)/emu $(BUILD)/asm $(BUILD)/disasm $(BUILD)/dbg $(BUILD)/mcc
	./$(BUILD)/test_cpu_core
	./$(BUILD)/test_assembler
	./$(BUILD)/test_integration
	./$(BUILD)/test_pipe
	./$(BUILD)/test_compiler
	sh tests/roundtrip.sh
	sh tests/dbg_test.sh
	sh tests/cc_test.sh
	sh tests/cc_difftest.sh

# Verilog cores: need Icarus Verilog (rtl-test), Verilator (rtl-lint, rtl-cosim)
# and Python 3 (rtl-cosim) on PATH.
IVERILOG := iverilog -g2005 -Wall -Irtl

$(BUILD)/cpu_single.vvp: sim/tb.v $(RTL_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s tb -o $@ sim/tb.v $(RTL_SRC)

$(BUILD)/cpu_pipe.vvp: sim/tb.v $(RTL_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s tb -DPIPE -o $@ sim/tb.v $(RTL_SRC)

$(BUILD)/cpu_pipe_nofwd.vvp: sim/tb.v $(RTL_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s tb -DPIPE -Ptb.FORWARD=0 -o $@ sim/tb.v $(RTL_SRC)

$(PRED_VVP): $(BUILD)/cpu_pipe_%.vvp: sim/tb.v $(RTL_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s tb -DPIPE -Ptb.PREDICTOR=$(PRED_$*) -o $@ sim/tb.v $(RTL_SRC)

$(BUILD)/cpu_pipe_cache.vvp: sim/tb.v $(RTL_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s tb -DPIPE $(patsubst -G%,-Ptb.%,$(cache3)) -o $@ sim/tb.v $(RTL_SRC)

$(BUILD)/soc.vvp: sim/soc_tb.v $(RTL_SRC) $(SOC_SRC) rtl/isa.vh | $(BUILD)
	$(IVERILOG) -s soc_tb -o $@ sim/soc_tb.v $(RTL_SRC) $(SOC_SRC)

rtl-test: $(RTL_VVP) $(BUILD)/bin2hex $(BUILD)/emu $(BUILD)/asm $(BUILD)/mcc
	sh tests/rtl_test.sh

soc-test: $(BUILD)/soc.vvp $(BUILD)/bin2hex $(BUILD)/emu $(BUILD)/asm $(BUILD)/mcc
	sh tests/soc_test.sh

# A board's top level behind a pseudo-terminal, standing in for the board for
# tools/load.py.
$(BUILD)/soc_pty_%: sim/soc_pty.cpp sim/rPLL.v fpga/%.v $(FPGA_SRC) rtl/isa.vh | $(BUILD)
	verilator --cc --exe --build -j 0 -Irtl --prefix Vboard --top-module $* -Mdir $@.dir \
	    -CFLAGS -std=c++17 -CFLAGS -DCLKS_PER_BIT=$(CLKS_$*) -CFLAGS -DBTN_IDLE=$(BTN_$*) \
	    -o $(CURDIR)/$@ sim/soc_pty.cpp sim/rPLL.v fpga/$*.v $(FPGA_SRC)

board-test: $(BUILD)/soc_pty_$(BOARD) $(BUILD)/emu $(BUILD)/asm $(BUILD)/mcc
	SOC_PTY=$(BUILD)/soc_pty_$(BOARD) sh tests/board_test.sh

rtl-lint:
	verilator --lint-only -Wall -Irtl --top-module cpu_single $(RTL_SRC)
	verilator --lint-only -Wall -Irtl --top-module cpu_pipe $(RTL_SRC)
	verilator --lint-only -Wall -Irtl --top-module cpu_pipe -GFORWARD=0 $(RTL_SRC)
	for p in 1 2 3 4 5 6; do \
	    verilator --lint-only -Wall -Irtl --top-module cpu_pipe -GPREDICTOR=$$p $(RTL_SRC) || exit 1; \
	done
	verilator --lint-only -Wall -Irtl --top-module cpu_pipe -GPREDICTOR=5 -GGHIST_BITS=2 $(RTL_SRC)
	for c in "$(cache1)" "$(cache2)" "$(cache3)" "$(cache4)"; do \
	    verilator --lint-only -Wall -Irtl --top-module cpu_pipe $$c $(RTL_SRC) || exit 1; \
	done
	verilator --lint-only -Wall -Irtl --top-module soc $(RTL_SRC) $(SOC_SRC)
	verilator --lint-only -Wall -Irtl --top-module soc -GRAM_HOLE=1 -GPREDICTOR=1 -GIN_BITS=8 \
	    $(RTL_SRC) $(SOC_SRC)

# The bitstream for $(BOARD), build/$(BOARD).fs: needs Yosys,
# nextpnr-himbaechel and gowin_pack on PATH.
$(BUILD)/$(BOARD).json: fpga/$(BOARD).v $(FPGA_SRC) rtl/isa.vh | $(BUILD)
	yosys -q -l $(BUILD)/$(BOARD)-synth.log \
	    -p "read_verilog -Irtl $(FPGA_SRC) $<; synth_gowin -top $(BOARD) -json $@"

$(BUILD)/$(BOARD)-pnr.json: $(BUILD)/$(BOARD).json fpga/$(BOARD).cst
	nextpnr-himbaechel -q -l $(BUILD)/$(BOARD)-pnr.log --json $< --write $@ \
	    --device $(DEVICE_$(BOARD)) --vopt family=$(FAMILY_$(BOARD)) --vopt cst=fpga/$(BOARD).cst \
	    --freq $(FREQ_$(BOARD))

$(BUILD)/$(BOARD).fs: $(BUILD)/$(BOARD)-pnr.json
	gowin_pack -d $(FAMILY_$(BOARD)) -o $@ $<

fpga: $(BUILD)/$(BOARD).fs

$(BUILD)/core/%.o: src/%.c | $(BUILD)/core
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD)/core:
	mkdir -p $@

$(BUILD)/libcore.a: $(CORE_OBJ) $(BUILD)/core/bpred.o $(BUILD)/core/cache.o
	ar rcs $@ $^

# $(call cosim,top module[,verilator flags]): sim/cosim.cpp linked with that core
cosim = verilator --cc --exe --build -j 0 -Irtl --prefix Vcore --top-module $(1) $(2) \
    -Mdir $@.dir -CFLAGS -std=c++17 -CFLAGS -Wno-unknown-warning-option \
    -CFLAGS -I$(CURDIR)/include -o $(CURDIR)/$@ sim/cosim.cpp $(RTL_SRC) $(CURDIR)/$(BUILD)/libcore.a

$(COSIM): sim/cosim.cpp $(RTL_SRC) rtl/isa.vh $(BUILD)/libcore.a

$(BUILD)/cosim:
	$(call cosim,cpu_single)

$(BUILD)/cosim_pipe:
	$(call cosim,cpu_pipe,-CFLAGS -DCPU_PIPE)

$(BUILD)/cosim_pipe_nofwd:
	$(call cosim,cpu_pipe,-GFORWARD=0 -CFLAGS -DCPU_PIPE)

$(PRED_FWD): $(BUILD)/cosim_pipe_%:
	$(call cosim,cpu_pipe,-GPREDICTOR=$(PRED_$*) -CFLAGS -DCPU_PIPE)

$(PRED_NOFWD): $(BUILD)/cosim_pipe_%_nofwd:
	$(call cosim,cpu_pipe,-GPREDICTOR=$(PRED_$*) -GFORWARD=0 -CFLAGS -DCPU_PIPE)

$(PRED_HIST2): $(BUILD)/cosim_pipe_%_ghist2:
	$(call cosim,cpu_pipe,-GPREDICTOR=$(PRED_$*) -GGHIST_BITS=2 -CFLAGS -DCPU_PIPE)

$(CACHE_COSIM): $(BUILD)/cosim_%:
	$(call cosim,cpu_pipe,$($*) -CFLAGS -DCPU_PIPE)

rtl-cosim: $(COSIM) $(BUILD)/asm $(BUILD)/mcc $(BUILD)/pipe
	sh tests/rtl_cosim.sh

$(BUILD)/test_cpu_core: tests/test_cpu_core.c $(CORE_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/test_assembler: tests/test_assembler.c $(ASM_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

$(BUILD)/test_integration: tests/test_integration.c $(CORE_SRC) $(ASM_SRC) | $(BUILD)
	$(CC) $(CFLAGS) tests/test_integration.c src/memory.c src/cpu.c src/isa.c src/device.c src/lexer.c src/parser.c src/encoder.c -o $@

$(BUILD)/test_pipe: tests/test_pipe.c src/pipe_sim.c src/bpred.c src/cache.c $(CORE_SRC) $(ASM_SRC) | $(BUILD)
	$(CC) $(CFLAGS) tests/test_pipe.c src/pipe_sim.c src/bpred.c src/cache.c src/memory.c src/cpu.c src/isa.c src/device.c src/lexer.c src/parser.c src/encoder.c -o $@

$(BUILD)/test_compiler: tests/test_compiler.c $(CC_SRC) | $(BUILD)
	$(CC) $(CFLAGS) $^ -o $@

clean:
	rm -rf $(BUILD)
