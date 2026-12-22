MEASURE_RULES := Makefile mk/measure.mk

REGRESSION_LIMITS := test/regression_limits.json
REGRESSION_CHECK := tools/check_regression_limits.py
REGRESSION_TBS := \
	$(foreach width,$(WIDTHS),build/test/rc16/native/full/$(width)/tb) \
	build/test/nano/tb \
	$(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS),build/test/$(pipeline)/ecp5-block/$(multiplier)/tb))
REGRESSION_PPA := \
	build/area/ecp5-block/rc16/sys/2.lut \
	build/area/ecp5-block/rc32/sys/2.lut \
	$(foreach width,$(WIDTHS),build/area/ecp5-block/rc32/full/$(width).lut) \
	build/area/ecp5-block/nano.lut \
	$(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS), \
	  $(foreach rf,block timed,build/area/ecp5-$(rf)/$(pipeline)/$(multiplier).resources))) \
	build/fmax/ecp5/rc16/sys/2.mhz \
	build/fmax/ecp5/rc32/sys/2.mhz \
	$(foreach width,$(WIDTHS),build/fmax/ecp5/rc32/full/$(width).mhz) \
	build/fmax/ecp5/nano.mhz \
	$(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS),build/fmax/ecp5/$(pipeline)/$(multiplier).mhz)) \
	$(foreach pipeline,$(CACHED_PIPELINES),build/fmax/ecp5/$(pipeline)/dsp.mhz)


# Wide uses the same mapping for both RFs and timing.
WIDE32_PROFILES := $(RC32_PROFILES) $(EXTENSIONS)
WIDE32_RECIPE_min := compact-dch
WIDE32_RECIPE_sys := compact-dc2
WIDE32_RECIPE_full := compact-balanced
WIDE32_RECIPE_mullhu := compact-dc2x2
WIDE32_RECIPE_muldiv := compact-dch
wide32_profile = $(if $(filter $(EXTENSIONS),$(1)),full,$(1))
wide32_mdu = $(or $(EXTENSION_MDU_$(1)),0)
wide32_params = $(call wide_yosys_params,32,$(call wide32_profile,$(1)),$(call wide32_mdu,$(1)))
# The compact recipes share the same ECP5 techmap and equivalence check.
AREA_RECIPE_OPTIONS_compact := compact
AREA_RECIPE_OPTIONS_refactor := compact-refactor
AREA_RECIPE_OPTIONS_rewrite := compact-rewrite
AREA_RECIPE_OPTIONS_dc2 := compact-dc2
AREA_RECIPE_OPTIONS_balance := compact-balance
AREA_RECIPE_OPTIONS_default :=
AREA_RECIPE_OPTIONS_dff := -dff
AREA_RECIPE_OPTIONS_abc2 := -abc2
AREA_RECIPE_OPTIONS_abc2-dff := -abc2 -dff
AREA_RECIPE_OPTIONS_abc9 := -abc9
AREA_RECIPE_OPTIONS_noccu2 := -noccu2
AREA_RECIPE_OPTIONS_noccu2-dff := -noccu2 -dff
AREA_RECIPE_OPTIONS_abc2-noccu2 := -abc2 -noccu2
AREA_RECIPE_OPTIONS_abc2-noccu2-dff := -abc2 -noccu2 -dff
AREA_RECIPE_OPTIONS_timed := compact-timed
AREA_RECIPE_OPTIONS_timed2 := compact-timed2
AREA_RECIPE_OPTIONS_dc2x2 := compact-dc2x2
AREA_RECIPE_OPTIONS_balanced := compact-balanced
AREA_RECIPE_OPTIONS_dch := compact-dch

