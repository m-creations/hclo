/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "hclo.h"
#include "minunit.h"
#include "test_helpers.h"

#define MINVERSION_TEST_PORT 17895
#define CIPHER_TEST_PORT 17896
#define MAXVERSION_TEST_PORT 17897
#define MTLS_TEST_PORT 17898

#define HCLO_TEST_TLS1_2 0x0303
#define HCLO_TEST_TLS1_3 0x0304

int mu_tests_run = 0;

static void echo_handler(hclo_request_t *req, int64_t handler_id)
{
    char body[256];
    int len = snprintf(body, sizeof(body), "id=%lld\n", (long long)handler_id);
    hclo_header_t headers[] = {
        {{"Content-Type", 12}, {"text/plain", 10}},
    };
    hclo_respond(req, 200, "OK", headers, 1, body, (size_t)len);
}

static int curl_exit_code(const char *cmd)
{
    char response[4096];
    FILE *p = popen(cmd, "r");
    assert(p != NULL);
    fread(response, 1, sizeof(response) - 1, p);
    return pclose(p);
}

static const char *test_min_version_floor_rejects_a_client_capped_below_it(void)
{
    char cmd[160];
    snprintf(cmd, sizeof(cmd), "curl -sk --tlsv1.2 --tls-max 1.2 https://127.0.0.1:%d/", MINVERSION_TEST_PORT);
    mu_assert("expected TLS1.2-capped client to be rejected by a TLS1.3 floor", curl_exit_code(cmd) != 0);
    return NULL;
}

static const char *test_cipher_suite_pins_the_negotiated_pre_tls1_3_cipher(void)
{
    char cmd[220];
    char response[4096];
    snprintf(cmd, sizeof(cmd),
             "curl -sk -v --tlsv1.2 --tls-max 1.2 --ciphers ECDHE-RSA-AES256-GCM-SHA384 "
             "https://127.0.0.1:%d/ 2>&1",
             CIPHER_TEST_PORT);
    FILE *p = popen(cmd, "r");
    mu_assert("popen failed", p != NULL);
    size_t n = fread(response, 1, sizeof(response) - 1, p);
    response[n] = '\0';
    mu_assert("curl exited nonzero for the allowed cipher", pclose(p) == 0);
    mu_assert("expected the configured cipher to be negotiated",
              strstr(response, "ECDHE-RSA-AES256-GCM-SHA384") != NULL);
    return NULL;
}

static const char *test_cipher_suite_rejects_a_cipher_not_in_the_list(void)
{
    /* a client offering only an excluded cipher must fail */
    char cmd[200];
    snprintf(cmd, sizeof(cmd),
             "curl -sk --tlsv1.2 --tls-max 1.2 --ciphers ECDHE-RSA-AES128-GCM-SHA256 "
             "https://127.0.0.1:%d/",
             CIPHER_TEST_PORT);
    mu_assert("expected excluded cipher to be rejected", curl_exit_code(cmd) != 0);
    return NULL;
}

static const char *test_max_version_ceiling_rejects_a_client_offering_only_above_it(void)
{
    char cmd[160];
    snprintf(cmd, sizeof(cmd), "curl -sk --tlsv1.3 --tls-max 1.3 https://127.0.0.1:%d/", MAXVERSION_TEST_PORT);
    mu_assert("expected TLS1.3-only client to be rejected by a TLS1.2 ceiling", curl_exit_code(cmd) != 0);
    return NULL;
}

static const char *test_client_ca_file_accepts_a_request_with_the_right_client_cert(void)
{
    char cmd[300];
    char response[4096];
    snprintf(cmd, sizeof(cmd),
             "curl -sk --cert build/tls_config_client_cert.pem --key build/tls_config_client_key.pem "
             "https://127.0.0.1:%d/",
             MTLS_TEST_PORT);
    FILE *p = popen(cmd, "r");
    mu_assert("popen failed", p != NULL);
    size_t n = fread(response, 1, sizeof(response) - 1, p);
    response[n] = '\0';
    mu_assert("curl exited nonzero with a valid client cert", pclose(p) == 0);
    mu_assert("expected id=42 with a valid client cert", strstr(response, "id=42") != NULL);
    return NULL;
}

