#include <riscc/os.h>
#include <riscc/platform.h>

#include "libc/test.h"

enum { STACK_WORDS = 512, ROUNDS = 4 };
static riscc_thread_t thread, late;
static uintptr_t stack[STACK_WORDS], spare[STACK_WORDS];
static riscc_sem_t gate;
static riscc_queue_t mailbox;
static uintptr_t message[1];
static _Thread_local volatile uintptr_t initialized = 0x1234;
static _Thread_local volatile uintptr_t cleared;

/* Single writer per native word on these single-core targets. The fixture
 * timeout catches stalled handshakes without calling into the scheduler. */
static volatile uintptr_t request, reply, waiting, done;

static void test_queue(void)
{
    riscc_queue_t queue;
    uintptr_t storage[3], value;

    riscc_queue_init(&queue, storage, 3);
    CHECK(riscc_queue_receive(&queue, &value) == 0, 1);
    CHECK(riscc_queue_send(&queue, 11) == 1, 2);
    CHECK(riscc_queue_send(&queue, 22) == 1, 3);
    CHECK(riscc_queue_send(&queue, 33) == 1, 4);
    CHECK(riscc_queue_send(&queue, 44) == 0, 5);
    CHECK(riscc_queue_receive(&queue, &value) == 1 && value == 11, 6);
    CHECK(riscc_queue_send(&queue, UINTPTR_MAX) == 1, 7);
    CHECK(riscc_queue_receive(&queue, &value) == 1 && value == 22, 8);
    CHECK(riscc_queue_receive(&queue, &value) == 1 && value == 33, 9);
    CHECK(riscc_queue_receive(&queue, &value) == 1 && value == UINTPTR_MAX, 10);
    CHECK(riscc_queue_receive(&queue, &value) == 0, 11);
}

static void worker(void *arg)
{
    volatile uintptr_t local = 0xbeef;
    uint16_t before;

    CHECK(arg == &gate && !done, 12);
    CHECK(initialized == 0x1234 && cleared == 0, 13);
    initialized = 0x3456;
    cleared = 0x4567;

    for (unsigned i = 1; i <= ROUNDS; ++i)
    {
        while (request != i)
            ;
        CHECK(local == 0xbeef && initialized == 0x3456 && cleared == 0x4567, 14);
        reply = i;
    }
    /* Even the last reply must reach main by preemption, not sleep. */
    while (request == ROUNDS)
        ;

    before = riscc_ticks();
    riscc_sleep(3);
    CHECK((uint16_t)(riscc_ticks() - before) >= 3, 15);

    riscc_sem_wait(&gate);
    waiting = 1;
    riscc_sem_wait(&gate);
    CHECK(local == 0xbeef && initialized == 0x3456 && cleared == 0x4567, 16);
    CHECK(riscc_queue_send(&mailbox, local), 26);
    done = 1;
}

int main(void)
{
    volatile uintptr_t local = 0xcafe;
    uint16_t before;

    CHECK(initialized == 0x1234 && cleared == 0, 17);
    riscc_sem_init(&gate, 1);
    riscc_queue_init(&mailbox, message, 1);
    CHECK(riscc_thread_create(&thread, worker, &gate, stack, 0) != 0, 18);
    CHECK(riscc_thread_create(&thread, worker, &gate, stack, STACK_WORDS) == 0, 19);
    CHECK(riscc_thread_create(&thread, worker, &gate, spare, STACK_WORDS) != 0, 20);
    initialized = 0x5678;
    cleared = 0x6789;
    riscc_os_start();
    test_queue();

    for (unsigned i = 1; i <= ROUNDS; ++i)
    {
        request = i;
        while (reply != i)
            ;
        CHECK(local == 0xcafe && initialized == 0x5678 && cleared == 0x6789, 21);
    }
    request = ROUNDS + 1;
    CHECK(riscc_thread_create(&late, worker, &gate, spare, STACK_WORDS) != 0, 22);

    while (!waiting)
        ;
    /* Allow a preemption between publishing waiting and entering wait. */
    before = riscc_ticks();
    while ((uint16_t)(riscc_ticks() - before) < 3)
        ;
    CHECK(!done, 23);
    CHECK(riscc_sem_post(&gate) == 1, 24);
    while (!done)
        ;

    uintptr_t value;
    CHECK(riscc_queue_receive(&mailbox, &value) && value == 0xbeef, 27);
    /* The worker returns. With no other runnable thread, the scheduler must
     * still observe timer progress and wake main on the scheduler stack. */
    riscc_yield();
    riscc_timer_t once, periodic;
    riscc_timer_start(&once, 2, 0);
    riscc_timer_start(&periodic, 2, 2);
    before = riscc_ticks();
    riscc_sleep(3);
    CHECK((uint16_t)(riscc_ticks() - before) >= 3, 28);
    CHECK(riscc_timer_poll(&once) && !riscc_timer_poll(&once), 29);
    CHECK(riscc_timer_poll(&periodic), 30);
    riscc_sleep(2);
    CHECK(riscc_timer_poll(&periodic) && !riscc_timer_poll(&once), 31);
    riscc_timer_start(&periodic, 0, 2);
    CHECK(!riscc_timer_poll(&periodic), 32);
    CHECK(local == 0xcafe && initialized == 0x5678 && cleared == 0x6789, 25);
    pass();
}
