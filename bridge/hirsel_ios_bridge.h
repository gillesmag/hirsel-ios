#ifndef HIRSEL_IOS_BRIDGE_H
#define HIRSEL_IOS_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =========================================================================
 * Hirsel FFI-5 surface (called from Hirsel via Foreign[ios.Ios])
 * Every symbol carries the `hios_` prefix required by FFI-3.
 * ========================================================================= */

void *hios_attach(void);
int32_t hios_detach(void *session);

/* Non-waits: copies command bytes into outbound queue and wakes iOS main queue. */
int32_t hios_commit(void *session, const uint8_t *ptr, uint64_t len);

/* Waits: blocks on helper thread until next event arrives or timeout_ms expires.
 * Returns:
 *   > 0 : byte length written into out_ptr
 *     0 : timed out with no event
 *    -1 : bridge shut down / error
 *    -2 : out_len too small (event kept at head of queue; retry with larger buffer)
 */
int32_t hios_next_event(void *session, uint32_t timeout_ms, uint8_t *out_ptr, uint64_t out_len);

/* Non-waits: wakes any blocked hios_next_event call immediately. */
int32_t hios_wake(void *session);

/* Test helpers (allow headless Hirsel tests to drive the exact same C broker). */
int32_t hios_push_local_event(void *session, const uint8_t *ptr, uint64_t len);
int32_t hios_drain_local_command(void *session, uint8_t *out_ptr, uint64_t out_len);

/* =========================================================================
 * Native iOS Host surface (called from Swift / Objective-C on Thread 0)
 * ========================================================================= */

typedef void (*hios_wake_fn)(void *ctx);

void hios_host_register_wake(hios_wake_fn fn, void *ctx);
int32_t hios_host_push_event(const uint8_t *ptr, uint64_t len);

/* Pops oldest committed command buffer. Returns 1 if popped, 0 if empty.
 * Caller owns *out_buf and must release it with hios_host_free_buffer. */
int32_t hios_host_pop_command(uint8_t **out_buf, uint64_t *out_len);
void hios_host_free_buffer(uint8_t *buf);

void hios_host_shutdown(void);

/* Entry point exported by `hirsel build --staticlib`. */
int32_t hirsel_app_main(int32_t argc, char **argv);

#ifdef __cplusplus
}
#endif

#endif /* HIRSEL_IOS_BRIDGE_H */
