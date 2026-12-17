#ifndef RISCC_CLOCK_CONFIG_H
#define RISCC_CLOCK_CONFIG_H

/* Board clocks count display frames; the simulator counts milliseconds. */
#ifdef RISCC_BOARD_DEMO
#define RISCC_TICK_HZ 60u
#else
#define RISCC_TICK_HZ 1000u
#endif

#endif
