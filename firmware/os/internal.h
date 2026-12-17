#ifndef RISCC_OS_INTERNAL_H
#define RISCC_OS_INTERNAL_H

#include <riscc/os.h>
#include <time.h>

/* Unsigned subtraction handles one clock wrap between samples. */
static inline uint16_t elapsed_ticks(uint16_t *since)
{
    uint16_t now = (uint16_t)clock();
    uint16_t elapsed = now - *since;
    *since = now;
    return elapsed;
}

/* BSP hooks run masked. Poll must not block, even when all threads sleep.
 * Return a thread removed from a BSP wait slot, or NULL for round-robin. */
void riscc_os_port_start(void);
riscc_thread_t *riscc_os_port_poll(void);

/* With interrupts masked, arm the device and pass an empty, persistent
 * slot. Returns with interrupts enabled when the BSP wakes this thread. */
void riscc_os_block(riscc_thread_t **slot);

/* A call would spill the link around each single-instruction critical
 * section boundary. The memory clobber keeps shared accesses inside it. */
static inline void lock(void)
{
    __asm__ volatile ("CLI" ::: "memory");
}

static inline void unlock(void)
{
    __asm__ volatile ("STI" ::: "memory");
}

#endif
