#ifndef RISCC_COMPILER_RESULT_H
#define RISCC_COMPILER_RESULT_H

/* Standalone compiler tests run without the SDK include path. */
#ifdef __RISCC_RC32__
#define RESULT_WORD (*(volatile unsigned int *)0xfffffffcu)
#else
#define RESULT_WORD (*(volatile unsigned short *)0xfffeu)
#endif

#endif
