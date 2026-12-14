# Pinned, standalone Embench workloads; opt in separately from test-all.
EMBENCH_OPT ?= -O2
EMBENCH_SCALE ?= 1
EMBENCH_WARMUP ?= 1
EMBENCH_MAX_CYCLES ?= 500000000
EMBENCH_MAX_INSNS ?= 500000000
EMBENCH_TIMEOUT ?= 300
EMBENCH_CYCLE_BASE ?= 0
EMBENCH_SIZE_JOBS ?= 8
EMBENCH_UNICORN_PATH ?= build/embench/python
EMBENCH_SOURCE := external/embench
EMBENCH_PORT := test/compiler/embench
EMBENCH_BENCHMARKS := aha-mont64 crc32 depthconv edn huffbench matmult-int \
	md5sum nettle-aes nettle-sha256 nsichneu picojpeg qrduino sglib-combined \
	slre statemate tarfind ud wikisort xgboost
EMBENCH_SELECTED ?= $(EMBENCH_BENCHMARKS)
ifneq ($(filter-out $(EMBENCH_BENCHMARKS),$(EMBENCH_SELECTED)),)
$(error Unknown EMBENCH_SELECTED workload: $(filter-out $(EMBENCH_BENCHMARKS),$(EMBENCH_SELECTED)))
endif
ifeq ($(filter $(EMBENCH_OPT),-O0 -O1 -O2 -O3 -Os -Oz),)
$(error EMBENCH_OPT must be -O0, -O1, -O2, -O3, -Os or -Oz)
endif
EMBENCH_FULL32_BUILD ?= build/embench/full32/$(patsubst -%,%,$(EMBENCH_OPT))/scale$(EMBENCH_SCALE)-warm$(EMBENCH_WARMUP)
EMBENCH_FEATURES := $(strip $(RISCC_TARGET_FEATURES))
EMBENCH_FEATURE_ARGS := $(if $(filter mulhu mdu,$(EMBENCH_FEATURES)),--mulhu,) \
	$(if $(filter adds,$(EMBENCH_FEATURES)),--adds,) \
	$(if $(filter vsh,$(EMBENCH_FEATURES)),--vsh,)
EMBENCH_RTL_MULH := $(if $(filter mulhu mdu,$(EMBENCH_FEATURES)),1,0)
EMBENCH_RTL_ADDS := $(if $(filter adds,$(EMBENCH_FEATURES)),1,0)
EMBENCH_RTL_VSH := $(if $(filter vsh,$(EMBENCH_FEATURES)),1,0)
EMBENCH_RTL_FEATURE_TAG := $(subst $(RISCC_FEATURE_SPACE),-,$(strip \
	$(if $(filter 1,$(EMBENCH_RTL_MULH)),mulhu) \
	$(if $(filter 1,$(EMBENCH_RTL_ADDS)),adds) \
	$(if $(filter 1,$(EMBENCH_RTL_VSH)),vsh)))
EMBENCH_BUILD := build/embench/rc32/$(patsubst -%,%,$(EMBENCH_OPT))$(if $(filter 1,$(EMBENCH_RTL_VSH)),/$(EMBENCH_RTL_FEATURE_TAG))/scale$(EMBENCH_SCALE)-warm$(EMBENCH_WARMUP)
EMBENCH_RTL_DIR := build/coremark/rtl/btb32$(if $(EMBENCH_RTL_FEATURE_TAG),/$(EMBENCH_RTL_FEATURE_TAG))
EMBENCH_RTL_TBS := $(foreach cached,0 1,$(EMBENCH_RTL_DIR)/$(cached)/Vriscc_coremark_tb)
# Read the tracked manifest, so a first build works before sources are fetched.
EMBENCH_FILES := $(shell $(PYTHON) -c 'import json; print(" ".join(json.load(open("$(EMBENCH_SOURCE)/UPSTREAM.json"))["files"]))')
EMBENCH_HEADERS := $(addprefix $(EMBENCH_SOURCE)/,$(filter %.h,$(EMBENCH_FILES)))
EMBENCH_RULES := Makefile mk/embench.mk mk/firmware.mk $(EMBENCH_SOURCE)/UPSTREAM.json
EMBENCH_CFLAGS := $(filter-out -O%,$(RISCC_CFLAGS)) $(EMBENCH_OPT) -std=c11 \
	-I$(EMBENCH_SOURCE)/support -Ifirmware/include \
	-DGLOBAL_SCALE_FACTOR=$(EMBENCH_SCALE) -DWARMUP_HEAT=$(EMBENCH_WARMUP)
