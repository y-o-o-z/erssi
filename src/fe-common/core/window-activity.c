/*
 window-activity.c : irssi

    Copyright (C) 1999-2000 Timo Sirainen

    This program is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License along
    with this program; if not, write to the Free Software Foundation, Inc.,
    51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
*/

#include "module.h"
#include <irssi/src/core/signals.h>
#include <irssi/src/core/commands.h>
#include <irssi/src/core/levels.h>
#include <irssi/src/core/servers.h>
#include <irssi/src/core/channels.h>
#include <irssi/src/core/misc.h>
#include <irssi/src/core/settings.h>

#include <irssi/src/fe-common/core/fe-windows.h>
#include <irssi/src/fe-common/core/window-items.h>
#include <irssi/src/core/nicklist.h>
#include <irssi/src/fe-common/core/hilight-text.h>
#include <irssi/src/fe-common/core/formats.h>
#include <irssi/src/fe-common/core/printtext.h>
#include <irssi/src/fe-common/core/fe-common-core.h>

#include <stdlib.h>
#include <string.h>

static char **hide_targets;
static int hide_level, msg_level, hilight_level, signal_window_hilight_check;
/* WINDOW_REC * -> gint64 * (monotonic expiry in microseconds; 0 = indefinite) */
static GHashTable *muted_windows;

static gboolean window_is_muted(WINDOW_REC *win)
{
	gint64 *exp;

	if (muted_windows == NULL || win == NULL)
		return FALSE;
	exp = g_hash_table_lookup(muted_windows, win);
	if (exp == NULL)
		return FALSE;
	if (*exp != 0 && g_get_monotonic_time() >= *exp) {
		g_hash_table_remove(muted_windows, win);
		return FALSE;
	}
	return TRUE;
}

/* Parse duration like 30s, 15m, 2h, 1d, or 0/forever -> seconds (-1 on invalid) */
static gint64 parse_mute_duration(const char *str)
{
	char *endp = NULL;
	long val;
	gint64 mult;
	/* Cap at 365 days to prevent gint64 overflow when converting to usec */
	const gint64 max_secs = (gint64) 365 * 86400;

	if (str == NULL || *str == '\0')
		return 30 * 60; /* default 30m */
	if (g_ascii_strcasecmp(str, "forever") == 0 || g_strcmp0(str, "0") == 0)
		return 0;

	errno = 0;
	val = strtol(str, &endp, 10);
	if (errno == ERANGE || endp == str || val < 0)
		return -1;
	if (*endp == '\0' || g_ascii_strcasecmp(endp, "m") == 0)
		mult = 60;
	else if (g_ascii_strcasecmp(endp, "s") == 0)
		mult = 1;
	else if (g_ascii_strcasecmp(endp, "h") == 0)
		mult = 3600;
	else if (g_ascii_strcasecmp(endp, "d") == 0)
		mult = 86400;
	else
		return -1;

	if ((gint64) val > max_secs / mult)
		return -1;
	return (gint64) val * mult;
}

static WINDOW_REC *resolve_window_arg(const char *arg, SERVER_REC *server)
{
	char *endp = NULL;
	long num;
	WINDOW_REC *win;
	WI_ITEM_REC *item;

	if (arg == NULL || *arg == '\0')
		return active_win;

	num = strtol(arg, &endp, 10);
	if (endp != arg && *endp == '\0' && num > 0) {
		win = window_find_refnum((int) num);
		if (win != NULL)
			return win;
	}

	if (server != NULL) {
		item = window_item_find(server, arg);
		if (item != NULL)
			return window_item_window(item);
	}
	win = window_find_name(arg);
	if (win != NULL)
		return win;
	win = window_find_item(server, arg);
	return win;
}

static const char *window_label(WINDOW_REC *win)
{
	if (win == NULL)
		return "?";
	if (win->active != NULL && win->active->visible_name != NULL)
		return win->active->visible_name;
	if (win->name != NULL && *win->name != '\0')
		return win->name;
	return "(unnamed)";
}

