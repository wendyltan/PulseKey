#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool ever_received_host_msg;
    bool online;
    uint32_t last_pulse_ms;
    uint32_t last_hello_ms;
    bool prev_usb_connected;
} pk_session_sm_t;

void pk_session_sm_init(pk_session_sm_t *sm);

/**
 * @brief Evaluate whether comms_task should transmit a `hello` handshake now.
 * Sends on USB connect rising edge or periodically while `ever_received_host_msg` is false.
 */
bool pk_session_sm_should_send_hello(pk_session_sm_t *sm,
                                     bool usb_connected,
                                     uint32_t now_ms,
                                     uint32_t retry_interval_ms);

/**
 * @brief Handle incoming Host -> Device message.
 * @param is_ping  True if message type is PK_MSG_PING.
 * @param is_pulse True if message type is PK_MSG_PULSE.
 * @return True if `hello` should be sent alongside `pong` (when unshaken / timed out / ping reconnect).
 */
bool pk_session_sm_on_host_msg(pk_session_sm_t *sm,
                               bool is_ping,
                               bool is_pulse,
                               uint32_t now_ms);

/**
 * @brief Check telemetry timeout; resets `ever_received_host_msg = false` and `online = false`
 * so `hello` handshake resumes automatically if the host app restarts or reconnects.
 * @return True on transition from online -> standby timeout.
 */
bool pk_session_sm_check_timeout(pk_session_sm_t *sm,
                                 uint32_t now_ms,
                                 uint32_t timeout_ms);

#ifdef __cplusplus
}
#endif
