# Build script for kexec-mod
#
# Copyright (C) 2021 Fabian Mastenbroek.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.

.PHONY: all module clean prepare local-clean kernel-release

KERNEL_MAKE_DIR := $(if $(KERNEL_SRC),$(KERNEL_SRC),$(KERNEL_BUILD))
KERNEL_BUILD_ARG := $(if $(KERNEL_SRC),$(if $(KERNEL_BUILD),O=$(KERNEL_BUILD)))
KERNEL_RELEASE_DIR := $(if $(KERNEL_BUILD),$(KERNEL_BUILD),$(KERNEL_MAKE_DIR))
KMAKE_ARGS := $(KERNEL_BUILD_ARG) $(if $(ARCH),ARCH=$(ARCH)) $(if $(LOCALVERSION),LOCALVERSION=$(LOCALVERSION)) KERNEL_COMPAT=$(KERNEL_COMPAT)

ifeq ($(KERNEL_MAKE_DIR),)
need-kernel-path = $(error KERNEL_BUILD or KERNEL_SRC is required, e.g. make KERNEL_BUILD=/lib/modules/$$(uname -r)/build ARCH=x86 KERNEL_COMPAT=4.14)
endif

ifeq ($(KERNEL_COMPAT),)
need-kernel-compat = $(error KERNEL_COMPAT is required, e.g. KERNEL_COMPAT=4.14)
endif

all: module

module: kernel-release
	$(need-kernel-path)
	$(need-kernel-compat)
	make -C $(KERNEL_MAKE_DIR) $(KMAKE_ARGS) M=$(CURDIR) modules

kernel-release:
	$(need-kernel-path)
	$(need-kernel-compat)
	$(if $(KERNEL_VERSION),mkdir -p $(KERNEL_RELEASE_DIR)/include/generated $(KERNEL_RELEASE_DIR)/include/config && printf '#define UTS_RELEASE "%s"\n' '$(KERNEL_VERSION)' > $(KERNEL_RELEASE_DIR)/include/generated/utsrelease.h && printf '%s\n' '$(KERNEL_VERSION)' > $(KERNEL_RELEASE_DIR)/include/config/kernel.release,true)

clean: local-clean
	$(if $(KERNEL_MAKE_DIR),$(if $(KERNEL_COMPAT),make -C $(KERNEL_MAKE_DIR) $(KMAKE_ARGS) M=$(CURDIR) clean,true),true)

local-clean:
	$(RM) -r .tmp_versions Module.symvers modules.order
	$(RM) *.o *.ko *.mod *.mod.c .*.cmd
	$(RM) arch/*/*.o arch/*/*.ko arch/*/*.mod arch/*/*.mod.c arch/*/.*.cmd

prepare:
	$(need-kernel-path)
	$(need-kernel-compat)
	make -C $(KERNEL_MAKE_DIR) $(KMAKE_ARGS) modules_prepare
