# Standalone structural Nano. No change to the portable core or its RF options.
NANO_ECP5_RTL := rtl/riscc_nano_ecp5.v
NANO_ECP5_DIR := build/nano-ecp5
NANO_RAM_DIR := build/nano-ecp5-ram
NANO_RAM_RTL := rtl/riscc_nano_ecp5_ram.v
NANO_DIRS := $(NANO_ECP5_DIR) $(NANO_RAM_DIR)
ECP5_CELLS ?= /usr/share/yosys/ecp5/cells_sim.v
NANO_ECP5_SIM := -DNO_INCLUDES -I$(dir $(ECP5_CELLS)) -Irtl/test -DRISCC_TRACE

.PHONY: test-nano-ecp5 fuzz-nano-ecp5 measure-nano-ecp5
$(NANO_ECP5_DIR)/tb: $(NANO_ECP5_RTL) $(ECP5_CELLS) $(TB_SRC) $(TRACE_RTL) mk/nano-ecp5.mk
	@mkdir -p $(@D)
	+$(VERILATOR) -cc --exe --build $(VERILATOR_MAKEFLAGS_ARG) $(NANO_ECP5_SIM) \
	  --top-module riscc_nano_ecp5 --prefix Vriscc -Mdir $(@D) \
	  -CFLAGS "$(TB_CXXFLAGS) -DRISCC_TB_MEM_OE_N -DRISCC_TB_TRACE" -o tb \
	  $(NANO_ECP5_RTL) $(ECP5_CELLS) $(abspath $(TB_SRC))

$(NANO_ECP5_DIR)/lockstep.vvp: test/riscc_nano_ecp5_tb.v $(NANO_ECP5_RTL) rtl/riscc_nano.v \
    $(ECP5_CELLS) $(RISCC_RF_RTL) $(TRACE_RTL) mk/nano-ecp5.mk
	@mkdir -p $(@D)
	iverilog -g2012 $(NANO_ECP5_SIM) -s riscc_nano_ecp5_tb -o $@ $(filter %.v,$^)

test-nano-ecp5: $(NANO_ECP5_DIR)/tb $(NANO_ECP5_DIR)/lockstep.vvp $(NANO_ECP5_DIR)/core.il \
    build/bin/nano.bin $(NANO_BENCH_BIN)
	vvp $(NANO_ECP5_DIR)/lockstep.vvp
	$< build/bin/nano.bin --max-cycles 200000
	$< $(NANO_BENCH_BIN) --max-cycles 2000000

.PHONY: test-nano-ecp5-ram fuzz-nano-ecp5-ram measure-nano-ecp5-ram
$(NANO_RAM_DIR)/tb: $(NANO_RAM_RTL) $(ECP5_CELLS) $(TB_SRC) $(TRACE_RTL) mk/nano-ecp5.mk
	@mkdir -p $(@D)
	+$(VERILATOR) -cc --exe --build $(VERILATOR_MAKEFLAGS_ARG) $(NANO_ECP5_SIM) \
	  -DRISCC_TB_NANO_RAM --top-module riscc_nano_ecp5_ram --prefix Vriscc -Mdir $(@D) \
	  -CFLAGS "$(TB_CXXFLAGS) -DRISCC_TB_NANO_RAM -DRISCC_TB_MEM_HANDSHAKE -DRISCC_TB_TRACE" -o tb \
	  $(NANO_RAM_RTL) $(ECP5_CELLS) $(abspath $(TB_SRC))

$(NANO_RAM_DIR)/%.vh: build/bin/%.bin tools/bin_to_memh.py mk/nano-ecp5.mk
	@mkdir -p $(@D)
	$(PYTHON) tools/bin_to_memh.py --format verilog --depth 960 $< -o $@

build/bin/nano-ram.bin: test/test_nano_ecp5_ram.asm test/flat.ld $(RISCC_MC) $(RISCC_LLD) $(RISCC_OBJCOPY)
	$(call ASSEMBLE_IMAGE,$<,nano,,$(ASM_DEFINES_nano),test/flat.ld)

$(NANO_RAM_DIR)/bus.vvp: test/riscc_nano_ecp5_ram_tb.v $(NANO_RAM_RTL) $(ECP5_CELLS) \
    $(NANO_RAM_DIR)/nano-ram.vh mk/nano-ecp5.mk
	iverilog -g2012 -DNO_INCLUDES -I$(dir $(ECP5_CELLS)) -I$(@D) \
	  -s riscc_nano_ecp5_ram_tb -o $@ $(filter %.v,$^)

