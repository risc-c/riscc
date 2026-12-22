.DEFAULT_GOAL := all

PROFILES := nano min sys full
RC16_PROFILES := min sys full
RC32_PROFILES := min sys full
WIDTHS := 1 2 4 8 16
TEST_MODES := native ecp5-lutram ecp5-block
EXTENSIONS := mullhu muldiv
FAST_MEMORIES := ecp5-block agilex
MULTIPLIERS := soft dsp
PIPELINES := fast fast32
CACHED_PIPELINES := cached cached32
OPT_LEVELS := o0 o2 os
BENCH_OPT_LEVELS := o2 os

PROFILE ?= full
WIDTH ?= 16
XLEN ?= 16
MODE ?= native
EXTENSION ?= muldiv
MEMORY ?= ecp5-block
MULTIPLIER ?= dsp
RISCC_BENCHMARK_FEATURES ?= mullhu
# The comparison wrappers target the folding pipeline, even with direct SRAM.
RISCC_BENCHMARK_TARGET = RISCC_XLEN=32 PROFILE=full RISCC_TUNE=$(or $(RISCC_TUNE),branch-fold) \
	RISCC_TARGET_FEATURES='$(RISCC_BENCHMARK_FEATURES)'

PYTHON ?= python3
PYTHONDONTWRITEBYTECODE ?= 1
export PYTHONDONTWRITEBYTECODE
CXX ?= g++
RISCC_VERSION := $(strip $(shell cat VERSION))
PKG_CONFIG ?= pkg-config
VERILATOR ?= verilator
YOSYS ?= yosys
NEXTPNR_ECP5 ?= nextpnr-ecp5
PNR_SEED ?= 1
TUNE_SEEDS ?= 1
ECPPACK ?= ecppack
QUARTUS_SH ?= quartus_sh
QUARTUS_CDB ?= $(patsubst %quartus_sh,%quartus_cdb,$(QUARTUS_SH))
QUARTUS_ASM ?= $(patsubst %quartus_sh,%quartus_asm,$(QUARTUS_SH))
QUARTUS_FLOW_ARGS ?=

# Pass Make's -j value to nested LLVM and Quartus builds.  Without an explicit
# -j, nested tools use every host CPU; use `make -jN` for parallel prerequisites.
# Command-line variable values can also contain -j flags in MAKEFLAGS.
# The first match is Make's own job count.
RISCC_BUILD_JOBS ?= $(firstword $(or \
	$(patsubst -j%,%,$(filter -j%,$(MAKEFLAGS))), \
	$(patsubst --jobs=%,%,$(filter --jobs=%,$(MAKEFLAGS))),$(shell nproc)))
CCACHE ?= $(shell command -v ccache 2>/dev/null)
CCACHE_DIR ?= $(CURDIR)/build/ccache
export CCACHE_DIR

TB_CXXFLAGS ?= -std=c++17
RISCC_SIM_CXXFLAGS ?= -std=c++17 -O3 -DNDEBUG -DRISCC_VERSION=\"$(RISCC_VERSION)\"
SDL2_CFLAGS ?= $(shell $(PKG_CONFIG) --cflags sdl2 2>/dev/null)
SDL2_LIBS ?= $(shell $(PKG_CONFIG) --libs sdl2 2>/dev/null)
STB_CFLAGS ?= $(shell $(PKG_CONFIG) --cflags stb 2>/dev/null)
STB_LIBS ?= $(shell $(PKG_CONFIG) --libs stb 2>/dev/null)
VERILATOR_OPT_FAST ?= -O1
VERILATOR_OPT_GLOBAL ?= -O1
OBJCACHE ?= $(CCACHE)
VERILATOR_MAKEFLAGS ?= $(strip \
	OPT_FAST=$(VERILATOR_OPT_FAST) OPT_GLOBAL=$(VERILATOR_OPT_GLOBAL) \
	OBJCACHE=$(OBJCACHE))
VERILATOR_MAKEFLAGS_ARG = -MAKEFLAGS "$(VERILATOR_MAKEFLAGS)"