void window_activity(WINDOW_REC *window, int data_level,
		     const char *hilight_color)
{
	int old_data_level;

	old_data_level = window->data_level;
	if (data_level == 0 || window->data_level < data_level) {
		window->data_level = data_level;
                g_free_not_null(window->hilight_color);
		window->hilight_color = g_strdup(hilight_color);
		signal_emit("window hilight", 1, window);
	}

	signal_emit("window activity", 2, window,
		    GINT_TO_POINTER(old_data_level));
}

void window_item_activity(WI_ITEM_REC *item, int data_level,
			  const char *hilight_color)
{
	int old_data_level;

	old_data_level = item->data_level;
	if (data_level == 0 || item->data_level < data_level) {
		item->data_level = data_level;
                g_free_not_null(item->hilight_color);
		item->hilight_color = g_strdup(hilight_color);
		signal_emit("window item hilight", 1, item);
	}

	signal_emit("window item activity", 2, item,
		    GINT_TO_POINTER(old_data_level));
}

static void sig_hilight_text(TEXT_DEST_REC *dest, const char *msg)
{
	WI_ITEM_REC *item;
	int data_level;
	int cb_ignore = 0;

	if (dest->window == active_win || (dest->level & hide_level) ||
	    window_is_muted(dest->window))
		return;

	if (dest->level & hilight_level) {
		data_level = DATA_LEVEL_HILIGHT+dest->hilight_priority;
	} else {
		data_level = (dest->level & msg_level) ?
			DATA_LEVEL_MSG : DATA_LEVEL_TEXT;
	}

	if (hide_targets != NULL && (dest->level & MSGLEVEL_HILIGHT) == 0) {
		/* check for both target and tag/target */
		if (strarray_find_dest(hide_targets, dest))
			return;
	}

	/* we should ask the text view if this line is hidden */
	signal_emit_id(signal_window_hilight_check, 4, dest, msg, &data_level, &cb_ignore);
	if (cb_ignore) {
		return;
	}

	if (dest->target != NULL) {
		item = window_item_find(dest->server, dest->target);
		if (item != NULL) {
			window_item_activity(item, data_level,
					     dest->hilight_color);
		}
	}
	window_activity(dest->window, data_level, dest->hilight_color);
}

static void sig_dehilight_window(WINDOW_REC *window)
{
        GSList *tmp;

	g_return_if_fail(window != NULL);

	if (window->data_level != 0) {
		window_activity(window, 0, NULL);
		for (tmp = window->items; tmp != NULL; tmp = tmp->next)
			window_item_activity(tmp->data, 0, NULL);
	}
}

static void read_settings(void)
{
	const char *targets;

	if (hide_targets != NULL)
		g_strfreev(hide_targets);

        targets = settings_get_str("activity_hide_targets");
	hide_targets = *targets == '\0' ? NULL :
		g_strsplit(targets, " ", -1);

	hide_level = MSGLEVEL_NEVER | MSGLEVEL_NO_ACT |
		settings_get_level("activity_hide_level");
	msg_level = settings_get_level("activity_msg_level");
	hilight_level = MSGLEVEL_HILIGHT |
		settings_get_level("activity_hilight_level");
}

static void sig_window_destroyed_mute(WINDOW_REC *win)
{
	if (muted_windows != NULL && win != NULL)
		g_hash_table_remove(muted_windows, win);
}

