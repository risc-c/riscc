# Shared by the runtime build and application Makefiles. ISA extensions and
# scheduling are independent: neither Full nor MULLHU implies branch folding.
RISCC_TARGET_FEATURES ?=
RISCC_FEATURE_FLAGS := $(addprefix -m,$(RISCC_TARGET_FEATURES))
RISCC_FEATURE_EMPTY :=
RISCC_FEATURE_SPACE := $(RISCC_FEATURE_EMPTY) $(RISCC_FEATURE_EMPTY)
RISCC_FEATURE_TAG := $(subst $(RISCC_FEATURE_SPACE),-,$(sort $(RISCC_TARGET_FEATURES)))
RISCC_FEATURE_RUNTIME_SUFFIX := $(if $(RISCC_FEATURE_TAG),-$(RISCC_FEATURE_TAG))

ifeq ($(RISCC_TUNE),branch-fold)
ifeq ($(PROFILE),nano)
$(error Nano does not support branch-fold tuning)
endif
RISCC_FEATURE_FLAGS += -mtune=branch-fold
RISCC_TUNE_SUFFIX := -branch-fold
RISCC_APP_OPT ?= -O2
else ifeq ($(or $(RISCC_TUNE),generic),generic)
RISCC_APP_OPT ?= $(if $(filter nano min,$(PROFILE)),-Oz,-Os)
else
$(error RISCC_TUNE must be generic or branch-fold)
endif

# Generic builds retain their original paths. Never reuse archives across tunes.
RISCC_LIB_OPT ?= -Oz
ifeq ($(filter $(RISCC_LIB_OPT),-O0 -O1 -O2 -O3 -Os -Oz),)
$(error RISCC_LIB_OPT must be -O0, -O1, -O2, -O3, -Os or -Oz)
endif
RISCC_RUNTIME_SUFFIX := $(RISCC_FEATURE_RUNTIME_SUFFIX)$(RISCC_TUNE_SUFFIX)$(if $(filter -Oz,$(RISCC_LIB_OPT)),,$(RISCC_LIB_OPT))