TB_SRC := test/riscc_test.cpp
RTL_TEST_DIR := rtl/test
TRACE_RTL := $(RTL_TEST_DIR)/riscc_trace_ports.vh $(RTL_TEST_DIR)/riscc_trace_state.vh
RISCC_RF_RTL := rtl/riscc_rf.vh
RISCC_SIM_HEADLESS := build/tools/riscc_sim-headless
export RISCC_SIM := $(if $(filter 1,$(HEADLESS)),$(RISCC_SIM_HEADLESS),build/tools/riscc_sim)
BENCH_BIN := build/bin/bench.bin
NANO_BENCH_BIN := build/bin/bench-nano.bin
FUNNEL_BIN := build/bin/funnel.bin
RC32_SYS_BIN := build/bin/rc32-sys.bin
RC32_SYS_ISS_BIN := build/bin/rc32-sys-iss.bin
ISA_IRQ_BIN := build/bin/isa-irq.bin
ISA_IRQ_MDU_BIN := build/bin/isa-irq-mdu.bin
RC32_ISA_IRQ_BIN := build/bin/rc32-isa-irq.bin
RC32_FULL_ISA_IRQ_BIN := build/bin/rc32-full-isa-irq.bin
RC32_MDU_BIN := build/bin/rc32-mdu.bin
RC32_MIN_TRACE_BIN := build/bin/rc32-min-trace.bin
HIGH_ADDRESS_BIN := build/bin/high-address.bin
PERIPHERAL_TB := build/tb/peripherals/tb
PERIPHERAL_RTL := boards/shared/rtl/riscc_timer_mmio.v \
	boards/shared/rtl/riscc_irq_ctrl.v \
	$(RTL_TEST_DIR)/riscc_peripherals_top.v

empty :=
space := $(empty) $(empty)
comma := ,
join_with_commas = $(subst $(space),$(comma),$(strip $(1)))

# RC16 /16 uses the wide core; narrower RC16 and RC32 /1-/16 use slices.
# Verilator and Yosys share the same numeric profile and extension values.
SERIAL_PROFILE_min := 0
SERIAL_PROFILE_sys := 1
SERIAL_PROFILE_full := 2
EXTENSION_MDU_mullhu := 1
EXTENSION_MDU_muldiv := 2

wide_verilator_params = -GXLEN=$(1) -GPROFILE=$(SERIAL_PROFILE_$(2)) -GMDU=$(3)
wide_yosys_params = chparam -set XLEN $(1) riscc_wide; chparam -set PROFILE $(SERIAL_PROFILE_$(2)) riscc_wide; chparam -set MDU $(3) riscc_wide;
rc16_source = $(if $(filter 16,$(1)),rtl/riscc_wide.v,rtl/riscc_serial.v)
rc16_top = $(if $(filter 16,$(1)),riscc_wide,riscc_serial)
rc16_verilator_width = $(if $(filter 16,$(1)),$(call wide_verilator_params,16,$(2),0),-GXLEN=16 -GW=$(1) -GPROFILE=$(SERIAL_PROFILE_$(2)))
rc16_yosys_width = $(if $(filter 16,$(1)),$(call wide_yosys_params,16,$(2),0),chparam -set XLEN 16 riscc_serial; chparam -set W $(1) riscc_serial; chparam -set PROFILE $(SERIAL_PROFILE_$(2)) riscc_serial;)

rc32_source = rtl/riscc_serial.v
rc32_top = riscc_serial
rc32_verilator_width = -GXLEN=32 -GW=$(1) -GPROFILE=$(SERIAL_PROFILE_$(2))
rc32_yosys_width = chparam -set XLEN 32 riscc_serial; chparam -set W $(1) riscc_serial; chparam -set PROFILE $(SERIAL_PROFILE_$(2)) riscc_serial;

SIM_FLAGS_min := --min
SIM_FLAGS_sys :=
SIM_FLAGS_full := --full
SIM_FLAGS_nano := --nano

ASM_DEFINES_min := RISCC_MIN
ASM_DEFINES_sys := RISCC_SYS
ASM_DEFINES_full := RISCC_FULL RISCC_SYS
ASM_DEFINES_nano := RISCC_NANO

RF_DEFINES_native :=
RF_DEFINES_ecp5-lutram := -DRISCC_ECP5
RF_DEFINES_ecp5-block := -DRISCC_ECP5 -DRISCC_ECP5_BLOCK_RF

