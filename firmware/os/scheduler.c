#include <limits.h>

#include "internal.h"

/* Both linker scripts align and pad TLS to whole native words. */
extern uintptr_t __tls_start[], __tls_end[];
extern void *__riscc_current_context;
extern void __riscc_os_switch(void);

static riscc_thread_t initial;
/* Before start this is the list head. Linking main closes the ring. */
riscc_thread_t *__riscc_os_current = &initial;

/* Poll once per round. If nobody can run, this doubles as the idle loop. */
static riscc_thread_t *pick_next(void)
{
    riscc_thread_t *next = __riscc_os_current;
    for (;;)
    {
        riscc_thread_t *ready = riscc_os_port_poll();
        if (ready)
        {
            ready->waiting = NULL;
            return ready;
        }
        do
        {
            next = next->next;
            if (next->delay)
            {
                uint16_t elapsed = elapsed_ticks(&next->since);
                next->delay = elapsed >= next->delay ? 0 : next->delay - elapsed;
            }
            if (!next->delay && !next->waiting)
                return next;
        } while (next != __riscc_os_current);
    }
}

riscc_thread_t *__riscc_os_schedule(void)
{
    riscc_thread_t *next = pick_next();
    __riscc_os_current = next;
    __riscc_current_context = next->tls;
    return next;
}

static void thread_exit(void)
{
    lock();
    /* Nobody signals a thread's own descriptor. */
    __riscc_os_current->waiting = __riscc_os_current;
    __riscc_os_switch();
    __builtin_unreachable();
}

int riscc_thread_create(riscc_thread_t *thread, void (*entry)(void *),
                        void *arg, uintptr_t *stack, size_t words)
{
    size_t tls_bytes = (uintptr_t)__tls_end - (uintptr_t)__tls_start;
    size_t tls_words = tls_bytes / sizeof(*stack);
    if (initial.next || !thread || thread->next || !entry || !stack ||
        words < tls_words + 32)
        return -1;

    /* First RETI enters the worker like a C call: r1 = arg, S3 = link. */
    thread->registers[1] = (uintptr_t)arg;
    thread->registers[7] = (uintptr_t)(stack + words);
    thread->registers[9] = (uintptr_t)thread_exit;
    thread->registers[14] = (uintptr_t)entry;
    thread->tls = stack;
    for (size_t i = 0; i < tls_words; ++i)
        stack[i] = __tls_start[i];
    thread->next = __riscc_os_current;
    __riscc_os_current = thread;
    return 0;
}

void riscc_os_start(void)
{
    if (initial.next)
        return;
    lock();
    initial.tls = __riscc_current_context;
    initial.next = __riscc_os_current;
    __riscc_os_current = &initial;
    riscc_os_port_start();
    unlock();
}

void riscc_yield(void)
{
    lock();
    __riscc_os_switch();
}

void riscc_sleep(uint16_t ticks)
{
    lock();
    __riscc_os_current->since = (uint16_t)clock();
    __riscc_os_current->delay = ticks;
    __riscc_os_switch();
}

void riscc_os_block(riscc_thread_t **slot)
{
    *slot = __riscc_os_current;
    __riscc_os_current->waiting = slot;
    __riscc_os_switch();
}

void riscc_sem_init(riscc_sem_t *sem, unsigned count)
{
    sem->count = count;
}

void riscc_sem_wait(riscc_sem_t *sem)
{
    lock();
    if (sem->count)
    {
        --sem->count;
        unlock();
        return;
    }
    __riscc_os_current->waiting = sem;
    __riscc_os_switch();
}

int riscc_sem_post(riscc_sem_t *sem)
{
    lock();
    riscc_thread_t *thread = __riscc_os_current->next;
    while (thread != __riscc_os_current && thread->waiting != sem)
        thread = thread->next;
    int ok = 1;
    if (thread != __riscc_os_current)
        thread->waiting = NULL;
    else if (sem->count == UINT_MAX)
        ok = 0;
    else
        ++sem->count;
    unlock();
    return ok;
}
