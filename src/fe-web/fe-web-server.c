/* Enable GNU extensions (strcasestr) */
#define _GNU_SOURCE

/*
 fe-web-server.c : TCP / Unix socket WebSocket server for fe-web

    Copyright (C) 2025

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.
*/

#include "module.h"
#include "fe-web.h"
#include "fe-web-ssl.h"
#include "fe-web-crypto.h"
#include "fe-web-pacing.h"

#include <irssi/src/core/network.h>
#include <irssi/src/core/net-sendbuffer.h>
#include <irssi/src/core/settings.h>
#include <irssi/src/core/levels.h>
#include <irssi/src/core/misc.h>
#include <irssi/src/fe-common/core/printtext.h>

#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/file.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>

static GIOChannel *listen_channel = NULL;
static int listen_port = -1;
static int listen_tag = -1;

/* Unix socket mode (fe_web_socket): the path listened on, and the device
 * and inode of the socket file made there - only that file is removed when
 * the server stops, never one something else has put in its place. */
static char *listen_path = NULL;
static dev_t listen_dev;
static ino_t listen_ino;
/* flock() on "<socket>.lock", held for as long as the socket listens, so
 * that another erssi can tell a busy erssi's socket from a stale one
 * (socket_lock()); -1 when not held */
static int listen_lock_fd = -1;

/* Linux reports a listener whose queue is full with EAGAIN; the BSDs and
 * macOS report ECONNREFUSED, as for no listener */
#ifdef __linux__
static gboolean econnrefused_means_no_listener = TRUE;
#else
static gboolean econnrefused_means_no_listener = FALSE;
#endif

/* Limits for clients that have not logged in yet: one password guess per
 * connection, a few KB of request and a few seconds to send it. */
#define FE_WEB_MAX_CLIENTS 16
#define FE_WEB_HANDSHAKE_TIMEOUT 10
static guint relisten_tag = 0;
static time_t refused_logged = 0;
/* After FE_WEB_MAX_FAILS wrong passwords within a minute from one peer,
 * logins from that peer are paced: one password is checked every
 * FE_WEB_CHECK_INTERVAL seconds and requests in between are refused
 * unchecked (429), until a minute passes without a wrong password
 * (fe-web-pacing.h). Not a full lockout, and per peer: fe-web usually
 * listens on a loopback port every user of a shared box can reach, and
 * where the owner's uid is known (the Unix socket, Linux) none of them may
 * keep the owner's web client out; on a shared key they can, as below. The owner's own
 * processes (own_peer_key) are never paced: they can read the password in
 * the config anyway. Both are made on the first login.
 *
 * A proxy that runs as the owner's user (a reverse proxy, socat, an ssh -L
 * tunnel others can use) connects as the owner, so every client behind it
 * counts as the owner and is never paced: such a proxy must sign its own
 * users in, as a web client that keeps the fe-web password on its side
 * and has its own sign-in does. */
static FE_WEB_PACING *login_pacing = NULL;
static char *own_peer_key = NULL;
/* new connections per peer, before their TLS handshake (fe-web-pacing.h) */
static FE_WEB_ACCEPT_LIMIT *accept_limit = NULL;
/* connections of the shared key waiting for a handshake token, oldest
 * first; they are pending clients like any other (the pending limit
 * closes the oldest of them for a new one), and are read once a token
 * is theirs. tls_wait_tag hands the tokens out. */
static GQueue tls_waiting = G_QUEUE_INIT;
static guint tls_wait_tag = 0;
#define FE_WEB_TLS_WAIT_STEP 20 /* ms */
/* the pacing notice is printed once a minute at most, the peers paced in
 * between are counted */
static time_t paced_logged = 0;
static int paced_unlogged = 0;
/* /proc/net/tcp lookups of loopback peers (fe_web_tcp_peer_uid()) */
static FE_WEB_PROC_BUDGET proc_budget;

/* Connections still logging in have their own limit (FE_WEB_MAX_PENDING,
 * fe-web-pacing.h), so they can never take the places of logged-in
 * clients; when it is reached one of them makes room
 * (fe_web_pending_victim(): idle connections cannot keep new logins out). */
static int refused_unlogged = 0;

/* Output a client does not take yet is queued up to this much; a client
 * that stops reading for longer is closed instead of eating memory. */
#ifndef FE_WEB_MAX_OUTPUT
#define FE_WEB_MAX_OUTPUT (32 * 1024 * 1024)
#endif
/* How long a client being closed gets to take its last frame (a close
 * frame, a 401 or 429) */
#define FE_WEB_LINGER_TIMEOUT 5

/* Forward declarations */
static void sig_listen(void);
static void client_input(WEB_CLIENT_REC *client);
static void log_refused(WEB_CLIENT_REC *client, const char *reason);
static void log_refused_addr(const char *addr, const char *reason);

/* Close client connection */
static void fe_web_close_client(WEB_CLIENT_REC *client)
{
	if (client == NULL) {
		return;
	}

	if (client->handshake_tag != 0) {
		g_source_remove(client->handshake_tag);
		client->handshake_tag = 0;
	}

	if (client->close_tag != 0) {
		g_source_remove(client->close_tag);
		client->close_tag = 0;
	}

	g_queue_remove(&tls_waiting, client);

	/* Remove input and output handlers */
	if (client->recv_tag != -1) {
		g_source_remove(client->recv_tag);
		client->recv_tag = -1;
	}
	if (client->send_tag != -1) {
		g_source_remove(client->send_tag);
		client->send_tag = -1;
	}

	/* Free SSL channel if exists. With output still queued a TLS write
	 * may be half done: no close_notify then. */
	if (client->ssl_channel != NULL) {
		if (client->output_buffer->len > client->output_pos)
			client->ssl_channel->failed = 1;
		fe_web_ssl_channel_free(client->ssl_channel);
		client->ssl_channel = NULL;
	}

	/* Close socket */
	if (client->handle != NULL) {
		net_sendbuffer_destroy(client->handle, TRUE);
		client->handle = NULL;
	}

	/* Destroy client record */
	fe_web_client_destroy(client);
}

/* Output: every byte for a client goes through fe_web_client_send_raw().
 * The socket is non-blocking and a client may read slowly (a phone on
 * mobile data, a large state dump), so what the socket does not take is
 * queued in order and written when the socket is writable again. */

static gsize output_pending(WEB_CLIENT_REC *client)
{
	return client->output_buffer->len - client->output_pos;
}

/* One write to the socket: bytes written, 0 when the socket is full,
 * FE_WEB_SSL_WANT_READ when TLS has to read first, -1 on error. */
static int output_write(WEB_CLIENT_REC *client, const guchar *data, gsize len)
{
	int n = len > G_MAXINT ? G_MAXINT : (int) len;
	int ret;

	if (client->use_ssl) {
		if (client->ssl_channel == NULL)
			return -1;
		ret = fe_web_ssl_write(client->ssl_channel, (const char *) data, n);
		return ret == FE_WEB_SSL_WANT_WRITE ? 0 : ret;
	}
	if (client->handle == NULL)
		return -1;
	return net_transmit(net_sendbuffer_handle(client->handle), (const char *) data, n);
}

static void output_ready(WEB_CLIENT_REC *client);

/* A writable watch exactly while there is output the socket can take -
 * not while TLS waits for a read: the socket is writable then and the
 * watch would spin; client_input() retries after reading. */
static void output_watch_update(WEB_CLIENT_REC *client)
{
	gboolean want = output_pending(client) > 0 && !client->output_want_read &&
	                !client->output_failed && client->handle != NULL;

	if (want && client->send_tag == -1) {
		client->send_tag = i_input_add(net_sendbuffer_handle(client->handle),
		                               I_INPUT_WRITE, (GInputFunction) output_ready,
		                               client);
	} else if (!want && client->send_tag != -1) {
		g_source_remove(client->send_tag);
		client->send_tag = -1;
	}
}

/* Write what is queued, as far as the socket takes it. FALSE on a write
 * error. */
static gboolean output_flush(WEB_CLIENT_REC *client)
{
	GByteArray *buf = client->output_buffer;
	int ret;

	client->output_want_read = FALSE;
	while (output_pending(client) > 0) {
		ret = output_write(client, buf->data + client->output_pos, output_pending(client));
		if (ret > 0) {
			client->output_pos += ret;
		} else if (ret == 0) {
			break;
		} else if (ret == FE_WEB_SSL_WANT_READ) {
			client->output_want_read = TRUE;
			break;
		} else {
			return FALSE;
		}
	}

	if (output_pending(client) == 0) {
		g_byte_array_set_size(buf, 0);
		client->output_pos = 0;
	} else if (client->output_pos >= 65536 && client->output_pos >= buf->len / 2) {
		/* the written part is dropped once it is most of the buffer, not
		 * after every write. The unwritten bytes keep their contents,
		 * which is all a TLS retry needs. */
		g_byte_array_remove_range(buf, 0, client->output_pos);
		client->output_pos = 0;
	}
	output_watch_update(client);
	return TRUE;
}

static gboolean close_later(gpointer data)
{
	WEB_CLIENT_REC *client = data;

	client->close_tag = 0;
	fe_web_close_client(client);
	return FALSE;
}

/* Output to this client failed or overflowed: nothing more is sent to it
 * and it is closed from the main loop - not here, where the caller may be
 * walking web_clients or still using the client. */