static const char *test_client_ca_file_rejects_a_request_without_a_client_cert(void)
{
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "curl -sk https://127.0.0.1:%d/", MTLS_TEST_PORT);
    mu_assert("expected a request with no client cert to be rejected", curl_exit_code(cmd) != 0);
    return NULL;
}

static const char *all_tests(void)
{
    mu_run_test(test_min_version_floor_rejects_a_client_capped_below_it);
    mu_run_test(test_cipher_suite_pins_the_negotiated_pre_tls1_3_cipher);
    mu_run_test(test_cipher_suite_rejects_a_cipher_not_in_the_list);
    mu_run_test(test_max_version_ceiling_rejects_a_client_offering_only_above_it);
    mu_run_test(test_client_ca_file_accepts_a_request_with_the_right_client_cert);
    mu_run_test(test_client_ca_file_rejects_a_request_without_a_client_cert);
    return NULL;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);
    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);

    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/tls_config_key.pem -out build/tls_config_cert.pem "
                   "-days 1 -subj /CN=localhost >/dev/null 2>&1") == 0);

    hclo_tls_config_t minver_config = {
        .cert_chain_file = "build/tls_config_cert.pem",
        .private_key_file = "build/tls_config_key.pem",
        .min_version = HCLO_TEST_TLS1_3,
    };
    hclo_tls_ctx_t *minver_ctx = hclo_tls_ctx_create(&minver_config);
    assert(minver_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", MINVERSION_TEST_PORT, minver_ctx) == 0);

    hclo_tls_config_t cipher_config = {
        .cert_chain_file = "build/tls_config_cert.pem",
        .private_key_file = "build/tls_config_key.pem",
        .cipher_suite = "ECDHE-RSA-AES256-GCM-SHA384",
    };
    hclo_tls_ctx_t *cipher_ctx = hclo_tls_ctx_create(&cipher_config);
    assert(cipher_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", CIPHER_TEST_PORT, cipher_ctx) == 0);

    hclo_tls_config_t maxver_config = {
        .cert_chain_file = "build/tls_config_cert.pem",
        .private_key_file = "build/tls_config_key.pem",
        .max_version = HCLO_TEST_TLS1_2,
    };
    hclo_tls_ctx_t *maxver_ctx = hclo_tls_ctx_create(&maxver_config);
    assert(maxver_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", MAXVERSION_TEST_PORT, maxver_ctx) == 0);

    /* mTLS: a CA and a client certificate it signs */
    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/tls_config_ca_key.pem -out build/tls_config_ca_cert.pem "
                   "-days 1 -subj /CN=test-ca >/dev/null 2>&1") == 0);
    assert(system("openssl req -newkey rsa:2048 -nodes "
                   "-keyout build/tls_config_client_key.pem -out build/tls_config_client_csr.pem "
                   "-subj /CN=test-client >/dev/null 2>&1") == 0);
    assert(system("openssl x509 -req -in build/tls_config_client_csr.pem "
                   "-CA build/tls_config_ca_cert.pem -CAkey build/tls_config_ca_key.pem -CAcreateserial "
                   "-out build/tls_config_client_cert.pem -days 1 >/dev/null 2>&1") == 0);
    hclo_tls_config_t mtls_config = {
        .cert_chain_file = "build/tls_config_cert.pem",
        .private_key_file = "build/tls_config_key.pem",
        .client_ca_file = "build/tls_config_ca_cert.pem",
    };
    hclo_tls_ctx_t *mtls_ctx = hclo_tls_ctx_create(&mtls_config);
    assert(mtls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", MTLS_TEST_PORT, mtls_ctx) == 0);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, hclo_test_run_server, server) == 0);

    const char *result = all_tests();
    printf("%d test(s) run\n", mu_tests_run);
    if (result != NULL) {
        printf("FAIL: %s\n", result);
        return 1;
    }
    printf("PASS: TLS configuration (versions, ciphers, mTLS)\n");
    return 0;
}
