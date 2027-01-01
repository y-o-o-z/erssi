/*
 * sidepanels-render.c : erssi
 *
 * Copyright (C) 2024-2025 erssi-org team
 * Lead Developer: Jerzy (kofany) Dąbrowski <https://github.com/kofany>
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along
 * with this program; if not, write to the Free Software Foundation, Inc.,
 * 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
 */

#include "module.h"
#include <irssi/src/core/signals.h>
#include <irssi/src/core/settings.h>
#include <irssi/src/fe-ansi/mainwindows.h>
#include <irssi/src/fe-ansi/sidepanels.h>
#include <irssi/src/fe-ansi/sidepanels-render.h>
#include <irssi/src/fe-ansi/sidepanels-layout.h>
#include <irssi/src/fe-ansi/sidepanels-text.h>
#include <irssi/src/fe-ansi/sidepanels-activity.h>
#include <irssi/src/core/servers.h>
#include <irssi/src/core/channels.h>
#include <irssi/src/core/queries.h>
#include <irssi/src/core/nicklist.h>
#include <irssi/src/fe-common/core/fe-windows.h>
#include <irssi/src/fe-common/core/window-items.h>
#include <irssi/src/core/levels.h>
#include <irssi/src/fe-ansi/term.h>
#include <irssi/src/fe-common/core/formats.h>
#include <irssi/src/fe-ansi/module-formats.h>
#include <irssi/src/fe-common/core/themes.h>
#include <irssi/src/fe-ansi/gui-printtext.h>
#include <irssi/src/fe-common/core/printtext.h>
#include <irssi/src/fe-ansi/textbuffer-view.h>
#include <irssi/src/core/special-vars.h>
#include <stdarg.h>
#include <stdlib.h>

/* SP_MAINWIN_CTX is now defined in sidepanels-types.h */

/* Redraw batching system to prevent excessive redraws during mass events */
gboolean redraw_pending = FALSE;
int redraw_timer_tag = -1;
int redraw_batch_timeout = 5; /* ms - WeeChat uses 1ms, we use 5ms for safety */

/* The window whose theme the left panel is drawn with: the active one of
   the active main window. (Each band of the right panel is drawn with the
   theme of the window it shows.) */
static WINDOW_REC *panel_window(void)
{
	return active_mainwin != NULL ? active_mainwin->active : active_win;
}

/* Forward declarations - ci_nick_compare is declared in activity header */

/*
 * ============================================================================
 * DIFFERENTIAL RENDERING CACHE MANAGEMENT
 * ============================================================================
 *
 * These functions manage the line cache for differential rendering.
 * Instead of clearing and redrawing entire panels, we compare new state
 * with cached state and only redraw lines that actually changed.
 */

/* Allocate and initialize a panel cache */
SP_PANEL_CACHE *sp_cache_create(void)
{
	SP_PANEL_CACHE *cache = g_new0(SP_PANEL_CACHE, 1);
	cache->initialized = TRUE;
	return cache;
}

/* Free a single cache line's allocated memory */
static void sp_cache_line_free(SP_LINE_CACHE *line)
{
	if (!line)
		return;
	g_free(line->text);
	g_free(line->prefix);
	line->text = NULL;
	line->prefix = NULL;
	line->valid = FALSE;
}

/* Clear all lines in a panel cache */
void sp_cache_clear(SP_PANEL_CACHE *cache)
{
	int i;
	if (!cache)
		return;
	for (i = 0; i < cache->count; i++) {
		sp_cache_line_free(&cache->lines[i]);
	}
	cache->count = 0;
	cache->blank = FALSE;
}

/* Free a panel cache completely */
void sp_cache_free(SP_PANEL_CACHE *cache)
{
	if (!cache)
		return;
	sp_cache_clear(cache);
	g_free(cache);
}

/* Check if a cache line matches new content */
static gboolean sp_cache_line_matches(SP_LINE_CACHE *cached, const char *text,
                                       const char *prefix, int format, int refnum)
{
	if (!cached || !cached->valid)
		return FALSE;

	if (cached->format != format)
		return FALSE;

	if (cached->refnum != refnum)
		return FALSE;

	if (g_strcmp0(cached->text, text) != 0)
		return FALSE;

	if (g_strcmp0(cached->prefix, prefix) != 0)
		return FALSE;

	return TRUE;
}

/* Update a cache line with new content */
static void sp_cache_line_update(SP_LINE_CACHE *line, const char *text,
                                  const char *prefix, int format, int refnum)
{
	g_free(line->text);
	g_free(line->prefix);

	line->text = g_strdup(text);
	line->prefix = prefix ? g_strdup(prefix) : NULL;
	line->format = format;
	line->refnum = refnum;
	line->valid = TRUE;
}

/* Clear a single line on screen (fill with spaces for tmux compatibility) */
static void sp_clear_line(TERM_WINDOW *tw, int y, int width)
{
	int x;
	if (!tw)
		return;
	term_set_color(tw, ATTR_RESET);
	term_move(tw, 0, y);
	/* Use explicit spaces instead of clrtoeol for tmux compatibility */
	for (x = 0; x < width; x++)
		term_addch(tw, ' ');
}

/* Invalidate cache when panel dimensions change */
static gboolean sp_cache_needs_full_redraw(SP_PANEL_CACHE *cache, int height,
                                            int width, int scroll_offset)
{
	if (!cache || !cache->initialized)
		return TRUE;

	/* Full redraw needed if dimensions changed */
	if (cache->panel_height != height || cache->panel_width != width)
		return TRUE;

	/* Full redraw needed if scroll position changed */
	if (cache->scroll_offset != scroll_offset)
		return TRUE;

	return FALSE;
}

void clear_window_full(TERM_WINDOW *tw, int width, int height)
{
	int y;
	int x;
	if (!tw)
		return;
	term_set_color(tw, ATTR_RESET);
	for (y = 0; y < height; y++) {
		term_move(tw, 0, y);
		for (x = 0; x < width; x++)
			term_addch(tw, ' ');
	}
}