static void output_fail(WEB_CLIENT_REC *client)
{
	if (client->ssl_channel != NULL && output_pending(client) > 0)
		client->ssl_channel->failed = 1; /* no close_notify after a cut record */
	client->output_failed = TRUE;
	g_byte_array_set_size(client->output_buffer, 0);
	client->output_pos = 0;
	output_watch_update(client);
	if (client->close_tag != 0)
		g_source_remove(client->close_tag);
	/* a timeout, not an idle: it has the priority of the input watches,
	 * so a busy socket cannot keep it from running */
	client->close_tag = g_timeout_add(0, close_later, client);
}

/* Writable watch */
static void output_ready(WEB_CLIENT_REC *client)
{
	if (!output_flush(client)) {
		fe_web_close_client(client);
		return;
	}
	if (client->closing && output_pending(client) == 0)
		fe_web_close_client(client);
}

/* Send bytes to a client, in order after everything sent before. What the
 * socket does not take now is queued. Never closes the client itself:
 * FALSE when it can no longer be sent to (it is closed shortly). */
gboolean fe_web_client_send_raw(WEB_CLIENT_REC *client, const void *data, gsize len)
{
	const guchar *p = data;
	gboolean queued_before;
	int ret;

	if (client == NULL || client->output_failed || client->closing)
		return FALSE;
	if (len == 0)
		return TRUE;

	queued_before = output_pending(client) > 0;
	if (!queued_before && !client->output_want_read) {
		/* nothing queued: straight to the socket */
		while (len > 0) {
			ret = output_write(client, p, len);
			if (ret > 0) {
				p += ret;
				len -= ret;
			} else if (ret == 0) {
				break;
			} else if (ret == FE_WEB_SSL_WANT_READ) {
				client->output_want_read = TRUE;
				break;
			} else {
				output_fail(client);
				return FALSE;
			}
		}
		if (len == 0)
			return TRUE;
	}

	if (output_pending(client) + len > FE_WEB_MAX_OUTPUT) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: [%s] %s does not read what is sent to it "
		          "(over %d MB queued) - disconnected",
		          client->id, client->addr, FE_WEB_MAX_OUTPUT >> 20);
		output_fail(client);
		return FALSE;
	}
	g_byte_array_append(client->output_buffer, p, len);

	/* with output queued before, the socket may have room again by now */
	if (queued_before && !client->output_want_read && !output_flush(client)) {
		output_fail(client);
		return FALSE;
	}
	output_watch_update(client);
	return TRUE;
}

/* Close the client once its queued output (a last frame, an HTTP error)
 * is written, or after FE_WEB_LINGER_TIMEOUT. Nothing is read from it or
 * sent to it any more. */
static void fe_web_close_client_flushed(WEB_CLIENT_REC *client)
{
	if (output_pending(client) == 0 || client->output_failed || client->handle == NULL) {
		fe_web_close_client(client);
		return;
	}

	client->closing = TRUE;
	if (client->recv_tag != -1) {
		g_source_remove(client->recv_tag);
		client->recv_tag = -1;
	}
	if (client->handshake_tag != 0) {
		g_source_remove(client->handshake_tag);
		client->handshake_tag = 0;
	}
	if (client->close_tag != 0)
		g_source_remove(client->close_tag);
	client->close_tag = g_timeout_add_seconds(FE_WEB_LINGER_TIMEOUT, close_later, client);
	output_watch_update(client);
}

/* The "password" parameter of the query in the request line, percent-
 * decoded; NULL when there is none, when it has a broken %-escape or an
 * escaped NUL, or when the target has a '#' (a request target has no
 * fragment, RFC 9112 3.2). '+' stays a plus (RFC 3986 gives it no meaning in a query,
 * and clients that did not encode the password sent it as a plus). */
static char *query_password(const char *data)
{
	const char *line_end, *target, *target_end, *p;

	line_end = strstr(data, "\r\n");
	if (line_end == NULL)
		return NULL;
	target = memchr(data, ' ', line_end - data);
	if (target == NULL)
		return NULL;
	target++;
	target_end = memchr(target, ' ', line_end - target);
	if (target_end == NULL)
		target_end = line_end;
	if (memchr(target, '#', target_end - target) != NULL)
		return NULL;
	p = memchr(target, '?', target_end - target);
	if (p == NULL)
		return NULL;

	for (p++; p < target_end;) {
		const char *param_end = memchr(p, '&', target_end - p);

		if (param_end == NULL)
			param_end = target_end;
		if (param_end - p >= 9 && memcmp(p, "password=", 9) == 0)
			return g_uri_unescape_segment(p + 9, param_end, NULL);
		p = param_end + 1;
	}
	return NULL;
}

/* Check the password of an upgrade request (NUL-terminated, the request
 * line and headers). It is accepted in two places:
 *  - an "Authorization: Bearer <password>" header, the way to send it:
 *    it stays out of the URL and so out of anything that logs URLs;
 *  - when the request has no Authorization header at all (one without a
 *    Bearer password is a wrong password), the "password" parameter of
 *    the query (GET /?password=<percent-encoded password>), because
 *    NexusIRC as published (kofany/nexus, server/feWebClient/feWebSocket.ts)
 *    still sends it there. A URL can end up in the logs of proxies and
 *    tunnels.
 * One password per request, compared in time independent of its value. */
static int fe_web_verify_password(const char *data)
{
	const char *configured_password;
	char *password = NULL;
	gboolean from_header = FALSE;
	gboolean have_header = FALSE;
	int result = 0;

	configured_password = settings_get_str("fe_web_password");

	/* Password is REQUIRED - reject if not configured */
	if (configured_password == NULL || *configured_password == '\0') {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: REJECTED - No password configured! Use /SET fe_web_password <password>");
		return 0;
	}

	/* "Authorization: Bearer <password>" header - the password stays out of
	 * the request line (and of anything that logs URLs) */
	{
		const char *headers = strstr(data, "\r\n");
		const char *h = headers;

		/* the first Authorization header is the one read */
		while (h != NULL && !have_header) {
			h += 2;
			if (strncmp(h, "\r\n", 2) == 0)
				break;  /* end of headers */
			if (g_ascii_strncasecmp(h, "Authorization:", 14) == 0) {
				const char *v = h + 14;
				const char *end = strstr(v, "\r\n");

				have_header = TRUE;

				while (*v == ' ' || *v == '\t')
					v++;
				if (g_ascii_strncasecmp(v, "Bearer ", 7) == 0 && end != NULL) {
					/* RFC 9110 5.5: whitespace at the end of a field
					 * value is not part of it (a proxy may add some) */
					while (end > v + 7 && (end[-1] == ' ' || end[-1] == '\t'))
						end--;
					if (end > v + 7) {
						password = g_strndup(v + 7, end - (v + 7));
						from_header = TRUE;
					}
				}
			}
			h = strstr(h, "\r\n");
		}
	}

	/* without one, the query of the request line */
	if (!have_header)
		password = query_password(data);

	/* Verify password: compare digests, in time independent of where
	 * the first difference is */
	if (password != NULL) {
		unsigned char want[EVP_MAX_MD_SIZE], got[EVP_MAX_MD_SIZE];
		unsigned int want_len_md = 0, got_len_md = 0;
		gsize want_len = strlen(configured_password);

		/* a header cannot carry whitespace at the end of the password
		 * (see above): such a password is compared without it */
		while (from_header && want_len > 0 &&
		       (configured_password[want_len - 1] == ' ' ||
		        configured_password[want_len - 1] == '\t'))
			want_len--;
		/* EVP_Digest() into the stack, compared in constant time and
		 * cleansed: g_compute_checksum_*() freed a GChecksum whose block
		 * buffer still held the hashed password (and each guess) */
		result = EVP_Digest(configured_password, want_len, want, &want_len_md,
		                    EVP_sha256(), NULL) == 1 &&
		         EVP_Digest(password, strlen(password), got, &got_len_md,
		                    EVP_sha256(), NULL) == 1 &&
		         want_len_md == got_len_md &&
		         CRYPTO_memcmp(want, got, want_len_md) == 0;
		/* OPENSSL_cleanse(): a memset() right before free() may be
		 * dropped by the compiler */
		OPENSSL_cleanse(password, strlen(password));
		OPENSSL_cleanse(want, sizeof(want));
		OPENSSL_cleanse(got, sizeof(got));
		g_free(password);
	}

	return result;
}

/* Notice that logins from peer are paced now; 'overflow': from every peer
 * of the overflow bucket; 'shared': the peer is an address other users of
 * this machine have too */
static void log_paced(const char *peer, gboolean overflow, gboolean shared)
{
	time_t now = time(NULL);

	/* a clock that went back counts as a minute passed */
	if (now >= paced_logged && now - paced_logged < 60) {
		paced_unlogged++;
		return;
	}
	if (paced_unlogged > 0)
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: logins from %d more %s paced since the last notice",
		          paced_unlogged, paced_unlogged == 1 ? "peer" : "peers");
	if (overflow)
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: %d wrong passwords within a minute from new peers, last %s "
		          "(more than %d peers, counted together) - checking one login from "
		          "all of them every %d s",
		          FE_WEB_MAX_FAILS, peer, FE_WEB_PACING_MAX_PEERS, FE_WEB_CHECK_INTERVAL);
	else
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: %d wrong passwords within a minute from %s - "
		          "checking one login from there every %d s",
		          FE_WEB_MAX_FAILS, peer, FE_WEB_CHECK_INTERVAL);
	if (shared)
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: other users of this machine can reach this port - "
		          "/SET fe_web_socket ~/.erssi/fe-web.sock lets only your own "
		          "processes in");
	paced_logged = now;
	paced_unlogged = 0;
}

