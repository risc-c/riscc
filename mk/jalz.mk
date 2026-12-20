# Fast and Cached implement a fixed ISA profile. Exercise both Fast RFs.
jalz_sources_wide := rtl/riscc_wide.v
jalz_sources_fast := rtl/riscc_fast.v rtl/riscc_pipeline_shared.v
jalz_sources_cached := rtl/riscc_cached.v rtl/riscc_pipeline_shared.v
jalz_flags_wide := -DJALZ_WIDE
jalz_flags_fast := -DJALZ_FAST

.PHONY: test-jalz-cores

define jalz_core_test
.PHONY: test-jalz-$(1)-$(2)-$(3)
test-jalz-cores: test-jalz-$(1)-$(2)-$(3)
test-jalz-$(1)-$(2)-$(3): build/test/jalz/$(1)-$(2)-$(3).vvp
	vvp $$<
	vvp $$< +STALL

build/test/jalz/$(1)-$(2)-$(3).vvp: test/riscc_jalz_cores_tb.v $(jalz_sources_$(1)) $(RISCC_RF_RTL) mk/jalz.mk Makefile
	@mkdir -p $$(@D)
	iverilog -g2012 -s riscc_jalz_cores_tb $(jalz_flags_$(1)) $(FAST_MEMORY_DEFINES_$(3)) \
	  $(if $(filter ecp5-block,$(3)),-DRISCC_ECP5) -P riscc_jalz_cores_tb.XLEN=$(2) \
	  -P riscc_jalz_cores_tb.PROFILE=$(if $(filter wide,$(1)),$(SERIAL_PROFILE_$(3)),2) \
	  -o $$@ $$< $(jalz_sources_$(1))
endef

$(foreach x,16 32,$(foreach p,$(RC$(x)_PROFILES),$(eval $(call jalz_core_test,wide,$(x),$(p)))))
$(foreach x,16 32,$(foreach m,$(FAST_MEMORIES),$(eval $(call jalz_core_test,fast,$(x),$(m)))))
$(foreach x,16 32,$(eval $(call jalz_core_test,cached,$(x),full)))
