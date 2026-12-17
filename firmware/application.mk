# Optional application configuration dependency. Include after the default
# goal and make all application objects and assembly listings depend on it.
RISCC_CONFIG := $(BUILD)/.$(APP).riscc-config
RISCC_CONFIG_VARS := RISCC_CLANG RISCC_OBJCOPY RISCC_TARGET_FLAGS RISCC_CFLAGS \
	RISCC_CXXFLAGS RISCC_ASFLAGS RISCC_LDFLAGS RISCC_STARTFILES RISCC_LIBRARIES \
	RISCC_LIB_OPT APP_SRC

.PHONY: riscc-check-config
$(RISCC_CONFIG): riscc-check-config
	@mkdir -p $(@D)
	@printf '%s\n' $(foreach var,$(RISCC_CONFIG_VARS),\
	  '$(var)=$(subst ','\'',$($(var)))') > $@.tmp
	@if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi
