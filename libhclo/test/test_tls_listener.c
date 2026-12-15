/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#define _GNU_SOURCE /* strcasestr */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define PLAIN_TEST_PORT 17893
#define TLS_TEST_PORT 17894

int mu_tests_run = 0;

static void echo_handler(hclo_request_t *req, int64_t handler_id)
{
    char body[256];
    int len = snprintf(body, sizeof(body), "id=%lld\n", (long long)handler_id);
    /* X-Custom-Foo is no token header: it shows the lowercasing of plain names */
    hclo_header_t headers[] = {
        {{"Content-Type", 12}, {"text/plain", 10}},
        {{"X-Custom-Foo", 12}, {"bar", 3}},
    };
    hclo_respond(req, 200, "OK", headers, 2, body, (size_t)len);
}

static const char *test_tls_listener_serves_https_over_http1_1(void)
{
    char cmd[160];
    char response[4096];
    snprintf(cmd, sizeof(cmd), "curl -sk --http1.1 https://127.0.0.1:%d/", TLS_TEST_PORT);
    FILE *p = popen(cmd, "r");
    mu_assert("popen failed", p != NULL);
    size_t n = fread(response, 1, sizeof(response) - 1, p);
    response[n] = '\0';
    mu_assert("curl exited nonzero", pclose(p) == 0);
    mu_assert("expected id=42 over TLS", strstr(response, "id=42") != NULL);
    return NULL;
}

static const char *test_tls_listener_negotiates_http2_with_mixed_case_headers(void)
{
    char cmd[192];
    char response[4096];
    snprintf(cmd, sizeof(cmd),
             "curl -sk --http2 -i -w '\\n___HTTPVER:%%{http_version}___\\n' https://127.0.0.1:%d/", TLS_TEST_PORT);
    FILE *p = popen(cmd, "r");
    mu_assert("popen failed", p != NULL);
    size_t n = fread(response, 1, sizeof(response) - 1, p);
    response[n] = '\0';
    mu_assert("curl exited nonzero", pclose(p) == 0);
    mu_assert("expected HTTP/2 negotiated", strstr(response, "___HTTPVER:2___") != NULL);
    mu_assert("expected id=42 body over h2", strstr(response, "id=42") != NULL);
    mu_assert("expected mixed-case custom header lowercased and delivered",
               strcasestr(response, "x-custom-foo: bar") != NULL);
    return NULL;
}

static const char *test_plain_listener_on_the_same_server_still_works(void)
{
    char response[4096];
    hclo_test_http_get(PLAIN_TEST_PORT, "/", response, sizeof(response));
    mu_assert("expected 200 for plain listener", strstr(response, "HTTP/1.1 200") != NULL);
    mu_assert("expected id=42 for plain listener", strstr(response, "id=42") != NULL);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_tls_listener_serves_https_over_http1_1);
    mu_run_test(test_tls_listener_negotiates_http2_with_mixed_case_headers);
    mu_run_test(test_plain_listener_on_the_same_server_still_works);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);
    assert(hclo_listen(server, "127.0.0.1", PLAIN_TEST_PORT) == 0);

    /* Self-signed cert generated fresh per test run. */
    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/tls_listener_key.pem -out build/tls_listener_cert.pem "
                   "-days 1 -subj /CN=localhost >/dev/null 2>&1") == 0);
    hclo_tls_config_t tls_config = {
        .cert_chain_file = "build/tls_listener_cert.pem",
        .private_key_file = "build/tls_listener_key.pem",
    };
    hclo_tls_ctx_t *tls_ctx = hclo_tls_ctx_create(&tls_config);
    assert(tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_TEST_PORT, tls_ctx) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: TLS listener support\n");
    return 0;
}
