#ifndef IRSSI_E2E_PROTO_H
#define IRSSI_E2E_PROTO_H

/*
 The RPE2E protocol on an in-memory keyring (e2e-keyring.h): identity,
 key exchange (KEYREQ / KEYRSP / REKEY), trust decisions, the outbound
 gate and the decryption of incoming messages - rpe2e.pl's logic without
 irssi. Loading, saving and printing are the caller's.

 Contexts: a channel name, or "@ident@host" for a query. Outgoing DM keys
 and the config of a query are keyed by the PEER's handle ("@<peer>"),
 incoming DM sessions by OUR handle ("@<own>", recipient-keyed, see
 repartee's docs/rpe2e-dm-addendum.md).

 Networks (e2e-scope.h): a parameter named ctx is a STORAGE context,
 "<label>\x1f<wire>" - keyring keys and "channel" members are built from
 it as it is. Everything on the wire (c=, the AAD, the HKDF info of a
 wrap, what is signed) is the bare e2e_ctx_wire(ctx). The handlers and
 the gate take the network (const E2E_NET *) and find the storage
 context with e2e_ctx_lookup / e2e_ctx_find (old rows used in place);
 only the gate takes old rows over (e2e_ctx_resolve), for a line it
 encrypts. An old unscoped context
 that may not be used there (BLOCKED) is treated as E2E off by the
 handlers and refused by the gate. A NULL net is the behaviour before the
 scope: every context as it is.
*/

#include "e2e-json.h"
#include "e2e-scope.h"
#include "e2e-wire.h"

#define E2E_KEYREQ_MIN_INTERVAL         30
/* automatic KEYREQs of all senders together: at most BURST per WINDOW s */
#define E2E_AUTO_KEYREQ_BURST           3
#define E2E_AUTO_KEYREQ_WINDOW          10
/* every handshake NOTICE sent by ourselves, of anyone, per WINDOW s */
#define E2E_HANDSHAKE_CEILING           10
/* requests of people the user did not confirm that store something or
   are answered, all together, per WINDOW s */
#define E2E_INBOUND_BURST               5
#define E2E_KEYREQ_INBOUND_MIN_INTERVAL 10
/* handshakes of one sender of each kind, for any context, read per
   E2E_KEYREQ_INBOUND_MIN_INTERVAL s: room for a peer in many shared
   channels, not for one that names a new context with every NOTICE.
   KEYRSPs and REKEYs come in bursts across all the channels shared with
   a peer (the answers to our requests after a rejoin, a rotation): they
   get more, and act only on our own pending request or a session we hold */
#define E2E_HANDSHAKE_SENDER_MAX        16
#define E2E_HANDSHAKE_SENDER_MAX_REPLY  64
#define E2E_PENDING_KEYREQ_TTL          120
/* growth limits of what anyone can make us store */
#define E2E_MAX_PENDING_INBOUND         64
/* all networks together */
#define E2E_MAX_PENDING_INBOUND_ALL     (4 * E2E_MAX_PENDING_INBOUND)
#define E2E_MAX_UNACCEPTED_PEERS        256
#define E2E_MAX_PENDING_OUT             256
#define E2E_MAX_TRUST_CHANGES           128
#define E2E_MAX_SEEN_REKEYS             1024
/* seconds the key a REKEY replaced still opens chunks */
#define E2E_PREV_KEY_GRACE              120

/* seconds since the epoch; tests replace it */
extern gint64 (*e2e_now)(void);
/* the e2e_bot_bypass setting: channel lines that look like bot commands
   ('.' or '!' and a letter) go out in clear text where E2E is on (as
   rpe2e.pl did); FALSE (the default): encrypted like any other line */
extern gboolean e2e_bot_bypass;

typedef struct {
	unsigned char pk[32];
	unsigned char sk[64];	/* seed || pk, as libsodium and keyring.json */
	unsigned char fp[16];
	char fp_hex[33];
} E2E_IDENTITY;

/* The keyring's identity. A missing one is created into kr when create is
   set (*created tells; the caller saves). A damaged one is an error, never
   replaced. */
gboolean e2e_identity_get(E2E_JSON *kr, E2E_IDENTITY *id, gboolean create,
                          gboolean *created, char **error);
void e2e_identity_wipe(E2E_IDENTITY *id);
char *e2e_fingerprint_hex(const unsigned char pk[32]);

/* "at most once per interval seconds" per key, expired stamps pruned once
   the map holds more than 256 - at most once a second, so a map full of
   fresh stamps is not scanned again at every call */
