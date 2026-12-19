# Icepi Zero standalone 50 MHz Nano image, independent of the RC32 demo.
EDID_DIR := build/icepi_zero/nano-edid
EDID_MIN_STACK ?= 128
EDID_RTL := $(ICEPI_DIR)/rtl/nano_edid.v $(NANO_RAM_RTL)
EDID_SRC := firmware/vectors.S firmware/nano/crt0.S $(ICEPI_DIR)/sw/nano_uart.S $(ICEPI_DIR)/sw/nano_edid.c
EDID_SIM := $(EDID_DIR)/sim/Vnano_edid_tb

.PHONY: icepi-zero-nano-edid-bit icepi-zero-nano-edid-rtlsim test-nano-edid
test-applications: test-nano-edid
icepi-zero-nano-edid-bit: $(EDID_DIR)/nano_edid.bit
icepi-zero-nano-edid-rtlsim test-nano-edid: $(EDID_SIM)
	$<

.PHONY: edid-config-force
$(EDID_DIR)/min-stack: edid-config-force
	@mkdir -p $(@D)
	@printf '%s\n' '$(EDID_MIN_STACK)' > $@.tmp
	@cmp -s $@.tmp $@ && rm $@.tmp || mv $@.tmp $@

$(EDID_DIR)/nano_edid.elf: $(EDID_SRC) firmware/nano/unified.ld mk/nano-edid.mk $(EDID_DIR)/min-stack $(RISCC_CLANG) $(RISCC_LLD)
	$(RISCC_CLANG) --target=riscc-none-elf -mcpu=nano -Oz -ffreestanding -fno-builtin \
	  -fno-pic -fno-pie -ffunction-sections -Ifirmware/include -nostdlib -fuse-ld=lld \
	  -Wl,--gc-sections,--defsym=__riscc_ram_length=0x780,--defsym=__riscc_min_stack=$(EDID_MIN_STACK) \
	  -Wl,-T,firmware/nano/unified.ld,-Map,$(@:.elf=.map) \
	  $(EDID_SRC) -o $@
	$(LLVM_BIN)/llvm-size $@

$(EDID_DIR)/nano_edid.bin: $(EDID_DIR)/nano_edid.elf $(RISCC_OBJCOPY)
	$(RISCC_OBJCOPY) -O binary $< $@

$(EDID_DIR)/nano_edid.vh: $(EDID_DIR)/nano_edid.bin tools/bin_to_memh.py
	$(PYTHON) tools/bin_to_memh.py --format verilog --depth 960 $< -o $@

$(EDID_SIM): $(EDID_DIR)/nano_edid.vh $(EDID_RTL) $(ECP5_CELLS) $(ICEPI_DIR)/sim/nano_edid_tb.sv mk/nano-edid.mk
	+$(VERILATOR) --binary --timing $(VERILATOR_MAKEFLAGS_ARG) --top-module nano_edid_tb \
	  -DNO_INCLUDES -DEDID_MIN_STACK=$(EDID_MIN_STACK) -I$(dir $(ECP5_CELLS)) -I$(EDID_DIR) --Mdir $(@D) $(filter %.v %.sv,$^)

$(EDID_DIR)/nano_edid.json: $(EDID_DIR)/nano_edid.vh $(EDID_RTL) mk/nano-edid.mk
	$(YOSYS) -ql $@.log -p "read_verilog -I$(EDID_DIR) $(EDID_RTL); \
	  synth_ecp5 -top icepi_nano_edid; select -assert-count 1 t:DP16KD; write_json $@"

$(EDID_DIR)/nano_edid.config: $(EDID_DIR)/nano_edid.json $(ICEPI_DIR)/icepi-zero.lpf
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed $(ICEPI_SPEED) --freq 50 \
	  $(ICEPI_NEXTPNR_OPTIONS) --lpf $(ICEPI_DIR)/icepi-zero.lpf --json $< --textcfg $@.tmp \
	  --report $(EDID_DIR)/timing.json --detailed-timing-report \
	  >$@.log 2>&1 || { tail -30 $@.log; exit 1; }
	@mv $@.tmp $@
	@awk $(ICEPI_TIMING_REPORT) $@.log

$(EDID_DIR)/nano_edid.bit: $(EDID_DIR)/nano_edid.config
	$(ECPPACK) --compress $< $@