FAST_MEMORY_DEFINES_ecp5-block := -DRISCC_FAST_BLOCK_RF
FAST_MEMORY_DEFINES_agilex :=
include mk/toolchain.mk
include mk/firmware.mk
include mk/rtl.mk
include mk/serial.mk
include mk/jalz.mk
include mk/wide.mk
include mk/boards.mk
include mk/vblank-test.mk
include mk/measure.mk
include mk/nano-ecp5.mk
include mk/nano-edid.mk
include mk/compiler-tests.mk
include mk/coremark.mk
include mk/embench.mk

.PHONY: help clean distclean

help:
	@printf '%s\n' \
	  'Usage: make TARGET [VARIABLE=value]' \
	  '' \
	  'Build' \
	  '  all                         correctness tests and benchmarks' \
	  '  firmware                    runtime for PROFILE' \
	  '  firmware-all                runtimes for all profiles' \
	  '  firmware-rc32               RC32 Min, Sys, and Full runtimes' \
	  '  llvm-riscc-configure        configure the LLVM toolchain' \
	  '  llvm-riscc                  build the LLVM toolchain' \
	  '  clean                       remove generated tests and reports' \
	  '  distclean                   also remove the toolchain and runtimes' \
	  '' \
	  'RTL and instruction simulator' \
	  '  asm                         assemble every test image' \
	  '  sim-cpp                     build the instruction simulator (HEADLESS=1 for CLI only)' \
	  '  sim-headless                build the ISS without SDL2 or STB' \
	  '  sim                         simulate PROFILE' \
	  '  sim-all                     simulate every profile' \
	  '  sim-fast                    simulate fast core instructions' \
	  '  test                        test PROFILE, WIDTH, and MODE' \
	  '  test-core                   same as test' \
	  '  test-cores                  test all RC16 profiles and widths' \
	  '  test-serial                 test parameterized XLEN, W, PROFILE, MODE' \
	  '  test-serial-all             test all parameterized serial configurations' \
	  '  test-serial-jalz            test zero-page calls on all serial cores' \
	  '  test-wide                   test full-width XLEN, PROFILE, MDU, MODE' \
	  '  test-wide-all               test all ten full-width configurations' \
	  '  test-wide-irq-all           sweep interrupts across full-width instructions' \
	  '  test-extension              test EXTENSION and MODE' \
	  '  test-extensions             test all arithmetic extensions' \
	  '  test-nano                   test Nano, including JALZ' \
	  '  test-nano-jalz              test Nano zero-page calls and returns' \
	  '  test-nano-ecp5              test structural ECP5 Nano against Nano' \
	  '  fuzz-nano-ecp5              compare structural ECP5 Nano with the ISS' \
	  '  measure-nano-ecp5           ECP5 Nano area and 128-seed timing' \
	  '  test-nano-ecp5-ram          test Nano with shared code, data and RF EBR' \
	  '  fuzz-nano-ecp5-ram          compare single-EBR Nano with the ISS' \
	  '  measure-nano-ecp5-ram       single-EBR Nano area and 128-seed timing' \
	  '  test-fast                   test XLEN, MEMORY and MULTIPLIER' \
	  '  test-fast-word              test the RC32 Fast word port and fetch queue' \
	  '  test-fast-a3                test RC32 Fast A3 pipeline, writeback and IRQ' \
	  '  test-fast-all               test all fast-core variants' \
	  '  test-fast-irq-all           sweep IRQ timing across all Fast variants' \
	  '  test-hf                     check RC32 HF pipeline, extensions and IRQ timing' \
	  '  fuzz-hf                     compare RC32 HF to the ISS with memory stalls' \
	  '  test-cached                  test XLEN and MEMORY with DSP Cached' \
	  '  test-cached-all              test RC16/RC32 Cached caches and pipeline' \
	  '  test-cached-models           compare RC32 ISS and Verilator timing traces' \
	  '  test-cached-extensions       test independent Cached MULLHU/VSH options' \
	  '  test-cached-latency          check immediate and variable shift timing' \
	  '  test-cached-irq-all          sweep IRQ timing across RC16/RC32 Cached' \
	  '  test-cached-pipeline         run Cached split-memory pipeline checks' \
	  '  test-cached-hits             check warmed Cached cache-hit timing' \
	  '  test-cached-address          check full-address caching and code coherence' \
	  '  test-cached-sram             check Cached low-address SRAM timing and hazards' \
	  '  test-cache                   run Cached cache checks' \
	  '  test-sdram / fuzz-sdram       test both board SDRAM controllers and cache access' \
	  '  test-sdram-bench / fuzz-sdram-bench  test queued SDRAM traffic on both boards' \
	  '  test-sdram-bridge / fuzz-sdram-bridge  test SDRAM bridge clock crossing' \
	  '  test-funnel                 test interrupt funneling' \
	  '  test-peripherals            test timer and interrupt peripherals' \
	  '  test-rc32                   test and fuzz RC32 Min, Sys, and Full' \
	  '  test-nano-application       build/run riscc.mk Nano application' \
	  '  test-rc32-application       build/run riscc.mk RC32 application' \
	  '  test-isa                    test every supported ISA instruction' \
	  '  test-high-address           test RC16 execution near 0x8000/0xfffe' \
	  '  test-rtl                    run the complete RTL regression' \
	  '  test-all                    run all deterministic correctness tests' \
	  '  fuzz                        fuzz RC16 and Nano' \
	  '  fuzz-rc32                   fuzz RC32' \
	  '  fuzz-serial / fuzz-serial32  fuzz parameterized RC16 / RC32' \
	  '  fuzz-wide / fuzz-wide32      fuzz full-width RC16 / RC32, including MDU' \
	  '  fuzz-fast / fuzz-fast32     fuzz RC16 / RC32 Fast' \
	  '  fuzz-cached / fuzz-cached32 fuzz RC16 / RC32 DSP Cached' \
	  '  fuzz-cached-extensions      fuzz optional Cached MULLHU/VSH combinations' \
	  '  fuzz-all                    run all fuzz campaigns' \
	  '  trace                       trace PROFILE and WIDTH' \
	  '  trace-nano                  trace Nano' \
	  '  trace-rc32                  trace RC32 PROFILE and WIDTH' \
	  '  bench                       run matching RC16 and RC32 core benchmarks' \
	  '  bench-rc16 / bench-rc32      run one architecture benchmark' \
	  '  bench-fast32                run the RC32 kernels on Fast' \
	  '  bench-cached                benchmark the Cached core' \
	  '  cached-model-images         build eight RC32 C benchmarks for timing models' \
	  '  bench-cached-models         compare RC32 architectures across four suites' \
	  '  bench-serial                run parameterized RC16 Full benchmarks' \
	  '  check-regressions           enforce size/cycle/ECP5 PPA limits' \
	  '' \
	  'Compiler and libraries' \
	  '  compiler-smoke              compiler smoke tests in ISS and RTL' \
	  '  compiler-stdio              stdio UART test' \
	  '  compiler-irqs               compiler interrupt tests' \
	  '  test-os-iss                 OS runtime unit tests on RC16/RC32 Sys and Full, ISS only' \
	  '  test-os                     OS ISS tests plus preemption on RTL' \
	  '  compiler-smoke-matrix       smoke tests at O0, O2, and Os' \
	  '  compiler-features           C and ABI feature tests' \
	  '  compiler-features-rtl       feature tests on Nano RTL' \
	  '  compiler-benchmarks         C benchmarks in ISS (RISCC_XLEN=16/32)' \
	  '  compiler-benchmarks-rtl     C benchmark cycles on Full/Fast/Cached' \
	  '  benchmark-tables            measure images and generate Markdown (BENCHMARK_ARGS=...)' \
	  '  benchmark-report            regenerate from BENCHMARK_ROOT; optional BENCHMARK_BASELINE' \
	  '  coremark                   RC32 CoreMark CRC checks and RTL cycle measurements' \
	  '  coremark-full32            CoreMark on the base RC32 Full /32 core' \
	  '  test-benchmark-fixture     Full /32 SRAM, UART and clock coherence checks' \
	  '  coremark-iss               CoreMark correctness in the instruction simulator' \
	  '  dhrystone                  RC32 Full MULLHU Dhrystone RTL comparison' \
	  '  embench                    RC32 Embench verification, throughput and binary sizes' \
	  '  embench-full32             Embench on the base RC32 Full /32 core' \
	  '  embench-iss                Embench correctness in the instruction simulator' \
	  '  embench-size               common-compiler RC32, RISC-V and Arm binary sizes' \
	  '  compiler-float              floating-point compiler tests' \
	  '  compiler-profiles           feature tests for every profile' \
	  '  compiler-libc               libc tests' \
	  '  compiler-libm               libm tests' \
	  '  compiler-libc-size          report and check libc size' \
	  '  compiler-nano               Nano compiler and library tests' \
	  '  compiler-cpp                freestanding C++ matrix and policy' \
	  '  check-llvm-mc-encodings     compare assembler encodings' \
	  '  check-rc32-mc-encodings     compare RC32 encodings' \
	  '  check-llvm-riscc            run LLVM RISC-C lit tests' \
	  '  test-compiler               run the compiler/runtime regression' \
	  '  test-runtime                differential integer and floating-point tests' \
	  '' \
	  'FPGA measurements' \
	  '  area                        Lattice area tables' \
	  '  area-lattice                Lattice area tables' \
	  '  area-agilex                 Agilex area table' \
	  '  area-all                    all area tables' \
	  '  fmax                        Lattice Fmax tables' \
	  '  fmax-lattice                Lattice Fmax tables' \
	  '  fmax-agilex                 Agilex Fmax table' \
	  '  fmax-all                    all Fmax tables' \
	  '  test-jalz-cores             test Wide, Fast and Cached zero-page calls' \
	  '  measure-cached-extensions   ECP5 area/timing for Cached MULLHU/VSH options' \
	  '  characterize-agilex         characterize AGILEX_FAMILY' \
	  '  tables-lattice              tuned Lattice area, Fmax, and benchmarks' \
	  '  tables-serial               ECP5 sweep of parameterized serial cores' \
	  '  tables                      all FPGA tables and benchmarks' \
	  '' \
	  'Boards' \
	  '  test-nano-edid              simulate Nano bit-banged DDC and UART on Icepi Zero' \
	  '  icepi-zero-nano-edid-bit    build the single-EBR Nano EDID reader' \
	  '  icepi-zero-demo-bin         Icepi Zero demo firmware' \
	  '  icepi-zero-demo-iss         run the demo in the ISS' \
	  '  icepi-zero-demo-iss-test    check the demo banner and threaded UART echo' \
	  '  icepi-zero-demo-rtlsim      run the demo in RTL simulation' \
	  '  icepi-zero-demo-json        synthesize the Icepi Zero demo' \
	  '  icepi-zero-demo-bit         build the Icepi Zero bitstream' \
	  '  icepi-zero-test-bit         build the SoC SDRAM test bitstream' \
	  '  icepi-zero-video-test-bit   build the video-test bitstream' \
	  '  atum-a3-demo-bin            Atum A3 Nano demo firmware' \
	  '  atum-a3-demo-iss            run the demo in the ISS' \
	  '  atum-a3-demo-rtlsim         run the demo in RTL simulation' \
	  '  atum-a3-demo                build the Atum A3 Nano image' \
	  '  atum-a3-test                build the SoC SDRAM test image' \
	  '  de23-lite-demo             build the DE23-Lite image' \
	  '  de23-lite-demo-rtlsim      simulate the DE23-Lite demo' \
	  '  de23-lite-test             build the DE23-Lite SDRAM test image' \
	  '' \
	  'Utilities' \
	  '  version                     print the RISC-C version' \
	  '  check-version               compare VERSION with the ISA manual' \
	  '  help                        show this list' \
	  '' \
	  'Selections' \
	  '  PROFILE=nano|min|sys|full   default: full' \
	  '  WIDTH=1|2|4|8|16           default: 16' \
	  '  XLEN=16|32 MDU=0|1|2       full-width core: base / MULLHU / MULLHU+DIVREMU' \
	  '  MODE=native|ecp5-lutram|ecp5-block' \
	  '  EXTENSION=mullhu|muldiv     default: muldiv' \
	  '  MEMORY=ecp5-block|agilex' \
	  '  MULTIPLIER=soft|dsp         default: dsp' \
	  '  TUNE_SEEDS=N                seeds searched by tables-lattice (default: 1)' \
	  '  QUARTUS_SH=/path/quartus_sh required for Agilex targets'

clean:
	rm -rf __pycache__ tools/build
	@if test -d build; then \
	  find build -mindepth 1 -maxdepth 1 ! -name llvm-riscc ! -name firmware \
	    -exec rm -rf {} +; \
	fi

distclean: clean
	rm -rf build/llvm-riscc build/firmware