GHashTable *e2e_stamps_new(void);
gboolean e2e_stamp_allow(GHashTable *stamps, const char *key, int interval);

/* ---- keyring lookups ---- */
gboolean e2e_ctx_enabled(const E2E_JSON *kr, const char *ctx);
/* the newest peer seen with this nick (case-insensitive): its handle */
const char *e2e_find_handle_by_nick(const E2E_JSON *kr, const char *nick);
/* the peer whose last handle this is: its fingerprint (hex), and *peer */
const char *e2e_find_peer_by_handle(const E2E_JSON *kr, const char *handle, E2E_JSON **peer);
/* rpe2e.pl's _glob_match_ci: * and ?, ASCII case-insensitive */
gboolean e2e_glob_match(const char *pattern, const char *text);
gboolean e2e_autotrust_matches(const E2E_JSON *kr, const char *handle, const char *ctx);
/* the outgoing key of ctx; a new one when there is none or a rotation is
   due (*rotated). FALSE when a stored key is damaged. */
gboolean e2e_outgoing_key(E2E_JSON *kr, const char *ctx, unsigned char key[32],
                          gboolean *rotated, gboolean *generated);

/* ---- key exchange ---- */

/* "\001RPEE2E KEYREQ ...\001"; NULL and *error (e.g. "key exchange already
   pending for ...") */
char *e2e_build_keyreq(E2E_JSON *kr, const E2E_IDENTITY *id, const char *ctx,
                       const char *handle, char **error);
char *e2e_build_keyrsp_for_req(E2E_JSON *kr, const E2E_IDENTITY *id, const char *ctx,
                               const char *sender_handle, const unsigned char req_pub[32],
                               const unsigned char req_eph[32]);
char *e2e_build_rekey(const E2E_IDENTITY *id, const char *ctx,
                      const unsigned char peer_pk[32], const unsigned char new_key[32]);

/* An incoming KEYREQ: *rsp (KEYRSP to send) and *reciprocal (our own
   KEYREQ back) when they are due; both NULL when it is ignored or waits
   for /e2e accept (then pending_inbound has it). outgoing_stamps is the
   30 s limiter of KEYREQs we send. */
void e2e_handle_keyreq(E2E_JSON *kr, const E2E_IDENTITY *id, GHashTable *outgoing_stamps,
                       const E2E_NET *net, const char *sender_handle, const char *nick,
                       const char *body, const char *own_handle, char **rsp, char **reciprocal);
/* the pending_inbound key a KEYREQ from sender for wire waits under on
   net, as e2e_handle_keyreq stores it; NULL when it cannot wait there */
char *e2e_pending_inbound_key(const E2E_JSON *kr, const E2E_NET *net, const char *sender,
                              const char *wire);
/* TRUE when a session was installed */
gboolean e2e_handle_keyrsp(E2E_JSON *kr, const E2E_NET *net, const char *sender_handle,
                           const char *nick, const char *body);
gboolean e2e_handle_rekey(E2E_JSON *kr, const E2E_IDENTITY *id, const E2E_NET *net,
                          const char *sender_handle, const char *nick, const char *body);
/* "at most once per 10 s" for each kind of handshake, sender and context */
gboolean e2e_handshake_allow(GHashTable *stamps, E2E_HS_TYPE type, const char *sender,
                             const char *ctx);
/* and at most E2E_HANDSHAKE_SENDER_MAX KEYREQs, E2E_HANDSHAKE_SENDER_MAX_REPLY
   KEYRSPs and as many REKEYs per 10 s from sender (the caller puts the
   network in it), whatever the context: the context is the sender's to
   choose. budgets: e2e_stamps_new() */
gboolean e2e_handshake_sender_allow(GHashTable *budgets, E2E_HS_TYPE type, const char *sender);

/* ---- trust decisions of the user ---- */

/* the session row holds a real key (32 bytes, not all zero) */
gboolean e2e_session_has_key(const E2E_JSON *row);
/* handle may receive our key for ctx: /e2e accept, autotrust or auto-accept
   mode said so for this fingerprint ("accepted" in the keyring) */
gboolean e2e_peer_accepted(const E2E_JSON *kr, const char *handle, const char *ctx,
                           const char *fp_hex);
/* the incoming session handle|ctx (fingerprint fp) is of a peer the user
   accepted - for a DM session ("@<own>") the acceptance of "@<handle>" */
gboolean e2e_session_accepted(const E2E_JSON *kr, const char *handle, const char *ctx,
                              const char *fp);
/* the keys REKEYs replaced whose grace is over go (their nodes wiped);
   how many */
