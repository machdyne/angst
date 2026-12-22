# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Machdyne BASIC for Angst Einfall (draft target). Needs the BASIC
# repository (github.com/machdyne/basic) next to this one, or BASIC_DIR.
#
#   make             build/basic.img: SPI memory image (einfall_image.py)
#   make size        RAM and image size

BASIC_DIR ?= ../../../../basic
PREFIX    ?= riscv64-unknown-elf-
MEM_SIZE  ?= 32768
B         := build

CFLAGS = -march=rv32ec_zicsr -mabi=ilp32e -Os -ffreestanding -nostdlib -nostartfiles \
         -ffunction-sections -fdata-sections -fno-common -Wall \
         -DHW_FILES_FS -DHW_PWM -DEF_MEM_SIZE=$(MEM_SIZE) -DNO_HELP \
         -Ilibc -I.. -I$(BASIC_DIR) -I$(BASIC_DIR)/fs
SRC = ../crt0.S einfall_basic.c libc/string.c $(BASIC_DIR)/basic.c $(BASIC_DIR)/fs/fs.c $(BASIC_DIR)/sechs/sechs.c

all: $(B)/basic.img

$(B)/basic.elf: $(SRC) link_basic.ld ../einfall.h
	@mkdir -p $(B)
	$(PREFIX)gcc $(CFLAGS) -T link_basic.ld -Wl,--gc-sections -o $@ $(SRC) -lgcc

$(B)/basic.bin: $(B)/basic.elf
	$(PREFIX)objcopy -O binary $< $@

$(B)/basic.img: $(B)/basic.bin
	python3 ../../tools/einfall_image.py $< $@

size: $(B)/basic.elf
	$(PREFIX)size -A $< | grep -E "text|rodata|data|bss|progregs"
	@$(PREFIX)nm $< | grep -E " _bss_end| _stack_room"

clean:
	rm -rf $(B)

.PHONY: all size clean