/* Who the client counts as for login pacing */
static const char *client_peer(WEB_CLIENT_REC *client)
{
	return client->peer_key != NULL ? client->peer_key : "unknown";
}

/* How many web clients are logged in */
static int logged_in_clients(void)
{
	GSList *tmp;
	int n = 0;

	for (tmp = web_clients; tmp != NULL; tmp = tmp->next) {
		WEB_CLIENT_REC *c = tmp->data;

		if (c->authenticated)
			n++;
	}
	return n;
}

/* The line of the header name (in any case) among the request's headers,
 * which must be complete: NULL when there is none. Only a line's start
 * counts - "Sec-WebSocket-Key:" in the URL a page fetches is no header. */
static const char *request_header(const char *data, const char *name)
{
	const char *end = strstr(data, "\r\n\r\n"), *p = data;
	size_t n = strlen(name);

	while (end != NULL && (p = strstr(p, "\r\n")) != NULL && p < end) {
		p += 2;
		if (g_ascii_strncasecmp(p, name, n) == 0 && p[n] == ':')
			return p;
	}
	return NULL;
}

static gboolean request_has_header(const char *data, const char *name)
{
	return request_header(data, name) != NULL;
}

#ifdef HAVE_ZLIB
/* Check whether the upgrade request's Sec-WebSocket-Extensions header
 * offers the RFC 7692 permessage-deflate token. */
static gboolean client_offers_deflate(const char *headers)
{
	const char *ext_line, *p, *end;
	const char *tok = "permessage-deflate";
	gsize tok_len = strlen(tok);

	ext_line = request_header(headers, "Sec-WebSocket-Extensions");
	if (ext_line == NULL)
		return FALSE;

	p = ext_line + strlen("Sec-WebSocket-Extensions:");
	end = strpbrk(p, "\r\n");
	if (end == NULL)
		end = p + strlen(p);

	while (p < end) {
		const char *s, *e;
		while (p < end && (*p == ' ' || *p == '\t' || *p == ',' || *p == ';'))
			p++;
		s = p;
		while (p < end && *p != ' ' && *p != '\t' && *p != ',' && *p != ';')
			p++;
		e = p;
		if ((gsize) (e - s) == tok_len && g_ascii_strncasecmp(s, tok, tok_len) == 0)
			return TRUE;
	}
	return FALSE;
}
#endif

/* Handle WebSocket handshake (RFC 6455) */
static int fe_web_handle_handshake(WEB_CLIENT_REC *client, const char *data)
{
	char *key_line;
	char *key_start;
	char *key_end;
	char *accept_key;
	GString *response;
	time_t now;
	const char *peer;
	gboolean paced;

	/* Look for Sec-WebSocket-Key header: a header line of its own (a
	 * page's plain GET can put the text into its URL, but not set the
	 * header, nor leave out Origin on a WebSocket) */
	key_line = (char *) request_header(data, "Sec-WebSocket-Key");
	if (key_line == NULL)
		return 0; /* Not complete handshake yet */

	/* Check for end of headers */
	if (strstr(data, "\r\n\r\n") == NULL) {
		return 0; /* Headers not complete */
	}

	/* Paced after too many wrong passwords from this peer: one check per
	 * interval. A client without a peer key counts as one peer with all
	 * the others that have none. */
	now = time(NULL);
	if (login_pacing == NULL)
		login_pacing = fe_web_pacing_new();
	if (own_peer_key == NULL)
		own_peer_key = fe_web_peer_key_uid((unsigned long) getuid());
	peer = client_peer(client);
	/* the owner's uid is exempt - and so is whatever connects through a
	 * proxy running as the owner (see login_pacing). Not a web page in
	 * the owner's browser (it sends Origin; Nexus and the other clients
	 * that run as a server send none): it runs as the owner's uid but
	 * reads no password, and could guess one at the speed of TLS */
	paced = strcmp(peer, own_peer_key) != 0 || request_has_header(data, "Origin");
	client->login_paced = paced;
	if (paced && !fe_web_pacing_may_check(login_pacing, peer, now)) {
		static const char busy[] = "HTTP/1.1 429 Too Many Requests\r\n"
		                           "Retry-After: " G_STRINGIFY(FE_WEB_CHECK_INTERVAL) "\r\n"
		                           "Content-Length: 0\r\n\r\n";
		fe_web_client_send_raw(client, busy, sizeof(busy) - 1);
		log_refused(client, "too many wrong passwords, logins paced");
		return -1;
	}

	/* The client limit again: it is checked when a connection is
	 * accepted, but the connections accepted while fewer clients were
	 * logged in would take the count past it. Refused before the
	 * password is checked: no guess is made, none is counted. */
	if (logged_in_clients() >= FE_WEB_MAX_CLIENTS) {
		static const char full[] = "HTTP/1.1 503 Service Unavailable\r\n"
		                           "Content-Length: 0\r\n\r\n";
		fe_web_client_send_raw(client, full, sizeof(full) - 1);
		log_refused(client, "too many web clients logged in");
		return -1;
	}

	/* Verify password */
	if (!fe_web_verify_password(data)) {
		/* the owner's wrong passwords count nowhere: not in the
		 * table, not towards the ceiling */
		if (paced && fe_web_pacing_failed(login_pacing, peer, now))
			log_paced(peer, fe_web_pacing_in_overflow(login_pacing, peer),
			          client->peer_shared);
		log_refused(client, "wrong or missing password");

		/* 401 Unauthorized; the caller closes once it is written */
		response = g_string_new("");
		g_string_append(response, "HTTP/1.1 401 Unauthorized\r\n");
		g_string_append(response, "Content-Type: text/plain\r\n");
		g_string_append(response, "Content-Length: 13\r\n");
		g_string_append(response, "\r\n");
		g_string_append(response, "Unauthorized\n");
		fe_web_client_send_raw(client, response->str, response->len);
		g_string_free(response, TRUE);
		return -1; /* Authentication failed */
	}

	/* Extract key value */
	key_start = key_line + strlen("Sec-WebSocket-Key:");
	while (*key_start == ' ' || *key_start == '\t') {
		key_start++;
	}

	key_end = strchr(key_start, '\r');
	if (key_end == NULL) {
		key_end = strchr(key_start, '\n');
	}

	if (key_end == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: [%s] Invalid WebSocket key format",
		          client->id);
		return 0;
	}

	/* Store key */
	if (client->websocket_key != NULL) {
		g_free(client->websocket_key);
	}
	client->websocket_key = g_strndup(key_start, key_end - key_start);

	/* Compute accept key */
	accept_key = fe_web_websocket_compute_accept(client->websocket_key);

	/* Build handshake response */
	response = g_string_new("");
	g_string_append(response, "HTTP/1.1 101 Switching Protocols\r\n");
	g_string_append(response, "Upgrade: websocket\r\n");
	g_string_append(response, "Connection: Upgrade\r\n");
	g_string_append_printf(response, "Sec-WebSocket-Accept: %s\r\n", accept_key);
#ifdef HAVE_ZLIB
	if (client_offers_deflate(data)) {
		client->deflate_enabled = TRUE;
		g_string_append(
		    response,
		    "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n");
	}
#endif
	g_string_append(response, "\r\n");

	/* Send response (queued if the socket is full) */
	if (!fe_web_client_send_raw(client, response->str, response->len)) {
		g_free(accept_key);
		g_string_free(response, TRUE);
		return -1;
	}

	g_free(accept_key);
	g_string_free(response, TRUE);

	client->handshake_done = TRUE;
	return 1;
}

/* Close codes (RFC 6455 7.4.1) */
#define WS_CLOSE_PROTOCOL_ERROR 1002
#define WS_CLOSE_INVALID_DATA 1007 /* a text message that is not UTF-8 */
#define WS_CLOSE_TOO_BIG 1009

/* Fail the connection (RFC 6455 7.1.7): a close frame with 'code' after
 * what is queued, then close. Nothing more of the client is read. */
static void close_with_status(WEB_CLIENT_REC *client, int code)
{
	guchar status[2];
	guchar *close_frame;
	gsize close_len;

	status[0] = code >> 8;
	status[1] = code & 0xff;
	close_frame = fe_web_websocket_create_frame(WS_OPCODE_CLOSE, status, 2, &close_len);
	fe_web_client_send_raw(client, close_frame, close_len);
	g_free(close_frame);
	fe_web_close_client_flushed(client);
}

/* What RFC 6455 refuses in the header of a frame, as a close code; 0 when
 * the frame may come. Checked before its payload is waited for, so that a
 * frame that is refused anyway is not buffered first. */
static int frame_refused(WEB_CLIENT_REC *client, guchar first_byte, int opcode,
                         guint64 payload_len)
{
	/* 5.2 & RFC 7692 6.1: RSV2/RSV3 are never negotiated; RSV1 is only
	 * valid on the first frame of a data message when permessage-deflate
	 * was negotiated */
	if ((first_byte & 0x30) != 0)
		return WS_CLOSE_PROTOCOL_ERROR;
	if ((first_byte & 0x40) != 0 &&
	    (!client->deflate_enabled ||
	     (opcode != WS_OPCODE_TEXT && opcode != WS_OPCODE_BINARY)))
		return WS_CLOSE_PROTOCOL_ERROR;

	switch (opcode) {
	case WS_OPCODE_TEXT:
	case WS_OPCODE_BINARY:
		/* 5.4: the fragments of one message are not interleaved
		 * with another message (only control frames come between) */
		if (client->fragments != NULL)
			return WS_CLOSE_PROTOCOL_ERROR;
		return payload_len > FE_WEB_MAX_FRAME ? WS_CLOSE_TOO_BIG : 0;
	case WS_OPCODE_CONTINUATION:
		/* a continuation of no message */
		if (client->fragments == NULL)
			return WS_CLOSE_PROTOCOL_ERROR;
		if (payload_len > FE_WEB_MAX_FRAME - client->fragments->len ||
		    client->fragments_count >= FE_WEB_MAX_FRAGMENTS)
			return WS_CLOSE_TOO_BIG;
		return 0;
	case WS_OPCODE_CLOSE:
	case WS_OPCODE_PING:
	case WS_OPCODE_PONG:
		return 0;
	default:
		/* 5.2: an opcode with no meaning */
		return WS_CLOSE_PROTOCOL_ERROR;
	}
}