# Compact area/timing recipes selected using fixed seeds 1–32.
# Columns are W=1, 2, 4, 8, 16. RC16 /16 uses the Wide implementation.
# RC32 Wide has separate /32 targets below.
SERIAL_WIDTH_INDEX_1 := 1
SERIAL_WIDTH_INDEX_2 := 2
SERIAL_WIDTH_INDEX_4 := 3
SERIAL_WIDTH_INDEX_8 := 4
SERIAL_WIDTH_INDEX_16 := 5
SERIAL_RECIPES_ecp5-block_16_min := dc2x2 timed2 dc2x2 dch timed2
SERIAL_RECIPES_ecp5-block_16_sys := refactor refactor rewrite balanced timed2
SERIAL_RECIPES_ecp5-block_16_full := dc2x2 balance compact refactor timed
SERIAL_RECIPES_ecp5-block_32_min := dc2 dc2x2 rewrite balanced balanced
SERIAL_RECIPES_ecp5-block_32_sys := refactor balance rewrite balanced rewrite
SERIAL_RECIPES_ecp5-block_32_full := compact refactor dch dch balanced
SERIAL_RECIPES_ecp5-lutram_16_min := compact compact compact dch timed2
SERIAL_RECIPES_ecp5-lutram_16_sys := rewrite refactor rewrite balanced timed2
SERIAL_RECIPES_ecp5-lutram_16_full := refactor refactor compact dc2 timed
SERIAL_RECIPES_ecp5-lutram_32_min := dc2 dc2 refactor balanced balanced
SERIAL_RECIPES_ecp5-lutram_32_sys := dc2 balance balance balanced balanced
SERIAL_RECIPES_ecp5-lutram_32_full := dch dc2 dc2 compact refactor
SERIAL_WIDE_PLACEMENT := --placer sa --starttemp 2 --tmg-ripup
# RC32 Wide Min does not reliably complete the 32-seed sweep with SA.
WIDE32_PLACEMENT_min := --placer-heap-alpha 0.12 --placer-heap-timingweight 120 --tmg-ripup
serial_recipe = $(word $(SERIAL_WIDTH_INDEX_$(4)),$(SERIAL_RECIPES_$(1)_$(2)_$(3)))
serial_options = $(AREA_RECIPE_OPTIONS_$(call serial_recipe,$(1),$(2),$(3),$(4)))
rc16_area_options = $(call serial_options,$(1),16,$(2),$(3))
rc32_area_options = $(call serial_options,$(1),32,$(2),$(3))
PIPELINE_TARGET_MHZ := 67
# Fast: measure both RF areas and route the LUTRAM mapping. Drive timing
# rip-up above the acceptance floor; check the final routed clock below.
# Columns: block RF, LUTRAM RF, timed LUTRAM, heap weight, alpha, route MHz.
# flow* selects ABC9 with an optional cut limit; other names use AREA_RECIPE_OPTIONS.
FAST_RECIPE_fast_dsp    := flow2-12 flow-4   flow2-5  100 0.4  122
FAST_RECIPE_fast_soft   := flow-4   flow2-4  flow2-4  220 0.12 120
FAST_RECIPE_fast32_dsp  := abc2     flow-4   flow-4   140 0.2  102
FAST_RECIPE_fast32_soft := abc2     flow2-6  flow2-8  100 0.12 100
FAST_COLUMN_block := 1
FAST_COLUMN_lutram := 2
FAST_COLUMN_timed := 3
fast_abc9 = scratchpad -copy abc9.script.$(firstword $(1)) abc9.script; \
  $(if $(word 2,$(1)),scratchpad -set abc9.if.C $(word 2,$(1));)
fast_recipe = $(word $(FAST_COLUMN_$(3)),$(FAST_RECIPE_$(1)_$(2)))
fast_options = $(if $(filter flow%,$(1)),-abc9,$(AREA_RECIPE_OPTIONS_$(1)))
fast_setup = $(if $(filter flow%,$(1)),$(call fast_abc9,$(subst -, ,$(1))))

# Cached: both caches and the fixed distributed RF are included. Columns:
# minimum-area recipe, timed recipe, heap timing weight, placement/router options.
CACHED_MULTIPLIERS := dsp
CACHED_MEASURE_RTL := $(abspath rtl/riscc_cached.v rtl/riscc_pipeline_shared.v)
CACHED_EXTENSIONS := mullhu vsh mullhu-vsh adds mullhu-adds mullhu-vsh-adds
CACHED_RECIPE_cached_dsp              := abc2-dff abc2-dff 220 --tmg-ripup
CACHED_RECIPE_cached_mullhu           := abc2-dff dff      130
CACHED_RECIPE_cached_vsh              := dff      dff       60 --placer-heap-alpha 0.4
CACHED_RECIPE_cached_mullhu-vsh       := dff      dff      220 --placer-heap-alpha 0.4
CACHED_RECIPE_cached_adds             := default  abc2-dff  75 --tmg-ripup
CACHED_RECIPE_cached_mullhu-adds      := abc2-dff abc2     120
CACHED_RECIPE_cached_mullhu-vsh-adds  := default  default   60 --tmg-ripup
CACHED_RECIPE_cached32_dsp            := default  default   75 --tmg-ripup
CACHED_RECIPE_cached32_mullhu         := default  abc2-dff  80
CACHED_RECIPE_cached32_vsh            := default  abc2     220
CACHED_RECIPE_cached32_mullhu-vsh     := dff      abc2-dff  95
CACHED_RECIPE_cached32_adds           := dff      abc2     300 --placer-heap-alpha 0.5
CACHED_RECIPE_cached32_mullhu-adds    := default  abc2     200
CACHED_RECIPE_cached32_mullhu-vsh-adds := default  default  100 --tmg-ripup
cached_options = $(AREA_RECIPE_OPTIONS_$(word $(if $(filter timed,$(3)),2,1),$(CACHED_RECIPE_$(1)_$(2))))
cached_placement = --placer-heap-timingweight $(wordlist 3,5,$(CACHED_RECIPE_$(1)_$(2)))
cached_mullhu = $(if $(findstring mullhu,$(1)),1,0)
cached_vsh = $(if $(findstring vsh,$(1)),1,0)
cached_adds = $(if $(findstring adds,$(1)),1,0)

# Agilex tables consume only generated Quartus results. Published snapshots
# belong in the hardware documentation, not in build logic.
AGILEX_CHARACTERIZE_DIR := build/agilex
AGILEX_RESULTS := $(AGILEX_CHARACTERIZE_DIR)/results.tsv
AGILEX_REPORT := tools/agilex_results.py
AGILEX_CHARACTERIZE := tools/agilex_core_characterize.py
# Fitter memory peaks are independent of the Make job budget. Keep projects
# sequential unless the caller explicitly requests concurrent fits.
AGILEX_PARALLEL_CONFIGS ?= 1
AREA_RTL := $(wildcard rtl/riscc*.v rtl/riscc*.vh)
AGILEX_RTL := $(AREA_RTL) $(RTL_TEST_DIR)/riscc_fmax_top.v $(TRACE_RTL)

