/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <assert.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "hclo.h"

#define TEST_PORT 17890
#define TLS_TEST_PORT 17891
#define TLS_MINVERSION_TEST_PORT 17901
#define TLS_CIPHER_TEST_PORT 17902
#define TLS_MTLS_TEST_PORT 17903
#define TLS_MAXVERSION_TEST_PORT 17905

/* raw OpenSSL *_VERSION values */
#define HCLO_TEST_TLS1_2 0x0303
#define HCLO_TEST_TLS1_3 0x0304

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

static hclo_pending_t *g_hold_pending = NULL;
static hclo_pending_t *g_cancelled_pending = NULL;

static void defer_handler(hclo_request_t *req, int64_t handler_id)
{
    static const char body[] = "deferred hello\n";
    hclo_pending_t *pending;

    (void)handler_id;
    pending = hclo_defer_response(req);
    hclo_complete_response(pending, 200, "OK", NULL, 0, body, sizeof(body) - 1);
}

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

static void *run_server(void *arg)
{
    hclo_server_t *server = arg;
    hclo_run(server);
    return NULL;
}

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

static int connect_and_send(const char *target)
{
    int fd = -1;

    for (int attempt = 0; attempt < 50; attempt++) {
        fd = socket(AF_INET, SOCK_STREAM, 0);
        assert(fd != -1);

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(TEST_PORT);
        addr.sin_addr.s_addr = htonl(0x7f000001);

        if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0)
            break;

        close(fd);
        fd = -1;
        usleep(10000); /* 10ms */
    }
    assert(fd != -1);

    char request[256];
    int req_len = snprintf(request, sizeof(request), "GET %s HTTP/1.1\r\nHost: default\r\nConnection: close\r\n\r\n", target);
    assert(write(fd, request, (size_t)req_len) == req_len);
    return fd;
}

static size_t read_response(int fd, char *out, size_t outsz)
{
    size_t total = 0;
    ssize_t n;

    while (total < outsz - 1 && (n = read(fd, out + total, outsz - 1 - total)) > 0)
        total += (size_t)n;
    out[total] = '\0';
    close(fd);
    return total;
}

static size_t http_get(const char *target, char *out, size_t outsz)
{
    return read_response(connect_and_send(target), out, outsz);
}

