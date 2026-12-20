BOARD_RULES := Makefile mk/boards.mk mk/agilex3-board.mk mk/firmware.mk

.PHONY: test-board-map
test-board-map:
	$(PYTHON) tools/test_board_map.py --verilator $(VERILATOR)

.PHONY: test-sdram-cpu fuzz-sdram-cpu test-sdram-scanout
test-sdram-cpu: llvm-riscc test-sdram-write-stream
	$(PYTHON) tools/test_sdram_cpu.py --verilator $(VERILATOR)

fuzz-sdram-cpu: llvm-riscc test-sdram-write-stream
	$(PYTHON) tools/test_sdram_cpu.py --verilator $(VERILATOR) --seeds 8

test-sdram-scanout:
	@mkdir -p build/test-sdram-scanout
	iverilog -g2012 -s sdram_scanout_tb -o build/test-sdram-scanout/test.vvp \
	  boards/shared/rtl/riscc_sdram_scanout.v test/sdram_scanout_tb.v
	vvp build/test-sdram-scanout/test.vvp

.PHONY: test-video-palette
test-video-palette:
	$(PYTHON) tools/test_video_palette.py
	$(PYTHON) tools/test_video_palette_scanout.py
	$(PYTHON) tools/test_video_palette_icepi.py

.PHONY: test-icepi-tmds
test-icepi-tmds:
	$(PYTHON) tools/test_tmds_encoder.py
	$(PYTHON) tools/test_tmds_serializer.py
	$(PYTHON) tools/test_icepi_video_timing.py

# Standalone external-memory controllers and their cache-facing protocol.
.PHONY: test-sdram fuzz-sdram
test-sdram:
	$(PYTHON) tools/test_sdram.py --verilator $(VERILATOR)

.PHONY: test-sdram-bench fuzz-sdram-bench
test-sdram-bench:
	$(PYTHON) tools/test_sdram_bench.py --verilator $(VERILATOR)

fuzz-sdram-bench:
	$(PYTHON) tools/test_sdram_bench.py --verilator $(VERILATOR) --seeds 8

.PHONY: test-sdram-bridge fuzz-sdram-bridge
test-sdram-bridge:
	$(PYTHON) tools/test_sdram_bridge.py --verilator $(VERILATOR)

fuzz-sdram-bridge:
	$(PYTHON) tools/test_sdram_bridge.py --verilator $(VERILATOR) --seeds 8

fuzz-sdram:
	$(PYTHON) tools/test_sdram.py --verilator $(VERILATOR) --seeds 8

DEMO_PROGRAM ?= boards/shared/sw/demo.cpp
# Hardware tests use the normal SoC with separate firmware and build outputs.
.PHONY: icepi-zero-test-bin icepi-zero-test-bit atum-a3-test-bin atum-a3-test
icepi-zero-test-bin:
	+$(MAKE) ICEPI_BUILD=build/icepi_zero_test ICEPI_IMAGE=test \
	  ICEPI_PROGRAM=boards/shared/test/sdram/hardware_test.cpp \
	  icepi-zero-demo-bin

# Replace only boot RAM so the test exercises the timing-verified demo circuit.
icepi-zero-test-bit: icepi-zero-demo-bit icepi-zero-test-bin tools/update_ecp5_bootram.py
	$(PYTHON) tools/update_ecp5_bootram.py $(ICEPI_CONFIG) build/icepi_zero_test/test.config \
	  --from-hex $(ICEPI_MEMH) --to-hex build/icepi_zero_test/test.memh
	$(ECPPACK) --compress build/icepi_zero_test/test.config build/icepi_zero_test/test.bit
	@printf 'Icepi test bitstream: %s\n' 'build/icepi_zero_test/test.bit'

