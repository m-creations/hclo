/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#include "hclo.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <unistd.h>

#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509_vfy.h>

#include <h2o.h>
#include <h2o/socket/evloop.h>
#include <h2o/http3_server.h>
#include <picotls.h>
#include <picotls/openssl.h>
#include <quicly.h>
#include <quicly/defaults.h>

struct hclo_server {
    h2o_globalconf_t config;
    h2o_context_t ctx;
    int ctx_initialized;
};

struct hclo_tls_ctx {
    SSL_CTX *ssl_ctx;
    /* certificate and key paths, kept for the picotls context of QUIC */
    char *cert_chain_file;
    char *private_key_file;
    int has_client_ca;
    ptls_context_t *ptls;
};

typedef struct {
    h2o_handler_t super;
    hclo_handler_fn cb;
    int64_t handler_id;
} hclo_internal_handler_t;

static int hclo_dispatch(h2o_handler_t *self, h2o_req_t *req)
{
    hclo_internal_handler_t *h = (hclo_internal_handler_t *)self;
    hclo_request_t creq = {
        .method = {req->method.base, req->method.len},
        .path = {req->path_normalized.base, req->path_normalized.len},
        .query = {NULL, 0},
        .body = {req->entity.base, req->entity.len},
        .req_handle = req,
    };

    if (req->query_at != SIZE_MAX && req->query_at + 1 < req->path.len) {
        creq.query.base = req->path.base + req->query_at + 1;
        creq.query.len = req->path.len - req->query_at - 1;
    }

    h->cb(&creq, h->handler_id);
    return 0;
}

hclo_server_t *hclo_server_create(void)
{
    hclo_server_t *server = h2o_mem_alloc(sizeof(*server));
    memset(server, 0, sizeof(*server));
    h2o_config_init(&server->config);
    return server;
}

hclo_hostconf_t *hclo_add_host(hclo_server_t *server, const char *hostname, uint16_t port)
{
    h2o_hostconf_t *hostconf = h2o_config_register_host(&server->config, h2o_iovec_init(hostname, strlen(hostname)), port);
    return (hclo_hostconf_t *)hostconf;
}

int hclo_register_path(hclo_hostconf_t *hostconf, const char *path, hclo_handler_fn cb, int64_t handler_id)
{
    h2o_pathconf_t *pathconf = h2o_config_register_path((h2o_hostconf_t *)hostconf, path, 0);
    hclo_internal_handler_t *h = (hclo_internal_handler_t *)h2o_create_handler(pathconf, sizeof(*h));

    h->super.on_req = hclo_dispatch;
    h->cb = cb;
    h->handler_id = handler_id;
    return 0;
}

static void hclo_on_accept(h2o_socket_t *listener, const char *err)
{
    if (err != NULL)
        return;

    h2o_socket_t *sock = h2o_evloop_socket_accept(listener);
    if (sock == NULL)
        return;

    h2o_accept((h2o_accept_ctx_t *)listener->data, sock);
}

static void hclo_ensure_ctx(hclo_server_t *server)
{
    if (!server->ctx_initialized) {
        h2o_context_init(&server->ctx, h2o_evloop_create(), &server->config);
        server->ctx_initialized = 1;
    }
}

static int hclo_listen_common(hclo_server_t *server, const char *address, uint16_t port, SSL_CTX *ssl_ctx)
{
    struct sockaddr_in addr;
    int fd, reuseaddr_flag = 1;

    hclo_ensure_ctx(server);

    h2o_accept_ctx_t *accept_ctx = h2o_mem_alloc(sizeof(*accept_ctx));
    memset(accept_ctx, 0, sizeof(*accept_ctx));
    accept_ctx->ctx = &server->ctx;
    accept_ctx->hosts = server->config.hosts;
    accept_ctx->ssl_ctx = ssl_ctx;

    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, address, &addr.sin_addr) != 1) {
        errno = EINVAL;
        return -1;
    }

    if ((fd = socket(AF_INET, SOCK_STREAM, 0)) == -1)
        return -1;

    if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuseaddr_flag, sizeof(reuseaddr_flag)) != 0 ||
        bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, SOMAXCONN) != 0) {
        int saved_errno = errno;
        close(fd);
        errno = saved_errno;
        return -1;
    }

    h2o_socket_t *sock = h2o_evloop_socket_create(server->ctx.loop, fd, H2O_SOCKET_FLAG_DONT_READ);
    sock->data = accept_ctx;
    h2o_socket_read_start(sock, hclo_on_accept);
    return 0;
}

