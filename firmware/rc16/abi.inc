// Shared arithmetic loops may reuse Nano's link after saving it, or
// mainline's callee-saved r6 after saving it in the ABI prologue.
#ifdef __RISCC_NANO__
#define SP r6
#define TMP r7
#else
#define SP r7
#define TMP r6
#endif