DEMO_RAM_LENGTH ?= 0x4000
# Board images use RC32 Full and compact libraries, independent of application
# defaults. Their fixed runtime directory is separate from application builds.
DEMO_TARGET_FLAGS := --target=riscc-none-elf -mcpu=full -mrc32 -mtune=branch-fold -DRISCC_BOARD_DEMO
DEMO_FIRMWARE_BUILD := build/firmware/boards-rc32/full
DEMO_VECTORS := $(DEMO_FIRMWARE_BUILD)/vectors.o
DEMO_CRT0 := $(DEMO_FIRMWARE_BUILD)/crt0.o
DEMO_LIBS := $(addprefix $(DEMO_FIRMWARE_BUILD)/,libc.a libm.a libbsp.a libos.a libirq.a libbuiltins.a)
DEMO_LINKER_SCRIPT := firmware/rc32/unified.ld
.PHONY: demo-firmware
demo-firmware:
	+$(MAKE) --no-print-directory RISCC_XLEN=32 PROFILE=full RISCC_LIB_OPT=-Oz \
	  RISCC_FIRMWARE_BUILD=$(DEMO_FIRMWARE_BUILD) \
	  RISCC_TARGET_FLAGS='$(DEMO_TARGET_FLAGS)' firmware

ifneq ($(RISCC_FIRMWARE_BUILD),$(DEMO_FIRMWARE_BUILD))
# Recheck archive timestamps after the submake, before deciding to relink.
$(DEMO_VECTORS) $(DEMO_CRT0) $(DEMO_LIBS): demo-firmware ;
endif

DEMO_LD_FLAGS := -Wl,--defsym=__riscc_ram_length=$(DEMO_RAM_LENGTH)

# Icepi Zero

.PHONY: icepi-zero-demo-bin icepi-zero-demo-iss icepi-zero-demo-iss-test \
	icepi-zero-demo-rtlsim icepi-zero-demo-json icepi-zero-demo-bit \
	icepi-zero-video-test-bit

ICEPI_DIR := boards/icepi_zero
ICEPI_BUILD := build/icepi_zero
ICEPI_IMAGE ?= demo
ICEPI_BIN := $(ICEPI_BUILD)/$(ICEPI_IMAGE).bin
ICEPI_PROGRAM ?= $(DEMO_PROGRAM)
ICEPI_OBJ := $(ICEPI_BUILD)/$(ICEPI_IMAGE).o
ICEPI_PROGRAM_SELECTION := $(ICEPI_BUILD)/$(ICEPI_IMAGE).program
ICEPI_ELF := $(ICEPI_BUILD)/$(ICEPI_IMAGE).elf
ICEPI_MEMH := $(ICEPI_BUILD)/$(ICEPI_IMAGE).memh
ICEPI_JSON := $(ICEPI_BUILD)/$(ICEPI_IMAGE).json
ICEPI_CONFIG := $(ICEPI_BUILD)/$(ICEPI_IMAGE).config
ICEPI_BIT := $(ICEPI_BUILD)/$(ICEPI_IMAGE).bit
ICEPI_VIDEO_TEST_JSON := $(ICEPI_BUILD)/video_test.json
ICEPI_VIDEO_TEST_CONFIG := $(ICEPI_BUILD)/video_test.config
ICEPI_VIDEO_TEST_BIT := $(ICEPI_BUILD)/video_test.bit
ICEPI_RTLSIM := $(ICEPI_BUILD)/rtlsim/Vicepi_zero_soc_sim
# LUTRAM keeps CPU operand reads off the slower EBR output path.
ICEPI_CPU_DEFINES := -DRISCC_ECP5
ICEPI_DEFINES := -DRISCC_ICEPI_ZERO
ICEPI_SYNTH_OPTIONS ?= -abc9
ICEPI_SPEED ?= 6
ICEPI_NEXTPNR_OPTIONS ?= --seed $(PNR_SEED) --placer heap --tmg-ripup --placer-heap-timingweight 75 --placer-heap-alpha 0.12
ICEPI_SYNTH_REPORT = '/Number of cells:/ { cells = $$4 } \
	$$1 == "LUT4" { lut = $$2 } \
	$$1 == "DP16KD" { ebr = $$2 } \
	$$1 == "MULT18X18D" { dsp = $$2 } \
	END { printf "Icepi synth: %d cells, %d LUT4, %d EBR, %d DSP\n", \
	             cells, lut, ebr, dsp }'
ICEPI_TIMING_REPORT = '/Max frequency for clock/ { \
	if (!($$6 in clocks)) order[++count] = $$6; clocks[$$6] = $$0 \
	} END { for (i = 1; i <= count; ++i) print clocks[order[i]] }'