guint e2e_prune_prev_keys(E2E_JSON *kr);
/* key requests waiting for /e2e accept longer than E2E_PENDING_INBOUND_TTL
   go, with the keyless session row stored with them; how many */
#define E2E_PENDING_INBOUND_TTL (24 * 3600)
guint e2e_prune_old_requests(E2E_JSON *kr);
/* Once per keyring (the member E2E_CONFIRM_MIGRATED marks it): the keys
   trusted in a keyring of an erssi before 2026.10.3 or of rpe2e.pl count
   as confirmed - their owners were trusted before the caps knew the
   difference. An export carries the marker, and an import always sets
   it: an import never makes a key confirmed. TRUE when it ran (the
   caller saves). */
#define E2E_CONFIRM_MIGRATED "confirmed_migrated"
gboolean e2e_migrate_confirmed(E2E_JSON *kr);
/* our pending KEYREQs to handle for the bare context wire go (they
   were never sent): on any network; how many */
guint e2e_forget_keyreq_wire(E2E_JSON *kr, const char *wire, const char *handle);
/* our pending KEYREQ of ctx to handle goes (it was not sent) */
void e2e_forget_keyreq(E2E_JSON *kr, const char *ctx, const char *handle);
/* the key at handle is one the user confirmed (/e2e accept, autotrust,
   reverify, unrevoke, an exchange the user started) */
gboolean e2e_handle_confirmed(const E2E_JSON *kr, const char *handle);
/* how many addresses keys known as nick (ASCII case) are at */
guint e2e_nick_addresses(const E2E_JSON *kr, const char *nick);
/* our pending KEYREQ of ctx to handle is one the user started
   (/e2e handshake, /e2e reverify): its answer confirms the key */
void e2e_mark_user_keyreq(E2E_JSON *kr, const char *ctx, const char *handle);
/* the ident@host of every "@<handle>" config with E2E on that belongs to
   nick (its "nick" member, or a peer last seen as nick there), of net:
   its own configs and old unscoped ones that none of its own hides */
GPtrArray *e2e_dm_configs_of(const E2E_JSON *kr, const E2E_NET *net, const char *nick);
/* what e2e_dm_configs_of and e2e_enabled_dm_elsewhere read of kr, and
   nothing else: the channel and query configs, and each peer's last
   handle and nick - no key, so it can be kept for every message */
E2E_JSON *e2e_dm_view(const E2E_JSON *kr);
/* /e2e off in the query with nick (live: its ident@host now, or NULL):
   the "@<handle>" contexts to turn off - bare, the caller finds them on
   its network */
GPtrArray *e2e_query_off_targets(const E2E_JSON *kr, const E2E_NET *net, const char *nick,
                                 const char *live);
/* some "accepted" row is for this fingerprint - a damaged one
   (e2e_dm_row_foreign) does not count */
gboolean e2e_fingerprint_accepted(const E2E_JSON *kr, const char *fp_hex);
/* /e2e revoke, decline, forget: handle no longer gets our key for ctx */
void e2e_forget_acceptance(E2E_JSON *kr, const char *handle, const char *ctx);
/* the same, and handle is no recipient of our key for ctx any more (no
   REKEY reaches them): TRUE when they had it - accepted or a recipient.
   Our key is not rotated (as in repartee): what they hold reads our
   messages there until it rotates (/e2e revoke, /e2e rotate). */
/* /e2e decline of handle in ctx: its incoming session there is revoked;
   where there is none yet, a revoked row without a key (of the declined
   key fp_hex, "" when it is not known) stands in for it, so that neither
   their next message or request nor the answer to a request of ours
   makes one trusted */
/* With net, the sessions of the same channel spelt otherwise there (as
   every server of its CASEMAPPING takes them, e2e_casefold_narrow()) are
   revoked as well; /e2e accept, unrevoke or handshake in a spelling then
   trust that one again. */
void e2e_decline_session(E2E_JSON *kr, const E2E_NET *net, const char *handle, const char *ctx,
                         const char *fp_hex);
gboolean e2e_stop_giving_key(E2E_JSON *kr, const char *handle, const char *ctx);

typedef enum {
	E2E_ACCEPT_SENT,	/* a pending request answered: *rsp (and *reciprocal) */
	E2E_ACCEPT_TRUSTED,	/* no pending request: the session with a key trusted */
	E2E_ACCEPT_NO_KEY,	/* only a session without a real key: nothing changed */
	E2E_ACCEPT_NOTHING,	/* neither a pending request nor a session */
	E2E_ACCEPT_DAMAGED,	/* the pending request does not decode */
	E2E_ACCEPT_FAILED,	/* the KEYRSP could not be built */
	E2E_ACCEPT_NOT_PEER,	/* ctx is a query of another address than handle
				   (or no address): nothing changed - our key
				   for that query goes to its own peer only */
	E2E_ACCEPT_SELF		/* the key offered as the peer's is our own
				   identity key (a reflection): nothing changed -
				   a session with ourselves is never made */
} E2E_ACCEPT_RESULT;