int hclo_listen(hclo_server_t *server, const char *address, uint16_t port)
{
    return hclo_listen_common(server, address, port, NULL);
}

hclo_tls_ctx_t *hclo_tls_ctx_create(const hclo_tls_config_t *config)
{
    SSL_CTX *ssl_ctx = SSL_CTX_new(TLS_server_method());

    if (ssl_ctx == NULL)
        return NULL;

    SSL_CTX_set_min_proto_version(ssl_ctx, config->min_version != 0 ? config->min_version : TLS1_2_VERSION);
    if (config->max_version != 0)
        SSL_CTX_set_max_proto_version(ssl_ctx, config->max_version);

    if (SSL_CTX_use_certificate_chain_file(ssl_ctx, config->cert_chain_file) != 1 ||
        SSL_CTX_use_PrivateKey_file(ssl_ctx, config->private_key_file, SSL_FILETYPE_PEM) != 1) {
        SSL_CTX_free(ssl_ctx);
        return NULL;
    }

    if (config->cipher_suite != NULL && SSL_CTX_set_cipher_list(ssl_ctx, config->cipher_suite) != 1) {
        SSL_CTX_free(ssl_ctx);
        return NULL;
    }
    if (config->cipher_suite_tls1_3 != NULL && SSL_CTX_set_ciphersuites(ssl_ctx, config->cipher_suite_tls1_3) != 1) {
        SSL_CTX_free(ssl_ctx);
        return NULL;
    }
    if (config->server_cipher_preference)
        SSL_CTX_set_options(ssl_ctx, SSL_OP_CIPHER_SERVER_PREFERENCE);

    if (config->client_ca_file != NULL) {
        SSL_CTX_set_verify(ssl_ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, NULL);
        if (SSL_CTX_load_verify_locations(ssl_ctx, config->client_ca_file, NULL) != 1) {
            SSL_CTX_free(ssl_ctx);
            return NULL;
        }
        X509_VERIFY_PARAM_set_flags(SSL_CTX_get0_param(ssl_ctx), X509_V_FLAG_PARTIAL_CHAIN);
    }

    h2o_ssl_register_alpn_protocols(ssl_ctx, h2o_alpn_protocols);

    hclo_tls_ctx_t *tls_ctx = h2o_mem_alloc(sizeof(*tls_ctx));
    tls_ctx->ssl_ctx = ssl_ctx;
    tls_ctx->cert_chain_file = h2o_strdup(NULL, config->cert_chain_file, SIZE_MAX).base;
    tls_ctx->private_key_file = h2o_strdup(NULL, config->private_key_file, SIZE_MAX).base;
    tls_ctx->has_client_ca = config->client_ca_file != NULL;
    tls_ctx->ptls = NULL;
    return tls_ctx;
}

int hclo_listen_tls(hclo_server_t *server, const char *address, uint16_t port, hclo_tls_ctx_t *tls_ctx)
{
    return hclo_listen_common(server, address, port, tls_ctx->ssl_ctx);
}

static int hclo_h3_on_client_hello_cb(ptls_on_client_hello_t *self, ptls_t *tls, ptls_on_client_hello_parameters_t *params)
{
    size_t i, j;
    (void)self;

    if (params->negotiated_protocols.count == 0)
        return 0;
    for (i = 0; i != sizeof(h2o_http3_alpn) / sizeof(h2o_http3_alpn[0]); ++i)
        for (j = 0; j != params->negotiated_protocols.count; ++j)
            if (h2o_memis(h2o_http3_alpn[i].base, h2o_http3_alpn[i].len, params->negotiated_protocols.list[j].base,
                          params->negotiated_protocols.list[j].len))
                return ptls_set_negotiated_protocol(tls, (const char *)h2o_http3_alpn[i].base, h2o_http3_alpn[i].len);
    return PTLS_ALERT_NO_APPLICATION_PROTOCOL;
}

static ptls_on_client_hello_t hclo_h3_on_client_hello = {hclo_h3_on_client_hello_cb};

