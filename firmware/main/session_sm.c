#include "session_sm.h"

#include <string.h>

void pk_session_sm_init(pk_session_sm_t *sm)
{
    if (!sm) return;
    memset(sm, 0, sizeof(*sm));
}

bool pk_session_sm_should_send_hello(pk_session_sm_t *sm,
                                     bool usb_connected,
                                     uint32_t now_ms,
                                     uint32_t retry_interval_ms)
{
    if (!sm) return false;
    bool send_now = false;
    if (usb_connected && !sm->prev_usb_connected) {
        send_now = true;
    } else if (usb_connected &&
               !sm->ever_received_host_msg &&
               (now_ms - sm->last_hello_ms) >= retry_interval_ms) {
        send_now = true;
    }
    sm->prev_usb_connected = usb_connected;
    if (send_now) {
        sm->last_hello_ms = now_ms;
    }
    return send_now;
}

bool pk_session_sm_on_host_msg(pk_session_sm_t *sm,
                               bool is_ping,
                               bool is_pulse,
                               uint32_t now_ms)
{
    if (!sm) return false;
    bool need_hello = false;
    if (is_ping) {
        // Always answer ping with hello as well when unshaken or after timeout/app-restart
        // (and on any ping probe so a restarted host app recovers fw/mac immediately)
        need_hello = true;
        sm->last_hello_ms = now_ms;
    }
    sm->ever_received_host_msg = true;
    if (is_pulse) {
        sm->online = true;
        sm->last_pulse_ms = now_ms;
    }
    return need_hello;
}

bool pk_session_sm_check_timeout(pk_session_sm_t *sm,
                                 uint32_t now_ms,
                                 uint32_t timeout_ms)
{
    if (!sm) return false;
    if (sm->online && (now_ms - sm->last_pulse_ms) >= timeout_ms) {
        sm->online = false;
        sm->ever_received_host_msg = false;
        return true;
    }
    return false;
}