/* /e2e accept: handle and ctx as in pending_inbound; own_ctx is "@<own>"
   for a query (where its DM session lives), else NULL */
E2E_ACCEPT_RESULT e2e_accept(E2E_JSON *kr, const E2E_IDENTITY *id, const char *handle,
                             const char *ctx, const char *own_ctx, const char *own_handle,
                             char **rsp, char **reciprocal);
/* a row "<handle>|<ctx>" of a query context ctx that is not handle's own
   ("@" + handle): damaged (rpe2e.pl stored another person's request for
   a query, and /e2e accept then accepted it). Such a row gets nothing:
   no KEYRSP, no REKEY, it is never "accepted". Channels: FALSE. */
gboolean e2e_dm_row_foreign(const char *handle, const char *ctx);
/* the damaged rows of the query context ctx (e2e_dm_row_foreign) of
   handle (NULL: of anyone) go: requests waiting (pending_inbound),
   "accepted", "incoming" and "outgoing_recipients". When one of them
   could have had our key (accepted, a recipient) our key for ctx rotates
   (*rotated). How many rows went. */
guint e2e_drop_damaged_dm(E2E_JSON *kr, const char *ctx, const char *handle, gboolean *rotated);
/* A damaged entry that may hold our key for its query - accepted, a
   recipient, or a trusted session of another address under a query with
   a config of its own - makes that key rotate (pending_rotation), once:
   the entry is marked (E2E_DAMAGED_MEMBER), a recipient row dropped. Of
   ctx, or of every context for NULL. The entries newly found: "<handle>",
   "<ctx>" pairs (an empty array when none; the caller saves when not). */
GPtrArray *e2e_rotate_for_damaged(E2E_JSON *kr, const char *ctx);
#define E2E_DAMAGED_MEMBER "damaged_rotated"
/* /e2e unrevoke: the sessions of handle on ctx and own_ctx that hold a key
   are trusted again; how many (0: nothing changed) */
int e2e_unrevoke(E2E_JSON *kr, const char *handle, const char *ctx, const char *own_ctx);
/* the peer of handle is no longer revoked (its key exchanges are not
   refused any more; no session is trusted by it); TRUE when it was */
gboolean e2e_unrevoke_peer(E2E_JSON *kr, const char *handle);
/* remove all "<handle>|..." and "...|<handle>" entries from a keyring store; returns count */
int e2e_remove_handle_rows(E2E_JSON *store, const char *handle);

/* ---- the outbound gate ---- */

/* live handle of a nick (open query, common channel) or the keyring's,
   g_free'd by the caller; NULL when unknown. kr NULL: the live handle
   only (no keyring cache). */
typedef char *(*E2E_RESOLVE_FUNC)(const char *nick, const E2E_JSON *kr, void *data);

typedef enum {
	E2E_GATE_PASS,		/* send the line unchanged */
	E2E_GATE_CIPHER,	/* send wires instead */
	E2E_GATE_REFUSE,	/* send nothing, show message */
	E2E_GATE_BYPASS		/* bot command: send in clear text, show message if set */
} E2E_GATE_ACTION;

typedef struct {
	E2E_GATE_ACTION action;
	char *ctx;		/* CIPHER: the storage context */
	GPtrArray *wires;	/* CIPHER: the message bodies */
	GPtrArray *notices;	/* REKEYs to send first: nick, body, nick, body ... */
	GPtrArray *warnings;	/* to show (rekey problems) */
	char *message;
	gboolean save_needed;	/* a key was generated, or old rows taken over */
} E2E_GATE_RESULT;

#define E2E_REFUSE_NO_HANDLE "cannot encrypt PM without peer handle — wait for a message from them first"
#define E2E_REFUSE_KEYRING   "cannot encrypt — keyring read failed; message NOT sent (E2E stays on)"
#define E2E_REFUSE_ENCRYPT   "encryption failed — message NOT sent as plaintext (use /e2e off to send cleartext)"
#define E2E_REFUSE_TOO_LONG  "the encrypted line would be longer than the server allows (target name too long) — message NOT sent"
#define E2E_REFUSE_NOT_SAVED "the new key could not be saved (the disk or the quota is full?) — message NOT sent; send it again once the keyring can be written"
#define E2E_REFUSE_LOST      "cannot encrypt — the keyring was corrupt and is moved aside, E2E state is lost; message NOT sent. /e2e reset starts a new keyring"
#define E2E_REFUSE_LEGACY "E2E for %s was set up before erssi kept networks apart, and erssi uses several networks — message NOT sent. /e2e adopt in this window binds it to %s; /e2e off turns it off here"