static ptls_context_t *hclo_build_ptls_ctx(hclo_tls_ctx_t *tls_ctx)
{
    ptls_context_t *ptls = h2o_mem_alloc(sizeof(*ptls));
    memset(ptls, 0, sizeof(*ptls));
    ptls->random_bytes = ptls_openssl_random_bytes;
    ptls->get_time = &ptls_get_time;
    ptls->key_exchanges = ptls_openssl_key_exchanges;
    ptls->cipher_suites = ptls_openssl_cipher_suites;
    ptls->require_dhe_on_psk = 1;
    ptls->on_client_hello = &hclo_h3_on_client_hello;
    quicly_amend_ptls_context(ptls);

    if (ptls_load_certificates(ptls, tls_ctx->cert_chain_file) != 0)
        goto Fail;

    FILE *fp = fopen(tls_ctx->private_key_file, "r");
    if (fp == NULL)
        goto Fail;
    EVP_PKEY *pkey = PEM_read_PrivateKey(fp, NULL, NULL, NULL);
    fclose(fp);
    if (pkey == NULL)
        goto Fail;

    ptls_openssl_sign_certificate_t *signer = h2o_mem_alloc(sizeof(*signer));
    int ret = ptls_openssl_init_sign_certificate(signer, pkey);
    EVP_PKEY_free(pkey);
    if (ret != 0) {
        free(signer);
        goto Fail;
    }
    ptls->sign_certificate = &signer->super;
    return ptls;

Fail:
    /* keep the errno of the first failure across the cleanup */
    {
        int saved_errno = errno;
        size_t i;
        for (i = 0; i < ptls->certificates.count; ++i)
            free(ptls->certificates.list[i].base);
        free(ptls->certificates.list);
        free(ptls);
        errno = saved_errno;
    }
    return NULL;
}

/* accepts a QUIC connection as an HTTP/3 connection */
static h2o_quic_conn_t *hclo_on_http3_accept(h2o_quic_ctx_t *ctx, quicly_address_t *destaddr, quicly_address_t *srcaddr,
                                             quicly_decoded_packet_t *packet)
{
    return (h2o_quic_conn_t *)h2o_http3_server_accept((h2o_http3_server_ctx_t *)ctx, destaddr, srcaddr, packet, NULL,
                                                      &H2O_HTTP3_CONN_CALLBACKS);
}

/* resumption tokens, sealed with a random key per listener; quicly
 * calls the generator without a NULL check */
struct hclo_token_generator {
    quicly_generate_resumption_token_t super;
    ptls_aead_context_t *aead;
};

static quicly_error_t hclo_generate_resumption_token(quicly_generate_resumption_token_t *self, quicly_conn_t *conn,
                                                     ptls_buffer_t *buf, quicly_address_token_plaintext_t *token)
{
    struct hclo_token_generator *gen = (struct hclo_token_generator *)self;
    (void)conn;
    return quicly_encrypt_address_token(ptls_openssl_random_bytes, gen->aead, buf, buf->off, token);
}

