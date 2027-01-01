/*
 fe-urls.c : lightweight per-window URL collector (/URLS) for erssi

    Copyright (C) 2026 the Shellter team

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.
*/

#include "module.h"
#include <irssi/src/core/signals.h>
#include <irssi/src/core/commands.h>
#include <irssi/src/core/levels.h>
#include <irssi/src/core/settings.h>
#include <irssi/src/core/servers.h>
#include <irssi/src/fe-common/core/fe-windows.h>
#include <irssi/src/fe-common/core/window-items.h>
#include <irssi/src/fe-common/core/printtext.h>
#include <irssi/src/fe-common/irc/fe-urls.h>

#include <stdlib.h>
#include <string.h>

typedef struct {
	char *nick;
	char *url;
	time_t when;
} URL_ENTRY_REC;

/* Key: "server_tag\0target_lower" -> GQueue of URL_ENTRY_REC* */
static GHashTable *url_buckets = NULL;

static void url_entry_free(URL_ENTRY_REC *e)
{
	if (e == NULL)
		return;
	g_free(e->nick);
	g_free(e->url);
	g_free(e);
}

static void url_queue_free(gpointer p)
{
	GQueue *q = p;
	if (q == NULL)
		return;
	while (!g_queue_is_empty(q))
		url_entry_free(g_queue_pop_head(q));
	g_queue_free(q);
}

static char *bucket_key(const char *server_tag, const char *target)
{
	char *low = g_ascii_strdown(target != NULL ? target : "", -1);
	char *key = g_strdup_printf("%s\t%s", server_tag != NULL ? server_tag : "", low);
	g_free(low);
	return key;
}

static void trim_trailing_punct(char *url)
{
	size_t n = strlen(url);
	while (n > 0) {
		char c = url[n - 1];
		if (c == '.' || c == ',' || c == ';' || c == ':' || c == '!' || c == '?' ||
		    c == '>' || c == ')' || c == ']' || c == '"' || c == '\'') {
			url[--n] = '\0';
		} else {
			break;
		}
	}
}

static void collect_urls_from_text(SERVER_REC *server, const char *target, const char *nick,
                                   const char *text)
{
	int max_entries;
	const char *p;
	char *key;
	GQueue *q;

	if (url_buckets == NULL || server == NULL || target == NULL || text == NULL)
		return;
	max_entries = settings_get_int("urls_max");
	if (max_entries <= 0)
		return;

	p = text;
	key = NULL;
	q = NULL;

	while (*p != '\0') {
		const char *hit = strstr(p, "https://");
		const char *hit_http = strstr(p, "http://");
		const char *end;
		char *url;
		URL_ENTRY_REC *last, *e;

		if (hit == NULL || (hit_http != NULL && hit_http < hit))
			hit = hit_http;
		if (hit == NULL)
			break;

		end = hit;
		while (*end != '\0' && (unsigned char) *end > 0x20 &&
		       (unsigned char) *end != 0x7f && *end != '<' && *end != '>')
			end++;

		url = g_strndup(hit, (gsize) (end - hit));
		trim_trailing_punct(url);

		if (strlen(url) > 10 && strlen(url) <= 2048) {
			if (q == NULL) {
				key = bucket_key(server->tag, target);
				q = g_hash_table_lookup(url_buckets, key);
				if (q == NULL) {
					/* Bound total buckets on long-running sessions / PM spam */
					if (g_hash_table_size(url_buckets) >= 256)
						g_hash_table_remove_all(url_buckets);
					q = g_queue_new();
					g_hash_table_insert(url_buckets, key, q);
					key = NULL;
				}
			}

			last = g_queue_peek_tail(q);
			if (last == NULL || g_strcmp0(last->url, url) != 0) {
				while ((int) g_queue_get_length(q) >= max_entries)
					url_entry_free(g_queue_pop_head(q));
				e = g_new0(URL_ENTRY_REC, 1);
				e->nick = g_strdup(nick != NULL ? nick : "?");
				e->url = url;
				e->when = time(NULL);
				g_queue_push_tail(q, e);
				url = NULL;
			}
		}

		g_free(url);
		p = end;
	}

	g_free(key);
}

static void sig_message_public(SERVER_REC *server, const char *msg, const char *nick,
                               const char *address, const char *target)
{
	(void) address;
	collect_urls_from_text(server, target, nick, msg);
}

static void sig_message_private(SERVER_REC *server, const char *msg, const char *nick,
                                const char *address, const char *target)
{
	(void) address;
	(void) target;
	collect_urls_from_text(server, nick, nick, msg);
}

static void sig_message_irc_action(SERVER_REC *server, const char *msg, const char *nick,
                                   const char *address, const char *target)
{
	const char *bucket;

	(void) address;
	if (server == NULL || target == NULL)
		return;
	bucket = (server->nick != NULL && g_ascii_strcasecmp(target, server->nick) == 0) ? nick
	                                                                                 : target;
	collect_urls_from_text(server, bucket, nick, msg);
}

/* SYNTAX: URLS [<count> | CLEAR] */
static void cmd_urls(const char *data, SERVER_REC *server, WI_ITEM_REC *item)
{
	const char *target;
	char *key, *line;
	GQueue *q;
	int count = 20;
	guint total, skip, idx = 0;
	GList *l;

	if (server == NULL || item == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "urls: no active channel or query");
		return;
	}

	target = window_item_get_target(item);
	if (target == NULL || *target == '\0') {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "urls: no active channel or query");
		return;
	}
	key = bucket_key(server->tag, target);

	if (data != NULL && g_ascii_strcasecmp(data, "clear") == 0) {
		g_hash_table_remove(url_buckets, key);
		g_free(key);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "urls: cleared list for %s", target);
		return;
	}

	if (data != NULL && *data != '\0') {
		int v = atoi(data);
		if (v > 0)
			count = v;
	}

	q = g_hash_table_lookup(url_buckets, key);
	g_free(key);

	if (q == NULL || g_queue_is_empty(q)) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "urls: no links captured in %s", target);
		return;
	}

	total = g_queue_get_length(q);
	skip = (guint) count < total ? total - (guint) count : 0;

	for (l = q->head; l != NULL; l = l->next) {
		URL_ENTRY_REC *e = l->data;
		idx++;
		if (idx <= skip)
			continue;
		line = g_strdup_printf("#%u <%s> %s", idx, e->nick, e->url);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP | MSGLEVEL_NO_ACT, "%s", line);
		g_free(line);
	}
}

void fe_urls_init(void)
{
	settings_add_int("lookandfeel", "urls_max", 50);
	url_buckets = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, url_queue_free);

	signal_add("message public", (SIGNAL_FUNC) sig_message_public);
	signal_add("message private", (SIGNAL_FUNC) sig_message_private);
	signal_add("message irc action", (SIGNAL_FUNC) sig_message_irc_action);
	command_bind("urls", NULL, (SIGNAL_FUNC) cmd_urls);
}

void fe_urls_deinit(void)
{
	command_unbind("urls", (SIGNAL_FUNC) cmd_urls);
	signal_remove("message public", (SIGNAL_FUNC) sig_message_public);
	signal_remove("message private", (SIGNAL_FUNC) sig_message_private);
	signal_remove("message irc action", (SIGNAL_FUNC) sig_message_irc_action);

	if (url_buckets != NULL) {
		g_hash_table_destroy(url_buckets);
		url_buckets = NULL;
	}
}
