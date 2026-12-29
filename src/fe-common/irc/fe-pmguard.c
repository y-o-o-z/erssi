/*
 fe-pmguard.c : native private message quarantine for erssi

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
#include <irssi/src/core/channels.h>
#include <irssi/src/core/nicklist.h>
#include <irssi/src/core/queries.h>
#include <irssi/src/fe-common/core/fe-windows.h>
#include <irssi/src/fe-common/core/printtext.h>
#include <irssi/src/fe-common/irc/fe-pmguard.h>

#define PMGUARD_MAX_QUEUED 64
#define PMGUARD_CTCP_WINDOW_SEC 30
#define PMGUARD_CTCP_MAX_BURST 3

enum {
	PMGUARD_CTCP_OFF = 0,
	PMGUARD_CTCP_LIMIT = 1,
	PMGUARD_CTCP_STRICT = 2,
	PMGUARD_CTCP_BLOCK = 3,
};

typedef struct {
	gint64 window_start;
	int count;
} CTCP_RATE_REC;

typedef struct {
	char *server_tag;
	char *nick;
	char *address;
	char *msg;
	time_t when;
} PMGUARD_ENTRY_REC;

static GHashTable *allow_nicks = NULL; /* lowercase nick -> GINT_TO_POINTER(1) */
static GHashTable *ctcp_rates = NULL;  /* lowercase nick -> CTCP_RATE_REC * */
static GQueue *quarantine = NULL;      /* PMGUARD_ENTRY_REC * */

static void entry_free(PMGUARD_ENTRY_REC *e)
{
	if (e == NULL)
		return;
	g_free(e->server_tag);
	g_free(e->nick);
	g_free(e->address);
	g_free(e->msg);
	g_free(e);
}

static char *nick_key(const char *nick)
{
	return g_ascii_strdown(nick != NULL ? nick : "", -1);
}

static gboolean is_allowed_nick(const char *nick)
{
	char *key;
	gboolean ok;

	if (allow_nicks == NULL || nick == NULL || *nick == '\0')
		return FALSE;
	key = nick_key(nick);
	ok = g_hash_table_contains(allow_nicks, key);
	g_free(key);
	return ok;
}

static gboolean shares_channel(SERVER_REC *server, const char *nick)
{
	GSList *tmp;

	if (server == NULL || nick == NULL)
		return FALSE;
	for (tmp = server->channels; tmp != NULL; tmp = tmp->next) {
		CHANNEL_REC *chan = tmp->data;
		if (nicklist_find(chan, nick) != NULL)
			return TRUE;
	}
	return FALSE;
}

static WINDOW_REC *pmguard_window_get(void)
{
	const char *name = settings_get_str("pmguard_window");
	WINDOW_REC *win;

	if (name == NULL || *name == '\0')
		return NULL;
	win = window_find_name(name);
	if (win == NULL) {
		win = window_create(NULL, TRUE);
		if (win != NULL)
			window_set_name(win, name);
	}
	return win;
}

static void record_quarantine(SERVER_REC *server, const char *nick, const char *address,
                              const char *msg)
{
	PMGUARD_ENTRY_REC *e;
	WINDOW_REC *win;
	char *line;

	if (quarantine == NULL)
		return;

	while (g_queue_get_length(quarantine) >= PMGUARD_MAX_QUEUED) {
		entry_free(g_queue_pop_head(quarantine));
	}

	e = g_new0(PMGUARD_ENTRY_REC, 1);
	e->server_tag = g_strdup(server != NULL && server->tag != NULL ? server->tag : "");
	e->nick = g_strdup(nick != NULL ? nick : "?");
	e->address = g_strdup(address != NULL ? address : "");
	e->msg = g_strdup(msg != NULL ? msg : "");
	e->when = time(NULL);
	g_queue_push_tail(quarantine, e);

	win = pmguard_window_get();
	line = g_strdup_printf("[%s] Blocked PM from %s (%s): %s  (/pmguard allow %s)",
	                       e->server_tag, e->nick, e->address, e->msg, e->nick);
	/* Print with MSGLEVEL_HILIGHT so the pmguard window highlights immediately */
	printtext_window(win, MSGLEVEL_CLIENTNOTICE | MSGLEVEL_HILIGHT, "%s", line);
	g_free(line);
}

