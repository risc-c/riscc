#include <riscc/os.h>
#include "libc/test.h"

int main(void)
{
    riscc_queue_t queue;
    uintptr_t slots[5], value = 42;
    riscc_os_start();

    riscc_queue_init(&queue, slots, 0);
    CHECK(!riscc_queue_send(&queue, 1), 1);
    CHECK(!riscc_queue_receive(&queue, &value) && value == 42, 2);

    /* Exercise every ring position, including the single-slot case. Keep
     * the queue full between rotations to catch overwrites on failed send. */
    for (unsigned n = 1; n <= 5; ++n)
    {
        riscc_queue_init(&queue, slots, n);
        for (unsigned i = 0; i < n; ++i)
            CHECK(riscc_queue_send(&queue, UINTPTR_MAX - i), 3);
        for (unsigned i = 0; i < 17; ++i)
        {
            CHECK(!riscc_queue_send(&queue, 0), 4);
            CHECK(riscc_queue_receive(&queue, &value) && value == UINTPTR_MAX - i, 5);
            CHECK(riscc_queue_send(&queue, UINTPTR_MAX - (i + n)), 6);
        }
        for (unsigned i = 0; i < n; ++i)
            CHECK(riscc_queue_receive(&queue, &value) && value == UINTPTR_MAX - (17 + i), 7);
        CHECK(!riscc_queue_receive(&queue, &value), 8);
    }
    pass();
}
