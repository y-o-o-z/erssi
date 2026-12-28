/*
 fe-web-websocket.c : WebSocket protocol implementation (RFC 6455)

    Copyright (C) 2025

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.
*/

#include "module.h"
#include "fe-web.h"

#include <string.h>
#include <glib.h>
#ifdef HAVE_ZLIB
#include <zlib.h>
#endif

/* WebSocket magic GUID for handshake */
#define WS_GUID "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


/* Compute WebSocket accept key from client key */
char *fe_web_websocket_compute_accept(const char *client_key)
{
	GChecksum *checksum;
	guint8 digest[20];
	gsize digest_len;
	char *accept_key;
	char *concat;

	if (client_key == NULL) {
		return NULL;
	}

	/* Concatenate client key with magic GUID */
	concat = g_strconcat(client_key, WS_GUID, NULL);

	/* Compute SHA-1 */
	digest_len = 20;
	checksum = g_checksum_new(G_CHECKSUM_SHA1);
	g_checksum_update(checksum, (const guchar *)concat, strlen(concat));
	g_checksum_get_digest(checksum, digest, &digest_len);
	g_checksum_free(checksum);

	/* Base64 encode */
	accept_key = g_base64_encode(digest, digest_len);

	g_free(concat);
	return accept_key;
}

/* Parse a WebSocket frame header */
int fe_web_websocket_parse_header(const guchar *data, gsize data_len, int *fin, int *opcode,
                                  int *masked, guint64 *payload_len, guchar mask_key[4],
                                  gsize *header_len)
{
	guint64 len;
	const guchar *p;

	if (data == NULL) {
		return -1;
	}
	/* A header cut between two reads is not an error: wait for the rest */
	if (data_len < 2) {
		return 0;
	}

	p = data;

	/* First byte: FIN, RSV, opcode */
	*fin = (*p & 0x80) ? 1 : 0;
	*opcode = *p & 0x0F;
	p++;

	/* Second byte: MASK, payload length */
	*masked = (*p & 0x80) ? 1 : 0;
	len = *p & 0x7F;
	p++;

	/* RFC 6455 5.5: control frames (close, ping, pong) carry at most 125
	 * bytes and are never fragmented */
	if ((*opcode & 0x08) != 0 && (len > 125 || !*fin)) {
		return -1;
	}

	/* Extended payload length */
	if (len == 126) {
		if (data_len < 4) {
			return 0;
		}
		len = (p[0] << 8) | p[1];
		p += 2;
	} else if (len == 127) {
		if (data_len < 10) {
			return 0;
		}
		len = ((guint64)p[0] << 56) | ((guint64)p[1] << 48) |
		      ((guint64)p[2] << 40) | ((guint64)p[3] << 32) |
		      ((guint64)p[4] << 24) | ((guint64)p[5] << 16) |
		      ((guint64)p[6] << 8) | (guint64)p[7];
		p += 8;
	}

	*payload_len = len;

	/* Masking key */
	if (*masked) {
		if (p + 4 > data + data_len) {
			return 0;
		}
		memcpy(mask_key, p, 4);
		p += 4;
	}

	*header_len = p - data;
	return 1;
}

/* Parse WebSocket frame header */
int fe_web_websocket_parse_frame(const guchar *data, gsize data_len,
                                  int *fin, int *opcode, int *masked,
                                  guint64 *payload_len, guchar mask_key[4],
                                  const guchar **payload)
{
	gsize header_len;
	int ret;

	ret = fe_web_websocket_parse_header(data, data_len, fin, opcode, masked, payload_len,
	                                    mask_key, &header_len);
	if (ret != 1) {
		return ret;
	}

	/* Larger than any message a web client sends: refuse instead of
	 * buffering it (and keep the length check below from overflowing) */
	if (*payload_len > FE_WEB_MAX_FRAME) {
		return -1;
	}

	/* Check if we have complete frame */
	if (*payload_len > data_len - header_len) {
		return 0; /* Incomplete frame */
	}

	*payload = data + header_len;
	return 1; /* Complete frame */
}

/* Unmask WebSocket payload */
void fe_web_websocket_unmask(guchar *payload, guint64 payload_len,
                              const guchar mask_key[4])
{
	guint64 i;

	for (i = 0; i < payload_len; i++) {
		payload[i] ^= mask_key[i % 4];
	}
}