/* Valid UTF-8 (RFC 3629). U+0000 is a character like any other: a text
 * message holding one is not refused for it (g_utf8_validate() with a
 * length stops at a NUL byte). */
static gboolean utf8_valid(const guchar *data, gsize len)
{
	const gchar *p = (const gchar *) data, *end;

	while (!g_utf8_validate(p, len, &end)) {
		if (*end != '\0')
			return FALSE;
		len -= end + 1 - p;
		p = end + 1;
	}
	return TRUE;
}

/* A whole message, unmasked, with a NUL after its 'len' bytes: a text
 * message is JSON, a binary one is encrypted JSON. Takes 'data'. Returns
 * FALSE when the client is closed for it. */
static gboolean handle_websocket_message(WEB_CLIENT_REC *client, int opcode, guchar *data,
                                         gsize len)
{
	/* 8.1: a text message is UTF-8, or the connection fails; the
	 * check is on the whole message, so a character may be split
	 * between two fragments */
	if (opcode == WS_OPCODE_TEXT && !utf8_valid(data, len)) {
		g_free(data);
		close_with_status(client, WS_CLOSE_INVALID_DATA);
		return FALSE;
	}

	/* Binary frame = encrypted data */
	if (opcode == WS_OPCODE_BINARY) {
		unsigned char *decrypted;
		int decrypted_len;
		const unsigned char *key;

		if (!client->encryption_enabled) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: [%s] Received encrypted data but encryption not enabled", client->id);
			g_free(data);
			fe_web_close_client(client);
			return FALSE;
		}

		key = fe_web_crypto_get_key();
		if (key == NULL) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: [%s] Encryption key not available", client->id);
			g_free(data);
			fe_web_close_client(client);
			return FALSE;
		}

		/* Allocate buffer for decrypted data */
		decrypted = g_malloc(len + 1);

		/* Decrypt */
		if (!fe_web_crypto_decrypt(data, len, key, decrypted, &decrypted_len)) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: [%s] Decryption failed - wrong password or tampered data", client->id);
			g_free(data);
			g_free(decrypted);
			fe_web_close_client(client);
			return FALSE;
		}

		/* Null-terminate decrypted JSON */
		g_free(data);
		data = g_malloc(decrypted_len + 1);
		memcpy(data, decrypted, decrypted_len);
		data[decrypted_len] = '\0';
		g_free(decrypted);
	}

	/* Handle JSON message */
	fe_web_client_handle_message(client, (const char *) data);
	g_free(data);
	return TRUE;
}

static gboolean deliver_data_message(WEB_CLIENT_REC *client, int opcode, gboolean compressed,
                                     guchar *data, gsize len)
{
#ifdef HAVE_ZLIB
	if (compressed) {
		guchar *inflated = NULL;
		gsize inflated_len = 0;
		int r;

		r = fe_web_websocket_inflate(data, len, FE_WEB_MAX_FRAME, &inflated, &inflated_len);
		g_free(data);
		if (r != 1) {
			close_with_status(client, r == -2 ? WS_CLOSE_TOO_BIG : WS_CLOSE_INVALID_DATA);
			return FALSE;
		}
		data = inflated;
		len = inflated_len;
	}
#else
	(void) compressed;
#endif
	return handle_websocket_message(client, opcode, data, len);
}

/* A text, binary or continuation frame that frame_refused() let through:
 * a whole message, or a fragment of one (RFC 6455 5.4), which is kept
 * until the last one (FIN set) comes. Returns FALSE when the client is
 * closed. */
static gboolean handle_data_frame(WEB_CLIENT_REC *client, int fin, int opcode, gboolean compressed,
                                  const guchar *payload, gsize len, const guchar mask_key[4])
{
	guchar *data;
	gsize start;

	/* every frame here is masked */
	if (opcode != WS_OPCODE_CONTINUATION && fin) {
		data = g_malloc(len + 1);
		memcpy(data, payload, len);
		fe_web_websocket_unmask(data, len, mask_key);
		data[len] = '\0';
		return deliver_data_message(client, opcode, compressed, data, len);
	}

	if (opcode != WS_OPCODE_CONTINUATION) {
		client->fragments = g_byte_array_new();
		client->fragments_opcode = opcode;
		client->fragments_count = 0;
		client->fragments_compressed = compressed ? 1 : 0;
	}
	/* each frame has its own mask, from its first byte */
	start = client->fragments->len;
	/* an empty first fragment leaves data NULL: no NULL + 0 */
	if (len > 0) {
		g_byte_array_append(client->fragments, payload, len);
		fe_web_websocket_unmask(client->fragments->data + start, len, mask_key);
	}
	client->fragments_count++;
	if (!fin)
		return TRUE;

	/* the last fragment: the message is complete */
	len = client->fragments->len;
	g_byte_array_append(client->fragments, (const guchar *) "", 1);
	data = g_byte_array_free(client->fragments, FALSE);
	client->fragments = NULL;
	return deliver_data_message(client, client->fragments_opcode,
	                            client->fragments_compressed != 0, data, len);
}

/* Handle WebSocket data */
static void fe_web_handle_websocket_data(WEB_CLIENT_REC *client)
{
	int fin;
	int opcode;
	int masked;
	guint64 payload_len;
	guchar mask_key[4];
	const guchar *payload;
	int ret, refused;
	gsize header_len;
	gsize frame_total_len;

	/* output_failed: the client is closed shortly, nothing it asks for
	 * can be answered */
	while (client->input_buffer->len > 0 && !client->output_failed) {
		/* RFC 6455 5.1: a client masks every frame, and a server closes
		 * the connection on one that is not masked. Refused on its
		 * header (the mask bit of byte 2), whatever the opcode, before
		 * its payload is waited for or anything of it is handled; the
		 * frames after it in the buffer are not handled either. */
		if (client->input_buffer->len >= 2 &&
		    (client->input_buffer->data[1] & 0x80) == 0) {
			close_with_status(client, WS_CLOSE_PROTOCOL_ERROR);
			return;
		}

		ret = fe_web_websocket_parse_header(client->input_buffer->data,
		                                    client->input_buffer->len,
		                                    &fin, &opcode, &masked,
		                                    &payload_len, mask_key, &header_len);

		if (ret == 0) {
			/* Incomplete header - wait for more data */
			break;
		}

		if (ret < 0) {
			/* a control frame that is too long or fragmented */
			close_with_status(client, WS_CLOSE_PROTOCOL_ERROR);
			return;
		}

		refused = frame_refused(client, client->input_buffer->data[0], opcode,
		                        payload_len);
		if (refused != 0) {
			close_with_status(client, refused);
			return;
		}

		if (payload_len > client->input_buffer->len - header_len) {
			/* Incomplete payload - wait for more data */
			break;
		}
		payload = client->input_buffer->data + header_len;

		/* Calculate total frame length */
		frame_total_len = header_len + payload_len;

		/* Handle different opcodes */
		if (opcode == WS_OPCODE_TEXT || opcode == WS_OPCODE_BINARY ||
		    opcode == WS_OPCODE_CONTINUATION) { /* binary = encrypted */
			gboolean compressed = (client->input_buffer->data[0] & 0x40) != 0;
			if (!handle_data_frame(client, fin, opcode, compressed, payload, payload_len,
			                       mask_key))
				return;
		} else if (opcode == WS_OPCODE_CLOSE) {
			/* RFC 6455 5.5.1: answer with a Close frame (echoing the
			 * status code), then close - the client then sees an orderly
			 * close instead of waiting for its timeout. A client's close
			 * payload is masked; only the 2-byte status code is echoed,
			 * and only a code an endpoint may send (7.4): 1005, 1006 and
			 * 1015 never go in a close frame, and an undefined code or a
			 * status cut to one byte is answered as a protocol error; a
			 * reason after the status that is not UTF-8, with 1007. */
			guchar status[2] = { 0x03, 0xE8 }; /* 1000 normal closure */
			guchar *close_frame;
			gsize close_len;

			if (payload_len > 2) {
				/* 5.5.1: the reason after the status is UTF-8 */
				guchar reason[125];
				gsize i;

				for (i = 2; i < payload_len; i++)
					reason[i - 2] = payload[i] ^ mask_key[i % 4];
				if (!utf8_valid(reason, payload_len - 2)) {
					close_with_status(client, WS_CLOSE_INVALID_DATA);
					return;
				}
			}
			if (payload_len >= 2) {
				int code = ((payload[0] ^ mask_key[0]) << 8) |
				           (payload[1] ^ mask_key[1]);

				if ((code >= 1000 && code <= 1003) ||
				    (code >= 1007 && code <= 1011) ||
				    (code >= 3000 && code <= 4999)) {
					status[0] = code >> 8;
					status[1] = code & 0xff;
				} else {
					status[0] = 0x03;
					status[1] = 0xEA; /* 1002 protocol error */
				}
			} else if (payload_len == 1) {
				status[0] = 0x03;
				status[1] = 0xEA;
			}
			close_frame = fe_web_websocket_create_frame(WS_OPCODE_CLOSE, status, 2, &close_len);
			fe_web_client_send_raw(client, close_frame, close_len);
			g_free(close_frame);

			/* after what is queued before it, the close frame too */
			fe_web_close_client_flushed(client);
			return;
		} else if (opcode == WS_OPCODE_PING) {
			/* Send pong, in order behind what is queued */
			guchar *pong_frame;
			guchar *pong_data;
			gsize pong_len;

			/* the pong carries the ping's data, unmasked */
			pong_data = g_malloc(payload_len + 1);
			memcpy(pong_data, payload, payload_len);
			fe_web_websocket_unmask(pong_data, payload_len, mask_key);
			pong_frame = fe_web_websocket_create_frame(WS_OPCODE_PONG, pong_data, payload_len, &pong_len);
			g_free(pong_data);

			fe_web_client_send_raw(client, pong_frame, pong_len);
			g_free(pong_frame);
		}
		/* WS_OPCODE_PONG - nothing to do */

		/* Remove processed frame from buffer */
		g_byte_array_remove_range(client->input_buffer, 0, frame_total_len);
	}
}