/* kr_ok: the keyring was read (an unreadable one may hold an enabled
   context: everything but a bot command is refused). id may be NULL
   (no REKEY then). net: the server's network; an old context of unknown
   network there is refused (E2E_REFUSE_LEGACY), one that may be taken
   over is (only when the line is encrypted: save_needed). */
/* the ident@host of another "@<handle>" config with E2E on for nick (a
   query's "nick" member, or a peer last seen as nick) than live; NULL
   when there is none. The gate refuses a DM to nick then. */
char *e2e_enabled_dm_elsewhere(const E2E_JSON *kr, const E2E_NET *net, const char *nick,
                               const char *live);
void e2e_gate_decide(E2E_JSON *kr, gboolean kr_ok, const E2E_IDENTITY *id,
                     const E2E_NET *net, const char *target, const char *body,
                     E2E_RESOLVE_FUNC resolve, void *resolve_data, E2E_GATE_RESULT *res);
void e2e_gate_result_clear(E2E_GATE_RESULT *res);
/* e2e_gate_decide, dry: what the gate would do with the line now - kr is
   never changed (no key is made or rotated, no old row taken over), no
   REKEY, no wires: CIPHER says only that it would be encrypted, under
   res->ctx */
void e2e_gate_decide_dry(const E2E_JSON *kr, gboolean kr_ok, const E2E_NET *net,
                         const char *target, const char *body,
                         E2E_RESOLVE_FUNC resolve, void *resolve_data, E2E_GATE_RESULT *res);
/* every IRC line of the wires fits max_len bytes (without CR LF) */
gboolean e2e_gate_lines_fit(const E2E_GATE_RESULT *res, const char *tags, const char *target,
                            gsize max_len);
/* An outgoing buffer with more than one IRC line in it (CR, LF or NUL
   before its end): the refusal message when one of its PRIVMSGs would
   need encryption or be refused by the gate, NULL when it may go out */
char *e2e_gate_multiline(E2E_JSON *kr, gboolean kr_ok, const E2E_NET *net,
                         const char *buf, gsize len,
                         E2E_RESOLVE_FUNC resolve, void *resolve_data);
/*
 While rpe2e.pl is loaded: the outgoing buffer buf, which the
 script let pass unchanged, decided as the module would decide it with a
 dry gate: kr is never changed, nothing is adopted, no key is made.
  - One line: decided on the rows rpe2e.pl cannot see - a copy of kr
    holding only the per-network (scoped) rows of the context stores;
    old (unscoped) rows are the script's own business - except a channel
    E2E is on for there that the server may take for the target under
    another name (CASEMAPPING): the script compares names exactly and
    would send it in clear (E2E_SCRIPT_REFUSE_CASE), and for a single
    nick with no address the script finds (a non-ASCII nick: none but a
    live one) an old bare-nick row of another spelling or an old
    query of that nick (its "nick", or a peer last seen as it)
    (E2E_SCRIPT_REFUSE_NICK, _NICK_UNKNOWN), or, at an address whose old
    config is off, a query of that nick with E2E on elsewhere
    (E2E_SCRIPT_REFUSE_MOVED). A body that is a
    wire passes only in a nested emission (nested: "server outgoing
    modify" emitted while another runs - the script sending its chunks
    with send_raw_now); a wire the user typed is text like any other.
  - Several lines (CR, LF or NUL inside): the script decides such a
    buffer by its first line only, so every PRIVMSG in it is decided on
    the whole keyring, old rows too, and no wire passes.
  - Pieces that are no PRIVMSG pass.
   E2E_GATE_REFUSE  a PRIVMSG the module would encrypt or refuse (E2E is
                    on there, a name another network took over, an
                    unreadable keyring - lost: the E2E_REFUSE_LOST hint):
                    *message the refusal, *target its target
   E2E_GATE_BYPASS  a bot command on such a channel: *message the warning
   E2E_GATE_PASS    everything else (*message NULL)
*/
E2E_GATE_ACTION e2e_script_guard(const E2E_JSON *kr, gboolean kr_ok, gboolean lost,
                                 gboolean nested, const E2E_NET *net, const char *buf,
                                 gsize len, E2E_RESOLVE_FUNC resolve, void *resolve_data,
                                 char **message, char **target);