/* SYNTAX: MUTE [<target|refnum>] [<duration>] | MUTE LIST */
static void cmd_mute(const char *data, SERVER_REC *server, WI_ITEM_REC *item)
{
	char **args;
	WINDOW_REC *win = active_win;
	gint64 secs = 30 * 60;
	gint64 *exp;
	char *line;

	(void) item;
	args = g_strsplit(data != NULL ? data : "", " ", 2);

	if (args[0] != NULL && g_ascii_strcasecmp(args[0], "list") == 0) {
		GHashTableIter iter;
		gpointer k, v;
		gint64 now = g_get_monotonic_time();
		int count = 0;

		g_hash_table_iter_init(&iter, muted_windows);
		while (g_hash_table_iter_next(&iter, &k, &v)) {
			WINDOW_REC *w = k;
			gint64 e = *(gint64 *) v;
			if (e != 0 && now >= e) {
				g_hash_table_iter_remove(&iter);
				continue;
			}
			count++;
			if (e == 0) {
				line = g_strdup_printf("muted: #%d %s (until /unmute)", w->refnum,
				                       window_label(w));
			} else {
				gint64 rem = (e - now) / G_USEC_PER_SEC;
				line = g_strdup_printf("muted: #%d %s (%ldm %lds left)", w->refnum,
				                       window_label(w), (long) (rem / 60),
				                       (long) (rem % 60));
			}
			printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
			g_free(line);
		}
		if (count == 0)
			printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "mute: no muted windows");
		g_strfreev(args);
		return;
	}

	if (args[0] != NULL && *args[0] != '\0') {
		if (args[1] != NULL && *args[1] != '\0') {
			win = resolve_window_arg(args[0], server);
			secs = parse_mute_duration(args[1]);
		} else {
			/* Single argument: either a duration for active window or a target */
			gint64 try_secs = parse_mute_duration(args[0]);
			if (try_secs >= 0) {
				secs = try_secs;
			} else {
				win = resolve_window_arg(args[0], server);
			}
		}
	}

	if (win == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR, "mute: window not found");
		g_strfreev(args);
		return;
	}
	if (secs < 0) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR,
		          "mute: invalid duration (use e.g. 30s, 15m, 2h, 1d, forever)");
		g_strfreev(args);
		return;
	}

	exp = g_new(gint64, 1);
	*exp = secs == 0 ? 0 : g_get_monotonic_time() + secs * G_USEC_PER_SEC;
	g_hash_table_replace(muted_windows, win, exp);

	if (secs == 0) {
		line = g_strdup_printf("mute: silenced #%d %s until /unmute", win->refnum,
		                       window_label(win));
	} else {
		line = g_strdup_printf("mute: silenced #%d %s for %lds", win->refnum,
		                       window_label(win), (long) secs);
	}
	printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
	g_free(line);
	g_strfreev(args);
}

/* SYNTAX: UNMUTE [<target|refnum> | ALL] */
static void cmd_unmute(const char *data, SERVER_REC *server, WI_ITEM_REC *item)
{
	WINDOW_REC *win;
	char *line;

	(void) item;
	if (data != NULL && g_ascii_strcasecmp(data, "all") == 0) {
		g_hash_table_remove_all(muted_windows);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "mute: unmuted all windows");
		return;
	}

	win = resolve_window_arg(data, server);
	if (win == NULL) {
		printtext(NULL, NULL, MSGLEVEL_CLIENTERROR, "unmute: window not found");
		return;
	}
	g_hash_table_remove(muted_windows, win);
	line = g_strdup_printf("mute: unmuted #%d %s", win->refnum, window_label(win));
	printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "%s", line);
	g_free(line);
}