/* Read data from client */
static void client_input_once(WEB_CLIENT_REC *client);

/* Read until nothing is left: OpenSSL may hold already-decrypted data (a
 * record larger than one read, several frames in one record) that never
 * makes the socket readable again, so stopping after one read would leave
 * those frames waiting for the next packet */
static void client_input(WEB_CLIENT_REC *client)
{
	int rounds = 0;

	do {
		client_input_once(client);
	} while (g_slist_find(web_clients, client) != NULL && !client->closing &&
	         !client->output_failed && client->use_ssl &&
	         client->ssl_channel != NULL && client->ssl_channel->ssl != NULL &&
	         client->ssl_channel->handshake_done &&
	         SSL_pending(client->ssl_channel->ssl) > 0 && ++rounds < 1024);

	if (g_slist_find(web_clients, client) == NULL)
		return;
	if (client->output_failed) {
		/* top level here: no need to wait for close_later() */
		fe_web_close_client(client);
	} else if (client->output_want_read && !client->closing) {
		/* TLS has read what it waited for (renegotiation, key update):
		 * the queued output can go on */
		if (!output_flush(client))
			fe_web_close_client(client);
	}
}

static void client_input_once(WEB_CLIENT_REC *client)
{
	guchar buffer[FE_WEB_READ_SIZE];
	int ret;
	GIOChannel *channel;

	if (client == NULL || client->handle == NULL || client->closing) {
		return;
	}
	if (client->output_failed) {
		fe_web_close_client(client);
		return;
	}

	/* SSL handshake if needed */
	if (client->use_ssl && client->ssl_channel != NULL && !client->ssl_channel->handshake_done) {
		ret = fe_web_ssl_accept(client->ssl_channel);

		if (ret == 0) {
			/* Need more data */
			return;
		} else if (ret < 0) {
			/* Handshake failed: not TLS, a port scan, an old client */
			log_refused(client, "TLS handshake failed");
			fe_web_close_client(client);
			return;
		}

		/* Handshake complete */
	}

	/* Read from socket (SSL or plain) */
	if (client->use_ssl && client->ssl_channel != NULL) {
		ret = fe_web_ssl_read(client->ssl_channel, (char *)buffer, sizeof(buffer));

		if (ret == -2) {
			/* SSL wants read - wait for more data */
			return;
		}
	} else {
		channel = net_sendbuffer_handle(client->handle);
		if (channel == NULL) {
			return;
		}
		ret = net_receive(channel, (char *)buffer, sizeof(buffer));
	}

	if (ret <= 0) {
		/* Connection closed or error */
		if (ret < 0) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: [%s] Connection error (ret=%d, errno=%d: %s)",
			          client->id, ret, errno, strerror(errno));
		}
		fe_web_close_client(client);
		return;
	}

	/* Append to input buffer; the read itself is wiped from the stack
	 * (the upgrade request holds the password) */
	g_byte_array_append(client->input_buffer, buffer, ret);
	OPENSSL_cleanse(buffer, ret);

	/* Handle handshake first */
	if (!client->handshake_done) {
		const guchar *data = client->input_buffer->data;
		const guchar *end;
		gsize request_len = 0;
		char *request;

		/* The request is what comes up to the empty line; RFC 6455 4.1
		 * lets the client send frames right after it, and those may be
		 * in this read too */
		end = memmem(data, client->input_buffer->len, "\r\n\r\n", 4);
		if (end != NULL)
			request_len = end - data + 4;
		ret = 0;
		if (request_len > 0 && request_len <= FE_WEB_MAX_REQUEST) {
			request = g_strndup((const char *) data, request_len);
			ret = fe_web_handle_handshake(client, request);
			/* the password is in there */
			OPENSSL_cleanse(request, strlen(request));
			g_free(request);
		}
		if (ret < 0 || (ret == 0 && client->input_buffer->len > FE_WEB_MAX_REQUEST)) {
			/* wrong password (after the 401 or 429 is written), failed
			 * write or an endless request; the request is not kept
			 * while the answer lingers */
			OPENSSL_cleanse(client->input_buffer->data, client->input_buffer->len);
			g_byte_array_set_size(client->input_buffer, 0);
			fe_web_close_client_flushed(client);
			return;
		}
		if (ret > 0) {
			/* Handshake complete - send auth_ok */
			WEB_MESSAGE_REC *msg;

			if (client->handshake_tag != 0) {
				g_source_remove(client->handshake_tag);
				client->handshake_tag = 0;
			}

			msg = fe_web_message_new(WEB_MSG_AUTH_OK);
			msg->id = fe_web_generate_message_id();
			fe_web_send_message(client, msg);
			fe_web_message_free(msg);

			client->authenticated = TRUE;
			/* the owner is never paced: it needs no place among
			 * the trusted peers - a web page of theirs is, and its
			 * success clears its wrong passwords */
			if (login_pacing != NULL && client->login_paced)
				fe_web_pacing_succeeded(login_pacing, client_peer(client));

			/* the request is done with; what came after it are
			 * frames */
			OPENSSL_cleanse(client->input_buffer->data, request_len);
			g_byte_array_remove_range(client->input_buffer, 0, request_len);
			if (client->input_buffer->len > 0 && !client->closing &&
			    !client->output_failed)
				fe_web_handle_websocket_data(client);
		}
		return;
	}

	/* Handle WebSocket frames */
	fe_web_handle_websocket_data(client);
}

/* Refused connections are reported once a minute at most, so a client
 * guessing passwords or a port scan cannot flood the windows. */
static void log_refused(WEB_CLIENT_REC *client, const char *reason)
{
	log_refused_addr(client->addr, reason);
}

static void log_refused_addr(const char *addr, const char *reason)
{
	time_t now = time(NULL);

	/* a clock that went back counts as a minute passed */
	if (now >= refused_logged && now - refused_logged < 60) {
		refused_unlogged++;
		return;
	}
	if (refused_unlogged > 0)
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: %d more connections refused", refused_unlogged);
	printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
	          "fe-web: connection from %s refused: %s", addr, reason);
	refused_logged = now;
	refused_unlogged = 0;
}

static gboolean handshake_timeout(gpointer data)
{
	WEB_CLIENT_REC *client = data;

	client->handshake_tag = 0;
	if (!client->handshake_done)
		fe_web_close_client(client);
	return FALSE;
}

static gboolean relisten(gpointer data)
{
	relisten_tag = 0;
	if (listen_channel != NULL && listen_tag == -1)
		listen_tag = i_input_add(listen_channel, I_INPUT_READ,
		                         (GInputFunction) sig_listen, NULL);
	return FALSE;
}

/* The uid of the process at the other end of a Unix socket connection.
 * Returns 1 when known, 0 when it could not be read and -1 when this system
 * has no way to tell (then the socket file's 0600 mode is the only guard). */
static int socket_peer_uid(int fd, uid_t *uid)
{
#if defined(__linux__) && defined(SO_PEERCRED)
	struct ucred cred;
	socklen_t len = sizeof(cred);

	if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) < 0)
		return 0;
	if (len != sizeof(cred)) {
		errno = EPROTO;
		return 0;
	}
	*uid = cred.uid;
	return 1;
#elif defined(__FreeBSD__) || defined(__DragonFly__) || defined(__OpenBSD__) || \
    defined(__NetBSD__) || defined(__APPLE__)
	gid_t gid;

	return getpeereid(fd, uid, &gid) == 0 ? 1 : 0;
#else
	(void) fd;
	(void) uid;
	return -1;
#endif
}

/* Accept a connection on the Unix socket */
static GIOChannel *socket_accept(GIOChannel *channel)
{
	struct sockaddr_un sa;
	socklen_t len = sizeof(sa);
	int fd;

	fd = accept(g_io_channel_unix_get_fd(channel), (struct sockaddr *) &sa, &len);
	if (fd < 0)
		return NULL;
	fcntl(fd, F_SETFL, O_NONBLOCK);
	/* /exec children must not inherit web clients' connections */
	fcntl(fd, F_SETFD, FD_CLOEXEC);
	return i_io_channel_new(fd);
}