ICEPI_DVI_RTL := \
  $(ICEPI_DIR)/rtl/icepi_fb_dvi.v \
  $(ICEPI_DIR)/rtl/icepi_tmds_ddr.v \
  $(ICEPI_DIR)/rtl/icepi_tmds_encoder.v \
  $(ICEPI_DIR)/rtl/icepi_dvi_pll.v
DEMO_PERIPH_RTL := \
  boards/shared/rtl/riscc_uart_mmio.v \
  boards/shared/rtl/riscc_timer_mmio.v \
  boards/shared/rtl/riscc_irq_ctrl.v
DEMO_SDRAM_RTL := \
  boards/shared/rtl/riscc_sdram_bridge.v \
  boards/shared/rtl/riscc_sdram.v \
  boards/shared/rtl/riscc_sdram_fabric.v \
  boards/shared/rtl/riscc_video_palette.v \
  boards/shared/rtl/riscc_sdram_scanout.v
ICEPI_SOC_RTL := \
  $(DEMO_PERIPH_RTL) \
  $(ICEPI_DIR)/rtl/icepi_zero_soc.v
ICEPI_SYNTH_RTL := \
  $(ICEPI_DIR)/rtl/top.v \
  $(DEMO_SDRAM_RTL) \
  $(ICEPI_DIR)/rtl/icepi_sdram.v \
  $(ICEPI_DIR)/rtl/icepi_sdram_pll.v \
  $(ICEPI_SOC_RTL) \
  $(ICEPI_DVI_RTL) \
  rtl/riscc_cached.v \
  rtl/riscc_pipeline_shared.v
DEMO_MEMORY_SIM_RTL := \
  boards/shared/rtl/riscc_sdram_bridge.v \
  boards/shared/rtl/riscc_sdram_fabric.v \
  boards/shared/rtl/riscc_video_palette.v \
  boards/shared/rtl/riscc_sdram_scanout.v \
  boards/shared/test/riscc_demo_memory_sim.v
ICEPI_SIM_RTL := \
  $(DEMO_MEMORY_SIM_RTL) \
  $(ICEPI_DIR)/rtl/icepi_zero_soc_sim.v \
  $(ICEPI_SOC_RTL) \
  $(ICEPI_DIR)/rtl/icepi_fb_dvi.v \
  $(ICEPI_DIR)/rtl/icepi_tmds_ddr.v \
  $(ICEPI_DIR)/rtl/icepi_tmds_encoder.v \
  rtl/riscc_cached.v \
  rtl/riscc_pipeline_shared.v

$(ICEPI_MEMH): $(ICEPI_BIN) tools/bin_to_memh.py $(BOARD_RULES)
	$(PYTHON) tools/bin_to_memh.py $< -o $@ --width 32 --depth 4096

icepi-zero-demo-bin: $(ICEPI_BIN) $(ICEPI_MEMH)


icepi-zero-demo-iss: $(ICEPI_BIN) $(RISCC_SIM)
	$(RISCC_SIM) $< --rc32-full --board-rc32 --uart --fb-icepi --fb-window --mhz 66.666667 --max-insns 0

icepi-zero-demo-iss-test: $(ICEPI_BIN) $(RISCC_SIM)
	@status=0; printf 'aZ7q' | $(RISCC_SIM) $< --rc32-full --board-rc32 --fb-icepi --uart \
	  --max-insns 3000000 > $(ICEPI_BUILD)/demo_uart.txt 2> $(ICEPI_BUILD)/demo_iss.log || status=$$?; \
	test $$status -eq 1 && grep -q '^TIMEOUT after 3000000 insns,' $(ICEPI_BUILD)/demo_iss.log && \
	  printf 'RISC-C on Icepi Zero\nAZ7Q' | cmp - $(ICEPI_BUILD)/demo_uart.txt || { \
	    cat $(ICEPI_BUILD)/demo_iss.log; exit 1; }
	@echo "Icepi demo ISS UART echo PASS"

$(ICEPI_RTLSIM): $(ICEPI_MEMH) $(ICEPI_SIM_RTL) \
		$(ICEPI_DIR)/sim/icepi_zero_soc_tb.cpp boards/shared/test/demo_checks.h $(BOARD_RULES)
	@mkdir -p $(@D)
	+$(VERILATOR) -cc --exe --build $(VERILATOR_MAKEFLAGS_ARG) \
	  --top-module icepi_zero_soc_sim --prefix Vicepi_zero_soc_sim \
	  -Mdir $(@D) $(ICEPI_CPU_DEFINES) -I$(abspath rtl) \
	  -CFLAGS "$(TB_CXXFLAGS)" -o Vicepi_zero_soc_sim \
	  $(abspath $(ICEPI_SIM_RTL)) $(abspath $(ICEPI_DIR)/sim/icepi_zero_soc_tb.cpp)

