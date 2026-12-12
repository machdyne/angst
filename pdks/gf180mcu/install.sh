#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Build and install the GF180MCU PDK (variant D, 7-track 5 V standard cells,
# I/O, primitives, verification decks) from source with open_pdks.
#
# Requirements: git, make, python3, Magic >= 8.3.693 in PATH (the PDK's Magic
# tech file refuses older versions).
#
#   PREFIX=/opt/pdk sh pdks/gf180mcu/install.sh
#
# Prefer a released PDK where your network allows it (e.g. `ciel enable
# --pdk-family gf180mcu <hash>`); this script is the fallback that only needs
# git access to GitHub. Tested with open_pdks commit OPEN_PDKS_REV below.

set -e
PREFIX=${PREFIX:-/opt/pdk}
SRC=${SRC:-/opt/pdk-src}
OPEN_PDKS_REV=${OPEN_PDKS_REV:-b1b17d1}

mkdir -p "$SRC"
cd "$SRC"
[ -d open_pdks ] || git clone https://github.com/RTimothyEdwards/open_pdks
cd open_pdks
git checkout "$OPEN_PDKS_REV"
./configure --prefix="$PREFIX" --enable-gf180mcu-pdk \
    --enable-primitive-gf180mcu --enable-verification-gf180mcu \
    --enable-io-gf180mcu --enable-sc-7t5v0-gf180mcu \
    --disable-sc-9t5v0-gf180mcu --disable-sram-gf180mcu \
    --disable-alpha-gf180mcu --disable-osu-sc-gf180mcu --disable-sky130-pdk
make ENABLED_VARIANTS=D
# the top-level install target always starts with variant A; install D only
cd gf180mcu
python3 ../common/staging_install.py -source "$PWD/gf180mcuD" \
    -finalpath "$PREFIX/share/pdk/gf180mcuD" -variable PDKPATH -link_from none
echo "GF180MCU installed in $PREFIX/share/pdk/gf180mcuD (PDK_ROOT=$PREFIX/share/pdk)"