/* The waiting connections of the shared key get their handshake tokens,
 * oldest first; a client closed meanwhile has left the queue
 * (fe_web_close_client()) */
static gboolean tls_wait_step(gpointer data)
{
	while (!g_queue_is_empty(&tls_waiting)) {
		WEB_CLIENT_REC *client = g_queue_peek_head(&tls_waiting);

		if (accept_limit != NULL &&
		    !fe_web_accept_shared_token(accept_limit, g_get_monotonic_time()))
			return TRUE;
		g_queue_pop_head(&tls_waiting);
		if (client->handle == NULL || client->closing)
			continue;
		client->recv_tag = i_input_add(net_sendbuffer_handle(client->handle), I_INPUT_READ,
		                               (GInputFunction) client_input, client);
	}
	/* nobody waits: the timer (if this is it) ends */
	if (tls_wait_tag != 0 && data == &tls_wait_tag)
		tls_wait_tag = 0;
	return FALSE;
}

/* Accept new connection */
static void sig_listen(void)
{
	IPADDR ip;
	int port;
	GIOChannel *handle;
	char host[MAX_IP_LEN];
	char *addr, *peer_key;
	gboolean peer_shared = FALSE, tls_wait = FALSE;
	WEB_CLIENT_REC *client;
	NET_SENDBUF_REC *sendbuf;

	/* Accept connection */
	if (listen_path != NULL)
		handle = socket_accept(listen_channel);
	else
		handle = net_accept(listen_channel, &ip, &port);
	if (handle != NULL) {
		/* not inherited by /exec children */
		fcntl(g_io_channel_unix_get_fd(handle), F_SETFD, FD_CLOEXEC);
	}
	if (handle == NULL) {
		/* Out of file descriptors: the connection stays queued and the
		 * socket stays readable - pause instead of spinning. */
		if ((errno == EMFILE || errno == ENFILE) && listen_tag != -1) {
			g_source_remove(listen_tag);
			listen_tag = -1;
			relisten_tag = g_timeout_add_seconds(1, relisten, NULL);
		}
		return;
	}

	if (listen_path != NULL) {
		uid_t uid = 0;
		int known;

		addr = g_strdup_printf("unix:%s", listen_path);
		/* only processes of the user running erssi */
		known = socket_peer_uid(g_io_channel_unix_get_fd(handle), &uid);
		if (known == 0 || (known > 0 && uid != getuid())) {
			char *reason = known == 0 ?
			    g_strdup_printf("cannot read peer credentials: %s", g_strerror(errno)) :
			    g_strdup_printf("process of uid %lu, not ours", (unsigned long) uid);

			log_refused_addr(addr, reason);
			g_free(reason);
			g_free(addr);
			net_disconnect(handle);
			return;
		}
		/* no way to tell on this system: the socket file's mode lets
		 * only our own processes in, but they are paced all the same.
		 * "uid:unknown" can never be own_peer_key, which is "uid:"
		 * and digits (fe_web_peer_key_uid()), so it is never exempt;
		 * Linux and the BSDs always know the uid, so no test reaches
		 * this. */
		peer_key = known > 0 ? fe_web_peer_key_uid((unsigned long) uid) :
		                       g_strdup("uid:unknown");
	} else {
		uid_t uid = 0;

		net_ip2host(&ip, host);
		addr = g_strdup_printf("%s:%d", host, port);
		/* A connection its peer reset or closed before it was taken
		 * is closed here, before TLS: its uid can no longer be found,
		 * so it would count as the shared loopback peer, and a TLS
		 * handshake (a signature) would still read what it sent - a
		 * free handshake for each connect, outside every limit */
		if (!fe_web_tcp_peer_alive(g_io_channel_unix_get_fd(handle))) {
			log_refused_addr(addr, "closed by its peer before it was taken");
			g_free(addr);
			net_disconnect(handle);
			return;
		}
		/* Every user of the machine can reach a loopback port, and
		 * all of them have the same address there: on Linux the
		 * peer counts as the uid of its socket (sock_diag, or
		 * /proc/net/tcp within proc_budget). Any other peer, or one
		 * whose uid is not known, counts as its address; every
		 * loopback address is the one shared "ip:loopback". */
		if (fe_web_tcp_peer_uid(g_io_channel_unix_get_fd(handle), &proc_budget, time(NULL),
		                        &uid) > 0) {
			peer_key = fe_web_peer_key_uid((unsigned long) uid);
		} else {
			peer_key = fe_web_peer_key_ip(&ip);
			peer_shared = fe_web_ip_is_loopback(&ip);
		}
	}

	if (own_peer_key == NULL)
		own_peer_key = fe_web_peer_key_uid((unsigned long) getuid());
	/* A TLS handshake costs a signature before any password is read: a
	 * loop of new connections is refused before it, not only made to
	 * close its older ones (fe-web-pacing.h). A peer that is one party
	 * (an address that is not loopback, a known uid) has its own count;
	 * one that logged in before is not held by the ceiling of all. A key
	 * many users share (ip:loopback: always on the BSDs, on Linux when
	 * the kernel cannot tell the uid) or "uid:unknown" may be the owner
	 * too: it is never refused here, its handshakes are only spaced out
	 * (tls_waiting). That bounds the CPU; on such a system another local
	 * user can still delay the owner's connection or, through the
	 * pending limit, close it while it waits, as in 2026.10.5 - only
	 * fe_web_socket avoids that. The owner's own connections are never
	 * counted. */
	if (strcmp(peer_key, own_peer_key) != 0) {
		gboolean shared = peer_shared || strcmp(peer_key, "uid:unknown") == 0;

		if (accept_limit == NULL)
			accept_limit = fe_web_accept_limit_new();
		if (shared) {
			/* behind the ones already waiting, oldest first: a
			   newcomer taking the token that just came would let a
			   stream of them starve a queued connection until the
			   pending limit closes it */
			tls_wait = !g_queue_is_empty(&tls_waiting) ||
			           !fe_web_accept_shared_token(accept_limit,
			                                       g_get_monotonic_time());
		} else if (!fe_web_accept_allow(accept_limit, peer_key,
		                                login_pacing != NULL &&
		                                fe_web_pacing_is_trusted(login_pacing, peer_key),
		                                time(NULL))) {
			log_refused_addr(addr, "too many new connections");
			g_free(addr);
			g_free(peer_key);
			net_disconnect(handle);
			return;
		}
	}

	{
		WEB_CLIENT_REC *victim;

		if (logged_in_clients() >= FE_WEB_MAX_CLIENTS) {
			log_refused_addr(addr, "too many web clients logged in");
			g_free(addr);
			g_free(peer_key);
			net_disconnect(handle);
			return;
		}
		/* The queue is full: the busiest peer loses its oldest
		 * connection, so a loop of new connections, from one peer or
		 * from many, closes its own. The owner's uid keeps its
		 * connections while anyone else is waiting; a trusted peer
		 * keeps only its oldest pending one, and its lingering
		 * connections go first (fe_web_pending_victim()). */
		victim = fe_web_pending_victim(web_clients, FE_WEB_MAX_PENDING, own_peer_key,
		                               login_pacing);
		if (victim != NULL) {
			log_refused(victim, "too many connections logging in, oldest closed");
			fe_web_close_client(victim);
		}
	}

	/* Increase the send buffer to 2MB for large state dumps. FreeBSD
	 * refuses one above kern.ipc.maxsockbuf (by default 2MB including its
	 * bookkeeping) with ENOBUFS: the largest of 1MB, 512KB, ... it takes */
	{
		int fd = g_io_channel_unix_get_fd(handle);
		int bufsize = 2 * 1024 * 1024; /* 2MB */
		int rc;

		for (;;) {
			rc = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufsize, sizeof(bufsize));
			if (rc == 0 || errno != ENOBUFS || bufsize <= 64 * 1024)
				break;
			bufsize /= 2;
		}
		if (rc < 0) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP,
			          "fe-web: Warning: Failed to set SO_SNDBUF to %d bytes: %s",
			          bufsize, strerror(errno));
		}
	}

	/* Create client record */
	client = fe_web_client_create(g_io_channel_unix_get_fd(handle), addr);
	client->peer_key = peer_key;
	client->peer_shared = peer_shared;

	/* Create send buffer */
	sendbuf = net_sendbuffer_create(handle, 0);
	client->handle = sendbuf;

	/* SSL is ALWAYS enabled - no option to disable */
	client->ssl_channel = fe_web_ssl_channel_create(handle);
	client->use_ssl = TRUE;
	if (client->ssl_channel == NULL) {
		/* never a plain text connection instead */
		fe_web_close_client(client);
		g_free(addr);
		return;
	}

	/* Encryption is ALWAYS enabled - no option to disable */
	client->encryption_enabled = TRUE;

	/* Add input handler - for a connection waiting for its handshake
	 * token, once it has one; the time limit of the login runs anyway */
	if (tls_wait) {
		client->recv_tag = -1;
		g_queue_push_tail(&tls_waiting, client);
		/* a token that is there already goes out now, to the oldest */
		if (tls_wait_step(NULL) && tls_wait_tag == 0)
			tls_wait_tag = g_timeout_add(FE_WEB_TLS_WAIT_STEP, tls_wait_step,
			                             &tls_wait_tag);
	} else {
		client->recv_tag = i_input_add(handle, I_INPUT_READ,
		                               (GInputFunction) client_input, client);
	}
	client->handshake_tag = g_timeout_add_seconds(FE_WEB_HANDSHAKE_TIMEOUT,
	                                              handshake_timeout, client);

	g_free(addr);
}