int hclo_listen_quic(hclo_server_t *server, const char *address, uint16_t port, hclo_tls_ctx_t *tls_ctx)
{
    struct sockaddr_in addr;
    int fd, sockopt_flag = 1;

    if (tls_ctx->has_client_ca) {
        /* no mTLS over QUIC */
        errno = ENOTSUP;
        return -1;
    }

    hclo_ensure_ctx(server);

    if (tls_ctx->ptls == NULL) {
        errno = 0;
        if ((tls_ctx->ptls = hclo_build_ptls_ctx(tls_ctx)) == NULL) {
            /* EINVAL only where no errno was set */
            if (errno == 0)
                errno = EINVAL;
            return -1;
        }
    }

    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, address, &addr.sin_addr) != 1) {
        errno = EINVAL;
        return -1;
    }

    if ((fd = socket(AF_INET, SOCK_DGRAM, 0)) == -1)
        return -1;

    /* h2o needs the destination address of each packet */
    if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &sockopt_flag, sizeof(sockopt_flag)) != 0 ||
        setsockopt(fd, IPPROTO_IP, IP_PKTINFO, &sockopt_flag, sizeof(sockopt_flag)) != 0 ||
        bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int saved_errno = errno;
        close(fd);
        errno = saved_errno;
        return -1;
    }

    quicly_context_t *quic = h2o_mem_alloc(sizeof(*quic));
    *quic = quicly_spec_context;
    quic->tls = tls_ctx->ptls;
    /* CIDs are encrypted with a random key per listener */
    uint8_t cid_key[16];
    ptls_openssl_random_bytes(cid_key, sizeof(cid_key));
    quic->cid_encryptor = quicly_new_default_cid_encryptor(&ptls_openssl_aes128ecb, &ptls_openssl_aes128ecb,
                                                           &ptls_openssl_sha256, ptls_iovec_init(cid_key, sizeof(cid_key)));
    ptls_clear_memory(cid_key, sizeof(cid_key)); /* the encryptor derives and keeps its own keys */
    if (quic->cid_encryptor == NULL) {
        int saved_errno = errno;
        close(fd);
        free(quic);
        errno = saved_errno != 0 ? saved_errno : ENOMEM;
        return -1;
    }
    struct hclo_token_generator *tokgen = h2o_mem_alloc(sizeof(*tokgen));
    uint8_t token_key[PTLS_AES128_KEY_SIZE];
    ptls_openssl_random_bytes(token_key, sizeof(token_key));
    tokgen->super.cb = hclo_generate_resumption_token;
    tokgen->aead = ptls_aead_new(&ptls_openssl_aes128gcm, &ptls_openssl_sha256, 1, token_key, "");
    ptls_clear_memory(token_key, sizeof(token_key)); /* the AEAD keeps its own key schedule */
    if (tokgen->aead == NULL) {
        int saved_errno = errno;
        close(fd);
        free(tokgen);
        free(quic);
        errno = saved_errno != 0 ? saved_errno : ENOMEM;
        return -1;
    }
    quic->generate_resumption_token = &tokgen->super;

    /* must run before h2o_http3_server_init_context */
    h2o_http3_server_amend_quicly_context(&server->config, quic);

    /* per-listener accept context, as in hclo_listen_common; no SSL_CTX */
    h2o_accept_ctx_t *accept_ctx = h2o_mem_alloc(sizeof(*accept_ctx));
    memset(accept_ctx, 0, sizeof(*accept_ctx));
    accept_ctx->ctx = &server->ctx;
    accept_ctx->hosts = server->config.hosts;

    h2o_http3_server_ctx_t *h3 = h2o_mem_alloc(sizeof(*h3));
    memset(h3, 0, sizeof(*h3));
    h3->accept_ctx = accept_ctx;
    h3->send_retry = 0;
    h3->qpack = (h2o_http3_qpack_context_t){16384, 16384}; /* h2o's own default (src/main.c) */

    quicly_cid_plaintext_t *next_cid = h2o_mem_alloc(sizeof(*next_cid));
    memset(next_cid, 0, sizeof(*next_cid)); /* single loop: node_id/thread_id 0 */

    h2o_socket_t *sock = h2o_evloop_socket_create(server->ctx.loop, fd, H2O_SOCKET_FLAG_DONT_READ);
    /* init_context starts reading by itself */
    h2o_http3_server_init_context(&server->ctx, &h3->super, server->ctx.loop, sock, NULL, quic, next_cid, hclo_on_http3_accept,
                                  NULL, server->config.http3.use_gso);
    return 0;
}

void hclo_run(hclo_server_t *server)
{
    signal(SIGPIPE, SIG_IGN);
    /* a signal ends epoll_wait with EINTR: run the loop again */
    while (1) {
        if (h2o_evloop_run(server->ctx.loop, INT32_MAX) != 0) {
            if (errno == EINTR)
                continue;
            break;
        }
    }
}

static void hclo_set_head(h2o_req_t *hreq, int status, const char *reason, const hclo_header_t *headers,
                           size_t nheaders)
{
    size_t i;

    hreq->res.status = status;
    hreq->res.reason = reason;
    for (i = 0; i < nheaders; i++) {
        h2o_iovec_t lc_name = h2o_strdup(&hreq->pool, headers[i].name.base, headers[i].name.len);
        h2o_strtolower(lc_name.base, lc_name.len);
        h2o_add_header_by_str(&hreq->pool, &hreq->res.headers, lc_name.base, lc_name.len, 1, headers[i].name.base,
                               headers[i].value.base, headers[i].value.len);
    }
}

static void hclo_send(h2o_req_t *hreq, int status, const char *reason, const hclo_header_t *headers, size_t nheaders,
                       const char *body, size_t body_len)
{
    h2o_iovec_t buf;

    hclo_set_head(hreq, status, reason, headers, nheaders);
    buf = h2o_strdup(&hreq->pool, body, body_len);
    h2o_send(hreq, &buf, 1, H2O_SEND_STATE_FINAL);
}

void hclo_respond(hclo_request_t *req, int status, const char *reason, const hclo_header_t *headers, size_t nheaders,
                   const char *body, size_t body_len)
{
    h2o_req_t *hreq = (h2o_req_t *)req->req_handle;
    static h2o_generator_t generator = {NULL, NULL};

    h2o_start_response(hreq, &generator);
    hclo_send(hreq, status, reason, headers, nheaders, body, body_len);
}