typedef struct {
	TERM_WINDOW *tw;
	int x, y;
	int max_width;
	int col;
	int last_color;
	unsigned int last_fg24, last_bg24;
} SP_DRAW_REC;

static gboolean draw_formatted_char(unichar chr, int width, int color, unsigned int fg24,
                                    unsigned int bg24, void *data)
{
	SP_DRAW_REC *rec = data;

	if (color != rec->last_color || fg24 != rec->last_fg24 || bg24 != rec->last_bg24) {
		term_set_color2(rec->tw, color, fg24, bg24);
		rec->last_color = color;
		rec->last_fg24 = fg24;
		rec->last_bg24 = bg24;
	}

	/* The theme may add characters around the (already truncated) name,
	 * so clip to max_width here and end with an ellipsis instead of
	 * letting the panel border cut a word in half. */
	if (rec->max_width > 0 && rec->col + width > rec->max_width) {
		term_move(rec->tw, rec->x + rec->max_width - 1, rec->y);
		term_addstr(rec->tw, sidepanel_ellipsis());
		return FALSE;
	}
	term_add_unichar(rec->tw, chr);
	rec->col += width;
	return TRUE;
}

/* Draw the output of format_get_text_theme*() - already expanded, it is
 * not passed through format_string_expand() again (see
 * sidepanel_text_walk()). */
static void draw_formatted(TERM_WINDOW *tw, int x, int y, const char *text, int max_width)
{
	SP_DRAW_REC rec;

	term_move(tw, x, y);
	term_set_color(tw, ATTR_RESET);

	rec.tw = tw;
	rec.x = x;
	rec.y = y;
	rec.max_width = max_width;
	rec.col = 0;
	rec.last_color = ATTR_RESET;
	rec.last_fg24 = rec.last_bg24 = UINT_MAX;
	sidepanel_text_walk(text, term_type, draw_formatted_char, &rec);
}

void draw_str_themed(TERM_WINDOW *tw, int x, int y, WINDOW_REC *wctx, int format_id,
                            const char *text, int max_width)
{
	TEXT_DEST_REC dest;
	THEME_REC *theme;
	char *out;

	format_create_dest(&dest, NULL, NULL, 0, wctx);
	theme = window_get_theme(wctx);
	out = format_get_text_theme(theme, MODULE_NAME, &dest, format_id, text);

	/* an empty format (a theme that hides these entries) draws nothing:
	   the raw text is not written instead - it would bypass the filter
	   and the clip of draw_formatted(), and a channel name from the
	   server may hold control characters (ESC) */
	if (out != NULL && *out != '\0')
		draw_formatted(tw, x, y, out, max_width);
	g_free(out);
}

/*
 * NEW DUAL-PARAMETER THEME FORMATS FOR NICKLIST CUSTOMIZATION
 *
 * The new *_status formats allow separate styling of status symbols and nicks:
 *
 * Example theme customization:
 *
 * "fe-text" = {
 *   # Different colors for @ symbol vs nick:
 *   sidepanel_nick_op_status = "%R$0%Y$1";        # Red @ + Yellow nick
 *
 *   # Decorative brackets around status:
 *   sidepanel_nick_op_status = "%Y[$0]%N$1";      # [@]nick
 *
 *   # Hide status completely (just colorized nick):
 *   sidepanel_nick_op_status = "%Y$1";            # Only yellow nick, no @
 *
 *   # Custom symbols instead of @ and +:
 *   sidepanel_nick_op_status = "%R⚡%N%Y$1";       # ⚡nick instead of @nick
 *   sidepanel_nick_voice_status = "%C◆%N%c$1";    # ◆nick instead of +nick
 * };
 */
void draw_str_themed_2params(TERM_WINDOW *tw, int x, int y, WINDOW_REC *wctx, int format_id,
                                    const char *param1, const char *param2, int max_width)
{
	TEXT_DEST_REC dest;
	THEME_REC *theme;
	char *out;
	char *args[3];

	format_create_dest(&dest, NULL, NULL, 0, wctx);
	theme = window_get_theme(wctx);

	/* Create args array for format_get_text_theme_charargs */
	args[0] = (char *) param1;
	args[1] = (char *) param2;
	args[2] = NULL;

	out = format_get_text_theme_charargs(theme, MODULE_NAME, &dest, format_id, args);

	/* empty: nothing, as in draw_str_themed() */
	if (out != NULL && *out != '\0')
		draw_formatted(tw, x, y, out, max_width);
	g_free(out);
}

/* Marker for text cut to fit a panel: a real ellipsis on UTF-8 terminals,
 * '+' (the classic irssi marker) elsewhere. Both are one column wide. */
const char *sidepanel_ellipsis(void)
{
	return term_type == TERM_TYPE_UTF8 ? "\xe2\x80\xa6" : "+";
}

char *truncate_nick_for_sidepanel(const char *nick, int max_width)
{
	char *result;
	const char *p;
	int truncated_len;
	int width;

	if (!nick)
		return g_strdup("");

	if (max_width <= 0)
		return g_strdup("+");

	/* Calculate display width using UTF-8 aware function */
	width = string_width(nick, -1);

	if (width <= max_width) {
		/* Nick fits completely */
		return g_strdup(nick);
	} else {
		/* Need to truncate */
		if (max_width >= 2) {
			/* Find truncation point that leaves space for + */
			p = nick;
			width = 0;
			while (*p && width < max_width - 1) {
				char const *str_ptr = p;
				int char_width = string_advance(&str_ptr, TREAT_STRING_AS_UTF8);
				if (width + char_width > max_width - 1)
					break;
				width += char_width;
				p = str_ptr;
			}

			if (p > nick) {
				/* Truncated nick followed by the ellipsis marker */
				truncated_len = p - nick;
				result = g_strdup_printf("%.*s%s", truncated_len, nick,
				                         sidepanel_ellipsis());
			} else {
				/* No space for nick, just the marker */
				result = g_strdup(sidepanel_ellipsis());
			}
		} else {
			/* max_width is 1, just the marker */
			result = g_strdup(sidepanel_ellipsis());
		}
	}

	return result;
}

