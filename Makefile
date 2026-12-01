# SPDX-License-Identifier: GPL-2.0
#
# Convenience wrapper around src/Makefile (the kbuild file DKMS uses).
#
#   make                     build all bus variants against the running kernel
#   make BUS=pcie            build the PCIe variant only (sdio, usb, all)
#   make KDIR=/path/to/build build against another kernel's build directory
#   make install             register and build/install with DKMS
#   make uninstall           remove the DKMS module
#   make clean               remove build products

KDIR ?= /lib/modules/$(shell uname -r)/build
BUS ?= all
JOBS ?= $(shell nproc)
DKMS_PACKAGE := bcmdhd
DKMS_VERSION := 101.10.591.52.27

.PHONY: all modules install uninstall clean help

all: modules

modules:
	@bash scripts/build.sh -b $(BUS) -j $(JOBS) $(KDIR)

install:
	dkms install . --force

uninstall:
	-dkms remove $(DKMS_PACKAGE)/$(DKMS_VERSION) --all

clean:
	@bash scripts/build.sh --clean $(KDIR)

help:
	@sed -n '3,10p' $(firstword $(MAKEFILE_LIST)) | sed 's/^# \{0,1\}//'
