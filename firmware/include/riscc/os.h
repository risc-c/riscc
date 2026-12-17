#ifndef RISCC_OS_H
#define RISCC_OS_H

#include <stddef.h>
#include <stdint.h>

#if !defined(__RISCC_SYS__) && !defined(__RISCC_FULL__)
#error "RISC-C threads require Sys or Full"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct { uint16_t since, delay, period; } riscc_timer_t;
typedef struct { unsigned count; } riscc_sem_t;
typedef struct {
    uintptr_t *data;
    unsigned capacity, read, write, used;
} riscc_queue_t;

/* Caller-owned storage. Fields are private to the scheduler. */
typedef struct riscc_thread {
    uintptr_t registers[15]; /* r0..r7, S2..S7, EPC */
    struct riscc_thread *next;
    void *tls;
    const void *waiting; /* Semaphore, BSP slot, or self after return. */
    uint16_t since, delay;
} riscc_thread_t;

/* Create before start, with a zeroed descriptor and a dedicated stack in
 * native words. The bottom holds a snapshot of main's TLS at creation.
 * Supply at least 32 additional words, plus space for the task's call chain.
 * Both objects must outlive the scheduler. Returns zero on success. */
int riscc_thread_create(riscc_thread_t *thread, void (*entry)(void *),
                        void *arg, uintptr_t *stack, size_t words);
/* Installs the scheduler on the IRQ vector and starts the BSP port.
 * Main remains a runnable thread. */
void riscc_os_start(void);
void riscc_yield(void);
void riscc_sleep(uint16_t ticks);
/* Single-owner software timers. Delay zero disarms; period zero is one-shot.
 * Poll at least once per 16-bit tick wrap. Missed periods coalesce. */
void riscc_timer_start(riscc_timer_t *timer, uint16_t delay, uint16_t period);
int riscc_timer_poll(riscc_timer_t *timer);

/* Thread context only. A post directly wakes one waiter, or increments the
 * count. Returns zero on overflow. Initialize before sharing. */
void riscc_sem_init(riscc_sem_t *sem, unsigned count);
void riscc_sem_wait(riscc_sem_t *sem);
int riscc_sem_post(riscc_sem_t *sem);

/* Nonblocking FIFO. Send/receive return one on success, zero on full/empty. */
void riscc_queue_init(riscc_queue_t *queue, uintptr_t *storage, unsigned capacity);
int riscc_queue_send(riscc_queue_t *queue, uintptr_t value);
int riscc_queue_receive(riscc_queue_t *queue, uintptr_t *value);

#ifdef __cplusplus
}
#endif
#endif