/*
 * Determine format for a window entry based on selection and activity
 */
static int get_window_format(WINDOW_REC *win, WINDOW_SORT_REC *sort_rec,
                              int selected_index)
{
	int activity = win->data_level;
	int format;

	/* Determine format based on selection and activity */
	if (win->refnum - 1 == selected_index) {
		format = TXT_SIDEPANEL_ITEM_SELECTED;
	} else if (sort_rec->sort_group == 0 || sort_rec->sort_group == 1) {
		/* Notices and server status windows use header format unless selected.
		 * For a collapsed network, propagate hidden channel/query priority. */
		int hidden_prio = (sort_rec->sort_group == 1 && sort_rec->server != NULL)
		                      ? sidepanels_collapsed_network_priority(sort_rec->server)
		                      : 0;
		if (activity >= DATA_LEVEL_HILIGHT || hidden_prio >= 4) {
			/* Check if this is a nick mention (has hilight_color indicating
			 * nick mention) */
			if (win->hilight_color != NULL || hidden_prio >= 4) {
				format = TXT_SIDEPANEL_ITEM_NICK_MENTION;
			} else {
				format = TXT_SIDEPANEL_ITEM_HIGHLIGHT;
			}
		} else if (hidden_prio == 3) {
			format = TXT_SIDEPANEL_ITEM_HIGHLIGHT;
		} else if (activity > DATA_LEVEL_NONE || hidden_prio > 0) {
			format = TXT_SIDEPANEL_ITEM_ACTIVITY;
		} else {
			format = TXT_SIDEPANEL_HEADER;
		}
	} else {
		/* Channels, queries, and other windows - SIMPLE PRIORITY SYSTEM */
		int current_priority = get_window_current_priority(win);

		switch (current_priority) {
		case 4: /* PRIORITY 4: Nick mention OR Query messages (magenta) */
			/* Use QUERY_MSG only for query windows, NICK_MENTION for channel
			 * mentions */
			if (win->active && IS_QUERY(win->active)) {
				format = TXT_SIDEPANEL_ITEM_QUERY_MSG;
			} else {
				format = TXT_SIDEPANEL_ITEM_NICK_MENTION;
			}
			break;
		case 3: /* PRIORITY 3: Channel activity (yellow) */
			format = TXT_SIDEPANEL_ITEM_ACTIVITY;
			break;
		case 2: /* PRIORITY 2: Highlights (red) */
			format = TXT_SIDEPANEL_ITEM_HIGHLIGHT;
			break;
		case 1: /* PRIORITY 1: Events (cyan) */
			format = TXT_SIDEPANEL_ITEM_EVENTS;
			break;
		default: /* PRIORITY 0: No activity (white) */
			format = TXT_SIDEPANEL_ITEM;
			break;
		}
	}
	return format;
}

/* A row whose scroll marker is no longer needed is redrawn, which clears
 * the marker. */
static void sp_cache_update_markers(SP_PANEL_CACHE *cache, int height,
                                    gboolean more_above, gboolean more_below)
{
	if (cache->marker_above && !more_above)
		cache->lines[0].valid = FALSE;
	if (cache->marker_below && !more_below && cache->marker_below_row >= 0 &&
	    cache->marker_below_row < SP_CACHE_MAX_LINES)
		cache->lines[cache->marker_below_row].valid = FALSE;
	cache->marker_above = more_above;
	cache->marker_below = more_below;
	cache->marker_below_row = height - 1;
}

/* Arrows marking more entries above/below the visible part of a panel
 * (or of a band of the right panel: rows top .. top + height - 1), in the
 * theme's sidepanel_scroll_arrow format ($0 is the arrow; the format must
 * stay one cell wide - colours only, no text around $0) on the panel
 * background. Returns the number of cells drawn. */
static int draw_scroll_markers(TERM_WINDOW *tw, WINDOW_REC *wctx, int x, int top, int height,
                               gboolean more_above, gboolean more_below)
{
	/* ASCII outside UTF-8: a non-UTF-8 terminal would get a C1 control
	 * byte instead of the arrow */
	gboolean utf8 = term_type == TERM_TYPE_UTF8;
	int drawn = 0;

	if (x < 0)
		return 0;

	if (more_above && height > 0) {
		draw_str_themed(tw, x, top, wctx, TXT_SIDEPANEL_SCROLL_ARROW,
		                utf8 ? "\xe2\x86\x91" : "^", 1); /* up arrow */
		drawn++;
	}
	if (more_below && height > 1) {
		draw_str_themed(tw, x, top + height - 1, wctx, TXT_SIDEPANEL_SCROLL_ARROW,
		                utf8 ? "\xe2\x86\x93" : "v", 1); /* down arrow */
		drawn++;
	}
	term_set_color(tw, ATTR_RESET);
	return drawn;
}