struct hclo_chunk {
    struct hclo_chunk *next;
    size_t len;
    char data[];
};

struct hclo_pending {
    h2o_generator_t super;
    h2o_req_t *req;
    hclo_cancel_fn cancel_cb;
    int64_t cancel_handler_id;
    /* streaming state; all zero for a plain deferred response */
    int started;
    int inflight;
    int closing;
    struct hclo_chunk *q_head;
    struct hclo_chunk *q_tail;
    struct hclo_chunk *sent;
};

static void hclo_stream_pump(hclo_pending_t *pending);

static void hclo_pending_proceed(h2o_generator_t *self, h2o_req_t *req)
{
    hclo_pending_t *pending = (hclo_pending_t *)self;
    (void)req;
    pending->inflight = 0;
    free(pending->sent); /* the chunk h2o has finished writing */
    pending->sent = NULL;
    hclo_stream_pump(pending);
}

static void hclo_pending_stop(h2o_generator_t *self, h2o_req_t *req)
{
    hclo_pending_t *pending = (hclo_pending_t *)self;
    struct hclo_chunk *chunk, *next;
    (void)req;
    pending->req = NULL;
    for (chunk = pending->q_head; chunk != NULL; chunk = next) {
        next = chunk->next;
        free(chunk);
    }
    pending->q_head = pending->q_tail = NULL;
    free(pending->sent);
    pending->sent = NULL;
    if (pending->cancel_cb != NULL)
        pending->cancel_cb(pending->cancel_handler_id);
}

void hclo_pending_on_cancel(hclo_pending_t *pending, hclo_cancel_fn cb, int64_t handler_id)
{
    pending->cancel_cb = cb;
    pending->cancel_handler_id = handler_id;
}

const char *hclo_request_find_header(hclo_request_t *req, const char *name, size_t *len)
{
    h2o_req_t *hreq = (h2o_req_t *)req->req_handle;
    ssize_t idx = h2o_find_header_by_str(&hreq->headers, name, strlen(name), -1);
    if (idx == -1)
        return NULL;
    *len = hreq->headers.entries[idx].value.len;
    return hreq->headers.entries[idx].value.base;
}

hclo_pending_t *hclo_defer_response(hclo_request_t *req)
{
    h2o_req_t *hreq = (h2o_req_t *)req->req_handle;
    hclo_pending_t *pending = h2o_mem_alloc_pool(&hreq->pool, hclo_pending_t, 1);

    pending->super.proceed = hclo_pending_proceed;
    pending->super.stop = hclo_pending_stop;
    pending->req = hreq;
    pending->cancel_cb = NULL; /* h2o_mem_alloc_pool does not zero memory */
    pending->cancel_handler_id = 0;
    pending->started = 0;
    pending->inflight = 0;
    pending->closing = 0;
    pending->q_head = pending->q_tail = NULL;
    pending->sent = NULL;
    h2o_start_response(hreq, &pending->super);
    return pending;
}

void hclo_complete_response(hclo_pending_t *pending, int status, const char *reason, const hclo_header_t *headers,
                             size_t nheaders, const char *body, size_t body_len)
{
    if (pending->req == NULL)
        return;

    hclo_send(pending->req, status, reason, headers, nheaders, body, body_len);
}

typedef struct {
    hclo_wakeup_fn cb;
    int64_t handler_id;
} hclo_wakeup_ctx_t;

static void hclo_on_wakeup(h2o_socket_t *sock, const char *err)
{
    hclo_wakeup_ctx_t *ctx = (hclo_wakeup_ctx_t *)sock->data;

    if (err != NULL)
        return;

    h2o_buffer_consume(&sock->input, sock->input->size);
    ctx->cb(ctx->handler_id);
}

int hclo_create_wakeup(hclo_server_t *server, hclo_wakeup_fn cb, int64_t handler_id)
{
    int fd = eventfd(0, EFD_NONBLOCK);

    if (fd == -1)
        return -1;

    hclo_ensure_ctx(server);

    hclo_wakeup_ctx_t *ctx = h2o_mem_alloc(sizeof(*ctx));
    ctx->cb = cb;
    ctx->handler_id = handler_id;

    h2o_socket_t *sock = h2o_evloop_socket_create(server->ctx.loop, fd, 0);
    sock->data = ctx;
    h2o_socket_read_start(sock, hclo_on_wakeup);
    return fd;
}