$(AGILEX_RESULTS): $(AGILEX_CHARACTERIZE) $(AGILEX_RTL) $(MEASURE_RULES)
	$(PYTHON) $(AGILEX_CHARACTERIZE) \
	  --quartus "$(QUARTUS_SH)" --out $(AGILEX_CHARACTERIZE_DIR) \
	  --family all --jobs $(RISCC_BUILD_JOBS) \
	  --parallel-configs $(AGILEX_PARALLEL_CONFIGS)

characterize-agilex:
	$(PYTHON) $(AGILEX_CHARACTERIZE) \
	  --quartus "$(QUARTUS_SH)" --out $(AGILEX_CHARACTERIZE_DIR) \
	  --family $(AGILEX_FAMILY) --jobs $(RISCC_BUILD_JOBS) \
	  --parallel-configs $(AGILEX_PARALLEL_CONFIGS)

AREA_TARGETS := ecp5-block ecp5-lutram
ECP5_AREA_TARGETS := ecp5-block ecp5-lutram
AGILEX_FAMILY ?= all

SYNTH_OPTIONS_ecp5_soft :=
SYNTH_OPTIONS_ecp5_dsp :=

ECP5_LUT_AWK = '$$1 == "LUT4" { lut = $$2 } \
	$$1 == "CCU2C" { carry = $$2 } \
	$$1 == "TRELLIS_DPR16X4" { ram = $$2 } \
	END { print lut + 2 * carry + 6 * ram }'
ECP5_RESOURCE_AWK = '$$1 == "LUT4" { lut = $$2 } \
	$$1 == "CCU2C" { carry = $$2 } \
	$$1 == "MULT18X18D" { dsp = $$2 } \
	$$1 == "TRELLIS_DPR16X4" { ram = $$2 } \
	$$1 == "DP16KD" { ebr = $$2 } \
	END { print lut + 2 * carry + 6 * ram, lut + 0, 2 * carry, \
	       4 * ram, 2 * ram, dsp + 0, ebr + 0 }'

# A DPR16X4 occupies four RAM LUT sites and two RAMW sites, hence 6*r.
# ECP5_LUT_AREA(output, sources, setup, synthesis_options, top)
define ECP5_LUT_AREA
$(1): $$(AREA_RTL) $(MEASURE_RULES)
	@mkdir -p $$(@D)
ifneq ($(filter compact%,$(4)),)
	@$$(call compact_synth,$(2),$(strip $(5)),,$(3),$(strip $(4)))
	@awk $$(ECP5_LUT_AWK) $$@.log > $$@
else
	@$$(YOSYS) -p "read_verilog $(2); $(3) synth_ecp5 $(4) -top $(5) -nowidelut; stat" \
	  2>/dev/null | awk $$(ECP5_LUT_AWK) > $$@
endif
endef

$(foreach target,$(ECP5_AREA_TARGETS), \
  $(foreach profile,$(RC16_PROFILES), \
    $(foreach width,$(WIDTHS), \
  $(eval $(call ECP5_LUT_AREA,build/area/$(target)/rc16/$(profile)/$(width).lut, \
    $(RF_DEFINES_$(target)) $(call rc16_source,$(width),$(profile)), \
    $(call rc16_yosys_width,$(width),$(profile)),$(call rc16_area_options,$(target),$(profile),$(width)), \
    $(call rc16_top,$(width),$(profile)))))))

# Shared by Nano and compact Serial/Wide recipes.
ABC_compact := +strash;dch,-f;if,-a,-C,16,-F,2,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-timed := +strash;dc2;dch;if,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-timed2 := +strash;dc2;dc2;dch,-f;if,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-dc2x2 := +strash;dc2;dc2;dch,-f;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-balanced := +strash;balance;dch,-f;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-dch := +strash;dch;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-refactor := +strash;refactor;dch;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-rewrite := +strash;balance;rewrite;refactor;balance;rewrite;dch,-f;if,-a,-C,8,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-dc2 := +strash;dc2;dch,-f;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
ABC_compact-balance := +strash;rewrite;balance;dch;if,-a,-C,16,-F,4,-A,2;mfs2;lutpack,-S,1;cec
# compact_synth(sources, top, output_commands, parameter_setup, recipe)
define compact_synth
$(YOSYS) -p "read_verilog $(1); $(4) \
  synth_ecp5 -top $(2) -nowidelut -dff -run :map_luts; \
  techmap -map +/ecp5/latches_map.v; \
  abc -dff -lut 4 -script $(ABC_$(or $(5),compact)); clean; \
  synth_ecp5 -top $(2) -nowidelut -run map_cells:; stat; $(3)" > $@.log