void draw_left_contents(SP_MAINWIN_CTX *ctx)
{
	WINDOW_REC *wctx = panel_window();
	TERM_WINDOW *tw;
	int row;
	int skip;
	int height;
	int width;
	GSList *sort_list, *s;
	int list_index;
	SP_PANEL_CACHE *cache;
	gboolean full_redraw;
	int new_count;
	int lines_changed = 0;
	int total_items;
	int max_scroll;
	int visible_height;
	gboolean has_more_above;
	gboolean has_more_below;

	if (!ctx)
		return;
	tw = ctx->left_tw;
	if (!tw)
		return;

	height = ctx->left_h;
	/* the row cache has a fixed size: rows below it stay empty */
	if (height > SP_CACHE_MAX_LINES)
		height = SP_CACHE_MAX_LINES;
	width = ctx->left_w;

	/* Get sorted list using shared function */
	sort_list = build_sorted_window_list();

	/* Count total items first */
	total_items = g_slist_length(sort_list);
	ctx->left_total_items = total_items;

	/* Calculate visible area (reserve rows for indicators if needed) */
	visible_height = height;

	/* Calculate max scroll offset - at least one item must be visible */
	max_scroll = MAX(0, total_items - 1);

	/* Clamp scroll offset */
	if (ctx->left_scroll_offset > max_scroll)
		ctx->left_scroll_offset = max_scroll;

	skip = ctx->left_scroll_offset;

	/* Check if we have more content above/below */
	has_more_above = (skip > 0);
	has_more_below = (total_items > skip + visible_height);

	/* Ensure cache exists */
	if (!ctx->left_cache) {
		ctx->left_cache = sp_cache_create();
	}
	cache = ctx->left_cache;
	sp_cache_update_markers(cache, height, has_more_above, has_more_below);

	/* Check if we need full redraw (dimensions or scroll changed) */
	full_redraw = sp_cache_needs_full_redraw(cache, height, width, skip);

	/* Count visible items and build new state */
	row = 0;
	list_index = 0;
	new_count = 0;

	for (s = sort_list; s && row < height; s = s->next) {
		WINDOW_SORT_REC *sort_rec = s->data;
		WINDOW_REC *win = sort_rec->win;
		const char *display_name = sort_rec->sort_key;
		int format;
		char refnum_str[16];
		int display_num;
		char *truncated_name;
		int refnum_width;
		int name_max_width;
		gboolean line_changed;

		/* Calculate display number (1-based position in sorted list) */
		display_num = list_index + 1;

		/* Skip items before our scroll offset */
		if (list_index++ < skip)
			continue;

		/* Get format for this window */
		format = get_window_format(win, sort_rec, ctx->left_selected_index);

		/* Build display string */
		g_snprintf(refnum_str, sizeof(refnum_str), "%d", display_num);

		/* Calculate available width for channel name */
		/* Format is "$0. $1" so we need space for: number + ". " (3 chars) + name */
		refnum_width = string_width(refnum_str, -1);
		if (sort_rec->sort_group == 1 && sort_rec->server != NULL &&
		    sidepanels_network_has_children(sort_rec->server) && width >= 10) {
			const char *badge =
			    sidepanels_network_is_collapsed(sort_rec->server->tag) ? "[+]" : "[-]";
			int avail = MAX(1, width - refnum_width - 3);
			int label_max = MAX(1, avail - 4);
			char *base_name = truncate_nick_for_sidepanel(
			    display_name ? display_name : "window", label_max);
			int base_w = string_width(base_name, -1);
			int pad = avail - base_w - 3;
			GString *buf = g_string_new(base_name);

			if (pad < 1)
				pad = 1;
			while (pad-- > 0)
				g_string_append_c(buf, ' ');
			g_string_append(buf, badge);
			truncated_name = g_string_free(buf, FALSE);
			g_free(base_name);
		} else {
			name_max_width = MAX(1, width - refnum_width - 3);
			truncated_name = truncate_nick_for_sidepanel(
			    display_name ? display_name : "window", name_max_width);
		}

		/* Check if this line changed from cache */
		line_changed = full_redraw ||
		               row >= cache->count ||
		               !sp_cache_line_matches(&cache->lines[row], truncated_name,
		                                       refnum_str, format, win->refnum);

		if (line_changed) {
			/* Clear line first with clrtoeol (no full panel clear!) */
			term_set_color(tw, ATTR_RESET);
			term_move(tw, 0, row);
			term_clrtoeol(tw);

			/* Draw the new content */
			draw_str_themed_2params(tw, 0, row, wctx, format,
			                        refnum_str, truncated_name, width - 1);

			/* Update cache */
			sp_cache_line_update(&cache->lines[row], truncated_name,
			                      refnum_str, format, win->refnum);
			lines_changed++;
		}

		g_free(truncated_name);
		row++;
		new_count++;
	}

	/* Clear ALL remaining lines below content (not just cached ones) */
	{
		int i;
		for (i = new_count; i < height; i++) {
			/* Free cache entry if it existed */
			if (i < cache->count) {
				sp_cache_line_free(&cache->lines[i]);
			}
			/* Always clear the line on screen */
			sp_clear_line(tw, i, width);
			lines_changed++;
		}
	}

	/* Update cache metadata */
	cache->count = new_count;
	cache->scroll_offset = skip;
	cache->panel_height = height;
	cache->panel_width = width;

	/* Clean up */
	free_sorted_window_list(sort_list);

	/* the border (the panel's last column) is the theme's
	   {window_border}, drawn by draw_panel_borders() after the panels */

	/* Scroll markers in the column next to the border */
	lines_changed += draw_scroll_markers(tw, wctx, width - 2, 0, height, has_more_above,
	                                     has_more_below);

	/* Only mark dirty if something changed */
	if (lines_changed > 0) {
		irssi_set_dirty();
	}
}

/* Nick comparison function for case-insensitive sorting - moved to activity module */

/* Per-channel recent speaker tracking for nicklist_sort = activity */
static GHashTable *nick_activity_by_chan = NULL;

typedef struct {
	const char *nick_prefix;
	GHashTable *activity_map;
	gint64 cutoff_us;
} NICK_SORT_CTX;

