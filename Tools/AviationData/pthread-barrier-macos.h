#pragma once

#ifdef __APPLE__
#include <pthread.h>

typedef struct {
    pthread_mutex_t mutex;
    pthread_cond_t changed;
    unsigned int count, waiting, generation;
} pthread_barrier_t;

static inline int pthread_barrier_init(pthread_barrier_t *barrier, const void *attr, unsigned int count) {
    (void)attr;
    int error = pthread_mutex_init(&barrier->mutex, NULL);
    if (error) return error;
    error = pthread_cond_init(&barrier->changed, NULL);
    if (error) {
        pthread_mutex_destroy(&barrier->mutex);
        return error;
    }
    barrier->count = count;
    barrier->waiting = 0;
    barrier->generation = 0;
    return 0;
}

static inline int pthread_barrier_wait(pthread_barrier_t *barrier) {
    pthread_mutex_lock(&barrier->mutex);
    unsigned int generation = barrier->generation;
    if (++barrier->waiting == barrier->count) {
        barrier->waiting = 0;
        ++barrier->generation;
        pthread_cond_broadcast(&barrier->changed);
    } else {
        while (generation == barrier->generation)
            pthread_cond_wait(&barrier->changed, &barrier->mutex);
    }
    pthread_mutex_unlock(&barrier->mutex);
    return 0;
}
#endif