@grep -q "ABC: Networks are equivalent" $@.log || { echo "ABC equivalence failed; see $@.log"; exit 1; }
endef
NANO_AREA_RESULTS := $(foreach target,$(ECP5_AREA_TARGETS),build/area/$(target)/nano.lut)
$(NANO_AREA_RESULTS): build/area/%/nano.lut: $(AREA_RTL) $(MEASURE_RULES)
	@mkdir -p $(@D)
	@$(call compact_synth,$(RF_DEFINES_$*) rtl/riscc_nano.v,riscc_nano)
	@awk $(ECP5_LUT_AWK) $@.log > $@

$(foreach target,$(ECP5_AREA_TARGETS), \
  $(foreach profile,$(RC32_PROFILES), \
    $(foreach width,$(WIDTHS), \
  $(eval $(call ECP5_LUT_AREA,build/area/$(target)/rc32/$(profile)/$(width).lut, \
    $(RF_DEFINES_$(target)) $(call rc32_source,$(profile)), \
    $(call rc32_yosys_width,$(width),$(profile)), \
    $(call rc32_area_options,$(target),$(profile),$(width)), \
    $(call rc32_top,$(profile)))))))

$(foreach target,$(ECP5_AREA_TARGETS), \
  $(foreach extension,$(EXTENSIONS), \
  $(eval $(call ECP5_LUT_AREA,build/area/$(target)/extension/$(extension).lut, \
    $(RF_DEFINES_$(target)) rtl/riscc_wide.v, \
    $(call wide_yosys_params,16,full,$(EXTENSION_MDU_$(extension))), \
    compact-timed,riscc_wide))))

# ECP5_RESOURCE_AREA(output, sources, synthesis_options, top, parameters)
define ECP5_RESOURCE_AREA
$(1): $$(AREA_RTL) $(MEASURE_RULES)
	@mkdir -p $$(@D)
	@$$(YOSYS) -e 'ABC: execution.*failed' -p "read_verilog $(2); $(5) \
	  synth_ecp5 $(3) \
	  -top $(4) -nowidelut; stat" > $$@.log 2>&1
	@awk $$(ECP5_RESOURCE_AWK) $$@.log > $$@
endef

$(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS), \
  $(foreach memory,block lutram timed, \
    $(eval $(call ECP5_RESOURCE_AREA,build/area/ecp5-$(memory)/$(pipeline)/$(multiplier).resources, \
      $(if $(filter block,$(memory)),-DRISCC_FAST_BLOCK_RF) -DRISCC_ECP5 \
      $(FAST_DEFINES_$(multiplier)) rtl/riscc_fast.v rtl/riscc_pipeline_shared.v, \
      $(SYNTH_OPTIONS_ecp5_$(multiplier)) $(call fast_options,$(call fast_recipe,$(pipeline),$(multiplier),$(memory))),riscc_fast, \
      $(if $(filter fast32,$(pipeline)),chparam -set XLEN 32 riscc_fast;) \
      $(call fast_setup,$(call fast_recipe,$(pipeline),$(multiplier),$(memory))))))))

$(foreach pipeline,$(CACHED_PIPELINES),$(foreach multiplier,$(CACHED_MULTIPLIERS), \
  $(foreach memory,block lutram timed, \
    $(eval $(call ECP5_RESOURCE_AREA,build/area/ecp5-$(memory)/$(pipeline)/$(multiplier).resources, \
      -DRISCC_ECP5 $(FAST_DEFINES_$(multiplier)) $(CACHED_MEASURE_RTL), \
      $(SYNTH_OPTIONS_ecp5_$(multiplier)) $(call cached_options,$(pipeline),$(multiplier),$(memory)),riscc_cached, \
      chparam -set XLEN $(if $(filter cached32,$(pipeline)),32,16) riscc_cached;)))))

RC16_AREA_RESULTS := $(foreach target,$(AREA_TARGETS),$(foreach profile,$(RC16_PROFILES), \
  $(foreach width,$(WIDTHS),build/area/$(target)/rc16/$(profile)/$(width).lut)))
RC32_AREA_RESULTS := $(foreach target,$(AREA_TARGETS),$(foreach profile,$(RC32_PROFILES), \
  $(foreach width,$(WIDTHS),build/area/$(target)/rc32/$(profile)/$(width).lut)))
EXTENSION_AREA_RESULTS := $(foreach target,$(AREA_TARGETS),$(foreach extension,$(EXTENSIONS), \
  build/area/$(target)/extension/$(extension).lut))
PIPELINE_AREA_RESULTS := $(foreach target,$(ECP5_AREA_TARGETS),$(foreach pipeline,$(PIPELINES), \
  $(foreach multiplier,$(MULTIPLIERS),build/area/$(target)/$(pipeline)/$(multiplier).resources)))
CACHED_PIPELINE_AREA_RESULTS := $(foreach target,$(ECP5_AREA_TARGETS),$(foreach pipeline,$(CACHED_PIPELINES), \
  $(foreach multiplier,$(CACHED_MULTIPLIERS),build/area/$(target)/$(pipeline)/$(multiplier).resources)))
RC32_AREA_RESULTS += $(foreach target,$(AREA_TARGETS),$(foreach profile,$(WIDE32_PROFILES), \
  build/area/$(target)/rc32/$(profile)/32.lut))
