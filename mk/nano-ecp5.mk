# Standalone structural Nano. No change to the portable core or its RF options.
NANO_ECP5_RTL := rtl/riscc_nano_ecp5.v
NANO_ECP5_DIR := build/nano-ecp5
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

fuzz-nano-ecp5: $(RISCC_SIM)
	RISCC_SIM=$(abspath $(RISCC_SIM)) ECP5_CELLS=$(abspath $(ECP5_CELLS)) \
	  $(PYTHON) tools/riscc_fuzz.py --family nano --cores nano-ecp5 \
	  --campaign $(FUZZ_SEEDS) $(FUZZ_SEED_ARGS) --jobs $(FUZZ_JOBS) --outdir build/fuzz/nano-ecp5

# Elaborate only: reject processes, memories and anything other than the
# five explicit primitive types before any optimization or technology mapping.
$(NANO_ECP5_DIR)/core.il: $(NANO_ECP5_RTL) mk/nano-ecp5.mk
	@mkdir -p $(@D)
	@$(YOSYS) -p "read_verilog -lib +/ecp5/cells_sim.v; read_verilog $<; \
	  hierarchy -check -top riscc_nano_ecp5; flatten; \
	  select -assert-none p:* m:* c:* t:LUT4 %d t:PFUMX %d t:L6MUX21 %d t:TRELLIS_FF %d t:DP16KD %d; \
	  select -assert-count 1 t:DP16KD; check -assert; stat; \
	  rename riscc_nano_ecp5 riscc_nano; setattr -mod -unset top riscc_nano; \
	  select riscc_nano; write_rtlil -selected $@" >$@.log

$(NANO_ECP5_DIR)/area: $(NANO_ECP5_DIR)/core.il
	@awk '$$1 == "LUT4" {lut = $$2} $$1 == "TRELLIS_FF" {ff = $$2} $$1 == "DP16KD" {ram = $$2} \
	  END {printf "%d LUT4, %d FF, %d EBR\n", lut, ff, ram}' $<.log >$@

# Map only the standard registered fixture. Replace its black box with the
# exact netlist counted above after all synthesis passes have finished.
$(NANO_ECP5_DIR)/timed.json: $(NANO_ECP5_DIR)/core.il $(FMAX_TOP) mk/nano-ecp5.mk $(MEASURE_RULES)
	@$(YOSYS) -p "read_rtlil -lib $<; read_verilog -DRISCC_FMAX_NANO $(FMAX_TOP); \
	  synth_ecp5 -nowidelut -top riscc_fmax_top; read_rtlil $<; \
	  flatten; check -assert; stat; write_json $@" >$@.log

$(NANO_ECP5_DIR)/seed-%.mhz: $(NANO_ECP5_DIR)/timed.json
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed 6 --lpf-allow-unconstrained \
	  --freq 40 --seed $* --placer sa --starttemp 2 --tmg-ripup --json $< >$@.log 2>&1
	@awk $(FMAX_AWK) $@.log >$@
	@test -s $@

measure-nano-ecp5: $(NANO_ECP5_DIR)/area $(foreach seed,$(shell seq 128),$(NANO_ECP5_DIR)/seed-$(seed).mhz)
	@cat $<
	@$(PYTHON) -c 'import statistics, sys; f = [float(open(p).read()) for p in sys.argv[1:]]; print("Seed 1: %.2f MHz; median (1-128): %.3f MHz" % (f[0], statistics.median(f)))' $(filter %.mhz,$^)