/* ------------------------------------------------------------------ */
/* Outbound requests                                                   */
/* ------------------------------------------------------------------ */

/* One blocking call over h2o's callback-driven client; the callbacks
 * share hclo_call_t. */

#define HCLO_HTTP_DEFAULT_TIMEOUT 30000

typedef struct {
    /* request, filled before connecting and read back by on_connect */
    h2o_iovec_t method;
    h2o_url_t url;
    h2o_header_t *headers;
    size_t nheaders;
    h2o_iovec_t body;
    /* response */
    int status;
    h2o_buffer_t *body_buf;
    /* completion */
    int done;
    int rc;
} hclo_call_t;

static int hclo_client_on_body(h2o_httpclient_t *client, const char *errstr,
                               h2o_header_t *trailers, size_t num_trailers)
{
    hclo_call_t *call = client->data;

    (void)trailers;
    (void)num_trailers;

    if (errstr != NULL && errstr != h2o_httpclient_error_is_eos) {
        call->rc = HCLO_HTTP_E_RESPONSE;
        call->done = 1;
        return -1;
    }

    /* copy the chunk: the client reuses its buffer */
    if ((*client->buf)->size != 0) {
        h2o_buffer_append(&call->body_buf, (*client->buf)->bytes,
                          (*client->buf)->size);
        h2o_buffer_consume(&(*client->buf), (*client->buf)->size);
    }

    if (errstr == h2o_httpclient_error_is_eos) {
        call->rc = HCLO_HTTP_OK;
        call->done = 1;
    }
    return 0;
}

static h2o_httpclient_body_cb hclo_client_on_head(h2o_httpclient_t *client,
                                                  const char *errstr,
                                                  h2o_httpclient_on_head_t *args)
{
    hclo_call_t *call = client->data;

    /* is_eos here: a response without a body, which is complete */
    if (errstr != NULL && errstr != h2o_httpclient_error_is_eos) {
        call->rc = HCLO_HTTP_E_RESPONSE;
        call->done = 1;
        return NULL;
    }

    call->status = args->status;

    if (errstr == h2o_httpclient_error_is_eos) {
        call->rc = HCLO_HTTP_OK;
        call->done = 1;
        return NULL;
    }
    return hclo_client_on_body;
}

static h2o_httpclient_head_cb hclo_client_on_connect(
    h2o_httpclient_t *client, const char *errstr, h2o_iovec_t *method,
    h2o_url_t *url, const h2o_header_t **headers, size_t *num_headers,
    h2o_iovec_t *body, h2o_httpclient_proceed_req_cb *proceed_req_cb,
    h2o_httpclient_properties_t *props, h2o_url_t *origin)
{
    hclo_call_t *call = client->data;

    (void)props;
    (void)origin;

    if (errstr != NULL) {
        /* nothing was sent: DNS, TCP or TLS failed */
        call->rc = HCLO_HTTP_E_CONNECT;
        call->done = 1;
        return NULL;
    }

    *method = call->method;
    *url = call->url;
    *headers = call->headers;
    *num_headers = call->nheaders;
    *body = call->body;
    *proceed_req_cb = NULL;   /* the whole body is supplied up front */

    return hclo_client_on_head;
}

/* one event loop per calling thread, created on first use and kept */
typedef struct {
    h2o_evloop_t *loop;
    h2o_multithread_queue_t *queue;
    h2o_multithread_receiver_t getaddr_receiver;
    SSL_CTX *ssl_ctx;
} hclo_client_thread_t;

static __thread hclo_client_thread_t hclo_client_self;

static int hclo_client_thread_init(hclo_client_thread_t *self, int timeout_ms)
{
    (void)timeout_ms;

    if (self->loop != NULL)
        return HCLO_HTTP_OK;

    if ((self->loop = h2o_evloop_create()) == NULL)
        return HCLO_HTTP_E_INTERNAL;
    self->queue = h2o_multithread_create_queue(self->loop);
    h2o_multithread_register_receiver(self->queue, &self->getaddr_receiver,
                                      h2o_hostinfo_getaddr_receiver);

    if ((self->ssl_ctx = SSL_CTX_new(TLS_client_method())) == NULL)
        return HCLO_HTTP_E_INTERNAL;
    /* the platform's trust store */
    if (SSL_CTX_set_default_verify_paths(self->ssl_ctx) != 1)
        return HCLO_HTTP_E_INTERNAL;
    SSL_CTX_set_verify(self->ssl_ctx,
                       SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT,
                       NULL);

    return HCLO_HTTP_OK;
}