LATTICE_AREA_RESULTS := $(RC16_AREA_RESULTS) $(NANO_AREA_RESULTS) \
  $(RC32_AREA_RESULTS) $(EXTENSION_AREA_RESULTS) $(PIPELINE_AREA_RESULTS) \
  $(CACHED_PIPELINE_AREA_RESULTS)

.PHONY: area area-lattice area-agilex area-all characterize-agilex

area: area-lattice

area-lattice: $(LATTICE_AREA_RESULTS)
	@for target in $(AREA_TARGETS); do \
	  case $$target in ecp5-block) title='ECP5 LUT sites (RF in block RAM)';; \
	    *) title='ECP5 LUT sites (LUTRAM RF included)';; esac; \
	  echo "$$title"; \
	  printf '%-16s %7s %7s %7s %7s %7s\n' profile /1 /2 /4 /8 /16; \
	  for profile in $(RC16_PROFILES); do \
	    printf '%-16s' $$profile; \
	    for width in $(WIDTHS); do \
	      printf ' %7s' "$$(cat build/area/$$target/rc16/$$profile/$$width.lut)"; \
	    done; echo; \
	  done; \
	  for profile in $(RC32_PROFILES); do \
	    printf '%-16s' "RC32 $$profile"; \
	    for width in $(WIDTHS); do \
	      printf ' %7s' "$$(cat build/area/$$target/rc32/$$profile/$$width.lut)"; \
	    done; echo; \
	  done; \
	  for profile in $(WIDE32_PROFILES); do printf '%-16s %7s\n' "RC32 $$profile /32" \
	    "$$(cat build/area/$$target/rc32/$$profile/32.lut)"; done; \
	  printf '%-16s %7s\n' nano "$$(cat build/area/$$target/nano.lut)"; \
	done
	@echo 'Other /16 implementations'
	@printf '%-16s %10s %10s\n' implementation 'ECP5 block' 'ECP5 LUTRAM'; \
	printf '%-16s %10s %10s\n' 'full base' \
	  "$$(cat build/area/ecp5-block/rc16/full/16.lut)" \
	  "$$(cat build/area/ecp5-lutram/rc16/full/16.lut)"; \
	for extension in $(EXTENSIONS); do printf '%-16s %10s %10s\n' "full $$extension" \
	  "$$(cat build/area/ecp5-block/extension/$$extension.lut)" \
	  "$$(cat build/area/ecp5-lutram/extension/$$extension.lut)"; done
	@printf '%-16s %22s %22s\n' implementation \
	  'ECP5 block LUT/DSP/EBR' 'ECP5 LUTRAM LUT/DSP/EBR'; \
	for pipeline in $(PIPELINES); do for multiplier in $(MULTIPLIERS); do \
	  set -- $$(cat build/area/ecp5-block/$$pipeline/$$multiplier.resources); \
	  blut=$$1; bdsp=$$6; bebr=$$7; \
	  set -- $$(cat build/area/ecp5-lutram/$$pipeline/$$multiplier.resources); \
	  llut=$$1; ldsp=$$6; lebr=$$7; \
	  printf '%-16s %16s/%s/%s %16s/%s/%s\n' "$$pipeline $$multiplier" \
	    $$blut $$bdsp $$bebr $$llut $$ldsp $$lebr; \
	done; done; \
	for pipeline in $(CACHED_PIPELINES); do for multiplier in $(CACHED_MULTIPLIERS); do \
	  set -- $$(cat build/area/ecp5-block/$$pipeline/$$multiplier.resources); \
	  blut=$$1; bdsp=$$6; bebr=$$7; \
	  set -- $$(cat build/area/ecp5-lutram/$$pipeline/$$multiplier.resources); \
	  llut=$$1; ldsp=$$6; lebr=$$7; \
	  printf '%-16s %16s/%s/%s %16s/%s/%s\n' "$$pipeline $$multiplier" \
	    $$blut $$bdsp $$bebr $$llut $$ldsp $$lebr; \
	done; done

area-agilex: $(AGILEX_RESULTS)
	$(PYTHON) $(AGILEX_REPORT) --metric area $<

area-all: area-lattice $(AGILEX_RESULTS)
	$(PYTHON) $(AGILEX_REPORT) --metric area $(AGILEX_RESULTS)

# Routed core timing

.PHONY: fmax fmax-lattice fmax-agilex fmax-all

FMAX_TOP := $(RTL_TEST_DIR)/riscc_fmax_top.v
FMAX_RTL := $(FMAX_TOP) $(AREA_RTL) $(MEASURE_RULES)

serial_fmax_defines = -DRISCC_FMAX_SERIAL -DRISCC_FMAX_SERIAL_XLEN=$(1) \
    -DRISCC_FMAX_SERIAL_W=$(3) -DRISCC_FMAX_SERIAL_PROFILE=$(SERIAL_PROFILE_$(2))
wide_fmax_defines = -DRISCC_FMAX_WIDE -DRISCC_FMAX_WIDE_XLEN=$(1) \
    -DRISCC_FMAX_WIDE_PROFILE=$(SERIAL_PROFILE_$(2)) -DRISCC_FMAX_WIDE_MDU=$(3)
rc16_fmax_defines = $(if $(filter 16,$(2)), \
    $(call wide_fmax_defines,16,$(1),0), \
    $(call serial_fmax_defines,16,$(1),$(2)))