#define E2E_SCRIPT_REFUSE "E2E is on for %s in the e2e module, which rpe2e.pl does not know - the message shown above was NOT delivered. Unload rpe2e.pl (/script unload rpe2e) to send it encrypted, or unload it, /e2e off here, and load it again"
#define E2E_SCRIPT_REFUSE_CASE "E2E is on for %s in rpe2e.pl's entries, the same channel as %s for the server, but rpe2e.pl compares names exactly and would send it in clear text - the message shown above was NOT delivered; write the name as %s"
#define E2E_SCRIPT_REFUSE_NICK "E2E is on for %s in rpe2e.pl's entries, where the server may deliver a message to %s, but rpe2e.pl does not find it under that name and would send it in clear text - the message shown above was NOT delivered; write the nick as %s"
#define E2E_SCRIPT_REFUSE_NICK_UNKNOWN "E2E is on for %s in rpe2e.pl's entries, where the server may deliver a message to %s, but rpe2e.pl cannot find it now and would send it in clear text - the message shown above was NOT delivered; open a query with %s (or share a channel) so that its address is known, or unload rpe2e.pl (/script unload rpe2e)"
#define E2E_SCRIPT_REFUSE_MOVED "E2E is on for %s at %s in rpe2e.pl's entries, but %s is now %s, where it is not, and rpe2e.pl would send it in clear text - the message shown above was NOT delivered. If it is the same person: /e2e on in the query encrypts to the new address (a new key exchange)"
#define E2E_SCRIPT_REFUSE_LIST "rpe2e.pl looks the target list %s up as one name, and E2E is on for %s in its entries - it would send the message in clear text: the message shown above was NOT delivered; send it to each target separately"
#define E2E_SCRIPT_REFUSE_OTHER "the e2e module does not let this out to %s in clear text (%s), and rpe2e.pl does not know its per-network entries - the message shown above was NOT delivered. Unload rpe2e.pl (/script unload rpe2e) and settle it with /e2e in this window"

/* one of the IRC lines in buf (split at CR, LF and NUL) is a PRIVMSG */
gboolean e2e_buffer_has_privmsg(const char *buf, gsize len);

/* ---- incoming messages ---- */

/* Chunks read lately, to drop one the server delivers again: the
   timestamp check lets a ciphertext through for E2E_TS_TOLERANCE either
   way, and repartee and rpe2e.pl show such a repeat again. A chunk is
   remembered by a SHA-256 of its storage context (network included),
   sender and parsed fields (msgid, ts, part, total, nonce, ciphertext -
   not its spelling) for as long as the timestamp check would take it;
   only chunks that opened are remembered, so lines that do not open
   push nothing out. Each sender in each context has a quota of
   per_sender: at it, that sender's own oldest chunk goes, never anyone
   else's; max bounds all of them together (then the sender with the
   most loses its oldest). */
typedef struct _E2E_REPLAY E2E_REPLAY;
#define E2E_REPLAY_MAX 16384
#define E2E_REPLAY_PER_SENDER 512
E2E_REPLAY *e2e_replay_new(guint max, guint per_sender);
void e2e_replay_free(E2E_REPLAY *r);
/* TRUE: seen within the time (a repeat); FALSE: new, remembered now */
gboolean e2e_replay_check(E2E_REPLAY *r, const char *ctx, const char *sender, const E2E_WIRE *w);
/* On disk, so that a restart does not open the window again: next to
   the keyring, written as it is (a new 0600 file, fsync'ed, renamed
   over; never through a symlink), only the chunks still inside the
   window, only as SHA-256 hashes and times (no text or keys). A file
   that is missing reads as empty; one that is damaged, too large or no
   regular file of this user reads as empty too, with *error, and is
   replaced at the next save. Nothing else depends on it. */
#define E2E_REPLAY_FILE "replay.cache"
gboolean e2e_replay_load(E2E_REPLAY *r, const char *path, char **error);
gboolean e2e_replay_save(E2E_REPLAY *r, const char *path, char **error);
/* a chunk was remembered since the last save */
gboolean e2e_replay_changed(const E2E_REPLAY *r);
guint e2e_replay_size(const E2E_REPLAY *r);