static void record_nick_spoke(SERVER_REC *server, const char *target, const char *nick)
{
	CHANNEL_REC *ch;
	GHashTable *map;
	char *low;
	gint64 *ts;
	gint64 now;

	if (nick_activity_by_chan == NULL || server == NULL || target == NULL || nick == NULL ||
	    *nick == '\0')
		return;
	ch = channel_find(server, target);
	if (ch == NULL)
		return;
	map = g_hash_table_lookup(nick_activity_by_chan, ch);
	if (map == NULL) {
		map = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
		g_hash_table_insert(nick_activity_by_chan, ch, map);
	}
	now = g_get_monotonic_time();
	/* Bound per-channel table size on long-running channels by pruning expired entries */
	if (g_hash_table_size(map) > 256) {
		int timeout_s = settings_get_int("nicklist_activity_timeout");
		gint64 cutoff = now - (gint64) (timeout_s > 0 ? timeout_s : 0) * G_USEC_PER_SEC;
		GHashTableIter iter;
		gpointer k, v;

		g_hash_table_iter_init(&iter, map);
		while (g_hash_table_iter_next(&iter, &k, &v)) {
			if (*(gint64 *) v < cutoff)
				g_hash_table_iter_remove(&iter);
		}
		if (g_hash_table_size(map) > 512)
			g_hash_table_remove_all(map);
	}
	low = g_ascii_strdown(nick, -1);
	ts = g_new(gint64, 1);
	*ts = now;
	g_hash_table_replace(map, low, ts);
}

static void sig_nick_act_public(SERVER_REC *server, const char *msg, const char *nick,
                                const char *address, const char *target)
{
	(void) msg;
	(void) address;
	record_nick_spoke(server, target, nick);
}

static void sig_nick_act_action(SERVER_REC *server, const char *msg, const char *nick,
                                const char *address, const char *target)
{
	(void) msg;
	(void) address;
	record_nick_spoke(server, target, nick);
}

static void sig_nick_act_channel_destroyed(CHANNEL_REC *ch)
{
	if (nick_activity_by_chan != NULL && ch != NULL)
		g_hash_table_remove(nick_activity_by_chan, ch);
}

static gint64 nick_recent_ts(GHashTable *map, const char *nick, gint64 cutoff_us)
{
	char *low;
	gint64 *ts;
	gint64 val = 0;

	if (map == NULL || nick == NULL)
		return 0;
	low = g_ascii_strdown(nick, -1);
	ts = g_hash_table_lookup(map, low);
	if (ts != NULL && *ts >= cutoff_us)
		val = *ts;
	g_free(low);
	return val;
}

static int nick_display_compare_activity(gconstpointer a, gconstpointer b, gpointer user_data)
{
	const NICK_REC *na = a;
	const NICK_REC *nb = b;
	const NICK_SORT_CTX *ctx = user_data;
	gint64 ta, tb;

	ta = nick_recent_ts(ctx->activity_map, na != NULL ? na->nick : NULL, ctx->cutoff_us);
	tb = nick_recent_ts(ctx->activity_map, nb != NULL ? nb->nick : NULL, ctx->cutoff_us);
	if (ta != tb)
		return ta > tb ? -1 : 1;
	return nicklist_compare((NICK_REC *) na, (NICK_REC *) nb, ctx->nick_prefix);
}

/* Wrapper for nicklist_compare to work with g_slist_sort_with_data */
static gint nick_display_compare_with_server(gconstpointer a, gconstpointer b, gpointer user_data)
{
	const NICK_REC *nick_a = a;
	const NICK_REC *nick_b = b;
	const char *nick_prefix = user_data;

	return nicklist_compare((NICK_REC *) nick_a, (NICK_REC *) nick_b, nick_prefix);
}

/* Get format and prefix string for a nick based on their highest privilege */
static void get_nick_format_and_prefix(NICK_REC *nick, int *format, const char **prefix_str)
{
	char prefix = nick->prefixes[0];

	switch (prefix) {
	case '~': /* Owner */
		*format = TXT_SIDEPANEL_NICK_OWNER_STATUS;
		*prefix_str = "~";
		break;
	case '&': /* Admin */
		*format = TXT_SIDEPANEL_NICK_ADMIN_STATUS;
		*prefix_str = "&";
		break;
	case '@': /* Operator */
		*format = TXT_SIDEPANEL_NICK_OP_STATUS;
		*prefix_str = "@";
		break;
	case '%': /* Half-op */
		*format = TXT_SIDEPANEL_NICK_HALFOP_STATUS;
		*prefix_str = "%";
		break;
	case '+': /* Voice */
		*format = TXT_SIDEPANEL_NICK_VOICE_STATUS;
		*prefix_str = "+";
		break;
	default: /* Regular user */
		*format = TXT_SIDEPANEL_NICK_NORMAL_STATUS;
		*prefix_str = "";
		break;
	}
}

static SP_RIGHT_BAND *right_band_new(void)
{
	SP_RIGHT_BAND *band = g_new0(SP_RIGHT_BAND, 1);

	band->cache = sp_cache_create();
	return band;
}

static void right_band_free(SP_RIGHT_BAND *band)
{
	if (band == NULL)
		return;
	g_slist_free(band->order);
	sp_cache_free(band->cache);
	g_free(band);
}

void sp_right_bands_free(SP_MAINWIN_CTX *ctx)
{
	guint i;

	if (ctx == NULL || ctx->right_bands == NULL)
		return;
	for (i = 0; i < ctx->right_bands->len; i++)
		right_band_free(ctx->right_bands->pdata[i]);
	g_ptr_array_free(ctx->right_bands, TRUE);
	ctx->right_bands = NULL;
}

/* Forget every line the right panel's bands drew (and the rows between
   them): they are drawn again in full the next time. */
void sp_right_caches_clear(SP_MAINWIN_CTX *ctx)
{
	guint i;

	if (ctx == NULL)
		return;
	for (i = 0; ctx->right_bands != NULL && i < ctx->right_bands->len; i++) {
		SP_RIGHT_BAND *band = ctx->right_bands->pdata[i];
		sp_cache_clear(band->cache);
	}
	ctx->right_gaps_dirty = TRUE;
}

/* A window that is gone is shown by no band (a click there must not reach
   it before the next draw). */
void sp_right_bands_forget_window(WINDOW_REC *window)
{
	SP_MAINWIN_CTX *ctx = sp_get_ctx(FALSE);
	guint i;

	for (i = 0; ctx != NULL && ctx->right_bands != NULL && i < ctx->right_bands->len; i++) {
		SP_RIGHT_BAND *band = ctx->right_bands->pdata[i];
		if (band->window == window) {
			band->window = NULL;
			band->item = NULL;
			sp_cache_clear(band->cache);
		}
	}
}

