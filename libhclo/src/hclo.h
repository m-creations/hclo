/* SPDX-FileCopyrightText: © 2023 m-creations GmbH */
/* SPDX-License-Identifier: AGPL-3.0-or-later */

#ifndef HCLO_H
#define HCLO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct hclo_server hclo_server_t;     /* opaque */
typedef struct hclo_hostconf hclo_hostconf_t; /* opaque */
typedef struct hclo_pending hclo_pending_t;   /* opaque */
typedef struct hclo_tls_ctx hclo_tls_ctx_t;   /* opaque */

typedef struct {
    const char *base;
    size_t len;
} hclo_str_t;

typedef struct {
    hclo_str_t method;
    hclo_str_t path;  /* normalized abs-path, no query string */
    hclo_str_t query; /* base == NULL, len == 0 if the request has none */
    hclo_str_t body;  /* base == NULL if the request has no entity */
    void *req_handle;
} hclo_request_t;

/* Value of request header NAME, which must be lowercase. Returns a pointer
 * into the request's memory and stores the length in *len, or NULL when
 * the header is absent. Valid during the handler callback only. */
const char *hclo_request_find_header(hclo_request_t *req, const char *name, size_t *len);

typedef struct {
    hclo_str_t name;
    hclo_str_t value;
} hclo_header_t;

typedef void (*hclo_handler_fn)(hclo_request_t *req, int64_t handler_id);

hclo_server_t *hclo_server_create(void);

hclo_hostconf_t *hclo_add_host(hclo_server_t *server, const char *hostname, uint16_t port);

int hclo_register_path(hclo_hostconf_t *hostconf, const char *path, hclo_handler_fn cb, int64_t handler_id);

/* Binds and registers a listening socket on the server's event loop.
 * Returns 0 on success, -1 on failure (errno set). */
int hclo_listen(hclo_server_t *server, const char *address, uint16_t port);

/* CERT_CHAIN_FILE and PRIVATE_KEY_FILE are required (PEM). Every other
 * field is optional; its zero value is the default:
 *
 * - min_version/max_version: 0 means TLS 1.2 as the floor and no ceiling.
 *   Otherwise a raw OpenSSL *_VERSION value (0x0304 for TLS 1.3).
 * - cipher_suite/cipher_suite_tls1_3: NULL means OpenSSL's default list.
 * - server_cipher_preference: 0 means the client's order wins, nonzero
 *   the server's.
 * - client_ca_file: NULL means no client certificate. Otherwise a PEM
 *   file of every trusted CA or client certificate; a client without a
 *   certificate then fails the handshake. */
typedef struct {
    const char *cert_chain_file;
    const char *private_key_file;
    uint16_t min_version;
    uint16_t max_version;
    const char *cipher_suite;
    const char *cipher_suite_tls1_3;
    int server_cipher_preference;
    const char *client_ca_file;
} hclo_tls_config_t;

/* Registers h2o's ALPN list (h2, then http/1.1). Returns NULL on failure. */
hclo_tls_ctx_t *hclo_tls_ctx_create(const hclo_tls_config_t *config);

/* Same as hclo_listen, but the listener terminates TLS using TLS_CTX before
 * handing requests to h2o. TLS_CTX must outlive SERVER. */
int hclo_listen_tls(hclo_server_t *server, const char *address, uint16_t port, hclo_tls_ctx_t *tls_ctx);

/* HTTP/3 (QUIC) listener on a UDP port, with the certificate and key of
 * TLS_CTX; its version and cipher fields do not apply (TLS 1.3 only).
 * TLS_CTX must outlive SERVER. Fails with ENOTSUP if TLS_CTX has a
 * client_ca_file. Sends no Alt-Svc advertisement.
 * Returns 0 on success, -1 on failure (errno set). */
int hclo_listen_quic(hclo_server_t *server, const char *address, uint16_t port, hclo_tls_ctx_t *tls_ctx);

/* Runs the event loop. Never returns. */
void hclo_run(hclo_server_t *server);

/* Synchronous response: headers/body are copied into the request's pool
 * before this returns, so the caller's buffers may be freed/reused
 * immediately afterwards. */
void hclo_respond(hclo_request_t *req, int status, const char *reason, const hclo_header_t *headers, size_t nheaders,
                   const char *body, size_t body_len);