int hclo_http_request(const char *method, const char *url,
                      const hclo_header_t *headers, size_t nheaders,
                      const char *body, size_t body_len,
                      int timeout_ms,
                      int *status,
                      char *body_out, size_t body_cap, size_t *body_len_out)
{
    hclo_client_thread_t *self = &hclo_client_self;
    h2o_mem_pool_t pool;
    h2o_httpclient_ctx_t ctx;
    hclo_call_t call;
    h2o_httpclient_t *client;
    uint64_t deadline;
    int rc;

    if (method == NULL || url == NULL || status == NULL ||
        body_len_out == NULL || (body == NULL && body_len > 0))
        return HCLO_HTTP_E_BAD_ARG;

    if (timeout_ms <= 0)
        timeout_ms = HCLO_HTTP_DEFAULT_TIMEOUT;

    if ((rc = hclo_client_thread_init(self, timeout_ms)) != HCLO_HTTP_OK)
        return rc;

    h2o_mem_init_pool(&pool);
    memset(&call, 0, sizeof(call));
    call.rc = HCLO_HTTP_E_INTERNAL;
    h2o_buffer_init(&call.body_buf, &h2o_socket_buffer_prototype);

    if (h2o_url_parse(&pool, url, SIZE_MAX, &call.url) != 0) {
        rc = HCLO_HTTP_E_URL;
        goto done;
    }

    call.method = h2o_iovec_init(method, strlen(method));
    call.body = h2o_iovec_init(body, body_len);

    if (nheaders > 0 && headers == NULL) {
        rc = HCLO_HTTP_E_BAD_ARG;
        goto done;
    }

    /* h2o sends a body only with a declared length: add content-length */
    {
        int have_length = 0;
        for (size_t i = 0; i < nheaders; i++) {
            if (headers[i].name.len == 14 &&
                strncasecmp(headers[i].name.base, "content-length", 14) == 0) {
                have_length = 1;
                break;
            }
        }
        call.nheaders = nheaders + ((body_len > 0 && !have_length) ? 1 : 0);
        call.headers = h2o_mem_alloc_pool(&pool, h2o_header_t,
                                          call.nheaders > 0 ? call.nheaders : 1);
        if (body_len > 0 && !have_length) {
            char *digits = h2o_mem_alloc_pool(&pool, char, 32);
            int n = snprintf(digits, 32, "%zu", body_len);
            h2o_iovec_t *name = h2o_mem_alloc_pool(&pool, h2o_iovec_t, 1);
            *name = h2o_iovec_init(H2O_STRLIT("content-length"));
            call.headers[nheaders].name = name;
            call.headers[nheaders].value = h2o_iovec_init(digits, (size_t)n);
            call.headers[nheaders].orig_name = NULL;
            call.headers[nheaders].flags = (h2o_header_flags_t){0};
        }
    }

    if (nheaders > 0) {
        for (size_t i = 0; i < nheaders; i++) {
            /* the header name as a plain string, without h2o's token table */
            h2o_iovec_t *name = h2o_mem_alloc_pool(&pool, h2o_iovec_t, 1);
            *name = h2o_iovec_init(headers[i].name.base, headers[i].name.len);
            call.headers[i].name = name;
            call.headers[i].value =
                h2o_iovec_init(headers[i].value.base, headers[i].value.len);
            call.headers[i].orig_name = NULL;
            call.headers[i].flags = (h2o_header_flags_t){0};
        }
    }

    memset(&ctx, 0, sizeof(ctx));
    ctx.loop = self->loop;
    ctx.getaddr_receiver = &self->getaddr_receiver;
    ctx.io_timeout = (uint64_t)timeout_ms;
    ctx.connect_timeout = (uint64_t)timeout_ms;
    ctx.first_byte_timeout = (uint64_t)timeout_ms;
    /* no keepalive */
    ctx.keepalive_timeout = 0;
    ctx.max_buffer_size = 1024 * 1024;
    ctx.protocol_selector.ratio.http2 = 100;

    /* h2o connects to one address only: after a connect failure, retry
     * once on IPv4 */
    for (int attempt = 0; attempt < 2; attempt++) {
        /* a socket pool per request, disposed before returning */
        h2o_socketpool_t sockpool;
        h2o_httpclient_connection_pool_t connpool;

        h2o_socketpool_init_global(&sockpool, 0);
        if (attempt == 1)
            sockpool.address_family = AF_INET;
        h2o_socketpool_set_timeout(&sockpool, (uint64_t)timeout_ms);
        h2o_socketpool_register_loop(&sockpool, self->loop);
        h2o_socketpool_set_ssl_ctx(&sockpool, self->ssl_ctx);
        h2o_httpclient_connection_pool_init(&connpool, &sockpool);

        call.done = 0;
        call.rc = HCLO_HTTP_E_INTERNAL;
        call.status = 0;
        h2o_buffer_consume(&call.body_buf, call.body_buf->size);

        client = NULL;
        h2o_httpclient_connect(&client, &pool, &call, &ctx, &connpool,
                               &call.url, NULL, hclo_client_on_connect);

        deadline = h2o_now(self->loop) + (uint64_t)timeout_ms;
        while (!call.done) {
            uint64_t now = h2o_now(self->loop);
            int32_t remaining = now >= deadline ? 0 : (int32_t)(deadline - now);
            if (remaining <= 0) {
                call.rc = HCLO_HTTP_E_TIMEOUT;
                break;
            }
            if (h2o_evloop_run(self->loop, remaining) != 0) {
                call.rc = HCLO_HTTP_E_INTERNAL;
                break;
            }
        }
        /* cancel: the request is still in flight and points into this
         * stack frame */
        if (!call.done && client != NULL)
            client->cancel(client);
        h2o_socketpool_dispose(&sockpool);

        if (call.rc != HCLO_HTTP_E_CONNECT)
            break;
    }
    rc = call.rc;

    if (rc == HCLO_HTTP_OK) {
        *status = call.status;
        *body_len_out = call.body_buf->size;
        if (body_cap < call.body_buf->size) {
            rc = HCLO_HTTP_E_SMALL_BUF;
        } else if (call.body_buf->size > 0) {
            if (body_out == NULL)
                rc = HCLO_HTTP_E_BAD_ARG;
            else
                memcpy(body_out, call.body_buf->bytes, call.body_buf->size);
        }
    }

done:
    h2o_buffer_dispose(&call.body_buf);
    h2o_mem_clear_pool(&pool);
    return rc;
}