/* The band over row ROW of the right panel (0 = its top row), NULL for a
   row between two bands. */
SP_RIGHT_BAND *sp_right_band_at(SP_MAINWIN_CTX *ctx, int row)
{
	guint i;

	for (i = 0; ctx != NULL && ctx->right_bands != NULL && i < ctx->right_bands->len; i++) {
		SP_RIGHT_BAND *band = ctx->right_bands->pdata[i];
		if (row >= band->y && row < band->y + band->h)
			return band;
	}
	return NULL;
}

/* The bands for the main windows as they are now. A band keeps its scroll
   position with the window it showed (or, as many bands as before, the
   band at the same place - one main window keeps it whatever it shows, as
   before the bands); its cached lines only with the same rows, window
   and item: the cache does not know whose nicks it holds. */
static void sync_right_bands(SP_MAINWIN_CTX *ctx)
{
	GArray *rows = sp_right_band_rows();
	GPtrArray *old = ctx->right_bands;
	GPtrArray *bands = g_ptr_array_new();
	gboolean moved;
	guint i, j;

	moved = old == NULL || old->len != rows->len;
	for (i = 0; i < rows->len; i++) {
		SP_BAND_ROWS *r = &g_array_index(rows, SP_BAND_ROWS, i);
		WINDOW_REC *win = r->mw->active;
		WI_ITEM_REC *item = win != NULL ? win->active : NULL;
		SP_RIGHT_BAND *band = NULL;
		int y = r->y - ctx->right_y;
		int h = r->bottom - r->y + 1;

		/* inside the panel (they are, it covers all of them) */
		if (y < 0) {
			h += y;
			y = 0;
		}
		if (y + h > ctx->right_h)
			h = ctx->right_h - y;
		if (h <= 0)
			continue;

		for (j = 0; old != NULL && j < old->len && band == NULL && win != NULL; j++) {
			SP_RIGHT_BAND *b = old->pdata[j];
			if (b != NULL && b->window == win) {
				band = b;
				old->pdata[j] = NULL;
			}
		}
		if (band == NULL && old != NULL && old->len == rows->len && old->pdata[i] != NULL) {
			band = old->pdata[i];
			old->pdata[i] = NULL;
		}
		if (band == NULL) {
			band = right_band_new();
			moved = TRUE;
		}
		if (band->y != y || band->h != h)
			moved = TRUE;
		if (band->y != y || band->h != h || band->window != win || band->item != item)
			sp_cache_clear(band->cache);
		band->y = y;
		band->h = h;
		band->window = win;
		band->item = item;
		g_ptr_array_add(bands, band);
	}
	if (old != NULL) {
		for (j = 0; j < old->len; j++)
			right_band_free(old->pdata[j]);
		g_ptr_array_free(old, TRUE);
	}
	ctx->right_bands = bands;
	if (moved)
		ctx->right_gaps_dirty = TRUE;
	g_array_free(rows, TRUE);
}

/* Draw one band: the nicks of its window's channel from its first row,
   the rest of its rows empty; all of it empty when the window is no
   channel. Returns the number of rows (and markers) drawn. */