/* Starts a deferred response for REQ and returns a handle to complete it
 * later with hclo_complete_response. Sends nothing yet. The handle is valid
 * for the lifetime of the request; after a client disconnect, completing
 * it is a no-op. Event-loop thread only. */
hclo_pending_t *hclo_defer_response(hclo_request_t *req);

/* Completes a response previously started with hclo_defer_response. A
 * no-op if the client disconnected in the meantime. Must be called at
 * most once per PENDING. */
void hclo_complete_response(hclo_pending_t *pending, int status, const char *reason, const hclo_header_t *headers,
                             size_t nheaders, const char *body, size_t body_len);

/* Invoked once, from the event-loop thread, if the client disconnects
 * before PENDING is completed -- see hclo_pending_on_cancel. */
typedef void (*hclo_cancel_fn)(int64_t handler_id);

/* Registers a callback that runs when the request of PENDING goes away
 * before completion. Overwrites a callback registered earlier. */
void hclo_pending_on_cancel(hclo_pending_t *pending, hclo_cancel_fn cb, int64_t handler_id);

/* Streaming responses: a deferred response sent in pieces.
 * The first call sends STATUS/REASON/HEADERS as the response head
 * together with the first chunk (or, with BODY_LEN 0, just the head);
 * every later call appends a chunk, and STATUS/REASON/HEADERS are then
 * ignored. Chunks are copied before returning and queued as h2o
 * consumes them, so the caller's buffer can be freed immediately.
 * Returns 0, or -1 after the client disconnected (or on allocation
 * failure). Do not mix with hclo_complete_response on the same
 * PENDING. Event-loop thread only. */
int hclo_stream_send(hclo_pending_t *pending, int status, const char *reason, const hclo_header_t *headers,
                      size_t nheaders, const char *body, size_t body_len);

/* Ends a streaming response once every queued chunk has been written.
 * A pending whose head was never sent is closed as 204. A no-op after
 * the client disconnected. Event-loop thread only. */
void hclo_stream_close(hclo_pending_t *pending);

/* handler_id is opaque to the shim, round-tripped back to the caller --
 * same convention as hclo_handler_fn. */
typedef void (*hclo_wakeup_fn)(int64_t handler_id);

/* Creates an eventfd, registers it on SERVER's event loop and returns its
 * file descriptor, or -1 on failure (errno set). Any thread may wake the
 * loop by writing an 8-byte counter to the descriptor; CB then runs on the
 * event-loop thread. */
int hclo_create_wakeup(hclo_server_t *server, hclo_wakeup_fn cb, int64_t handler_id);

/* ------------------------------------------------------------------ */
/* Outbound requests                                                   */
/* ------------------------------------------------------------------ */

/* Status codes of hclo_http_request, all negative. The HTTP status is
 * reported separately. */
#define HCLO_HTTP_OK            0
#define HCLO_HTTP_E_INTERNAL   -1  /* allocation or event-loop failure */
#define HCLO_HTTP_E_SMALL_BUF  -2  /* *body_len_out holds the length needed */
#define HCLO_HTTP_E_BAD_ARG    -3
#define HCLO_HTTP_E_URL        -4  /* url did not parse */
#define HCLO_HTTP_E_CONNECT    -5  /* DNS, TCP or TLS handshake failed */
#define HCLO_HTTP_E_TIMEOUT    -6
#define HCLO_HTTP_E_RESPONSE   -7  /* connected, then the exchange broke */

/* Performs one HTTP or HTTPS request and blocks until it completes.
 * Not for use inside a request handler: call it from a worker thread.
 *
 * METHOD is "GET", "POST", ... . URL must be absolute and may be https.
 * BODY may be NULL when BODY_LEN is 0.
 *
 * The response body is copied into BODY_OUT; *body_len_out receives its
 * length, or the length required when the buffer was too small.
 *
 * TIMEOUT_MS bounds the whole exchange; zero means the default.
 *
 * TLS verification is always on: an untrusted or mismatched certificate
 * fails with HCLO_HTTP_E_CONNECT. */
int hclo_http_request(const char *method, const char *url,
                      const hclo_header_t *headers, size_t nheaders,
                      const char *body, size_t body_len,
                      int timeout_ms,
                      int *status,
                      char *body_out, size_t body_cap, size_t *body_len_out);

#ifdef __cplusplus
}
#endif

#endif