FMAX_AWK = '/Routing complete/ { value = "" } /Max frequency for clock/ { \
	for (i = 1; i < NF; i++) if ($$(i + 1) == "MHz") value = $$i \
	} END { \
		if (value == "") { print FILENAME ": missing clock report" > "/dev/stderr"; exit 1 } \
		if (value + 0 < minimum + 0) { \
			print FILENAME ": routed clock " value " MHz below " minimum " MHz" > "/dev/stderr"; exit 1 \
		} \
		print value \
	}'

# ECP5_FMAX(output, definitions_and_source, synthesis_options, minimum_mhz,
#           nextpnr_options, parameter_setup, optional_route_mhz)
define ECP5_FMAX
$(1): $$(FMAX_RTL)
	@mkdir -p $$(@D)
ifneq ($(filter compact%,$(3)),)
	@$$(call compact_synth,$(2) $$(FMAX_TOP),riscc_fmax_top,write_json $$(@:.mhz=.json),$(6),$(strip $(3)))
else
	@$$(YOSYS) -q -e 'ABC: execution.*failed' -p "read_verilog $(2) $$(FMAX_TOP); \
	  $(6) synth_ecp5 $(3) -nowidelut -top riscc_fmax_top \
	  -json $$(@:.mhz=.json)"
endif
	@$$(NEXTPNR_ECP5) --25k --package CABGA256 --speed 6 \
	  --lpf-allow-unconstrained --freq $(strip $(or $(7),$(4))) --seed $$(PNR_SEED) \
	  $(5) $(if $(7),--timing-allow-fail) \
	  --json $$(@:.mhz=.json) --textcfg $$(@:.mhz=.config) >$$(@:.mhz=.log) 2>&1
	@awk -v minimum=$(4) $$(FMAX_AWK) $$(@:.mhz=.log) > $$@.tmp && mv $$@.tmp $$@
endef

$(foreach profile,$(RC16_PROFILES),$(foreach width,$(WIDTHS), \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/rc16/$(profile)/$(width).mhz, \
    -DRISCC_ECP5 -DRISCC_ECP5_BLOCK_RF \
    $(call rc16_fmax_defines,$(profile),$(width)) $(call rc16_source,$(width),$(profile)), \
    $(call rc16_area_options,ecp5-block,$(profile),$(width)),40,$(SERIAL_WIDE_PLACEMENT), \
    $(call rc16_yosys_width,$(width),$(profile))))))

$(foreach profile,$(RC32_PROFILES),$(foreach width,$(WIDTHS), \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/rc32/$(profile)/$(width).mhz, \
    -DRISCC_ECP5 -DRISCC_ECP5_BLOCK_RF $(call serial_fmax_defines,32,$(profile),$(width)) \
    $(call rc32_source,$(profile)),$(call rc32_area_options,ecp5-block,$(profile),$(width)),40, \
    $(SERIAL_WIDE_PLACEMENT), \
    $(call rc32_yosys_width,$(width),$(profile))))))

$(foreach profile,$(WIDE32_PROFILES), \
  $(foreach target,$(ECP5_AREA_TARGETS), \
    $(eval $(call ECP5_LUT_AREA,build/area/$(target)/rc32/$(profile)/32.lut, \
      $(RF_DEFINES_$(target)) rtl/riscc_wide.v, \
      $(call wide32_params,$(profile)),$(WIDE32_RECIPE_$(profile)),riscc_wide))) \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/rc32/$(profile)/32.mhz, \
    $(RF_DEFINES_ecp5-block) $(call wide_fmax_defines,32,$(call wide32_profile,$(profile)),$(call wide32_mdu,$(profile))) rtl/riscc_wide.v, \
    $(WIDE32_RECIPE_$(profile)),40, \
    $(or $(WIDE32_PLACEMENT_$(profile)),$(SERIAL_WIDE_PLACEMENT)),$(call wide32_params,$(profile)))))

build/fmax/ecp5/nano.mhz: $(FMAX_RTL)
	@mkdir -p $(@D)
	@$(call compact_synth,$(RF_DEFINES_ecp5-block) -DRISCC_FMAX_NANO rtl/riscc_nano.v $(FMAX_TOP),riscc_fmax_top,write_json $(@:.mhz=.json))
	@$(NEXTPNR_ECP5) --25k --package CABGA256 --speed 6 \
	  --lpf-allow-unconstrained --freq 40 --seed $(PNR_SEED) \
	  --placer sa --starttemp 2 --tmg-ripup \
	  --json $(@:.mhz=.json) --textcfg $(@:.mhz=.config) >$(@:.mhz=.log) 2>&1
	@awk $(FMAX_AWK) $(@:.mhz=.log) > $@

$(foreach extension,$(EXTENSIONS), \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/extension/$(extension).mhz, \
    -DRISCC_ECP5 -DRISCC_ECP5_BLOCK_RF \
    $(call wide_fmax_defines,16,full,$(EXTENSION_MDU_$(extension))) rtl/riscc_wide.v, \
    compact-timed,40,$(SERIAL_WIDE_PLACEMENT), \
    $(call wide_yosys_params,16,full,$(EXTENSION_MDU_$(extension))))))