static gboolean should_block_pm(SERVER_REC *server, const char *nick)
{
	if (!settings_get_bool("pmguard_enabled"))
		return FALSE;
	if (server == NULL || nick == NULL || *nick == '\0')
		return FALSE;
	if (server->nick != NULL && g_ascii_strcasecmp(nick, server->nick) == 0)
		return FALSE;
	if (query_find(server, nick) != NULL)
		return FALSE;
	if (is_allowed_nick(nick))
		return FALSE;
	if (settings_get_bool("pmguard_allow_shared_channel") && shares_channel(server, nick))
		return FALSE;
	return TRUE;
}

static void sig_message_private(SERVER_REC *server, const char *msg, const char *nick,
                                const char *address, const char *target)
{
	(void) target;
	if (!should_block_pm(server, nick))
		return;
	record_quarantine(server, nick, address, msg);
	signal_stop();
}

static void sig_message_irc_action(SERVER_REC *server, const char *msg, const char *nick,
                                   const char *address, const char *target)
{
	if (server == NULL || target == NULL || server->nick == NULL ||
	    g_ascii_strcasecmp(target, server->nick) != 0)
		return;
	if (!should_block_pm(server, nick))
		return;
	record_quarantine(server, nick, address, msg);
	signal_stop();
}

static void sig_ctcp_msg(SERVER_REC *server, const char *args, const char *nick,
                         const char *address, const char *target)
{
	int policy;
	char *key;
	gboolean block = FALSE;

	(void) target;
	policy = settings_get_choice("pmguard_ctcp");
	if (policy == PMGUARD_CTCP_OFF)
		return;
	if (server == NULL || nick == NULL || *nick == '\0' || address == NULL || *address == '\0')
		return;
	if (server->nick != NULL && g_ascii_strcasecmp(nick, server->nick) == 0)
		return;
	/* Never block /ME ACTION here (handled by sig_message_irc_action) */
	if (args != NULL && g_ascii_strncasecmp(args, "ACTION", 6) == 0 &&
	    (args[6] == '\0' || args[6] == ' '))
		return;

	if (policy == PMGUARD_CTCP_BLOCK) {
		block = !is_allowed_nick(nick);
	} else if (policy == PMGUARD_CTCP_STRICT) {
		if (query_find(server, nick) == NULL && !is_allowed_nick(nick) &&
		    !(settings_get_bool("pmguard_allow_shared_channel") &&
		      shares_channel(server, nick))) {
			block = TRUE;
		}
	} else if (policy == PMGUARD_CTCP_LIMIT && ctcp_rates != NULL) {
		gint64 now = g_get_monotonic_time();
		CTCP_RATE_REC *r;

		key = nick_key(nick);
		r = g_hash_table_lookup(ctcp_rates, key);
		if (r == NULL) {
			if (g_hash_table_size(ctcp_rates) > 256)
				g_hash_table_remove_all(ctcp_rates);
			r = g_new0(CTCP_RATE_REC, 1);
			r->window_start = now;
			r->count = 1;
			g_hash_table_insert(ctcp_rates, key, r);
		} else {
			g_free(key);
			if (now - r->window_start >
			    (gint64) PMGUARD_CTCP_WINDOW_SEC * G_USEC_PER_SEC) {
				r->window_start = now;
				r->count = 1;
			} else {
				r->count++;
				if (r->count > PMGUARD_CTCP_MAX_BURST)
					block = TRUE;
			}
		}
	}

	if (block) {
		char *summary = g_strdup_printf("[CTCP] %s", args != NULL ? args : "");
		record_quarantine(server, nick, address, summary);
		g_free(summary);
		signal_stop();
	}
}

