/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#ifndef HCLO_TEST_HELPERS_H
#define HCLO_TEST_HELPERS_H

#include <assert.h>
#include <netinet/in.h>
#include <pthread.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "hclo.h"

static void *hclo_test_run_server(void *arg)
{
    hclo_server_t *server = arg;
    hclo_run(server);
    return NULL;
}

static int hclo_test_connect_and_send(int port, const char *target)
{
    int fd = -1;

    for (int attempt = 0; attempt < 50; attempt++) {
        fd = socket(AF_INET, SOCK_STREAM, 0);
        assert(fd != -1);

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons((uint16_t)port);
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

static size_t hclo_test_read_response(int fd, char *out, size_t outsz)
{
    size_t total = 0;
    ssize_t n;

    while (total < outsz - 1 && (n = read(fd, out + total, outsz - 1 - total)) > 0)
        total += (size_t)n;
    out[total] = '\0';
    close(fd);
    return total;
}

__attribute__((unused)) static size_t hclo_test_http_get(int port, const char *target, char *out, size_t outsz)
{
    return hclo_test_read_response(hclo_test_connect_and_send(port, target), out, outsz);
}

__attribute__((unused)) static void hclo_test_get_and_disconnect(int port, const char *target)
{
    close(hclo_test_connect_and_send(port, target));
}

#endif
