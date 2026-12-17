#include <riscc/os.h>
#include "libc/test.h"

static riscc_thread_t threads[2];
static uintptr_t stacks[2][128];
static _Thread_local volatile unsigned identity;
static volatile unsigned visits[2];

static void worker(void *arg)
{
    unsigned id = (uintptr_t)arg;
    CHECK(identity == 10 + id, 1);
    identity = 20 + id;
    ++visits[id];
    riscc_sleep(0);
    CHECK(identity == 20 + id, 2);
    ++visits[id];
}

int main(void)
{
    CHECK(riscc_thread_create(NULL, worker, NULL, stacks[0], 128), 3);
    CHECK(riscc_thread_create(&threads[0], NULL, NULL, stacks[0], 128), 4);
    CHECK(riscc_thread_create(&threads[0], worker, NULL, NULL, 128), 5);
    CHECK(riscc_thread_create(&threads[0], worker, NULL, stacks[0], 32), 6);
    for (unsigned i = 0; i < 2; ++i)
    {
        identity = 10 + i;
        CHECK(!riscc_thread_create(&threads[i], worker, (void *)(uintptr_t)i, stacks[i], 128), 7);
    }
    identity = 42;
    riscc_os_start();
    riscc_os_start();
    /* Both workers must yield back within a single 50,000-cycle ISS tick. */
    uint16_t before = riscc_ticks();
    riscc_yield();
    CHECK(visits[0] == 1 && visits[1] == 1, 8);
    riscc_yield();
    CHECK(riscc_ticks() == before, 9);
    riscc_sleep(2);
    CHECK(visits[0] == 2 && visits[1] == 2 && identity == 42, 10);
    pass();
}
