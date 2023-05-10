/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include <assert.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "hclo.h"

#define TEST_PORT 17890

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

static void *run_server(void *arg)
{
    hclo_server_t *server = arg;
    hclo_run(server);
    return NULL;
}

static size_t http_get(const char *target, char *out, size_t outsz)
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

    size_t total = 0;
    ssize_t n;
    while (total < outsz - 1 && (n = read(fd, out + total, outsz - 1 - total)) > 0)
        total += (size_t)n;
    out[total] = '\0';
    close(fd);
    return total;
}

int main(void)
{
    hclo_server_t *server = hclo_server_create();
    hclo_hostconf_t *host = hclo_add_host(server, "default", 65535);

    assert(hclo_register_path(host, "/", echo_handler, 42) == 0);
    assert(hclo_register_path(host, "/other", echo_handler, 99) == 0);
    assert(hclo_listen(server, "127.0.0.1", TEST_PORT) == 0);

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

    return 0;
}
