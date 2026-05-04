# Build script for kexec-mod
#
# Copyright (C) 2021 Fabian Mastenbroek.
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.

.PHONY: all module clean prepare

all: module

module:
	make -C $(KDIR) $(if $(O),O=$(O)) M=$(CURDIR) modules

clean:
	make -C $(KDIR) $(if $(O),O=$(O)) M=$(CURDIR) clean

prepare:
	make -C $(KDIR) $(if $(O),O=$(O)) modules_prepare