EMBENCH_IMAGES := $(addsuffix /embench.bin,$(addprefix $(EMBENCH_BUILD)/,$(EMBENCH_SELECTED)))
EMBENCH_RUN_ARGS := --build-dir $(EMBENCH_BUILD) --benchmarks $(EMBENCH_SELECTED) \
	--compiler $(abspath $(RISCC_CLANG)) --size-tool $(abspath $(LLVM_BIN)/llvm-size) \
	--optimization=$(EMBENCH_OPT) --library-optimization=$(RISCC_LIB_OPT) \
	--cflags='$(RISCC_TARGET_FLAGS) $(EMBENCH_CFLAGS)' \
	--ldflags='$(RISCC_TARGET_FLAGS) $(RISCC_LDFLAGS) -fuse-ld=lld -nostdlib -Wl,-T,$(abspath $(EMBENCH_PORT)/link.ld)' \
	--scale $(EMBENCH_SCALE) --warmup $(EMBENCH_WARMUP) \
	--max-cycles $(EMBENCH_MAX_CYCLES) --max-insns $(EMBENCH_MAX_INSNS) \
	--timeout $(EMBENCH_TIMEOUT) --cycle-base $(EMBENCH_CYCLE_BASE) \
	$(EMBENCH_FEATURE_ARGS)

EMBENCH_BENCHMARK_GOALS := embench-build32 embench-iss32 embench-rtl32
ifneq ($(filter $(EMBENCH_BENCHMARK_GOALS),$(MAKECMDGOALS)),)
ifneq ($(filter mdu,$(RISCC_TARGET_FEATURES)),)
$(error Embench benchmark targets do not accept mdu; select RISCC_TARGET_FEATURES=mulhu)
endif
endif

.PHONY: embench embench-build embench-iss embench-size embench-fetch embench-check \
	embench-build32 embench-iss32 embench-rtl32 embench-config-force
embench: embench-check
	+$(MAKE) RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES='$(RISCC_BENCHMARK_FEATURES)' \
	  RISCC_LIB_OPT=$(EMBENCH_OPT) embench-rtl32
embench-build: embench-fetch
	+$(MAKE) RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES='$(RISCC_BENCHMARK_FEATURES)' \
	  RISCC_LIB_OPT=$(EMBENCH_OPT) embench-build32
embench-full32: embench-check
	+$(MAKE) RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES= \
	  RISCC_LIB_OPT=$(EMBENCH_OPT) EMBENCH_BUILD=$(EMBENCH_FULL32_BUILD) \
	  embench-full32-rtl32
embench-iss: embench-check
	+$(MAKE) RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES='$(RISCC_BENCHMARK_FEATURES)' \
	  RISCC_LIB_OPT=$(EMBENCH_OPT) embench-iss32
# Extend the existing LLVM tree; keep its configuration, objects and ccache.
embench-size: embench-fetch $(LLVM_CACHE) $(RISCC_SIM)
	$(CMAKE) -S $(LLVM_SOURCE) -B $(LLVM_BUILD) \
	  '-DLLVM_TARGETS_TO_BUILD=ARM;RISCV' -DLLVM_EXPERIMENTAL_TARGETS_TO_BUILD=RISCC
	$(CMAKE) --build $(LLVM_BUILD) --target clang lld llvm-ar llvm-objcopy llvm-size llvm-nm llvm-objdump \
	  --parallel $(RISCC_BUILD_JOBS)
	+$(MAKE) RISCC_TOOLCHAIN_READY=1 EMBENCH_OPT=-O2 embench-build
	+$(MAKE) RISCC_TOOLCHAIN_READY=1 EMBENCH_OPT=-Os embench-build
	$(PYTHON) tools/compare_embench_size.py --benchmarks $(EMBENCH_SELECTED) \
	  --jobs $(EMBENCH_SIZE_JOBS) --unicorn-path $(EMBENCH_UNICORN_PATH)
embench-fetch:
	$(PYTHON) tools/fetch_embench.py
embench-check: embench-fetch
	$(PYTHON) tools/test_fetch_embench.py
	$(PYTHON) tools/test_embench.py

$(addprefix $(EMBENCH_SOURCE)/,$(EMBENCH_FILES)): | embench-fetch
	@test -f $@

ifeq ($(RISCC_XLEN):$(PROFILE),32:full)
# The stamp changes only when options change, preserving incremental builds.
$(EMBENCH_BUILD)/config.txt: embench-config-force
	@mkdir -p $(@D)
	@printf '%s\n' '$(RISCC_TARGET_FLAGS) $(EMBENCH_CFLAGS)' '$(RISCC_LDFLAGS)' '$(RISCC_LIB_OPT)' '$(RISCC_BUILD_VFORMAT)' > $@.tmp
	@cmp -s $@.tmp $@ || cp $@.tmp $@
	@rm $@.tmp

$(EMBENCH_BUILD)/upstream-main.o: $(EMBENCH_SOURCE)/support/main.c \
		$(EMBENCH_HEADERS) $(LIBC_HEADERS) $(EMBENCH_RULES) $(EMBENCH_BUILD)/config.txt $(RISCC_CLANG)
	@mkdir -p $(@D)
	$(if $(CCACHE),$(CCACHE) )$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(EMBENCH_CFLAGS) \
	  -Dmain=embench_main -c $< -o $@