typedef struct {
	const char *nick;	/* sender */
	const char *handle;	/* sender's ident@host */
	const char *target;	/* channel; DM: the sender's nick, own line: the recipient
				   (a target that is no channel name makes it a DM) */
	char **alt_ctxs;	/* other readings of an ambiguous +#chan / &#chan, or NULL */
	gboolean is_own_line;	/* our own message relayed back (bouncer) */
	const char *own_handle;	/* NULL while unknown; a DM then has to wait */
	E2E_RESOLVE_FUNC resolve;
	void *resolve_data;
	GHashTable *keyreq_stamps;	/* the 30 s limiter of our KEYREQs */
	const E2E_NET *net;	/* the network; NULL: unscoped (as before) */
	E2E_REPLAY *replay;	/* chunks read lately (NULL: not checked) */
} E2E_IN_PARAMS;

typedef enum {
	E2E_IN_NOT_WIRE,	/* not an RPE2E message: leave it alone */
	E2E_IN_DROP,		/* hide it */
	E2E_IN_PLAIN,		/* show plain instead */
	E2E_IN_WAIT_OWN		/* a DM before our handle is known: hide, tell */
} E2E_IN_ACTION;

/* why a DROP is not shown: e2e_in_placeholder() says it to the user */
typedef enum {
	E2E_IN_WHY_NONE,
	E2E_IN_WHY_NO_SESSION,	/* no key from the sender here yet (res->ask) */
	E2E_IN_WHY_TRUST,	/* a trust change of the sender waits for the user
				   (e2e_trust_changes): no key is asked for */
	E2E_IN_WHY_REVOKED,	/* the sender's session here is revoked (/e2e decline,
				   /e2e revoke): not read, no key is asked for */
	E2E_IN_WHY_REJECTED,	/* it does not open under their key (res->reason) */
	E2E_IN_WHY_STALE,	/* its time is out of the window (res->skew) */
	E2E_IN_WHY_OWN_COPY,	/* our own line relayed back, not under our key now */
	E2E_IN_WHY_BLOCKED,	/* an old context of unknown network: off here */
	E2E_IN_WHY_REPEAT	/* the same chunk again (E2E_REPLAY): dropped */
} E2E_IN_WHY;

/* E2E_IN_WHY_NO_SESSION: what became of the key request */
typedef enum {
	E2E_IN_ASK_NONE,
	E2E_IN_ASK_SENT,	/* res->keyreq goes to the sender */
	E2E_IN_ASK_RECENT,	/* one went to that handle within E2E_KEYREQ_MIN_INTERVAL */
	E2E_IN_ASK_WAITING,	/* ours waits for their answer (E2E_PENDING_KEYREQ_TTL) */
	E2E_IN_ASK_OFF,		/* E2E is off here: nothing is asked */
	E2E_IN_ASK_FAILED,	/* no identity, or the request could not be made */
	E2E_IN_ASK_BUSY		/* the cap of all senders together is reached */
} E2E_IN_ASK;

typedef struct {
	E2E_IN_ACTION action;
	E2E_IN_WHY why;		/* DROP: why */
	E2E_IN_ASK ask;		/* E2E_IN_WHY_NO_SESSION, _REJECTED */
	char *reason;		/* E2E_IN_WHY_REJECTED: what was wrong, for the user */
	gint64 skew;		/* E2E_IN_WHY_STALE: now - its time */
	gboolean own;		/* our own line relayed back */
	char *plain;		/* PLAIN: valid UTF-8 */
	char *ctx;		/* the storage context (bare until it is found) */
	char *keyreq;		/* DROP: an automatic KEYREQ to send to the sender */
	char *debug;		/* why it was dropped */
	gboolean save_needed;	/* a KEYREQ of ours is pending, or old rows taken over */
	char *via;		/* PLAIN under the session of another channel, which the
				   server may keep apart from the wire's: that
				   channel's name, for the display (e2e_plain_with_via) */
} E2E_IN_RESULT;

void e2e_decrypt_incoming(E2E_JSON *kr, const E2E_IDENTITY *id, const E2E_IN_PARAMS *p,
                          const char *text, E2E_IN_RESULT *res);
void e2e_in_result_clear(E2E_IN_RESULT *res);
/* The text shown in place of an encrypted message that is not shown -
   one line per message, so the user sees that someone writes and why it
   cannot be read: res a DROP of e2e_decrypt_incoming (kr the keyring it
   used, for a trust change that waits), nick and handle its sender (shown
   with control bytes as '?'). Valid UTF-8, no line break. */
char *e2e_in_placeholder(const E2E_JSON *kr, const E2E_IN_RESULT *res, const char *nick,
                         const char *handle);
