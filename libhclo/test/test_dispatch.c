/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <stdint.h>
#include <stdio.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define TEST_PORT 17890

int mu_tests_run = 0;

static void echo_handler(hclo_request_t *req, int64_t handler_id)
{
    char body[256];
    int len;
    hclo_header_t headers[] = {
        {{"Content-Type", 12}, {"text/plain", 10}},
    };

    if (req->query.base != NULL)
        len = snprintf(body, sizeof(body), "id=%lld\nquery=%.*s\n", (long long)handler_id, (int)req->query.len, req->query.base);
    else
        len = snprintf(body, sizeof(body), "id=%lld\n", (long long)handler_id);

    hclo_respond(req, 200, "OK", headers, 1, body, (size_t)len);
}

static const char *test_dispatch_routes_to_registered_handler(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/", response, sizeof(response));
    mu_assert("expected 200 for /", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected id=42 for /", strstr(response, "id=42") != NULL);
    mu_assert("expected no query for /", strstr(response, "query=") == NULL);
    return NULL;
}

static const char *test_dispatch_routes_second_path_by_its_own_handler_id(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/other", response, sizeof(response));
    mu_assert("expected 200 for /other", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected id=99 for /other", strstr(response, "id=99") != NULL);
    return NULL;
}

static const char *test_query_string_is_parsed_and_passed_to_the_handler(void)
{
    char response[4096];
    hclo_test_http_get(TEST_PORT, "/?a=1&b=2", response, sizeof(response));
    mu_assert("expected 200 for /?a=1&b=2", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected id=42 for /?a=1&b=2", strstr(response, "id=42") != NULL);
    mu_assert("expected query=a=1&b=2", strstr(response, "query=a=1&b=2") != NULL);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_dispatch_routes_to_registered_handler);
    mu_run_test(test_dispatch_routes_second_path_by_its_own_handler_id);
    mu_run_test(test_query_string_is_parsed_and_passed_to_the_handler);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);
    assert(hclo_register_path(host, "/other", echo_handler, 99) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: dispatch and query-string routing\n");
    return 0;
}