/* fe_web_socket: "~/" is the home directory, a relative path is relative
 * to the irssi directory */
static char *socket_path_expand(const char *value)
{
	char *path, *full;

	path = convert_home(value);
	if (!g_path_is_absolute(path)) {
		full = g_build_filename(get_irssi_dir(), path, NULL);
		g_free(path);
		path = full;
	}
	return path;
}

/* No one else may be able to swap any part of the socket path: every
 * component is owned by the user or root, a directory writable by others
 * only if sticky (like /tmp), and a symbolic link only one owned by the
 * user or root (e.g. /home -> /usr/home on FreeBSD; another user's link in
 * /tmp could later be pointed elsewhere). Returns NULL when trusted, else
 * the offending component (to be freed). */
static char *socket_path_untrusted(const char *dir)
{
	char **parts, *prefix, *existing = NULL;
	gboolean link_seen = FALSE;
	int i;
	uid_t me = getuid();

	if (!g_path_is_absolute(dir))
		return g_strdup(dir);
	parts = g_strsplit(dir, "/", -1);
	prefix = g_strdup("/");
	for (i = 0; parts[i] != NULL; i++) {
		struct stat st;
		char *next;

		if (*parts[i] == '\0')
			continue;
		next = g_build_filename(prefix, parts[i], NULL);
		g_free(prefix);
		prefix = next;
		if (lstat(prefix, &st) < 0) {
			if (errno == ENOENT)
				break;	/* the rest is created 0700 by us */
			g_free(existing);
			g_strfreev(parts);
			return prefix;
		}
		g_free(existing);
		existing = g_strdup(prefix);
		if (st.st_uid != me && st.st_uid != 0)
			goto bad;
		if (S_ISLNK(st.st_mode)) {
			link_seen = TRUE;
			continue;
		}
		if (!S_ISDIR(st.st_mode))
			goto bad;
		if ((st.st_mode & (S_IWGRP | S_IWOTH)) != 0 && (st.st_mode & S_ISVTX) == 0)
			goto bad;
		continue;
bad:
		g_strfreev(parts);
		g_free(existing);
		return prefix;
	}
	g_strfreev(parts);
	g_free(prefix);
	if (link_seen) {
		/* a link of ours may still lead through a directory someone else
		 * can change - check where the existing part really is */
		char *real = realpath(existing, NULL), *bad;

		if (real == NULL)
			return existing;
		bad = strcmp(real, existing) == 0 ? NULL : socket_path_untrusted(real);
		free(real);
		g_free(existing);
		return bad;
	}
	g_free(existing);
	return NULL;
}

/* The socket's directory must be the user's own and writable only by the
 * user, and no one else may be able to swap any directory above it -
 * otherwise someone else could replace the socket with their own and
 * receive the web client's password. The directory itself must be a real
 * directory, not a symbolic link (lstat). A missing directory is made 0700. */
static gboolean socket_dir_check(const char *path)
{
	struct stat st;
	char *dir, *parent, *bad;
	gboolean ok = FALSE;

	dir = g_path_get_dirname(path);
	parent = g_path_get_dirname(dir);
	/* the directory itself is checked below, with a message for each case */
	bad = socket_path_untrusted(parent);
	g_free(parent);
	if (bad != NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: %s in the fe_web_socket path can be changed by "
		          "another user (owner, mode or a link that is not yours) - put the socket "
		          "in a directory of your own, e.g. ~/.erssi/fe-web.sock",
		          bad);
		g_free(bad);
		g_free(dir);
		return FALSE;
	}
	if (lstat(dir, &st) < 0) {
		/* errno is cleared after the mkdir: g_mkdir_with_parents() can
		 * succeed and still leave the ENOENT of its check for a missing
		 * parent, which would then be shown as the reason a directory
		 * that is not ours was refused */
		if (errno != ENOENT || g_mkdir_with_parents(dir, 0700) < 0 ||
		    (errno = 0, lstat(dir, &st) < 0) || !S_ISDIR(st.st_mode) ||
		    st.st_uid != getuid() || chmod(dir, 0700) < 0 || lstat(dir, &st) < 0) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: Not starting: directory %s of fe_web_socket: %s", dir,
			          errno ? g_strerror(errno) : "not created as a directory of yours");
			g_free(dir);
			return FALSE;
		}
		/* someone else may have made a missing directory above it
		 * between the check and mkdir - check the path again */
		parent = g_path_get_dirname(dir);
		bad = socket_path_untrusted(parent);
		g_free(parent);
		if (bad != NULL) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: Not starting: %s in the fe_web_socket path can be changed by "
			          "another user (it appeared while erssi created the directory)",
			          bad);
			g_free(bad);
			g_free(dir);
			return FALSE;
		}
	}

	if (S_ISLNK(st.st_mode)) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: directory %s of fe_web_socket is a symbolic link - "
		          "use the real directory",
		          dir);
	} else if (!S_ISDIR(st.st_mode)) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: %s is not a directory", dir);
	} else if (st.st_uid != getuid()) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: directory %s of fe_web_socket is not owned by you",
		          dir);
	} else if ((st.st_mode & (S_IWGRP | S_IWOTH)) != 0) {
		/* printtext() knows no %o */
		char *mode = g_strdup_printf("%04o", (unsigned int) (st.st_mode & 07777));

		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: directory %s of fe_web_socket is writable by "
		          "others (mode %s) - use a directory only you can write to, "
		          "e.g. chmod 700 %s",
		          dir, mode, dir);
		g_free(mode);
	} else {
		ok = TRUE;
	}
	g_free(dir);
	return ok;
}

static void socket_addr_set(struct sockaddr_un *sa, const char *path)
{
	memset(sa, 0, sizeof(*sa));
	sa->sun_family = AF_UNIX;
	strncpy(sa->sun_path, path, sizeof(sa->sun_path) - 1);
}

/* Lock "<path>.lock" (made 0600 when missing), so that only one erssi
 * uses the socket path. flock(), on Linux and the BSDs: the kernel drops
 * the lock when the process dies, so a lock file left by a killed erssi
 * holds no start, and the lock belongs to the open file - an fcntl() lock
 * is dropped by any close() of that file in the process, and one process
 * never conflicts with itself. The lock file is never removed: an erssi
 * that opened it just before could then lock a file no one else sees.
 * A symbolic link is refused, not followed (O_NOFOLLOW), and the file must
 * be a regular file of the user's own that no one else may open (a lock
 * held by another user would keep erssi from starting); not inherited by
 * /exec children.
 * Returns the fd; -1 when another process holds the lock; -2 when the
 * file system has no locks; -3 on any other error (errno set). */
static int socket_lock(const char *path)
{
	struct stat st;
	char *lock_path;
	int fd, err;

	lock_path = g_strconcat(path, ".lock", NULL);
	/* O_RDWR: Linux emulates flock() on NFS with fcntl() locks, and an
	 * exclusive one of those needs the file open for writing.
	 * O_NONBLOCK: a FIFO put there must not hang erssi in open();
	 * O_NOCTTY: nor may a terminal there become erssi's */
	fd = open(lock_path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_NOCTTY,
	          0600);
	err = errno;
	g_free(lock_path);
	if (fd < 0) {
		errno = err;
		return -3;
	}
	if (fstat(fd, &st) < 0)
		err = errno;
	else if (!S_ISREG(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 077) != 0)
		err = EPERM;
	else
		err = 0;
	if (err != 0) {
		close(fd);
		errno = err;
		return -3;
	}
	if (flock(fd, LOCK_EX | LOCK_NB) < 0) {
		err = errno;
		close(fd);
		if (err == EWOULDBLOCK || err == EAGAIN)
			return -1;
		if (err == EOPNOTSUPP || err == ENOLCK || err == EINVAL)
			return -2;
		errno = err;
		return -3;
	}
	return fd;
}

/* Why socket_lock() failed with 'err', for the message */
static void socket_lock_failed(const char *path, int err)
{
	struct stat st;
	char *lock_path, *why;

	lock_path = g_strconcat(path, ".lock", NULL);
	if (lstat(lock_path, &st) < 0)
		why = g_strdup(g_strerror(err));
	else if (S_ISLNK(st.st_mode))
		why = g_strdup("it is a symbolic link - remove it");
	else if (!S_ISREG(st.st_mode) || st.st_uid != getuid())
		why = g_strdup("it is not a regular file of yours - remove it");
	else if ((st.st_mode & 077) != 0)
		/* printtext() knows no %o */
		why = g_strdup_printf("others may open it (mode %04o) - chmod 600 %s",
		                      (unsigned int) (st.st_mode & 07777), lock_path);
	else
		why = g_strdup(g_strerror(err));
	printtext(NULL, NULL, MSGLEVEL_CLIENTERROR, "fe-web: Not starting: cannot lock %s: %s",
	          lock_path, why);
	g_free(why);
	g_free(lock_path);
}

/* A socket file left by an erssi that did not stop cleanly is removed - but
 * only a socket of the user's own that nothing listens on any more. With
 * 'locked' this erssi holds the lock of the path (socket_lock()), so no
 * other erssi uses it. */