static void hclo_stream_pump(hclo_pending_t *pending)
{
    struct hclo_chunk *chunk;
    h2o_iovec_t buf;

    if (pending->req == NULL || pending->inflight)
        return;
    chunk = pending->q_head;
    if (chunk == NULL) {
        if (pending->closing) {
            pending->inflight = 1;
            h2o_send(pending->req, NULL, 0, H2O_SEND_STATE_FINAL);
        }
        return;
    }
    pending->q_head = chunk->next;
    if (pending->q_head == NULL)
        pending->q_tail = NULL;
    pending->sent = chunk;
    pending->inflight = 1;
    buf = h2o_iovec_init(chunk->data, chunk->len);
    h2o_send(pending->req, &buf, 1, H2O_SEND_STATE_IN_PROGRESS);
}

int hclo_stream_send(hclo_pending_t *pending, int status, const char *reason, const hclo_header_t *headers,
                      size_t nheaders, const char *body, size_t body_len)
{
    struct hclo_chunk *chunk;

    if (pending->req == NULL)
        return -1;
    if (!pending->started) {
        hclo_set_head(pending->req, status, reason, headers, nheaders);
        pending->started = 1;
        if (body_len == 0) {
            /* nothing to queue: flush the head on its own */
            pending->inflight = 1;
            h2o_send(pending->req, NULL, 0, H2O_SEND_STATE_IN_PROGRESS);
            return 0;
        }
    }
    if (body_len > 0) {
        chunk = malloc(sizeof(*chunk) + body_len);
        if (chunk == NULL)
            return -1;
        chunk->next = NULL;
        chunk->len = body_len;
        memcpy(chunk->data, body, body_len);
        if (pending->q_tail != NULL)
            pending->q_tail->next = chunk;
        else
            pending->q_head = chunk;
        pending->q_tail = chunk;
    }
    hclo_stream_pump(pending);
    return 0;
}

void hclo_stream_close(hclo_pending_t *pending)
{
    if (pending->req == NULL)
        return;
    if (!pending->started) {
        /* a stream that never sent a head closes as an empty 204 */
        hclo_set_head(pending->req, 204, "No Content", NULL, 0);
        pending->started = 1;
    }
    pending->closing = 1;
    hclo_stream_pump(pending);
}