test-nano-ecp5-ram: $(NANO_RAM_DIR)/tb $(NANO_RAM_DIR)/core.il $(NANO_RAM_DIR)/bus.vvp \
    build/bin/nano.bin $(NANO_BENCH_BIN)
	vvp $(NANO_RAM_DIR)/bus.vvp
	$< build/bin/nano.bin --max-cycles 200000
	$< $(NANO_BENCH_BIN) --max-cycles 2000000

fuzz-nano-ecp5 fuzz-nano-ecp5-ram: $(RISCC_SIM)
	RISCC_SIM=$(abspath $(RISCC_SIM)) ECP5_CELLS=$(abspath $(ECP5_CELLS)) \
	  $(PYTHON) tools/riscc_fuzz.py --family nano --cores $(patsubst fuzz-%,%,$@) \
	  --campaign $(FUZZ_SEEDS) $(FUZZ_SEED_ARGS) --jobs $(FUZZ_JOBS) --outdir build/fuzz/$(patsubst fuzz-%,%,$@)

# Elaborate only: reject processes, memories and anything other than the
# five explicit primitive types before any optimization or technology mapping.
$(NANO_ECP5_DIR)/core.il: $(NANO_ECP5_RTL)
$(NANO_RAM_DIR)/core.il: $(NANO_RAM_RTL)
$(addsuffix /core.il,$(NANO_DIRS)): NANO_TOP = $(basename $(notdir $(filter %.v,$^)))
$(addsuffix /core.il,$(NANO_DIRS)): mk/nano-ecp5.mk
	@mkdir -p $(@D)
	@$(YOSYS) -p "read_verilog -lib +/ecp5/cells_sim.v; read_verilog $(filter %.v,$^); \
	  hierarchy -check -top $(NANO_TOP); flatten; \
	  select -assert-none p:* m:* c:* t:LUT4 %d t:PFUMX %d t:L6MUX21 %d t:TRELLIS_FF %d t:DP16KD %d; \
	  select -assert-count 1 t:DP16KD; check -assert; stat; \
	  rename $(NANO_TOP) riscc_nano; setattr -mod -unset top riscc_nano; \
	  select riscc_nano; write_rtlil -selected $@" >$@.log

$(addsuffix /area,$(NANO_DIRS)): %/area: %/core.il
	@awk '$$1 == "LUT4" {lut = $$2} $$1 == "TRELLIS_FF" {ff = $$2} $$1 == "DP16KD" {ram = $$2} \
	  END {printf "%d LUT4, %d FF, %d EBR\n", lut, ff, ram}' $<.log >$@

# Map only the standard registered fixture. Replace its black box with the
# exact netlist counted above after all synthesis passes have finished.
$(NANO_ECP5_DIR)/timed.json: NANO_HARNESS = -DRISCC_FMAX_NANO
$(NANO_RAM_DIR)/timed.json: NANO_HARNESS = -DRISCC_FMAX_NANO_RAM
$(addsuffix /timed.json,$(NANO_DIRS)): %/timed.json: %/core.il $(FMAX_TOP) mk/nano-ecp5.mk $(MEASURE_RULES)
	@$(YOSYS) -p "read_rtlil -lib $<; read_verilog $(NANO_HARNESS) $(FMAX_TOP); \
	  synth_ecp5 -nowidelut -top riscc_fmax_top; read_rtlil $<; \
	  flatten; check -assert; stat; write_json $@" >$@.log

NANO_SEEDS := $(shell seq 128)
NANO_ROUTES := $(foreach seed,$(NANO_SEEDS),seed-$(seed).mhz)
$(addprefix $(NANO_ECP5_DIR)/,$(NANO_ROUTES)): $(NANO_ECP5_DIR)/timed.json
$(addprefix $(NANO_RAM_DIR)/,$(NANO_ROUTES)): $(NANO_RAM_DIR)/timed.json
$(foreach dir,$(NANO_DIRS),$(addprefix $(dir)/,$(NANO_ROUTES))):
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed 6 --lpf-allow-unconstrained \
	  --freq 40 --seed $(patsubst seed-%.mhz,%,$(@F)) --placer sa --starttemp 2 --tmg-ripup --json $< >$@.log 2>&1
	@awk $(FMAX_AWK) $@.log >$@
	@test -s $@

measure-nano-ecp5 measure-nano-ecp5-ram: measure-%: build/%/area $(addprefix build/%/,$(NANO_ROUTES))
	@cat $<
	@$(PYTHON) -c 'import statistics, sys; f = [float(open(p).read()) for p in sys.argv[1:]]; print("Seed 1: %.2f MHz; median (1-128): %.3f MHz" % (f[0], statistics.median(f)))' $(filter %.mhz,$^)