$(EMBENCH_BUILD)/beebsc.o: $(EMBENCH_SOURCE)/support/beebsc.c \
		$(EMBENCH_HEADERS) $(LIBC_HEADERS) $(EMBENCH_RULES) $(EMBENCH_BUILD)/config.txt $(RISCC_CLANG)
	@mkdir -p $(@D)
	$(if $(CCACHE),$(CCACHE) )$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(EMBENCH_CFLAGS) -c $< -o $@
$(EMBENCH_BUILD)/boardsupport.o: $(EMBENCH_PORT)/boardsupport.c \
		$(EMBENCH_HEADERS) $(LIBC_HEADERS) $(EMBENCH_RULES) $(EMBENCH_BUILD)/config.txt $(RISCC_CLANG)
	@mkdir -p $(@D)
	$(if $(CCACHE),$(CCACHE) )$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(EMBENCH_CFLAGS) -c $< -o $@

define EMBENCH_BENCHMARK
EMBENCH_OBJS_$(1) := $(patsubst $(EMBENCH_SOURCE)/src/$(1)/%.c,$(EMBENCH_BUILD)/$(1)/%.o,$(addprefix $(EMBENCH_SOURCE)/,$(filter src/$(1)/%.c,$(EMBENCH_FILES))))
$(EMBENCH_BUILD)/$(1)/%.o: $(EMBENCH_SOURCE)/src/$(1)/%.c \
		$(EMBENCH_HEADERS) $(LIBC_HEADERS) $(EMBENCH_RULES) $(EMBENCH_BUILD)/config.txt $(RISCC_CLANG)
	@mkdir -p $$(@D)
	$(if $(CCACHE),$(CCACHE) )$$(RISCC_CLANG) $$(RISCC_TARGET_FLAGS) $$(EMBENCH_CFLAGS) -c $$< -o $$@
$(EMBENCH_BUILD)/$(1)/embench.elf: $$(FW_VECTORS) $$(FW_CRT0) \
		$$(EMBENCH_OBJS_$(1)) $(addprefix $(EMBENCH_BUILD)/,upstream-main.o beebsc.o boardsupport.o) \
		$$(FW_LIBS) $(EMBENCH_PORT)/link.ld $(EMBENCH_BUILD)/config.txt $$(RISCC_LLD)
	$$(RISCC_CLANG) $$(RISCC_TARGET_FLAGS) $$(RISCC_LDFLAGS) -fuse-ld=lld -nostdlib \
	  -Wl,-T,$$(abspath $(EMBENCH_PORT)/link.ld) -Wl,-Map,$$(@:.elf=.map) \
	  $$(filter %.o,$$^) $$(FW_LIBS) -o $$@
$(EMBENCH_BUILD)/$(1)/embench.bin: $(EMBENCH_BUILD)/$(1)/embench.elf $$(RISCC_OBJCOPY)
	$$(RISCC_OBJCOPY) -O binary $$< $$@
endef
$(foreach benchmark,$(EMBENCH_BENCHMARKS),$(eval $(call EMBENCH_BENCHMARK,$(benchmark))))

embench-build32: $(EMBENCH_IMAGES)
embench-iss32: $(EMBENCH_IMAGES) $(RISCC_SIM)
	$(PYTHON) tools/run_embench.py $(EMBENCH_RUN_ARGS) --iss $(RISCC_SIM) \
	  --output $(EMBENCH_BUILD)/results-iss.json
# Share CoreMark's checked 32-entry BTB, block-RF, one-clock SRAM fixture.
embench-rtl32: $(EMBENCH_IMAGES) $(EMBENCH_RTL_TBS)
	$(PYTHON) tools/run_embench.py $(EMBENCH_RUN_ARGS) \
	  --rtl sram=$(EMBENCH_RTL_DIR)/0/Vriscc_coremark_tb \
	  --rtl cached=$(EMBENCH_RTL_DIR)/1/Vriscc_coremark_tb \
	  --output $(EMBENCH_BUILD)/results-rtl.json
embench-full32-rtl32: $(EMBENCH_IMAGES) $(FULL32_BENCHMARK_TB)
	$(PYTHON) tools/run_embench.py $(EMBENCH_RUN_ARGS) \
	  --rtl full32=$(FULL32_BENCHMARK_TB) \
	  --output $(EMBENCH_BUILD)/results-rtl.json
else
embench-build32 embench-iss32 embench-rtl32 embench-full32-rtl32:
	@echo 'Use embench, embench-build or embench-iss (RC32 Full)' >&2
	@exit 2
endif

.PHONY: embench-full32 embench-full32-rtl32