static void get_and_disconnect(const char *target)
{
    close(connect_and_send(target));
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);
    assert(hclo_register_path(host, "/other", echo_handler, 99) == 0);
    assert(hclo_register_path(host, "/defer", defer_handler, 0) == 0);
    assert(hclo_register_path(host, "/defer-hold", defer_hold_handler, 0) == 0);
    assert(hclo_register_path(host, "/trigger", trigger_handler, 0) == 0);
    assert(hclo_register_path(host, "/defer-cancel", defer_cancel_handler, 0) == 0);
    assert(hclo_register_path(host, "/complete-cancel", complete_cancel_handler, 0) == 0);
    assert(hclo_register_path(host, "/async", async_handler, 0) == 0);
    assert(hclo_register_path(host, "/cancel-wiring", cancel_wiring_handler, 0) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

    /* self-signed certificate, generated per test run */
    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/tls_test_key.pem -out build/tls_test_cert.pem "
                   "-days 1 -subj /CN=localhost >/dev/null 2>&1") == 0);
    hclo_tls_config_t tls_config = {
        .cert_chain_file = "build/tls_test_cert.pem",
        .private_key_file = "build/tls_test_key.pem",
    };
    hclo_tls_ctx_t *tls_ctx = hclo_tls_ctx_create(&tls_config);
    assert(tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_TEST_PORT, tls_ctx) == 0);

    /* min_version: a client capped below it is rejected */
    hclo_tls_config_t minver_config = {
        .cert_chain_file = "build/tls_test_cert.pem",
        .private_key_file = "build/tls_test_key.pem",
        .min_version = HCLO_TEST_TLS1_3,
    };
    hclo_tls_ctx_t *minver_tls_ctx = hclo_tls_ctx_create(&minver_config);
    assert(minver_tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_MINVERSION_TEST_PORT, minver_tls_ctx) == 0);

    /* cipher_suite: the configured cipher is the one negotiated */
    hclo_tls_config_t cipher_config = {
        .cert_chain_file = "build/tls_test_cert.pem",
        .private_key_file = "build/tls_test_key.pem",
        .cipher_suite = "ECDHE-RSA-AES256-GCM-SHA384",
    };
    hclo_tls_ctx_t *cipher_tls_ctx = hclo_tls_ctx_create(&cipher_config);
    assert(cipher_tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_CIPHER_TEST_PORT, cipher_tls_ctx) == 0);

    /* max_version: a client offering only a higher version is rejected */
    hclo_tls_config_t maxver_config = {
        .cert_chain_file = "build/tls_test_cert.pem",
        .private_key_file = "build/tls_test_key.pem",
        .max_version = HCLO_TEST_TLS1_2,
    };
    hclo_tls_ctx_t *maxver_tls_ctx = hclo_tls_ctx_create(&maxver_config);
    assert(maxver_tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_MAXVERSION_TEST_PORT, maxver_tls_ctx) == 0);

    /* client_ca_file: a CA and a client certificate it signs */
    assert(system("openssl req -x509 -newkey rsa:2048 -nodes "
                   "-keyout build/tls_test_ca_key.pem -out build/tls_test_ca_cert.pem "
                   "-days 1 -subj /CN=test-ca >/dev/null 2>&1") == 0);
    assert(system("openssl req -newkey rsa:2048 -nodes "
                   "-keyout build/tls_test_client_key.pem -out build/tls_test_client_csr.pem "
                   "-subj /CN=test-client >/dev/null 2>&1") == 0);
    assert(system("openssl x509 -req -in build/tls_test_client_csr.pem "
                   "-CA build/tls_test_ca_cert.pem -CAkey build/tls_test_ca_key.pem -CAcreateserial "
                   "-out build/tls_test_client_cert.pem -days 1 >/dev/null 2>&1") == 0);
    hclo_tls_config_t mtls_config = {
        .cert_chain_file = "build/tls_test_cert.pem",
        .private_key_file = "build/tls_test_key.pem",
        .client_ca_file = "build/tls_test_ca_cert.pem",
    };
    hclo_tls_ctx_t *mtls_tls_ctx = hclo_tls_ctx_create(&mtls_config);
    assert(mtls_tls_ctx != NULL);
    assert(hclo_listen_tls(server, "127.0.0.1", TLS_MTLS_TEST_PORT, mtls_tls_ctx) == 0);

    g_wakeup_fd = hclo_create_wakeup(server, on_async_wakeup, 0);
    assert(g_wakeup_fd != -1);

    pthread_t thread;
    assert(pthread_create(&thread, NULL, run_server, server) == 0);

    char response[4096];

    http_get("/", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "id=42") != NULL);
    assert(strstr(response, "query=") == NULL);

    http_get("/other", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "id=99") != NULL);

    http_get("/?a=1&b=2", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "id=42") != NULL);
    assert(strstr(response, "query=a=1&b=2") != NULL);

    printf("PASS: per-path handler_id dispatch and query-string parsing both verified\n");

    http_get("/defer", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "deferred hello") != NULL);

    printf("PASS: defer-response + complete-response basic mechanism verified\n");

    int fd_a = connect_and_send("/defer-hold");

    http_get("/trigger", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "triggered") != NULL);

    read_response(fd_a, response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "deferred to A") != NULL);

    printf("PASS: deferred completion delivered to a separate, still-waiting client\n");

    get_and_disconnect("/defer-cancel");
    usleep(100000); /* give the evloop a moment, in case anything would notice the close */

    http_get("/complete-cancel", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "triggered") != NULL);

    printf("PASS: completing an already-abandoned pending a second time does not crash\n");

    http_get("/async", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(strstr(response, "async result") != NULL);

    printf("PASS: worker thread + eventfd wakeup delivered a deferred response\n");

    http_get("/cancel-wiring", response, sizeof(response));
    assert(strstr(response, "HTTP/1.1 200") != NULL);
    assert(g_cancel_wired);

    printf("PASS: hclo_pending_on_cancel wiring accepted without crashing\n");

    {
        char cmd[128];
        snprintf(cmd, sizeof(cmd), "curl -sk https://127.0.0.1:%d/", TLS_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        size_t n = fread(response, 1, sizeof(response) - 1, p);
        response[n] = '\0';
        assert(pclose(p) == 0);
        assert(strstr(response, "id=42") != NULL);
    }

    printf("PASS: hclo_listen_tls serves HTTPS over HTTP/1.1 (curl -k), plain listener unaffected\n");

    {
        char cmd[160];
        snprintf(cmd, sizeof(cmd), "curl -sk --tlsv1.2 --tls-max 1.2 https://127.0.0.1:%d/", TLS_MINVERSION_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        fread(response, 1, sizeof(response) - 1, p);
        assert(pclose(p) != 0); /* client capped at TLS1.2 must fail against a TLS1.3 floor */
    }

    printf("PASS: min_version floor rejects a client capped below it\n");

    {
        char cmd[220];
        snprintf(cmd, sizeof(cmd),
                 "curl -sk -v --tlsv1.2 --tls-max 1.2 --ciphers ECDHE-RSA-AES256-GCM-SHA384 "
                 "https://127.0.0.1:%d/ 2>&1",
                 TLS_CIPHER_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        size_t n = fread(response, 1, sizeof(response) - 1, p);
        response[n] = '\0';
        assert(pclose(p) == 0);
        assert(strstr(response, "ECDHE-RSA-AES256-GCM-SHA384") != NULL);
    }

    /* a client offering only an excluded cipher must fail */
    {
        char cmd[200];
        snprintf(cmd, sizeof(cmd),
                 "curl -sk --tlsv1.2 --tls-max 1.2 --ciphers ECDHE-RSA-AES128-GCM-SHA256 "
                 "https://127.0.0.1:%d/",
                 TLS_CIPHER_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        fread(response, 1, sizeof(response) - 1, p);
        assert(pclose(p) != 0); /* excluded cipher must be rejected */
    }

    printf("PASS: cipher_suite pins the negotiated pre-TLS1.3 cipher\n");

    {
        char cmd[160];
        snprintf(cmd, sizeof(cmd), "curl -sk --tlsv1.3 --tls-max 1.3 https://127.0.0.1:%d/", TLS_MAXVERSION_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        fread(response, 1, sizeof(response) - 1, p);
        assert(pclose(p) != 0); /* no version overlap => must fail */
    }

    printf("PASS: max_version ceiling rejects a client offering only above it\n");

    {
        char cmd[300];
        snprintf(cmd, sizeof(cmd),
                 "curl -sk --cert build/tls_test_client_cert.pem --key build/tls_test_client_key.pem "
                 "https://127.0.0.1:%d/",
                 TLS_MTLS_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        size_t n = fread(response, 1, sizeof(response) - 1, p);
        response[n] = '\0';
        assert(pclose(p) == 0);
        assert(strstr(response, "id=42") != NULL);
    }
    {
        char cmd[128];
        snprintf(cmd, sizeof(cmd), "curl -sk https://127.0.0.1:%d/", TLS_MTLS_TEST_PORT);
        FILE *p = popen(cmd, "r");
        assert(p != NULL);
        fread(response, 1, sizeof(response) - 1, p);
        assert(pclose(p) != 0); /* no client cert presented => must fail */
    }

    printf("PASS: client_ca_file requires a client cert, rejects requests without one\n");

    return 0;
}
