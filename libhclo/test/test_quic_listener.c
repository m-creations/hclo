/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define PLAIN_TEST_PORT 17910
#define QUIC_TEST_PORT 17911

/* from the h2o package, found on PATH */
#define H3_CLIENT "h2o-httpclient"

int mu_tests_run = 0;

static void echo_handler(hclo_request_t *req, int64_t handler_id)
{
    char body[256];
    int len = snprintf(body, sizeof(body), "id=%lld\n", (long long)handler_id);
    /* mixed-case names: the response must carry them lowercased */
    hclo_header_t headers[] = {
        {{"Content-Type", 12}, {"text/plain", 10}},
        {{"X-Custom-Foo", 12}, {"bar", 3}},
    };
    hclo_respond(req, 200, "OK", headers, 2, body, (size_t)len);
}

static const char *test_quic_listener_serves_http3(void)
{
    char cmd[192];
    char response[4096];
    /* -3 100: h3 only; 2>&1 keeps the response headers */
    snprintf(cmd, sizeof(cmd), "%s -3 100 -k https://127.0.0.1:%d/ 2>&1", H3_CLIENT, QUIC_TEST_PORT);
    FILE *p = popen(cmd, "r");
    mu_assert("popen failed", p != NULL);
    size_t n = fread(response, 1, sizeof(response) - 1, p);
    response[n] = '\0';
    mu_assert("h2o-httpclient exited nonzero", pclose(p) == 0);
    mu_assert("expected HTTP/3 status line", strstr(response, "HTTP/3 200") != NULL);
    mu_assert("expected id=42 body over h3", strstr(response, "id=42") != NULL);
    mu_assert("expected lowercased custom header over h3", strstr(response, "x-custom-foo: bar") != NULL);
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

static const char *test_listen_quic_rejects_mtls_ctx(void)
{
    /* client_ca_file set: hclo_listen_quic must fail with ENOTSUP */
    hclo_tls_config_t config = {
        .cert_chain_file = "build/quic_listener_cert.pem",
        .private_key_file = "build/quic_listener_key.pem",
        .client_ca_file = "build/quic_listener_cert.pem",
    };
    hclo_tls_ctx_t *mtls_ctx = hclo_tls_ctx_create(&config);
    mu_assert("mtls ctx creation failed", mtls_ctx != NULL);
    hclo_server_t *other = hclo_server_create();
    hclo_add_host(other, "default", 65535);
    errno = 0;
    mu_assert("expected hclo_listen_quic to fail for mTLS ctx",
              hclo_listen_quic(other, "127.0.0.1", QUIC_TEST_PORT + 1, mtls_ctx) == -1);
    mu_assert("expected ENOTSUP", errno == ENOTSUP);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_quic_listener_serves_http3);
    mu_run_test(test_plain_listener_on_the_same_server_still_works);
    mu_run_test(test_listen_quic_rejects_mtls_ctx);
    return NULL;
}

int main(void)
{
    /* a missing h3 client fails with a readable message */
    assert(system("command -v " H3_CLIENT " >/dev/null") == 0 &&
           "h2o-httpclient not on PATH (apt install h2o)");

    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);
    assert(hclo_listen(server, "127.0.0.1", PLAIN_TEST_PORT) == 0);

    /* Self-signed cert generated fresh per test run. */
    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/quic_listener_key.pem -out build/quic_listener_cert.pem "
                   "-days 1 -subj /CN=localhost >/dev/null 2>&1") == 0);
    hclo_tls_config_t tls_config = {
        .cert_chain_file = "build/quic_listener_cert.pem",
        .private_key_file = "build/quic_listener_key.pem",
    };
    hclo_tls_ctx_t *tls_ctx = hclo_tls_ctx_create(&tls_config);
    assert(tls_ctx != NULL);
    assert(hclo_listen_quic(server, "127.0.0.1", QUIC_TEST_PORT, tls_ctx) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: QUIC listener support\n");
    return 0;
}