$(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS), \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/$(pipeline)/$(multiplier).mhz, \
    -DRISCC_FMAX_$(if $(filter fast32,$(pipeline)),FAST32,FAST) -DRISCC_ECP5 \
    $(FAST_DEFINES_$(multiplier)) rtl/riscc_fast.v rtl/riscc_pipeline_shared.v, \
    $(SYNTH_OPTIONS_ecp5_$(multiplier)) $(call fast_options,$(call fast_recipe,$(pipeline),$(multiplier),timed)),$(PIPELINE_TARGET_MHZ),\
    --placer-heap-timingweight $(word 4,$(FAST_RECIPE_$(pipeline)_$(multiplier))) \
    --placer-heap-alpha $(word 5,$(FAST_RECIPE_$(pipeline)_$(multiplier))) --tmg-ripup, \
    $(if $(filter fast32,$(pipeline)),chparam -set XLEN 32 riscc_fast;) \
      $(call fast_setup,$(call fast_recipe,$(pipeline),$(multiplier),timed)),\
    $(word 6,$(FAST_RECIPE_$(pipeline)_$(multiplier)))))))

$(foreach pipeline,$(CACHED_PIPELINES),$(foreach multiplier,$(CACHED_MULTIPLIERS), \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/$(pipeline)/$(multiplier).mhz, \
    -DRISCC_ECP5 -DRISCC_FMAX_$(if $(filter cached32,$(pipeline)),CACHED32,CACHED) \
    $(FAST_DEFINES_$(multiplier)) $(CACHED_MEASURE_RTL), \
    $(SYNTH_OPTIONS_ecp5_$(multiplier)) $(call cached_options,$(pipeline),$(multiplier),timed),$(PIPELINE_TARGET_MHZ),\
    $(call cached_placement,$(pipeline),$(multiplier)), \
    chparam -set XLEN $(if $(filter cached32,$(pipeline)),32,16) riscc_cached;))))

# Match the tuner's source paths and order so both flows reproduce its netlist.
$(foreach pipeline,$(CACHED_PIPELINES),$(foreach multiplier,$(CACHED_MULTIPLIERS), \
  build/fmax/ecp5/$(pipeline)/$(multiplier).mhz)): FMAX_TOP := $(abspath $(FMAX_TOP))

# Optional arithmetic: timed mappings with routing at the same seed and
# board clock as the base core. Area includes the fixed distributed RF.
$(foreach pipeline,$(CACHED_PIPELINES),$(foreach extension,$(CACHED_EXTENSIONS), \
  $(foreach memory,block lutram timed, \
    $(eval $(call ECP5_RESOURCE_AREA,build/area/ecp5-$(memory)/$(pipeline)/dsp-$(extension).resources, \
      -DRISCC_ECP5 $(CACHED_MEASURE_RTL), \
      $(call cached_options,$(pipeline),$(extension),$(memory)),riscc_cached, \
      chparam -set XLEN $(if $(filter cached32,$(pipeline)),32,16) \
        -set MULLHU $(call cached_mullhu,$(extension)) -set VSH $(call cached_vsh,$(extension)) \
        -set ADDS $(call cached_adds,$(extension)) riscc_cached;))) \
  $(eval $(call ECP5_FMAX,build/fmax/ecp5/$(pipeline)/dsp-$(extension).mhz, \
    -DRISCC_ECP5 -DRISCC_FMAX_$(if $(filter cached32,$(pipeline)),CACHED32,CACHED) \
    -DRISCC_FMAX_CACHED_MULLHU=$(call cached_mullhu,$(extension)) \
    -DRISCC_FMAX_CACHED_VSH=$(call cached_vsh,$(extension)) \
    -DRISCC_FMAX_CACHED_ADDS=$(call cached_adds,$(extension)) $(CACHED_MEASURE_RTL), \
    $(call cached_options,$(pipeline),$(extension),timed),$(PIPELINE_TARGET_MHZ), \
    $(call cached_placement,$(pipeline),$(extension))))))

CACHED_EXTENSION_FMAX := $(foreach pipeline,$(CACHED_PIPELINES), \
  $(foreach extension,$(CACHED_EXTENSIONS),build/fmax/ecp5/$(pipeline)/dsp-$(extension).mhz))
$(CACHED_EXTENSION_FMAX): FMAX_TOP := $(abspath $(FMAX_TOP))
.PHONY: measure-cached-extensions
measure-cached-extensions: $(CACHED_EXTENSION_FMAX) \
  $(foreach pipeline,$(CACHED_PIPELINES),$(foreach extension,$(CACHED_EXTENSIONS), \
    $(foreach memory,block lutram timed,build/area/ecp5-$(memory)/$(pipeline)/dsp-$(extension).resources)))

RC16_FMAX_RESULTS := $(foreach profile,$(RC16_PROFILES), \
  $(foreach width,$(WIDTHS),build/fmax/ecp5/rc16/$(profile)/$(width).mhz))
RC32_FMAX_RESULTS := $(foreach profile,$(RC32_PROFILES), \
  $(foreach width,$(WIDTHS),build/fmax/ecp5/rc32/$(profile)/$(width).mhz))
