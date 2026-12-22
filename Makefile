# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Angst family: runs a target in every member directory. Member-specific
# targets (bit, char, seeds, asic flow, ...) run in the member's directory,
# e.g.  make -C zufall bit
MEMBERS = zufall einfall rasterfall

.PHONY: all lint sim datasheet clean
all lint sim datasheet clean:
	@for m in $(MEMBERS); do $(MAKE) -C $$m $@ || exit 1; done
