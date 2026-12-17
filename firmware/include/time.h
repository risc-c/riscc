#ifndef RISCC_TIME_H
#define RISCC_TIME_H

#include <stdint.h>

#if __has_include(<riscc/clock_config.h>)
#include <riscc/clock_config.h>
#endif
typedef uint32_t clock_t;
typedef uint32_t time_t;

#ifdef RISCC_TICK_HZ
#define CLOCKS_PER_SEC (RISCC_TICK_HZ * 1UL)
#else
#define CLOCKS_PER_SEC 1000UL
#endif

#ifdef __cplusplus
extern "C"
{
#endif

clock_t clock(void);
time_t time(time_t *result);

#ifdef __cplusplus
}
#endif

#endif
