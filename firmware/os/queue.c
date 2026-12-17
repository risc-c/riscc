#include "internal.h"

void riscc_queue_init(riscc_queue_t *queue, uintptr_t *storage, unsigned capacity)
{
    queue->data = storage;
    queue->capacity = capacity;
    queue->read = queue->write = queue->used = 0;
}

int riscc_queue_send(riscc_queue_t *queue, uintptr_t value)
{
    lock();
    int ok = queue->used < queue->capacity;
    if (ok)
    {
        queue->data[queue->write] = value;
        if (++queue->write == queue->capacity)
            queue->write = 0;
        ++queue->used;
    }
    unlock();
    return ok;
}

int riscc_queue_receive(riscc_queue_t *queue, uintptr_t *value)
{
    lock();
    int ok = queue->used != 0;
    if (ok)
    {
        *value = queue->data[queue->read];
        if (++queue->read == queue->capacity)
            queue->read = 0;
        --queue->used;
    }
    unlock();
    return ok;
}