/* Create WebSocket frame (server->client, unmasked) */
guchar *fe_web_websocket_create_frame_ex(int opcode, int rsv1, const guchar *payload,
                                         guint64 payload_len, gsize *frame_len)
{
	guchar *frame;
	gsize header_len;
	guchar *p;

	/* Calculate header length */
	header_len = 2;
	if (payload_len > 65535) {
		header_len += 8;
	} else if (payload_len > 125) {
		header_len += 2;
	}

	/* Allocate frame */
	*frame_len = header_len + payload_len;
	frame = g_malloc(*frame_len);
	p = frame;

	/* First byte: FIN=1, optional RSV1 (permessage-deflate), opcode */
	*p = 0x80 | (rsv1 ? 0x40 : 0) | (opcode & 0x0F);
	p++;

	/* Second byte: MASK=0, payload length */
	if (payload_len > 65535) {
		*p = 127;
		p++;
		*p++ = (payload_len >> 56) & 0xFF;
		*p++ = (payload_len >> 48) & 0xFF;
		*p++ = (payload_len >> 40) & 0xFF;
		*p++ = (payload_len >> 32) & 0xFF;
		*p++ = (payload_len >> 24) & 0xFF;
		*p++ = (payload_len >> 16) & 0xFF;
		*p++ = (payload_len >> 8) & 0xFF;
		*p++ = payload_len & 0xFF;
	} else if (payload_len > 125) {
		*p = 126;
		p++;
		*p++ = (payload_len >> 8) & 0xFF;
		*p++ = payload_len & 0xFF;
	} else {
		*p = payload_len & 0x7F;
		p++;
	}

	/* Copy payload */
	if (payload_len > 0 && payload != NULL) {
		memcpy(p, payload, payload_len);
	}

	return frame;
}

guchar *fe_web_websocket_create_frame(int opcode, const guchar *payload,
                                       guint64 payload_len, gsize *frame_len)
{
	return fe_web_websocket_create_frame_ex(opcode, 0, payload, payload_len, frame_len);
}

#ifdef HAVE_ZLIB
/* RFC 7692 7.2.1: raw DEFLATE with Z_SYNC_FLUSH, trailing 00 00 ff ff stripped */
gboolean fe_web_websocket_deflate(const guchar *in, gsize in_len, guchar **out, gsize *out_len)
{
	z_stream zs;
	uLong bound;
	guchar *buf;
	int ret;
	gsize produced;

	if (out == NULL || out_len == NULL || (in_len > 0 && in == NULL))
		return FALSE;

	memset(&zs, 0, sizeof(zs));
	if (deflateInit2(&zs, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) !=
	    Z_OK)
		return FALSE;

	bound = deflateBound(&zs, (uLong) in_len) + 16;
	buf = g_malloc(bound);

	zs.next_in = (Bytef *) in;
	zs.avail_in = (uInt) in_len;
	zs.next_out = buf;
	zs.avail_out = (uInt) bound;

	ret = deflate(&zs, Z_SYNC_FLUSH);
	produced = zs.total_out;
	deflateEnd(&zs);

	if (ret != Z_OK || zs.avail_in != 0 || produced < 4 || buf[produced - 4] != 0x00 ||
	    buf[produced - 3] != 0x00 || buf[produced - 2] != 0xff || buf[produced - 1] != 0xff) {
		g_free(buf);
		return FALSE;
	}

	*out = buf;
	*out_len = produced - 4;
	return TRUE;
}

/* RFC 7692 7.2.2: append 00 00 ff ff and raw INFLATE, bounded by max_out */
int fe_web_websocket_inflate(const guchar *in, gsize in_len, gsize max_out, guchar **out,
                             gsize *out_len)
{
	static const guchar tail[4] = { 0x00, 0x00, 0xff, 0xff };
	z_stream zs;
	guchar *buf;
	gsize cap, total;
	int ret, pass;

	if (out == NULL || out_len == NULL || (in_len > 0 && in == NULL))
		return -1;

	memset(&zs, 0, sizeof(zs));
	if (inflateInit2(&zs, -15) != Z_OK)
		return -1;

	cap = in_len * 2;
	if (cap < 256)
		cap = 256;
	if (cap > max_out)
		cap = max_out;
	buf = g_malloc(cap + 1);
	total = 0;

	for (pass = 0; pass < 2; pass++) {
		if (pass == 0) {
			zs.next_in = (Bytef *) in;
			zs.avail_in = (uInt) in_len;
		} else {
			zs.next_in = (Bytef *) tail;
			zs.avail_in = sizeof(tail);
		}

		while (zs.avail_in > 0) {
			if (total == cap) {
				if (cap >= max_out) {
					/* Probe one more byte to see if stream actually produces
					 * more output than max_out */
					guchar probe[1];
					zs.next_out = probe;
					zs.avail_out = 1;
					ret = inflate(&zs, Z_SYNC_FLUSH);
					if (ret == Z_OK && zs.avail_out == 0) {
						inflateEnd(&zs);
						g_free(buf);
						return -2;
					}
					if (ret == Z_STREAM_END || ret == Z_BUF_ERROR ||
					    (ret == Z_OK && zs.avail_in == 0))
						break;
					inflateEnd(&zs);
					g_free(buf);
					return -1;
				}
				cap = cap > max_out / 2 ? max_out : cap * 2;
				buf = g_realloc(buf, cap + 1);
			}

			zs.next_out = buf + total;
			zs.avail_out = (uInt) (cap - total);
			ret = inflate(&zs, Z_SYNC_FLUSH);
			total = cap - zs.avail_out;

			if (ret == Z_STREAM_END)
				break;
			if (ret == Z_BUF_ERROR && zs.avail_in == 0)
				break;
			if (ret != Z_OK) {
				inflateEnd(&zs);
				g_free(buf);
				return -1;
			}
		}
	}

	inflateEnd(&zs);
	buf[total] = '\0';
	*out = buf;
	*out_len = total;
	return 1;
}
#endif