icepi-zero-demo-rtlsim: $(ICEPI_RTLSIM)
	$(ICEPI_RTLSIM)

$(ICEPI_JSON): $(ICEPI_MEMH) $(ICEPI_SYNTH_RTL) $(RISCC_RF_RTL) $(BOARD_RULES)
	@mkdir -p $(@D)
	@$(YOSYS) -p "read_verilog $(ICEPI_CPU_DEFINES) $(ICEPI_SYNTH_RTL); \
	  chparam -set MEM_HEX \"$(ICEPI_MEMH)\" top; \
	  hierarchy -top top; setattr -mod -set keep_hierarchy 1 A:hdlname=*riscc_sdram; \
	  synth_ecp5 $(ICEPI_SYNTH_OPTIONS) -top top; \
	  setattr -mod -unset keep_hierarchy; setattr -unset keep_hierarchy; flatten; write_json $@" \
	  >$(ICEPI_BUILD)/$(ICEPI_IMAGE)-yosys.log 2>&1 || { \
	    tail -80 $(ICEPI_BUILD)/$(ICEPI_IMAGE)-yosys.log; exit 1; \
	  }
	@awk $(ICEPI_SYNTH_REPORT) $(ICEPI_BUILD)/$(ICEPI_IMAGE)-yosys.log

$(ICEPI_CONFIG): $(ICEPI_JSON) $(ICEPI_DIR)/icepi-zero.lpf $(ICEPI_DIR)/sdram-preplace.py
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed $(ICEPI_SPEED) \
	  $(ICEPI_NEXTPNR_OPTIONS) --pre-place $(ICEPI_DIR)/sdram-preplace.py --lpf $(ICEPI_DIR)/icepi-zero.lpf \
	  --json $< --textcfg $@.tmp >$(ICEPI_BUILD)/$(ICEPI_IMAGE)-nextpnr.log 2>&1 || \
	  { tail -80 $(ICEPI_BUILD)/$(ICEPI_IMAGE)-nextpnr.log; exit 1; }
	@mv $@.tmp $@
	@awk $(ICEPI_TIMING_REPORT) $(ICEPI_BUILD)/$(ICEPI_IMAGE)-nextpnr.log

$(ICEPI_BIT): $(ICEPI_CONFIG)
	@$(ECPPACK) --compress $< $@
	@printf 'Icepi bitstream: %s\n' '$@'

icepi-zero-demo-json: $(ICEPI_JSON)
icepi-zero-demo-bit: $(ICEPI_BIT)

$(ICEPI_VIDEO_TEST_JSON): $(ICEPI_MEMH) $(ICEPI_SYNTH_RTL) \
		$(RISCC_RF_RTL) $(BOARD_RULES)
	@mkdir -p $(@D)
	@$(YOSYS) -p "read_verilog $(ICEPI_CPU_DEFINES) \
	  -DICEPI_VIDEO_TEST $(ICEPI_SYNTH_RTL); \
	  chparam -set MEM_HEX \"$(ICEPI_MEMH)\" top; \
	  synth_ecp5 $(ICEPI_SYNTH_OPTIONS) -top top -json $@" \
	  >$(ICEPI_BUILD)/video-test-yosys.log 2>&1 || { \
	    tail -80 $(ICEPI_BUILD)/video-test-yosys.log; exit 1; \
	  }
	@echo 'Icepi video-test synthesis PASS'

$(ICEPI_VIDEO_TEST_CONFIG): $(ICEPI_VIDEO_TEST_JSON) \
		$(ICEPI_DIR)/icepi-zero.lpf $(ICEPI_DIR)/sdram-preplace.py
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed $(ICEPI_SPEED) \
	  $(ICEPI_NEXTPNR_OPTIONS) --pre-place $(ICEPI_DIR)/sdram-preplace.py --lpf $(ICEPI_DIR)/icepi-zero.lpf \
	  --json $< --textcfg $@.tmp >$(ICEPI_BUILD)/video-test-nextpnr.log 2>&1 || \
	  { tail -80 $(ICEPI_BUILD)/video-test-nextpnr.log; exit 1; }
	@mv $@.tmp $@
	@awk $(ICEPI_TIMING_REPORT) $(ICEPI_BUILD)/video-test-nextpnr.log

