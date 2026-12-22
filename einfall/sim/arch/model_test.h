// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
// RISC-V architecture-test model macros for the Nudel test bench.
#ifndef _NUDEL_MODEL_TEST_H
#define _NUDEL_MODEL_TEST_H

#define RVMODEL_DATA_SECTION \
        .pushsection .tohost,"aw",@progbits; \
        .align 8; .global tohost; tohost: .dword 0; \
        .align 8; .global fromhost; fromhost: .dword 0; \
        .popsection;

#define RVMODEL_BOOT
#define RVMODEL_HALT \
        li x1, 0xFFFFFFF0; \
        sw x0, 0(x1); \
1:      j 1b;

#define RVMODEL_DATA_BEGIN RVMODEL_DATA_SECTION .align 4; .global begin_signature; begin_signature:
#define RVMODEL_DATA_END   .align 4; .global end_signature; end_signature:

#define RVMODEL_IO_INIT
#define RVMODEL_IO_WRITE_STR(_R, _STR)
#define RVMODEL_IO_CHECK()
// checks the expected value from the test generator: a mismatch writes
// to 0xFFFFFFF8, which the test bench and the reference model count
#define RVMODEL_IO_ASSERT_GPR_EQ(_S, _R, _I) \
        li _S, _I; \
        beq _S, _R, 9f; \
        li _S, 0xFFFFFFF8; \
        sw _S, 0(_S); \
9:
#define RVMODEL_IO_ASSERT_SFPR_EQ(_F, _R, _I)
#define RVMODEL_IO_ASSERT_DFPR_EQ(_D, _R, _I)

#define RVMODEL_SET_MSW_INT
#define RVMODEL_CLR_MSW_INT
#define RVMODEL_CLR_MTIMER_INT
#define RVMODEL_CLR_MEXT_INT

#endif
