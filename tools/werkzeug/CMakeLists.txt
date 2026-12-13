# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Angst capture firmware for the Machdyne Werkzeug (RP2040).
cmake_minimum_required(VERSION 3.13)

set(PICO_BOARD machdyne_werkzeug)
include(pico_sdk_import.cmake)

project(angst_werkzeug C CXX ASM)
pico_sdk_init()

add_executable(angst_werkzeug main.c)
pico_generate_pio_header(angst_werkzeug ${CMAKE_CURRENT_LIST_DIR}/capture.pio)

target_compile_definitions(angst_werkzeug PRIVATE
    PICO_STDIO_DEFAULT_CRLF=0                  # binary-safe output
    PICO_STDIO_USB_STDOUT_TIMEOUT_US=5000000   # never drop data silently
)
target_link_libraries(angst_werkzeug PRIVATE pico_stdlib pico_multicore hardware_pio)

pico_enable_stdio_usb(angst_werkzeug 1)
pico_enable_stdio_uart(angst_werkzeug 0)
pico_add_extra_outputs(angst_werkzeug)
