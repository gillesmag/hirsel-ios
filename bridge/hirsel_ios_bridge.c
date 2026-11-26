#include "hirsel_ios_bridge.h"

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/*
 * FFI-3 ABI text binding this archive to `package/native.hirsel`.
 * Lines MUST be sorted bytewise by C symbol name and match `hirsel inspect --foreign-header`.
 */
#ifndef HIOS_OMIT_ABI_TEXT
#define HIOS_ABI_STRING \
    "hios_attach stack () -> new ios@1/ios/SessionHandle\n" \
    "hios_commit stack (handle ios@1/ios/SessionHandle, bytes) -> i32\n" \
    "hios_detach stack (take ios@1/ios/SessionHandle) -> i32\n" \
    "hios_drain_local_command stack (handle ios@1/ios/SessionHandle, mut bytes) -> i32\n" \
    "hios_next_event waits (handle ios@1/ios/SessionHandle, u32, mut bytes) -> i32\n" \
    "hios_push_local_event stack (handle ios@1/ios/SessionHandle, bytes) -> i32\n" \
    "hios_wake stack (handle ios@1/ios/SessionHandle) -> i32\n"

__attribute__((used, section("__TEXT,__hirsel_abi")))
static const char hios_abi_text[sizeof(HIOS_ABI_STRING) - 1] = HIOS_ABI_STRING;
#endif

typedef struct hios_frame {
    uint8_t *data;
    uint64_t len;
    struct hios_frame *next;
} hios_frame_t;

typedef struct hios_queue {
    hios_frame_t *head;
    hios_frame_t *tail;
    uint64_t count;
} hios_queue_t;

typedef struct hios_session {
    uint64_t magic;
} hios_session_t;

#define HIOS_SESSION_MAGIC UINT64_C(0x48494f535f534553)

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_event_cond = PTHREAD_COND_INITIALIZER;

static hios_queue_t g_events = { NULL, NULL, 0 };
static hios_queue_t g_commands = { NULL, NULL, 0 };
static bool g_shutdown = false;
static bool g_woken = false;
static hios_wake_fn g_wake_fn = NULL;
static void *g_wake_ctx = NULL;

static int32_t queue_push(hios_queue_t *q, const uint8_t *ptr, uint64_t len) {
    hios_frame_t *frame = (hios_frame_t *)malloc(sizeof(hios_frame_t));
    if (frame == NULL) {
        return -1;
    }
    uint8_t *copy = NULL;
    if (len > 0) {
        copy = (uint8_t *)malloc((size_t)len);
        if (copy == NULL) {
            free(frame);
            return -1;
        }
        memcpy(copy, ptr, (size_t)len);
    }
    frame->data = copy;
    frame->len = len;
    frame->next = NULL;
    if (q->tail != NULL) {
        q->tail->next = frame;
    } else {
        q->head = frame;
    }
    q->tail = frame;
    q->count += 1;
    return 0;
}

static hios_frame_t *queue_pop(hios_queue_t *q) {
    hios_frame_t *frame = q->head;
    if (frame == NULL) {
        return NULL;
    }
    q->head = frame->next;
    if (q->head == NULL) {
        q->tail = NULL;
    }
    q->count -= 1;
    frame->next = NULL;
    return frame;
}

void *hios_attach(void) {
    hios_session_t *session = (hios_session_t *)malloc(sizeof(hios_session_t));
    if (session == NULL) {
        return NULL;
    }
    session->magic = HIOS_SESSION_MAGIC;
    pthread_mutex_lock(&g_lock);
    g_shutdown = false;
    g_woken = false;
    pthread_mutex_unlock(&g_lock);
    return session;
}

int32_t hios_detach(void *raw) {
    hios_session_t *session = (hios_session_t *)raw;
    if (session != NULL) {
        session->magic = 0;
        free(session);
    }
    return 0;
}

int32_t hios_commit(void *raw, const uint8_t *ptr, uint64_t len) {
    if (raw == NULL || (ptr == NULL && len > 0)) {
        return -1;
    }
    hios_wake_fn wake = NULL;
    void *ctx = NULL;
    pthread_mutex_lock(&g_lock);
    int32_t rc = queue_push(&g_commands, ptr, len);
    if (rc == 0) {
        wake = g_wake_fn;
        ctx = g_wake_ctx;
    }
    pthread_mutex_unlock(&g_lock);
    if (wake != NULL) {
        wake(ctx);
    }
    return rc;
}