/* SYNTAX: FIND <fragment|refnum> */
static void cmd_find(const char *data, SERVER_REC *server, WI_ITEM_REC *item)
{
	char *needle;
	char *endp = NULL;
	long num;
	GSList *tmp;
	WINDOW_REC *exact = NULL, *prefix = NULL;
	GPtrArray *matches;
	guint i;

	(void) server;
	(void) item;
	if (data == NULL || *data == '\0') {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "Usage: /FIND <channel|nick|network|number>");
		return;
	}

	needle = g_ascii_strdown(data, -1);
	g_strstrip(needle);
	if (*needle == '\0') {
		g_free(needle);
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "Usage: /FIND <channel|nick|network|number>");
		return;
	}

	num = strtol(needle, &endp, 10);
	if (endp != needle && *endp == '\0' && num > 0) {
		WINDOW_REC *w = window_find_refnum((int) num);
		if (w != NULL) {
			window_set_active(w);
			g_free(needle);
			return;
		}
	}

	matches = g_ptr_array_new();
	for (tmp = windows; tmp != NULL; tmp = tmp->next) {
		WINDOW_REC *w = tmp->data;
		const char *lbl = window_label(w);
		const char *stag = (w->active != NULL && w->active->server != NULL &&
		                    w->active->server->tag != NULL)
		                       ? w->active->server->tag
		                       : "";
		char *lbl_low = g_ascii_strdown(lbl, -1);
		char *combo = g_strdup_printf("%s/%s", stag, lbl);
		char *combo_low = g_ascii_strdown(combo, -1);

		if (g_strcmp0(lbl_low, needle) == 0 || g_strcmp0(combo_low, needle) == 0) {
			if (exact == NULL)
				exact = w;
			g_ptr_array_add(matches, w);
		} else if (g_str_has_prefix(lbl_low, needle)) {
			if (prefix == NULL)
				prefix = w;
			g_ptr_array_add(matches, w);
		} else if (strstr(lbl_low, needle) != NULL || strstr(combo_low, needle) != NULL) {
			g_ptr_array_add(matches, w);
		}

		g_free(lbl_low);
		g_free(combo);
		g_free(combo_low);
	}

	if (exact != NULL) {
		window_set_active(exact);
	} else if (prefix != NULL) {
		window_set_active(prefix);
	} else if (matches->len > 0) {
		window_set_active(matches->pdata[0]);
	} else {
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP, "find: no window matching '%s'", data);
	}

	if (matches->len > 1 && exact == NULL) {
		GString *out = g_string_new("find matches: ");
		for (i = 0; i < matches->len && i < 12; i++) {
			WINDOW_REC *w = matches->pdata[i];
			if (i > 0)
				g_string_append(out, ", ");
			g_string_append_printf(out, "#%d:%s", w->refnum, window_label(w));
		}
		printtext(NULL, NULL, MSGLEVEL_CLIENTCRAP | MSGLEVEL_NO_ACT, "%s", out->str);
		g_string_free(out, TRUE);
	}

	g_ptr_array_free(matches, TRUE);
	g_free(needle);
}

void window_activity_init(void)
{
	settings_add_str("lookandfeel", "activity_hide_targets", "");
	settings_add_level("lookandfeel", "activity_hide_level", "");
	settings_add_level("lookandfeel", "activity_msg_level", "PUBLIC NOTICES");
	settings_add_level("lookandfeel", "activity_hilight_level", "MSGS DCCMSGS");
	signal_window_hilight_check = signal_get_uniq_id("window hilight check");
	muted_windows = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_free);

	read_settings();
	signal_add("print text", (SIGNAL_FUNC) sig_hilight_text);
	signal_add("window changed", (SIGNAL_FUNC) sig_dehilight_window);
	signal_add("window dehilight", (SIGNAL_FUNC) sig_dehilight_window);
	signal_add("window destroyed", (SIGNAL_FUNC) sig_window_destroyed_mute);
	signal_add("setup changed", (SIGNAL_FUNC) read_settings);
	command_bind("mute", NULL, (SIGNAL_FUNC) cmd_mute);
	command_bind("unmute", NULL, (SIGNAL_FUNC) cmd_unmute);
	command_bind("find", NULL, (SIGNAL_FUNC) cmd_find);
}

void window_activity_deinit(void)
{
	command_unbind("find", (SIGNAL_FUNC) cmd_find);
	command_unbind("unmute", (SIGNAL_FUNC) cmd_unmute);
	command_unbind("mute", (SIGNAL_FUNC) cmd_mute);
	if (hide_targets != NULL)
		g_strfreev(hide_targets);
	if (muted_windows != NULL) {
		g_hash_table_destroy(muted_windows);
		muted_windows = NULL;
	}

	signal_remove("print text", (SIGNAL_FUNC) sig_hilight_text);
	signal_remove("window changed", (SIGNAL_FUNC) sig_dehilight_window);
	signal_remove("window dehilight", (SIGNAL_FUNC) sig_dehilight_window);
	signal_remove("window destroyed", (SIGNAL_FUNC) sig_window_destroyed_mute);
	signal_remove("setup changed", (SIGNAL_FUNC) read_settings);
}
