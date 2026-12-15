/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define TEST_PORT 17892

int mu_tests_run = 0;

static pthread_mutex_t g_async_lock = PTHREAD_MUTEX_INITIALIZER;
static hclo_pending_t *g_async_pending = NULL;
static int g_wakeup_fd = -1;

static void *async_worker(void *arg)
{
    (void)arg;
    usleep(50000); /* stand-in for a slow query */

    uint64_t one = 1;
    assert(write(g_wakeup_fd, &one, sizeof(one)) == sizeof(one));
    return NULL;
}

static void async_handler(hclo_request_t *req, int64_t handler_id)
{
    pthread_t worker;

    (void)handler_id;
    pthread_mutex_lock(&g_async_lock);
    g_async_pending = hclo_defer_response(req);
    pthread_mutex_unlock(&g_async_lock);

    assert(pthread_create(&worker, NULL, async_worker, NULL) == 0);
    pthread_detach(worker);
}

static void on_async_wakeup(int64_t handler_id)
{
    static const char body[] = "async result\n";
    hclo_pending_t *pending;

    (void)handler_id;
    pthread_mutex_lock(&g_async_lock);
    pending = g_async_pending;
    g_async_pending = NULL;
    pthread_mutex_unlock(&g_async_lock);

    if (pending != NULL)
        hclo_complete_response(pending, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

static const char *test_worker_thread_and_eventfd_wakeup_deliver_a_deferred_response(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/async", response, sizeof(response));
    mu_assert("expected 200 for /async", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected async result body", strstr(response, "async result") != NULL);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_worker_thread_and_eventfd_wakeup_deliver_a_deferred_response);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/async", async_handler, 0) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

    g_wakeup_fd = hclo_create_wakeup(server, on_async_wakeup, 0);
    assert(g_wakeup_fd != -1);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: async worker pool (eventfd wakeup)\n");
    return 0;
}