static int draw_right_band(SP_MAINWIN_CTX *ctx, SP_RIGHT_BAND *band, int width)
{
	TERM_WINDOW *tw = ctx->right_tw;
	WINDOW_REC *aw = band->window;
	SP_PANEL_CACHE *cache = band->cache;
	int top = band->y;
	int height;
	int skip = 0;
	int index;
	int row;
	gboolean full_redraw;
	int new_count;
	int lines_changed = 0;
	int total_items;
	int max_scroll;
	gboolean has_more_above = FALSE;
	gboolean has_more_below = FALSE;

	/* the row cache has a fixed size: rows below it stay empty */
	height = MIN(band->h, SP_CACHE_MAX_LINES);
	index = 0;
	row = 0;
	new_count = 0;
	total_items = 0;

	/* Check if we need full redraw (dimensions or scroll changed) */
	full_redraw = sp_cache_needs_full_redraw(cache, height, width, skip);

	/* Free previous order list */
	if (band->order) {
		g_slist_free(band->order);
		band->order = NULL;
	}

	/* No channel = no nicks: every row of the band empty (they may hold
	   the nicks of the window that was there before), once */
	if (!aw || !aw->active || !aw->active->visible_name ||
	    !IS_CHANNEL(aw->active) || CHANNEL(aw->active)->server == NULL) {
		int i;

		band->scroll_offset = 0;
		if (!cache->blank || cache->panel_height != height ||
		    cache->panel_width != width) {
			for (i = 0; i < height; i++)
				sp_clear_line(tw, top + i, width);
			lines_changed = height;
		}
		for (i = 0; i < cache->count; i++)
			sp_cache_line_free(&cache->lines[i]);
		cache->count = 0;
		cache->scroll_offset = 0;
		cache->panel_height = height;
		cache->panel_width = width;
		cache->marker_above = cache->marker_below = FALSE;
		cache->blank = TRUE;
		return lines_changed;
	}
	cache->blank = FALSE;

	{
		CHANNEL_REC *ch = CHANNEL(aw->active);
		SERVER_REC *server = ch->server;
		GSList *nicks = nicklist_getnicks(ch);
		GSList *sorted_nicks;
		GSList *cur;
		NICK_REC *nick;
		char *truncated_nick;
		int format;
		const char *prefix_str;
		const char *nick_prefix;
		/* Calculate available width for nick display: panel width
		 * - 1 (start position) - 1 (status) - 1 (themes may put a space
		 * before the status) - 1 (outer column, for the scroll markers) */
		int nick_max_width = MAX(1, width - 4);

		/* Get nick prefix order from server (from ISUPPORT PREFIX) */
		nick_prefix = server->get_nick_flags ? server->get_nick_flags(server) : NULL;
		if (!nick_prefix || *nick_prefix == '\0')
			nick_prefix = "~&@%+"; /* fallback for servers without PREFIX */

		/* Sort all nicks in-place (nicklist_getnicks already returns a new GSList) */
		if (settings_get_choice("nicklist_sort") == 1 && nick_activity_by_chan != NULL) {
			NICK_SORT_CTX sctx;
			int timeout_s = settings_get_int("nicklist_activity_timeout");
			if (timeout_s < 0)
				timeout_s = 0;
			sctx.nick_prefix = nick_prefix;
			sctx.activity_map = g_hash_table_lookup(nick_activity_by_chan, ch);
			sctx.cutoff_us =
			    g_get_monotonic_time() - (gint64) timeout_s * G_USEC_PER_SEC;
			sorted_nicks = g_slist_sort_with_data(
			    nicks, (GCompareDataFunc) nick_display_compare_activity, &sctx);
		} else {
			sorted_nicks = g_slist_sort_with_data(
			    nicks, (GCompareDataFunc) nick_display_compare_with_server,
			    (gpointer) nick_prefix);
		}

		/* Count total nicks and clamp scroll offset */
		total_items = g_slist_length(sorted_nicks);

		/* Calculate max scroll offset - at least one item must be visible */
		max_scroll = MAX(0, total_items - 1);

		/* Clamp scroll offset */
		if (band->scroll_offset > max_scroll)
			band->scroll_offset = max_scroll;

		skip = band->scroll_offset;

		/* Force full redraw if cache was cleared (e.g., after switching from non-channel window)
		 * This fixes the bug where nicklist stays empty when returning from DCC chat */
		if (cache->count == 0 && total_items > 0)
			full_redraw = TRUE;

		/* Check if we have more content above/below */
		has_more_above = (skip > 0);
		has_more_below = (total_items > skip + height);
		sp_cache_update_markers(cache, height, has_more_above, has_more_below);

		/* Render sorted nicks with differential rendering */
		for (cur = sorted_nicks; cur; cur = cur->next) {
			gboolean line_changed;
			int nick_hash;

			nick = cur->data;
			if (!nick || !nick->nick)
				continue;

			/* Use prepend (O(1)) instead of append (O(n)) - will reverse at end */
			band->order = g_slist_prepend(band->order, nick);

			if (index++ < skip)
				continue;
			if (row >= height)
				continue;

			/* Get appropriate format and prefix for this nick */
			get_nick_format_and_prefix(nick, &format, &prefix_str);

			truncated_nick = truncate_nick_for_sidepanel(nick->nick, nick_max_width);

			/* Use pointer as hash for nick identity (unique per channel) */
			nick_hash = GPOINTER_TO_INT(nick);

			/* Check if this line changed from cache */
			line_changed = full_redraw ||
			               row >= cache->count ||
			               !sp_cache_line_matches(&cache->lines[row], truncated_nick,
			                                       prefix_str, format, nick_hash);

			if (line_changed) {
				/* Clear line first with clrtoeol (no full panel clear!) */
				term_set_color(tw, ATTR_RESET);
				term_move(tw, 0, top + row);
				term_clrtoeol(tw);

				/* Draw the new content */
				draw_str_themed_2params(tw, 1, top + row, aw, format,
				                        prefix_str, truncated_nick, width - 1);

				/* Update cache */
				sp_cache_line_update(&cache->lines[row], truncated_nick,
				                      prefix_str, format, nick_hash);
				lines_changed++;
			}

			g_free(truncated_nick);
			row++;
			new_count++;
		}

		/* Reverse to get correct order (we used prepend for performance) */
		band->order = g_slist_reverse(band->order);

		g_slist_free(sorted_nicks);
	}

	/* Clear ALL remaining lines below content (not just cached ones) */
	{
		int i;
		for (i = new_count; i < height; i++) {
			/* Free cache entry if it existed */
			if (i < cache->count) {
				sp_cache_line_free(&cache->lines[i]);
			}
			/* Always clear the line on screen */
			sp_clear_line(tw, top + i, width);
			lines_changed++;
		}
	}

	/* Update cache metadata */
	cache->count = new_count;
	cache->scroll_offset = skip;
	cache->panel_height = height;
	cache->panel_width = width;

	/* Scroll markers in the outer (right) column: column 1, right after the
	 * border, is the nick's mode prefix - a marker there read as part of the
	 * nick (e.g. "vKnut") */
	lines_changed += draw_scroll_markers(tw, aw, width - 1, top, height, has_more_above,
	                                     has_more_below);
	return lines_changed;
}

/* The right panel: a band for every row of main windows (with one main
 * window, one band over all the panel's rows), the rows between bands -
 * the statusbars of the rows above - empty, the border along all of it. */
void draw_right_contents(SP_MAINWIN_CTX *ctx)
{
	TERM_WINDOW *tw;
	int height;
	int width;
	int lines_changed = 0;
	guint i;

	if (!ctx)
		return;
	tw = ctx->right_tw;
	if (!tw)
		return;

	height = MIN(ctx->right_h, SP_CACHE_MAX_LINES);
	width = ctx->right_w;

	sync_right_bands(ctx);
	for (i = 0; i < ctx->right_bands->len; i++)
		lines_changed += draw_right_band(ctx, ctx->right_bands->pdata[i], width);

	if (ctx->right_gaps_dirty) {
		int y;

		for (y = 0; y < height; y++) {
			if (sp_right_band_at(ctx, y) == NULL) {
				sp_clear_line(tw, y, width);
				lines_changed++;
			}
		}
		ctx->right_gaps_dirty = FALSE;
	}

	/* Only mark dirty if something changed */
	if (lines_changed > 0) {
		irssi_set_dirty();
	}
}

/* The panels are laid out (sp_layout_panels: it may create or destroy
   them, e.g. the right one for a window that is no channel) before they
   are drawn - once for the screen, not once for each main window. */