RC32_FMAX_RESULTS += $(foreach profile,$(WIDE32_PROFILES),build/fmax/ecp5/rc32/$(profile)/32.mhz)
OTHER_FMAX_RESULTS := build/fmax/ecp5/nano.mhz \
  $(foreach extension,$(EXTENSIONS),build/fmax/ecp5/extension/$(extension).mhz) \
  $(foreach pipeline,$(PIPELINES),$(foreach multiplier,$(MULTIPLIERS), \
    build/fmax/ecp5/$(pipeline)/$(multiplier).mhz)) \
  $(foreach pipeline,$(CACHED_PIPELINES),$(foreach multiplier,$(CACHED_MULTIPLIERS), \
    build/fmax/ecp5/$(pipeline)/$(multiplier).mhz))
LATTICE_FMAX_RESULTS := $(RC16_FMAX_RESULTS) $(RC32_FMAX_RESULTS) $(OTHER_FMAX_RESULTS)

fmax: fmax-lattice

fmax-lattice: $(LATTICE_FMAX_RESULTS)
	@target=ecp5; \
	  echo "ECP5 LFE5U-25F speed 6, block-RAM RF; fixed seed $(PNR_SEED)"; \
	  printf '%-16s %7s %7s %7s %7s %7s\n' profile /1 /2 /4 /8 /16; \
	  for profile in $(RC16_PROFILES); do \
	    printf '%-16s' $$profile; \
	    for width in $(WIDTHS); do \
	      printf ' %7s' "$$(cat build/fmax/$$target/rc16/$$profile/$$width.mhz)"; \
	    done; echo; \
	  done; \
	  for profile in $(RC32_PROFILES); do \
	    printf '%-16s' "RC32 $$profile"; \
	    for width in $(WIDTHS); do \
	      printf ' %7s' "$$(cat build/fmax/$$target/rc32/$$profile/$$width.mhz)"; \
	    done; echo; \
	  done; \
	  for profile in $(WIDE32_PROFILES); do printf '%-16s %7s\n' "RC32 $$profile /32" \
	    "$$(cat build/fmax/$$target/rc32/$$profile/32.mhz)"; done; \
	  printf '%-16s %7s\n' nano "$$(cat build/fmax/$$target/nano.mhz)"; \
	  for extension in $(EXTENSIONS); do printf '%-16s %7s\n' "full $$extension" \
	    "$$(cat build/fmax/$$target/extension/$$extension.mhz)"; done; \
	  for pipeline in $(PIPELINES); do for multiplier in $(MULTIPLIERS); do \
	    printf '%-16s %7s\n' "$$pipeline $$multiplier" \
	      "$$(cat build/fmax/$$target/$$pipeline/$$multiplier.mhz)"; \
	  done; done; \
	  for pipeline in $(CACHED_PIPELINES); do for multiplier in $(CACHED_MULTIPLIERS); do \
	    printf '%-16s %7s\n' "$$pipeline $$multiplier" \
	      "$$(cat build/fmax/$$target/$$pipeline/$$multiplier.mhz)"; \
	  done; done

fmax-agilex: $(AGILEX_RESULTS)
	$(PYTHON) $(AGILEX_REPORT) --metric fmax $<

fmax-all: fmax-lattice $(AGILEX_RESULTS)
	$(PYTHON) $(AGILEX_REPORT) --metric fmax $(AGILEX_RESULTS)

.PHONY: tables tables-lattice test-measure-tools

BENCHMARK_ROOT ?= build/benchmark-tables
BENCHMARK_ARGS ?=
BENCHMARK_BASELINE ?=
BENCHMARK_REPORT_ARGS = --root "$(BENCHMARK_ROOT)" $(if $(BENCHMARK_BASELINE),--baseline "$(BENCHMARK_BASELINE)")

.PHONY: benchmark-tables benchmark-report test-benchmark-tables
benchmark-tables:
	$(PYTHON) -B tools/benchmark_tables.py $(BENCHMARK_REPORT_ARGS) --llvm-build "$(LLVM_BUILD)" $(BENCHMARK_ARGS)

benchmark-report:
	$(PYTHON) -B tools/benchmark_tables.py $(BENCHMARK_REPORT_ARGS) --report-only

test-benchmark-tables:
	$(PYTHON) -B -m unittest discover -s tools -p 'test_benchmark_*.py'

test-measure-tools: test-benchmark-tables
	$(PYTHON) tools/test_lattice_tune.py
	$(PYTHON) tools/test_agilex_core_characterize.py

tables:
	+$(MAKE) --no-print-directory tables-lattice
	+$(MAKE) --no-print-directory area-agilex
	+$(MAKE) --no-print-directory fmax-agilex

tables-lattice:
	$(PYTHON) tools/lattice_tune.py ecp5 all \
	  --seeds $(TUNE_SEEDS) -j $(RISCC_BUILD_JOBS)
	+$(MAKE) --no-print-directory bench

.PHONY: check-regressions
check-regressions: $(BENCH_BIN) $(NANO_BENCH_BIN) build/bin/bench-rc32.bin $(REGRESSION_TBS) \
		$(REGRESSION_PPA) compiler-libc-size \
		$(REGRESSION_LIMITS) $(REGRESSION_CHECK)
	$(PYTHON) $(REGRESSION_CHECK) $(REGRESSION_LIMITS)
