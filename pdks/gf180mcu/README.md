# GF180MCU

GlobalFoundries 180 nm MCU process, open PDK via
[open_pdks](https://github.com/RTimothyEdwards/open_pdks): variant **D**
(5 metal layers), standard cells `gf180mcu_fd_sc_mcu7t5v0` (7 tracks, 5 V
cells), timing at **3.3 V** (`tt_025C_3v30`; corners `ss_125C_3v00`,
`ff_n40C_3v60`).

Install: `PREFIX=/opt/pdk sh pdks/gf180mcu/install.sh` (needs Magic >=
8.3.693), or use a released PDK with `ciel`. Set `PDK_ROOT` if it is not
`/opt/pdk/share/pdk`.

Zufall's ring oscillators (`zufall/rtl/prim/gf180mcu/zufall_ro.v`): one NAND2 and STAGES-1 inverters
(`inv_1`), plus an output buffer. Post-route STA estimate with 45 / 63
stages: RO1 ~75 MHz, RO2 ~54 MHz typical (39 / 28 MHz slow, 125 / 90 MHz
fast). Confirm with SPICE before relying on these numbers.