/* the same for a message the module cannot even try to read */
#define E2E_PLACEHOLDER_LOST "[E2E: encrypted message not read - the keyring is lost: /e2e reset starts a new one, /e2e import loads an export]"
#define E2E_PLACEHOLDER_UNREADABLE "[E2E: encrypted message not read - the keyring cannot be read: fix the file (permissions, its layout) or /e2e import an export]"
#define E2E_PLACEHOLDER_OWN_UNKNOWN "[E2E: encrypted message not read - your own address is not known yet (waiting for the WHOIS reply); the next one will be]"

/* ---- trust changes ---- */

/* The trust changes recorded for key exchanges that are blocked and still
   are (rows of pending_trust_change: "handle", "channel", "change" -
   handle_changed, fingerprint_changed or revoked - "old_fp", "new_fp",
   "nick", "recorded_at"): a row whose change no longer holds (/e2e
   reverify, /e2e unrevoke, /e2e forget since) is left out. Of handle,
   or all for NULL; the newest first. The rows are kr's. */
GPtrArray *e2e_trust_changes(const E2E_JSON *kr, const char *handle);

typedef enum {
	E2E_REVERIFY_REBOUND,	/* a known key at a new address: it is that address's now */
	E2E_REVERIFY_INSTALLED,	/* a new key at a known address: trusted there now */
	E2E_REVERIFY_AMBIGUOUS,	/* several changes wait: listed, nothing done */
	E2E_REVERIFY_NO_MATCH,	/* none of them has the fingerprint given: listed, nothing done */
	E2E_REVERIFY_STALE,	/* the key of the change was forgotten since: the record goes */
	E2E_REVERIFY_PURGED,	/* nothing to accept: the data of the address went */
	E2E_REVERIFY_NOTHING,	/* nothing to accept, nothing stored */
	E2E_REVERIFY_NICK_AMBIGUOUS,	/* the nick names keys at several addresses:
					   candidates have their "handle" */
	E2E_REVERIFY_BAD_FP	/* the fingerprint given is not 8 or more hex digits */
} E2E_REVERIFY_RESULT;

typedef struct {
	E2E_REVERIFY_RESULT result;
	char *handle;		/* the address now (REBOUND: the new one) */
	char *old_handle;	/* REBOUND: where the key was */
	char *fp;		/* REBOUND, INSTALLED, STALE: the fingerprint accepted */
	char *old_fp;		/* INSTALLED: the key it replaces */
	char *nick;		/* the peer's nick, as last seen (or NULL) */
	GPtrArray *installed;	/* REBOUND, INSTALLED: the contexts where a session
				   from the blocked answer is trusted now */
	GPtrArray *ctxs;	/* REBOUND, INSTALLED: the other contexts of the
				   blocked exchanges, to ask for the key again */
	GPtrArray *candidates;	/* AMBIGUOUS, NO_MATCH: copies of the rows waiting */
	int removed;		/* PURGED: rows removed */
} E2E_REVERIFY;

/*
 /e2e reverify: the user accepts the trust change that waits for an
 address (e2e_trust_changes). who is what the user typed, an ident@host
 or a nick; live the nick's address now (a query, a common channel), or
 NULL - not used: who holds a nick now proves nothing; fp_prefix the
 start of the fingerprint to accept (any case) or NULL. A nick names the
 address of the key we trust known as it - refused when there are
 several - and only a change of such a key; an address names its own
 changes first, else a handle change away from it. A fingerprint is 8 or
 more hex digits. Exactly one change must be in question:
  - a handle change: the key is moved to the new address - its acceptance
    and recipient rows of channels go with it, the sessions of the old
    and of the new address go (a new key exchange sets them up), another
    key bound to the new address loses it;
  - a key change: the old key of the address goes with its sessions,
    acceptances and recipients, the new one is trusted there;
 the session of a blocked KEYRSP (kept with its record, signed by that
 key) is trusted then, so the next message reads; every change filed
 under the address goes. Without one (or with a
 revoked peer only, which /e2e unrevoke answers) the address's data goes:
 its peer, sessions and recipients, so that a new exchange starts anew.
 The caller saves and frees out (e2e_reverify_clear).
*/
void e2e_reverify(E2E_JSON *kr, const char *who, const char *live, const char *fp_prefix,
                  E2E_REVERIFY *out);
void e2e_reverify_clear(E2E_REVERIFY *r);
/* plain marked "\017 (E2E key of <via>)" - the formatting reset first,
   inside the \001 of an ACTION; control bytes of via shown as '?' */
char *e2e_plain_with_via(const char *plain, const char *via);

/* ---- /e2e export and import ---- */
E2E_JSON *e2e_keyring_export(const E2E_JSON *kr);
/* NULL and *error when doc is no keyring export */
E2E_JSON *e2e_keyring_import(const E2E_JSON *doc, char **error);

#endif
