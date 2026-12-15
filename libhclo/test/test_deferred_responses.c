/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <stdint.h>
#include <stdio.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define TEST_PORT 17891

int mu_tests_run = 0;

static void defer_handler(hclo_request_t *req, int64_t handler_id)
{
    static const char body[] = "deferred hello\n";
    hclo_pending_t *pending;

    (void)handler_id;
    pending = hclo_defer_response(req);
    hclo_complete_response(pending, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

static hclo_pending_t *g_hold_pending = NULL;

static void defer_hold_handler(hclo_request_t *req, int64_t handler_id)
{
    (void)handler_id;
    g_hold_pending = hclo_defer_response(req);
}

static void trigger_handler(hclo_request_t *req, int64_t handler_id)
{
    static const char deferred_body[] = "deferred to A\n";
    static const char body[] = "triggered\n";

    (void)handler_id;
    if (g_hold_pending != NULL) {
        hclo_complete_response(g_hold_pending, 200, "OK", NULL, 0, deferred_body, sizeof(deferred_body) - 1);
        g_hold_pending = NULL;
    }
    hclo_respond(req, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

static hclo_pending_t *g_cancelled_pending = NULL;

static void defer_cancel_handler(hclo_request_t *req, int64_t handler_id)
{
    (void)handler_id;
    g_cancelled_pending = hclo_defer_response(req);
}

static void complete_cancel_handler(hclo_request_t *req, int64_t handler_id)
{
    static const char stale_body[] = "stale completion, should not crash\n";
    static const char body[] = "triggered\n";

    (void)handler_id;
    if (g_cancelled_pending != NULL)
        hclo_complete_response(g_cancelled_pending, 200, "OK", NULL, 0, stale_body, sizeof(stale_body) - 1);

    hclo_respond(req, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

static int g_cancel_wired = 0;

static void on_cancel_noop(int64_t handler_id)
{
    (void)handler_id;
}

static void cancel_wiring_handler(hclo_request_t *req, int64_t handler_id)
{
    hclo_pending_t *pending = hclo_defer_response(req);
    (void)handler_id;
    hclo_pending_on_cancel(pending, on_cancel_noop, 0);
    g_cancel_wired = 1;
    hclo_complete_response(pending, 200, "OK", NULL, 0, "ok\n", 3);
}

static const char *test_defer_then_complete_sends_real_bytes(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/defer", response, sizeof(response));
    mu_assert("expected 200 for /defer", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected deferred hello body", strstr(response, "deferred hello") != NULL);
    return NULL;
}

static const char *test_deferred_completion_reaches_a_separate_waiting_client(void)
{
    char response[4096];

    /* A holds a deferred response, B's dispatch completes it, A receives it */
    int fd_a = hclo_test_connect_and_send(TEST_PORT, "/defer-hold");

    hclo_test_http_get(TEST_PORT, "/trigger", response, sizeof(response));
    mu_assert("expected 200 for /trigger", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected triggered body for B", strstr(response, "triggered") != NULL);

    hclo_test_read_response(fd_a, response, sizeof(response));
    mu_assert("expected 200 for A", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected deferred to A", strstr(response, "deferred to A") != NULL);
    return NULL;
}

static const char *test_completing_an_abandoned_pending_does_not_crash(void)
{
    char response[4096];

    hclo_test_get_and_disconnect(TEST_PORT, "/defer-cancel");
    usleep(100000); /* give the evloop a moment, in case anything would notice the close */

    hclo_test_http_get(TEST_PORT, "/complete-cancel", response, sizeof(response));
    mu_assert("expected 200 for /complete-cancel", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected triggered body", strstr(response, "triggered") != NULL);
    return NULL;
}

static const char *test_pending_on_cancel_wiring_accepted_without_crashing(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/cancel-wiring", response, sizeof(response));
    mu_assert("expected 200 for /cancel-wiring", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected cancel callback to be wired", g_cancel_wired);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_defer_then_complete_sends_real_bytes);
    mu_run_test(test_deferred_completion_reaches_a_separate_waiting_client);
    mu_run_test(test_completing_an_abandoned_pending_does_not_crash);
    mu_run_test(test_pending_on_cancel_wiring_accepted_without_crashing);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/defer", defer_handler, 0) == 0);
    assert(hclo_register_path(host, "/defer-hold", defer_hold_handler, 0) == 0);
    assert(hclo_register_path(host, "/trigger", trigger_handler, 0) == 0);
    assert(hclo_register_path(host, "/defer-cancel", defer_cancel_handler, 0) == 0);
    assert(hclo_register_path(host, "/complete-cancel", complete_cancel_handler, 0) == 0);
    assert(hclo_register_path(host, "/cancel-wiring", cancel_wiring_handler, 0) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: deferred responses (generator pattern)\n");
    return 0;
}