void redraw_all(void)
{
	SP_MAINWIN_CTX *ctx;

	if (!mainwindows)
		return;

	/* Freeze terminal updates to prevent flicker */
	term_refresh_freeze();

	sp_layout_panels();
	ctx = sp_get_ctx(FALSE);
	if (ctx != NULL) {
		draw_left_contents(ctx);
		if (ctx->right_tw && ctx->right_h > 0)
			draw_right_contents(ctx);
		draw_panel_borders();
		irssi_set_dirty();
	}

	/* Thaw and flush all updates at once */
	term_refresh_thaw();
}

void redraw_right_panels_only(const char *event_name)
{
	SP_MAINWIN_CTX *ctx;

	(void) event_name; /* unused */

	/* Safety check: ensure mainwindows is initialized */
	if (!mainwindows)
		return;

	term_refresh_freeze();
	sp_layout_panels();
	ctx = sp_get_ctx(FALSE);
	if (ctx != NULL && ctx->right_tw && ctx->right_h > 0) {
		draw_right_contents(ctx);
		draw_panel_borders();
		irssi_set_dirty();
	}
	term_refresh_thaw();
}

void redraw_left_panels_only(const char *event_name)
{
	SP_MAINWIN_CTX *ctx;

	(void) event_name; /* unused */

	/* Safety check: ensure mainwindows is initialized */
	if (!mainwindows)
		return;

	ctx = sp_get_ctx(FALSE);
	/* Only redraw left panel if it exists and is visible */
	if (ctx == NULL || !ctx->left_tw || ctx->left_h <= 0)
		return;

	term_refresh_freeze();
	sp_layout_panels();
	if (ctx->left_tw && ctx->left_h > 0) {
		draw_left_contents(ctx);
		/* Update borders as activity colors may have changed */
		draw_panel_borders();
		irssi_set_dirty();
	}
	term_refresh_thaw();
}

/* Forget what the panels drew: after the screen was cleared (full redraw,
   /REDRAW) the cached lines no longer exist on the terminal, and comparing
   against them skipped every line - the panels stayed blank, or kept an old
   line (a nick that had already left). */
void sidepanels_invalidate_caches(void)
{
	SP_MAINWIN_CTX *ctx = sp_get_ctx(FALSE);

	if (ctx == NULL)
		return;
	sp_cache_clear(ctx->left_cache);
	sp_right_caches_clear(ctx);
}

void redraw_both_panels_only(const char *event_name)
{
	SP_MAINWIN_CTX *ctx;
	gboolean needs_redraw = FALSE;

	(void) event_name; /* unused */

	/* Safety check: ensure mainwindows is initialized */
	if (!mainwindows)
		return;

	term_refresh_freeze();

	/* ALWAYS lay out first - it may create/destroy panels based on the
	 * current window type (channel vs DCC/query). This fixes the bug where
	 * nicklist stays empty when returning from DCC chat window. */
	sp_layout_panels();
	ctx = sp_get_ctx(FALSE);
	if (ctx != NULL) {
		if (ctx->left_tw && ctx->left_h > 0) {
			draw_left_contents(ctx);
			needs_redraw = TRUE;
		}
		if (ctx->right_tw && ctx->right_h > 0) {
			draw_right_contents(ctx);
			needs_redraw = TRUE;
		}
		/* Update borders if any panel was redrawn */
		if (needs_redraw) {
			draw_panel_borders();
			irssi_set_dirty();
		}
	}

	term_refresh_thaw();
}

/* Batching system for efficient redraws (adaptive under netsplit/flood bursts) */
static gint64 last_batch_us = 0;
static int batch_burst_count = 0;

static gboolean batched_redraw_timeout(gpointer data)
{
	const char *event_name = (const char *) data;

	redraw_both_panels_only(event_name);
	redraw_pending = FALSE;
	redraw_timer_tag = -1;
	last_batch_us = g_get_monotonic_time();
	batch_burst_count = 0;
	return FALSE; /* Don't repeat */
}

void schedule_batched_redraw(const char *event_name)
{
	int delay;

	if (redraw_pending) {
		batch_burst_count++;
		return;
	}

	redraw_pending = TRUE;
	delay = redraw_batch_timeout;
	if (last_batch_us != 0 && (g_get_monotonic_time() - last_batch_us) < 100000) {
		/* Rapid successive events (e.g. netsplit/mass join): widen batch window */
		delay = 35;
	}
	redraw_timer_tag = g_timeout_add(delay, batched_redraw_timeout, (gpointer) event_name);
}

void sidepanels_render_init(void)
{
	redraw_pending = FALSE;
	redraw_timer_tag = -1;
	settings_add_choice("lookandfeel", "nicklist_sort", 0, "rank;activity");
	settings_add_int("lookandfeel", "nicklist_activity_timeout", 1800);
	nick_activity_by_chan = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL,
	                                              (GDestroyNotify) g_hash_table_destroy);
	signal_add("message public", (SIGNAL_FUNC) sig_nick_act_public);
	signal_add("message irc action", (SIGNAL_FUNC) sig_nick_act_action);
	signal_add("channel destroyed", (SIGNAL_FUNC) sig_nick_act_channel_destroyed);
}

void sidepanels_render_deinit(void)
{
	signal_remove("message public", (SIGNAL_FUNC) sig_nick_act_public);
	signal_remove("message irc action", (SIGNAL_FUNC) sig_nick_act_action);
	signal_remove("channel destroyed", (SIGNAL_FUNC) sig_nick_act_channel_destroyed);
	if (nick_activity_by_chan != NULL) {
		g_hash_table_destroy(nick_activity_by_chan);
		nick_activity_by_chan = NULL;
	}
	if (redraw_timer_tag != -1) {
		g_source_remove(redraw_timer_tag);
		redraw_timer_tag = -1;
	}
	redraw_pending = FALSE;
}
