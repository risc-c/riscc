#include <limits.h>
#include <riscc/os.h>
#include "libc/test.h"

static riscc_thread_t workers[2];
static uintptr_t stacks[2][128];
static riscc_sem_t gate, ready, completed;
static volatile unsigned passed[2];

static void waiter(void *arg)
{
    unsigned id = (uintptr_t)arg;
    CHECK(riscc_sem_post(&ready), 1);
    riscc_sem_wait(&gate);
    passed[id] = 1;
    CHECK(riscc_sem_post(&completed), 2);
}

int main(void)
{
    riscc_sem_t counter;
    riscc_sem_init(&counter, UINT_MAX);
    riscc_sem_init(&gate, 0);
    riscc_sem_init(&ready, 0);
    riscc_sem_init(&completed, 0);
    for (unsigned i = 0; i < 2; ++i)
        CHECK(!riscc_thread_create(&workers[i], waiter, (void *)(uintptr_t)i, stacks[i], 128), 3);
    riscc_os_start();

    CHECK(!riscc_sem_post(&counter), 4);
    riscc_sem_wait(&counter);
    CHECK(riscc_sem_post(&counter) && !riscc_sem_post(&counter), 5);
    riscc_sem_wait(&ready);
    riscc_sem_wait(&ready);
    riscc_yield();
    CHECK(!passed[0] && !passed[1], 6);
    CHECK(riscc_sem_post(&gate), 7);
    riscc_sem_wait(&completed);
    riscc_yield();
    CHECK(passed[0] + passed[1] == 1, 8);
    CHECK(riscc_sem_post(&gate), 9);
    riscc_sem_wait(&completed);
    CHECK(passed[0] && passed[1], 10);
    pass();
}