/* SYNTAX: PMGUARD [status | list | allow <nick> | block <nick> | ctcp <off|limit|strict|block> | clear] */
static void cmd_pmguard(const char *data, SERVER_REC *server, WI_ITEM_REC *item)
{
	char **args;
	const char *sub;
	char *line;
	static const char *const ctcp_names[] = { "off", "limit", "strict", "block" };

	(void) server;
	(void) item;

	args = g_strsplit(data, " ", 2);
	sub = args[0] != NULL && *args[0] != '\0' ? args[0] : "status";

	if (g_ascii_strcasecmp(sub, "status") == 0) {
		int ctcp_pol = settings_get_choice("pmguard_ctcp");
		if (ctcp_pol < 0 || ctcp_pol > 3)
			ctcp_pol = 0;
		line = g_strdup_printf(
		    "pmguard: %s | ctcp=%s | shared-channel=%s | allowed=%u | quarantined=%u",
		    settings_get_bool("pmguard_enabled") ? "ON" : "OFF", ctcp_names[ctcp_pol],
		    settings_get_bool("pmguard_allow_shared_channel") ? "ON" : "OFF",
		    allow_nicks != NULL ? g_hash_table_size(allow_nicks) : 0,
		    quarantine != NULL ? g_queue_get_length(quarantine) : 0);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
		g_free(line);
	} else if (g_ascii_strcasecmp(sub, "ctcp") == 0 && args[1] != NULL && *args[1] != '\0') {
		char *mode = g_strstrip(g_strdup(args[1]));
		if (g_ascii_strcasecmp(mode, "off") == 0 ||
		    g_ascii_strcasecmp(mode, "limit") == 0 ||
		    g_ascii_strcasecmp(mode, "strict") == 0 ||
		    g_ascii_strcasecmp(mode, "block") == 0) {
			settings_set_str("pmguard_ctcp", mode);
			printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "pmguard: ctcp policy set to %s",
			          mode);
		} else {
			printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
			          "pmguard: valid ctcp modes: off, limit, strict, block");
		}
		g_free(mode);
	} else if (g_ascii_strcasecmp(sub, "allow") == 0 && args[1] != NULL && *args[1] != '\0') {
		char *nick = g_strstrip(g_strdup(args[1]));
		char *key = nick_key(nick);
		g_hash_table_replace(allow_nicks, key, GINT_TO_POINTER(1));
		line = g_strdup_printf("pmguard: allowed %s", nick);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
		g_free(line);
		g_free(nick);
	} else if (g_ascii_strcasecmp(sub, "block") == 0 && args[1] != NULL && *args[1] != '\0') {
		char *nick = g_strstrip(g_strdup(args[1]));
		char *key = nick_key(nick);
		g_hash_table_remove(allow_nicks, key);
		g_free(key);
		line = g_strdup_printf("pmguard: removed %s from allowlist", nick);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
		g_free(line);
		g_free(nick);
	} else if (g_ascii_strcasecmp(sub, "list") == 0) {
		GList *l;
		guint idx = 0;

		if (quarantine == NULL || g_queue_is_empty(quarantine)) {
			printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP | MSGLEVEL_NO_ACT,
			          "pmguard: quarantine is empty");
		} else {
			for (l = quarantine->head; l != NULL; l = l->next) {
				PMGUARD_ENTRY_REC *e = l->data;
				idx++;
				line = g_strdup_printf("#%u [%s] <%s> %s", idx, e->server_tag,
				                       e->nick, e->msg);
				printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP | MSGLEVEL_NO_ACT, "%s",
				          line);
				g_free(line);
			}
		}
	} else if (g_ascii_strcasecmp(sub, "clear") == 0) {
		if (quarantine != NULL) {
			while (!g_queue_is_empty(quarantine))
				entry_free(g_queue_pop_head(quarantine));
		}
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "pmguard: quarantine cleared");
	} else {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP,
		          "Usage: /PMGUARD [status | list | allow <nick> | block <nick> | clear]");
	}

	g_strfreev(args);
}

void fe_pmguard_init(void)
{
	settings_add_bool("pmguard", "pmguard_enabled", FALSE);
	settings_add_str("pmguard", "pmguard_window", "pmguard");
	settings_add_bool("pmguard", "pmguard_allow_shared_channel", TRUE);
	settings_add_choice("pmguard", "pmguard_ctcp", PMGUARD_CTCP_OFF, "off;limit;strict;block");

	allow_nicks = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
	ctcp_rates = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
	quarantine = g_queue_new();

	signal_add_first("message private", (SIGNAL_FUNC) sig_message_private);
	signal_add_first("message irc action", (SIGNAL_FUNC) sig_message_irc_action);
	signal_add_first("ctcp msg", (SIGNAL_FUNC) sig_ctcp_msg);
	command_bind("pmguard", NULL, (SIGNAL_FUNC) cmd_pmguard);
}

void fe_pmguard_deinit(void)
{
	command_unbind("pmguard", (SIGNAL_FUNC) cmd_pmguard);
	signal_remove("ctcp msg", (SIGNAL_FUNC) sig_ctcp_msg);
	signal_remove("message private", (SIGNAL_FUNC) sig_message_private);
	signal_remove("message irc action", (SIGNAL_FUNC) sig_message_irc_action);

	if (quarantine != NULL) {
		while (!g_queue_is_empty(quarantine))
			entry_free(g_queue_pop_head(quarantine));
		g_queue_free(quarantine);
		quarantine = NULL;
	}
	if (ctcp_rates != NULL) {
		g_hash_table_destroy(ctcp_rates);
		ctcp_rates = NULL;
	}
	if (allow_nicks != NULL) {
		g_hash_table_destroy(allow_nicks);
		allow_nicks = NULL;
	}
}
