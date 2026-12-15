/* SPDX-FileCopyrightText: © 2024 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <stdint.h>
#include <stdio.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define TEST_PORT 17885

int mu_tests_run = 0;

static const hclo_header_t event_stream_headers[] = {
    {{(char *)"content-type", 12}, {(char *)"text/event-stream", 17}},
};

static void stream_all_handler(hclo_request_t *req, int64_t handler_id)
{
    hclo_pending_t *pending;

    (void)handler_id;
    pending = hclo_defer_response(req);
    assert(hclo_stream_send(pending, 200, "OK", event_stream_headers, 1, "one\n", 4) == 0);
    assert(hclo_stream_send(pending, 0, "", NULL, 0, "two\n", 4) == 0);
    hclo_stream_close(pending);
}

static void stream_burst_handler(hclo_request_t *req, int64_t handler_id)
{
    hclo_pending_t *pending;
    char chunk[32];
    int i;

    (void)handler_id;
    pending = hclo_defer_response(req);
    assert(hclo_stream_send(pending, 200, "OK", NULL, 0, NULL, 0) == 0);
    for (i = 0; i < 50; i++) {
        int len = snprintf(chunk, sizeof(chunk), "chunk-%02d\n", i);
        assert(hclo_stream_send(pending, 0, "", NULL, 0, chunk, (size_t)len) == 0);
    }
    hclo_stream_close(pending);
}

static hclo_pending_t *g_held_stream = NULL;

static void stream_hold_handler(hclo_request_t *req, int64_t handler_id)
{
    (void)handler_id;
    g_held_stream = hclo_defer_response(req);
    assert(hclo_stream_send(g_held_stream, 200, "OK", event_stream_headers, 1, "hello ", 6) == 0);
}

static void stream_push_handler(hclo_request_t *req, int64_t handler_id)
{
    static const char body[] = "pushed\n";

    (void)handler_id;
    if (g_held_stream != NULL) {
        hclo_stream_send(g_held_stream, 0, "", NULL, 0, "world\n", 6);
        hclo_stream_close(g_held_stream);
        g_held_stream = NULL;
    }
    hclo_respond(req, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

static const char *test_stream_from_one_handler_arrives_in_order(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/stream-all", response, sizeof(response));
    mu_assert("expected 200 for /stream-all", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected content-type header", strstr(response, "text/event-stream") != NULL);
    mu_assert("expected first chunk", strstr(response, "one") != NULL);
    mu_assert("expected second chunk after first",
              strstr(response, "one") < strstr(response, "two"));
    return NULL;
}

static const char *test_burst_of_chunks_arrives_complete_and_in_order(void)
{
    static char response[16384];
    const char *prev, *cur;
    char needle[32];
    int i;

    hclo_test_http_get(TEST_PORT, "/stream-burst", response, sizeof(response));
    mu_assert("expected 200 for /stream-burst", strstr(response, "HTTP/1.1 200") != NULL);
    prev = response;
    for (i = 0; i < 50; i++) {
        snprintf(needle, sizeof(needle), "chunk-%02d\n", i);
        cur = strstr(response, needle);
        mu_assert("expected every chunk of the burst", cur != NULL);
        mu_assert("expected chunks in send order", cur > prev);
        prev = cur;
    }
    return NULL;
}

static const char *test_pushed_chunk_reaches_a_held_stream(void)
{
    char response[4096];

    int fd_a = hclo_test_connect_and_send(TEST_PORT, "/stream-hold");
    usleep(50000); /* let the hold handler run before pushing */

    hclo_test_http_get(TEST_PORT, "/stream-push", response, sizeof(response));
    mu_assert("expected 200 for /stream-push", strstr(response, "HTTP/1.1 200") != NULL);

    hclo_test_read_response(fd_a, response, sizeof(response));
    mu_assert("expected 200 for the held stream", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected both chunks on the held stream", strstr(response, "hello ") != NULL && strstr(response, "world") != NULL);
    return NULL;
}

static const char *test_sending_after_disconnect_does_not_crash(void)
{
    char response[4096];

    hclo_test_get_and_disconnect(TEST_PORT, "/stream-hold");
    usleep(100000);

    /* a push into the abandoned stream must not crash the server */
    hclo_test_http_get(TEST_PORT, "/stream-push", response, sizeof(response));
    mu_assert("expected 200 for /stream-push after disconnect", strstr(response, "HTTP/1.1 200") != NULL);

    hclo_test_http_get(TEST_PORT, "/stream-all", response, sizeof(response));
    mu_assert("expected the server still serviceable", strstr(response, "two") != NULL);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_stream_from_one_handler_arrives_in_order);
    mu_run_test(test_burst_of_chunks_arrives_complete_and_in_order);
    mu_run_test(test_pushed_chunk_reaches_a_held_stream);
    mu_run_test(test_sending_after_disconnect_does_not_crash);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/stream-all", stream_all_handler, 0) == 0);
    assert(hclo_register_path(host, "/stream-burst", stream_burst_handler, 0) == 0);
    assert(hclo_register_path(host, "/stream-hold", stream_hold_handler, 0) == 0);
    assert(hclo_register_path(host, "/stream-push", stream_push_handler, 0) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: streaming responses\n");
    return 0;
}