int32_t hios_next_event(void *raw, uint32_t timeout_ms, uint8_t *out_ptr, uint64_t out_len) {
    if (raw == NULL || (out_ptr == NULL && out_len > 0)) {
        return -1;
    }
    pthread_mutex_lock(&g_lock);
    if (g_events.head == NULL && !g_shutdown && !g_woken) {
        if (timeout_ms == 0) {
            while (g_events.head == NULL && !g_shutdown && !g_woken) {
                pthread_cond_wait(&g_event_cond, &g_lock);
            }
        } else {
            struct timespec ts;
            clock_gettime(CLOCK_REALTIME, &ts);
            uint64_t add_ns = (uint64_t)timeout_ms * UINT64_C(1000000);
            ts.tv_sec += (time_t)(add_ns / UINT64_C(1000000000));
            ts.tv_nsec += (long)(add_ns % UINT64_C(1000000000));
            if (ts.tv_nsec >= 1000000000L) {
                ts.tv_sec += 1;
                ts.tv_nsec -= 1000000000L;
            }
            while (g_events.head == NULL && !g_shutdown && !g_woken) {
                int err = pthread_cond_timedwait(&g_event_cond, &g_lock, &ts);
                if (err == ETIMEDOUT) {
                    break;
                }
            }
        }
    }

    if (g_events.head != NULL) {
        hios_frame_t *head = g_events.head;
        if (head->len > out_len || head->len > (uint64_t)INT32_MAX) {
            pthread_mutex_unlock(&g_lock);
            return -2;
        }
        hios_frame_t *frame = queue_pop(&g_events);
        pthread_mutex_unlock(&g_lock);
        int32_t n = (int32_t)frame->len;
        if (frame->len > 0) {
            memcpy(out_ptr, frame->data, (size_t)frame->len);
            free(frame->data);
        }
        free(frame);
        return n;
    }

    bool shutdown = g_shutdown;
    g_woken = false;
    pthread_mutex_unlock(&g_lock);
    return shutdown ? -1 : 0;
}

int32_t hios_wake(void *raw) {
    if (raw == NULL) {
        return -1;
    }
    pthread_mutex_lock(&g_lock);
    g_woken = true;
    pthread_cond_broadcast(&g_event_cond);
    pthread_mutex_unlock(&g_lock);
    return 0;
}

int32_t hios_push_local_event(void *raw, const uint8_t *ptr, uint64_t len) {
    if (raw == NULL) {
        return -1;
    }
    return hios_host_push_event(ptr, len);
}

int32_t hios_drain_local_command(void *raw, uint8_t *out_ptr, uint64_t out_len) {
    if (raw == NULL || (out_ptr == NULL && out_len > 0)) {
        return -1;
    }
    pthread_mutex_lock(&g_lock);
    if (g_commands.head == NULL) {
        pthread_mutex_unlock(&g_lock);
        return 0;
    }
    if (g_commands.head->len > out_len || g_commands.head->len > (uint64_t)INT32_MAX) {
        pthread_mutex_unlock(&g_lock);
        return -2;
    }
    hios_frame_t *frame = queue_pop(&g_commands);
    pthread_mutex_unlock(&g_lock);
    int32_t n = (int32_t)frame->len;
    if (frame->len > 0) {
        memcpy(out_ptr, frame->data, (size_t)frame->len);
        free(frame->data);
    }
    free(frame);
    return n;
}

void hios_host_register_wake(hios_wake_fn fn, void *ctx) {
    pthread_mutex_lock(&g_lock);
    g_wake_fn = fn;
    g_wake_ctx = ctx;
    bool has_pending = g_commands.head != NULL;
    pthread_mutex_unlock(&g_lock);
    if (has_pending && fn != NULL) {
        fn(ctx);
    }
}

int32_t hios_host_push_event(const uint8_t *ptr, uint64_t len) {
    if (ptr == NULL && len > 0) {
        return -1;
    }
    pthread_mutex_lock(&g_lock);
    int32_t rc = queue_push(&g_events, ptr, len);
    if (rc == 0) {
        pthread_cond_signal(&g_event_cond);
    }
    pthread_mutex_unlock(&g_lock);
    return rc;
}

int32_t hios_host_pop_command(uint8_t **out_buf, uint64_t *out_len) {
    if (out_buf == NULL || out_len == NULL) {
        return 0;
    }
    pthread_mutex_lock(&g_lock);
    hios_frame_t *frame = queue_pop(&g_commands);
    pthread_mutex_unlock(&g_lock);
    if (frame == NULL) {
        *out_buf = NULL;
        *out_len = 0;
        return 0;
    }
    *out_buf = frame->data;
    *out_len = frame->len;
    free(frame);
    return 1;
}

void hios_host_free_buffer(uint8_t *buf) {
    free(buf);
}

void hios_host_shutdown(void) {
    pthread_mutex_lock(&g_lock);
    g_shutdown = true;
    pthread_cond_broadcast(&g_event_cond);
    pthread_mutex_unlock(&g_lock);
}