static gboolean socket_stale_remove(const char *path, gboolean locked)
{
	struct sockaddr_un sa;
	struct stat st;
	int fd, ret, err;

	if (lstat(path, &st) < 0) {
		if (errno == ENOENT)
			return TRUE;
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Cannot use %s: %s", path, g_strerror(errno));
		return FALSE;
	}
	if (!S_ISSOCK(st.st_mode) || st.st_uid != getuid()) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: %s exists and is not a socket of yours - "
		          "remove it or choose another fe_web_socket",
		          path);
		return FALSE;
	}

	/* non-blocking: a listener with a full queue must not hang erssi */
	fd = socket(AF_UNIX, SOCK_STREAM, 0);
	if (fd < 0) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Cannot create a socket: %s", g_strerror(errno));
		return FALSE;
	}
	fcntl(fd, F_SETFL, O_NONBLOCK);
	socket_addr_set(&sa, path);
	ret = connect(fd, (struct sockaddr *) &sa, sizeof(sa));
	err = errno;
	close(fd);

	if (ret == 0 || err == EAGAIN || err == EINPROGRESS) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: another program is listening on unix:%s", path);
		return FALSE;
	}
	if (err != ECONNREFUSED) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: cannot check the old socket %s: %s", path,
		          g_strerror(err));
		return FALSE;
	}
	/* outside Linux this may be an erssi whose queue is full: only the
	 * lock tells it is not */
	if (!locked && !econnrefused_means_no_listener) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: cannot tell whether unix:%s is still in use - "
		          "remove it if no erssi uses it",
		          path);
		return FALSE;
	}
	if (unlink(path) < 0 && errno != ENOENT) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Cannot remove the old socket %s: %s", path, g_strerror(errno));
		return FALSE;
	}
	return TRUE;
}

/* Bind and listen. The socket file is made 0600 from the start (umask), so
 * there is no moment in which another user could connect. */
static GIOChannel *socket_listen(const char *path)
{
	struct sockaddr_un sa;
	struct stat st;
	mode_t old_umask;
	int fd, ret, err;

	if (strlen(path) >= sizeof(sa.sun_path)) {
		errno = ENAMETOOLONG;
		return NULL;
	}

	fd = socket(AF_UNIX, SOCK_STREAM, 0);
	if (fd < 0)
		return NULL;
	fcntl(fd, F_SETFL, O_NONBLOCK);
	fcntl(fd, F_SETFD, FD_CLOEXEC);

	socket_addr_set(&sa, path);
	old_umask = umask(077);
	ret = bind(fd, (struct sockaddr *) &sa, sizeof(sa));
	err = errno;
	umask(old_umask);
	if (ret < 0) {
		close(fd);
		errno = err;
		return NULL;
	}

	if (chmod(path, 0600) < 0 || lstat(path, &st) < 0 ||
	    listen(fd, FE_WEB_MAX_CLIENTS) < 0) {
		err = errno;
		unlink(path);
		close(fd);
		errno = err;
		return NULL;
	}
	listen_dev = st.st_dev;
	listen_ino = st.st_ino;
	return i_io_channel_new(fd);
}

/* Remove the socket file - if it still is the one this server made */
static void socket_remove(void)
{
	struct stat st;

	if (listen_path == NULL)
		return;
	if (lstat(listen_path, &st) == 0 && S_ISSOCK(st.st_mode) && st.st_dev == listen_dev &&
	    st.st_ino == listen_ino)
		unlink(listen_path);
	g_free(listen_path);
	listen_path = NULL;
}

static void server_listen_unix(const char *value)
{
	char *path;
	int lock_fd;

	path = socket_path_expand(value);
	{
		struct sockaddr_un sa;

		if (strlen(path) >= sizeof(sa.sun_path)) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "fe-web: Not starting: fe_web_socket path %s is too long "
			          "(at most %d bytes)",
			          path, (int) sizeof(sa.sun_path) - 1);
			g_free(path);
			return;
		}
	}
	if (!socket_dir_check(path)) {
		g_free(path);
		return;
	}
	/* the lock first: only its holder may decide that the socket there
	 * is stale and remove it */
	lock_fd = socket_lock(path);
	if (lock_fd == -1) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Not starting: another erssi is using unix:%s", path);
		g_free(path);
		return;
	}
	if (lock_fd == -3) {
		socket_lock_failed(path, errno);
		g_free(path);
		return;
	}
	if (!socket_stale_remove(path, lock_fd >= 0)) {
		if (lock_fd >= 0)
			close(lock_fd);
		g_free(path);
		return;
	}

	listen_channel = socket_listen(path);
	if (listen_channel == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Failed to listen on unix:%s: %s", path, g_strerror(errno));
		if (lock_fd >= 0)
			close(lock_fd);
		g_free(path);
		return;
	}
	listen_path = path;
	listen_lock_fd = lock_fd >= 0 ? lock_fd : -1;

	listen_tag = i_input_add(listen_channel, I_INPUT_READ,
	                         (GInputFunction) sig_listen, NULL);

	/* the AES-256-GCM layer is not named as protection: its key comes
	   from fe_web_password, which the client sends inside the same TLS
	   connection (/HELP FE_WEB) */
	printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
	          "fe-web: WebSocket server listening on unix:%s (TLS)", path);
	printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
	          "fe-web: Security: TLS, socket 0600, only your own processes");
}

/* Start the server; TRUE when it listens (also when it already did) */
gboolean fe_web_server_init(void)
{
	IPADDR *bind_ip;
	const char *bind_addr;
	const char *password;
	const char *socket_path;
	int port;

	/* Check if already running */
	if (listen_channel != NULL) {
		return TRUE;
	}

	/* SECURITY: Verify password is set */
	password = settings_get_str("fe_web_password");
	if (password == NULL || *password == '\0') {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: FATAL: Cannot start server without password!");
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Please set password: /SET fe_web_password <strong-password>");
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Use a long random secret, e.g. the output of: openssl rand -base64 32");
		return FALSE;
	}

	/* SECURITY: TLS context (key and certificate made at the first start;
	 * the Unix socket uses TLS too) */
	if (!fe_web_ssl_prepare()) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: not started: the TLS key and certificate could not be loaded or "
		          "made (see above)");
		return FALSE;
	}

	/* SECURITY: Verify encryption is initialized */
	if (!fe_web_crypto_is_enabled()) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: FATAL: Encryption not initialized!");
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Encryption key derivation failed. Check password setting.");
		return FALSE;
	}

	/* A Unix socket instead of TCP */
	socket_path = settings_get_str("fe_web_socket");
	if (socket_path != NULL && *socket_path != '\0') {
		server_listen_unix(socket_path);
		return listen_channel != NULL;
	}

	/* Get settings */
	port = settings_get_int("fe_web_port");
	bind_addr = settings_get_str("fe_web_bind");

	/* Parse bind address */
	bind_ip = g_new0(IPADDR, 1);
	if (net_host2ip(bind_addr, bind_ip) != 0) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Invalid bind address: %s", bind_addr);
		g_free(bind_ip);
		return FALSE;
	}

	/* Create listening socket */
	listen_channel = net_listen(bind_ip, &port);
	if (listen_channel != NULL)
		fcntl(g_io_channel_unix_get_fd(listen_channel), F_SETFD, FD_CLOEXEC);
	g_free(bind_ip);

	if (listen_channel == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "fe-web: Failed to bind to %s:%d: %s",
		          bind_addr, port, strerror(errno));
		return FALSE;
	}

	listen_port = port;

	/* Add input handler */
	listen_tag = i_input_add(listen_channel, I_INPUT_READ,
	                         (GInputFunction) sig_listen, NULL);

	printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
	          "fe-web: WebSocket server listening on wss://%s:%d (TLS)",
	          bind_addr, port);
	printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
	          "fe-web: Security: TLS with the certificate in ~/.erssi/fe-web-cert.pem: "
	          "a web client that pins it cannot be fooled by another listener");
#ifndef __linux__
	/* fe_web_tcp_peer_uid() cannot tell local users apart here: every
	   one of them, the owner too, is the peer "ip:loopback" */
	printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
	          "fe-web: on this system every local user connecting to the port is one "
	          "peer, you too: their wrong passwords slow down your logins, and their "
	          "pending connections can close yours. On a shared box use /SET "
	          "fe_web_socket (a Unix socket only you can reach)");
#endif
	return TRUE;
}

/* Deinitialize server */
void fe_web_server_deinit(void)
{
	GSList *tmp;
	GSList *next;
	gboolean was_listening = listen_channel != NULL;

	/* Close all clients */
	for (tmp = web_clients; tmp != NULL; tmp = next) {
		WEB_CLIENT_REC *client = tmp->data;
		next = tmp->next;
		fe_web_close_client(client);
	}
	g_queue_clear(&tls_waiting);
	if (tls_wait_tag != 0) {
		g_source_remove(tls_wait_tag);
		tls_wait_tag = 0;
	}

	if (relisten_tag != 0) {
		g_source_remove(relisten_tag);
		relisten_tag = 0;
	}

	/* Close listening socket */
	if (listen_tag != -1) {
		g_source_remove(listen_tag);
		listen_tag = -1;
	}

	if (listen_channel != NULL) {
		net_disconnect(listen_channel);
		listen_channel = NULL;
	}
	socket_remove();
	/* releases the lock; the lock file stays (socket_lock()) */
	if (listen_lock_fd >= 0) {
		close(listen_lock_fd);
		listen_lock_fd = -1;
	}

	listen_port = -1;

	fe_web_pacing_free(login_pacing);
	login_pacing = NULL;
	fe_web_accept_limit_free(accept_limit);
	accept_limit = NULL;
	g_free(own_peer_key);
	own_peer_key = NULL;

	/* not for a server that could not start */
	if (was_listening)
		printtext(NULL, NULL, MSGLEVEL_CLIENTNOTICE,
		          "fe-web: WebSocket server stopped");
}