$(ICEPI_VIDEO_TEST_BIT): $(ICEPI_VIDEO_TEST_CONFIG)
	@$(ECPPACK) --compress $< $@
	@printf 'Icepi video-test bitstream: %s\n' '$@'

icepi-zero-video-test-bit: $(ICEPI_VIDEO_TEST_BIT)

# Board metadata; both boards use the same hardware/firmware build recipe.
ATUM_CPU_MHZ := 200
ATUM_NAME := Atum A3 Nano
ATUM_DEFINES := -DRISCC_ATUM_A3
ATUM_TRANSMITTER_RTL := boards/atum_a3_nano/rtl/atum_tfp410_init.v
DE23_CPU_MHZ := 200
DE23_NAME := DE23-Lite
DE23_DEFINES := -DRISCC_DE23_LITE
DE23_TRANSMITTER_RTL := boards/de23_lite/rtl/adv7513_init.v
include mk/agilex3-board.mk

# Board firmware uses the same freestanding C++ subset as applications.
DEMO_CXXFLAGS := $(filter-out -O%,$(RISCC_CXXFLAGS)) -O2 -Ifirmware/include $(BSP_INCLUDE)

# Rebuild when switching back to a source older than the last selected program.
.PHONY: demo-program-selection-check
demo-program-selection-check:

$(ICEPI_PROGRAM_SELECTION): demo-program-selection-check
	@mkdir -p $(@D)
	@printf '%s\n' '$(abspath $(ICEPI_PROGRAM))' > $@.tmp
	@cmp -s $@.tmp $@ && rm $@.tmp || mv $@.tmp $@

-include $(ICEPI_OBJ:.o=.d)

$(ICEPI_OBJ): $(ICEPI_PROGRAM) $(ICEPI_PROGRAM_SELECTION) $(LIBC_HEADERS) $(BOARD_RULES) $(RISCC_CLANG)
	@mkdir -p $(@D)
	$(RISCC_CLANG) $(DEMO_TARGET_FLAGS) $(DEMO_CXXFLAGS) \
	  $(ICEPI_DEFINES) -MMD -MP -c $< -o $@

$(ICEPI_ELF): $(DEMO_VECTORS) $(DEMO_CRT0) \
		$(ICEPI_OBJ) $(DEMO_LIBS) $(DEMO_LINKER_SCRIPT) \
		$(RISCC_CLANG) $(RISCC_LLD)
	@mkdir -p $(@D)
	$(RISCC_CLANG) $(DEMO_TARGET_FLAGS) $(RISCC_LDFLAGS) -fuse-ld=lld -nostdlib \
	  -Wl,-T,$(abspath $(DEMO_LINKER_SCRIPT)) $(DEMO_LD_FLAGS) -Wl,-Map,$(@:.elf=.map) \
	  $(DEMO_VECTORS) $(DEMO_CRT0) $(ICEPI_OBJ) \
	  $(DEMO_LIBS) -o $@

$(ICEPI_BIN): $(ICEPI_ELF) $(RISCC_OBJCOPY)
	$(RISCC_OBJCOPY) -O binary $< $@

.PHONY: test-sdram-write-stream
test-sdram-write-stream:
	@mkdir -p build/test-sdram-write-stream
	@for clocks in '5 3' '3 5' '3 3'; do \
	  set -- $$clocks; \
	  output=build/test-sdram-write-stream/$$1-$$2.vvp; \
	  iverilog -g2012 -s sdram_write_stream_tb \
	    -Psdram_write_stream_tb.CPU_HALF=$$1 \
	    -Psdram_write_stream_tb.MEMORY_HALF=$$2 -o $$output \
	    boards/shared/rtl/riscc_sdram_bridge.v boards/shared/rtl/riscc_sdram_fabric.v \
	    test/sdram_write_stream_tb.v && vvp $$output || exit $$?; \
	done

.PHONY: test-board-i2c

test-board-i2c:
	$(PYTHON) tools/test_board_i2c.py
