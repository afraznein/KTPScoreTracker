/* KTP Score Tracker v1.1.9
 * Verbose capture scoring with chat output and HLStatsX-compatible logging
 *
 * AUTHOR: Nein_
 * VERSION: 1.1.9
 * DATE: 2026-12-05
 *
 * DESCRIPTION:
 * Consumes DODX control point forwards to provide real-time capture
 * notifications in chat and detailed server log entries. Tracks per-player
 * capture stats across a match and outputs a summary at match end.
 *
 * v1.1.0 adds timelimit capout recovery: detects when a team captures all
 * control points in the same engine frame that timelimit fires, which
 * prevents the game DLL from processing the capout bonus. When detected,
 * awards the bonus points via DODX and notifies players.
 *
 * REQUIREMENTS:
 * - DODX module with CP tracking (controlpoints_init, dod_control_point_captured,
 *   dod_score_event forwards)
 * - KTPMatchHandler v0.10.39+ (ktp_match_start/ktp_match_end forwards; 0.10.39
 *   added the 4th `half` param and made the start forward fire on every half).
 *   ktp_match_aborted needs 0.10.188+; on an older handler it never fires.
 * - ktp_matchhandler.inc at build time (forward signatures; see compile.sh)
 *
 * CHANGELOG:
 *   v1.1.9 (2026-12-05):
 *     * FIXED: per-match capture stats were slot-indexed and cleared on
 *       client_disconnected, which extension mode fires for every player at
 *       the halftime map change, so the summary covered the second half only.
 *       Stats are now keyed by authid and cleared only at the match boundary.
 *     * FIXED: a score event that starts a capture batch now sets the batch's
 *       CP and team from itself, not from the last capture forward.
 *     * FIXED: a long capture line is split across chat lines instead of cut off.
 *     * CHANGED: a failed Final Scores logevent registration is logged.
 *     * CHANGED: a KTP_TEST_MODE build reports its version with a -test suffix.
 *   v1.1.8 (2026-12-03):
 *     * ADDED: ST_CAPOUT_HANDLER log line at Final Scores handler entry and one
 *       ST_CAPOUT_DECISION line per run, so a real timelimit half shows whether
 *       the handler runs before the changelevel latch and why it skipped.
 *   v1.1.7 (2026-12-02):
 *     * FIXED: capout recovery never ran. register_logevent was called with
 *       argsnum 0, which AMXX rejects without an error, and "0=Final Scores"
 *       is an exact match against the whole line. Now argsnum 1 and a
 *       substring filter, matching DoD's "Final Scores: Allies: %d   Axis: %d".
 *     * ADDED: KTP_TEST_MODE build (KTP_TEST_MODE=1 bash compile.sh) with
 *       amx_ktp_score_test_capout / amx_ktp_score_test_reset rcons, so Tier 2
 *       can drive the Final Scores logevent through the award, the "engine
 *       handled it" skip and the gamerules-unavailable skip. Not in a normal build.
 *   v1.1.6 (2026-12-02):
 *     * FIXED: an aborted match (.forcereset, second-half .cancel, abandoned)
 *       left g_matchActive set until the next map, so later warmup or pub caps
 *       were logged and counted under the aborted matchid. ktp_match_aborted now
 *       disarms, flushes the pending batch, clears the matchid and resets stats,
 *       with no summary.
 *     * CHANGED: includes ktp_matchhandler.inc, so the forward handlers are
 *       checked against KTPMatchHandler's signatures at compile time.
 *   v1.1.5 (2026-08-09):
 *     * CHANGED: team symbols now come from dodconst.inc (ALLIES/AXIS) rather
 *       than local TEAM_ALLIES/TEAM_AXIS defines shadowing them
 *     * CHANGED: the two byte-identical capout-bonus lookups collapse into
 *       get_capout_bonus()
 *     * FIXED: comment claimed dodx_set_team_score aborts on failure; it has
 *       returned 0 since KTPAMXX 2.7.22, so the checked branch is live
 *
 *   v1.1.4 (2026-07-18):
 *     - ST-01: KTP_CP_CAPTURED / ktp_cap_score log lines now gated on
 *       g_matchActive, so h2 warmup caps aren't tagged with the carried-over
 *       live matchid and misattributed by HLStatsX
 *     - ST-02: deferred capture flush snapshots userid at add time and
 *       revalidates the slot before reading its name (slots recycle in the 0.1s)
 *   v1.1.3 (2026-07-08):
 *     - matchId copied on every ktp_match_start (explicit-OT first start is
 *       half=101, so the half==1 gate logged matchid="" for all OT caps);
 *       a changed id resets per-match stats (new-match boundary)
 *     - Per-player cap stats cleared on client_disconnected (subs no longer
 *       inherit a leaver's slot stats)
 *     - g_matchActive + pending batch cleared in plugin_init so half-2
 *       pre-live warmup caps stop counting into match stats
 *
 *   v1.1.2 (2026-07-06):
 *     - Capout recovery hardened for the pre-changelevel window: gamerules
 *       guard before any score read/write; dodx_set_team_score return
 *       checked so a failed write can't broadcast/log a score the server
 *       never held (KTP_CAPOUT_RECOVERY_FAILED on failure)
 *     - dod_score_event guards the player id before logging/batching
 *
 *   v1.1.1 (2026-04-25):
 *     - Adopted ktp_version_reporter shared include (amx_ktp_versions rcon)
 *     - compile.sh build-info generation (git SHA + UTC build time)
 *
 *   v1.1.0 (2026-04-01):
 *     - Timelimit capout recovery: awards stolen capout bonus when a team
 *       captures all CPs in the same frame as timelimit expiry
 *     - Hooks "Final Scores" log event to detect intermission start
 *     - Reads CP_owner for all CPs via DODX at intermission time
 *     - Awards mp_clan_scoring_bonus_allies/axis via dodx_set_team_score +
 *       dodx_broadcast_team_score
 *
 *   v1.0.0 (2026-02-26):
 *     - Initial release
 *     - Real-time capture chat notifications with player + point attribution
 *     - HLStatsX-compatible server log entries (KTP_CP_CAPTURED, ktp_cap_score,
 *       ktp_cap_summary)
 *     - Per-player capture stats with end-of-match summary
 *     - Batched score events for multi-player captures
 */

#include <amxmodx>
#include <amxmisc>
#include <dodx>
#include <ktp_version_reporter>

#define PLUGIN_NAME    "KTP Score Tracker"
// The test build carries rcons that rewrite CP owners and scores; its version
// must not read as a production build's.
#if defined KTP_TEST_MODE
#define PLUGIN_VERSION "1.1.9-test"
#else
#define PLUGIN_VERSION "1.1.9"
#endif
#define PLUGIN_AUTHOR  "Nein_"

#define MAX_CPS      12
#define MAX_CAPPERS  13
#define MAX_TRACKED  64

// SayText cuts a long line off; keep each capture line well under its limit.
#define CHAT_LINE_MAX 150

// Task ID for batch flush
#define TASK_FLUSH_CAPTURE 55700

// ALLIES/AXIS come from dodconst.inc via <dodx>. Local duplicates retired --
// two symbols for one value is how they silently desync.

// The header leaves the MatchType tag to the consumer; values are KTPMatchHandler's.
enum MatchType {
	MATCH_TYPE_COMPETITIVE = 0,
	MATCH_TYPE_SCRIM = 1,
	MATCH_TYPE_12MAN = 2,
	MATCH_TYPE_DRAFT = 3,
	MATCH_TYPE_KTP_OT = 4,
	MATCH_TYPE_DRAFT_OT = 5
};

// After the enum: the forward declarations carry this plugin's MatchType tag.
#include <ktp_matchhandler>

// CP name cache
new g_cpName[MAX_CPS][64];
new g_cpCount;

// Match state
new bool:g_matchActive;
new g_matchId[64];

// Per-match capture stats, keyed by player identity rather than slot: extension
// mode disconnects every slot at the halftime map change.
new g_statKey[MAX_TRACKED][40];
new g_statName[MAX_TRACKED][32];
new g_statAuth[MAX_TRACKED][35];
new g_statTeam[MAX_TRACKED][16];
new g_statUserId[MAX_TRACKED];
new g_statPoints[MAX_TRACKED];
new g_statCaps[MAX_TRACKED];
new g_statCount;
new bool:g_statFullLogged;

// Pending capture batch
new g_pendingCP = -1;
new g_pendingOwner;
new g_pendingPlayers[MAX_CAPPERS];
new g_pendingUserId[MAX_CAPPERS];   // userid snapshot — slots recycle across the 0.1s flush defer
new g_pendingPoints[MAX_CAPPERS];
new g_pendingCount;

// Capout recovery: track the last CP ownership change time
// If all CPs are owned by one team at intermission and the last flip
// was within CAPOUT_RECOVERY_WINDOW seconds, the capout was stolen.
#define CAPOUT_RECOVERY_WINDOW 2.0

new Float:g_lastCPFlipTime;       // game time of most recent CP ownership change
new g_lastCPFlipTeam;             // team that captured the most recent CP
new g_scoreAtLastFlip;            // team score snapshot at moment of last CP flip
new bool:g_capoutRecoveryDone;    // prevent double-award within a half

#if defined KTP_TEST_MODE
new bool:g_testNoGamerules;
new bool:g_testArmed;
new g_testSavedOwner[MAX_CPS];
new g_testSavedScore[3];
#endif

public plugin_init() {
	register_plugin(PLUGIN_NAME, PLUGIN_VERSION, PLUGIN_AUTHOR);
	KTP_RegisterVersion(PLUGIN_NAME, PLUGIN_VERSION);

	// "Final Scores" is logged by the DoD game DLL when intermission starts.
	// This fires at timelimit expiry BEFORE changelevel — the game is frozen
	// but we still have a brief window to read CP state and award points.
	// The line has no quotes or parens, so AMXX parses it as ONE argument holding
	// the whole text: argsnum must be 1 (0 is rejected silently) and the filter a
	// substring (&), since "=" would have to match the scores and newline too.
	if (!register_logevent("logevent_final_scores", 1, "0&Final Scores:"))
		log_amx("[KTPScoreTracker] register_logevent(Final Scores) FAILED: capout recovery cannot run");

#if defined KTP_TEST_MODE
	register_concmd("amx_ktp_score_test_capout", "cmd_test_capout", ADMIN_RCON,
		"<1|2> <award|engine|nogamerules> - TEST-MODE ONLY: stage a capout, then log Final Scores");
	register_concmd("amx_ktp_score_test_reset", "cmd_test_reset", ADMIN_RCON,
		"- TEST-MODE ONLY: restore CP owners, team scores and match state");
	log_amx("[KTPScoreTracker] TEST-MODE build: amx_ktp_score_test_* rcons registered");
#endif

	// Globals survive map changes in extension mode. Left armed, the h1→h2
	// map change would count half-2 warmup caps into match stats under the
	// live matchid; ktp_match_start re-arms when the half goes live.
	// g_matchId is NOT cleared — it must carry across the mid-match map change.
	g_matchActive = false;
	g_pendingCP = -1;
	g_pendingCount = 0;
}

// ============================================================
// CP Initialization
// ============================================================

// dodx re-fires this whenever it reorders the CP array, so re-caching from
// scratch each time is the point, not redundant work.
public controlpoints_init() {
	g_cpCount = dodx_objectives_get_num();
	if (g_cpCount > MAX_CPS)
		g_cpCount = MAX_CPS;

	// Slot i is the same number dod_control_point_captured and dod_score_event
	// report — dodx pins obj[i] to the DLL's SetObj order. Don't "fix" the reads
	// below to use CP_index: that is the 1-based point number (i+1), not this.
	for (new i = 0; i < g_cpCount; i++) {
		dodx_objective_get_data(i, CP_name, g_cpName[i], charsmax(g_cpName[]));
	}

	log_amx("[KTPScoreTracker] CP init: %d control points cached", g_cpCount);
}

// ============================================================
// Control Point Captured
// ============================================================

public dod_control_point_captured(cp_index, new_owner, old_owner) {
	// Flush any pending batch from a previous capture (shouldn't happen, safety)
	if (g_pendingCount > 0)
		flush_capture();

	g_pendingCP = cp_index;
	g_pendingOwner = new_owner;
	g_pendingCount = 0;

	// Track for capout recovery — snapshot team score BEFORE the engine
	// processes the capout. If the engine handles the capout normally,
	// the score will jump by the bonus amount before "Final Scores" fires.
	g_lastCPFlipTime = get_gametime();
	g_lastCPFlipTeam = new_owner;
	g_scoreAtLastFlip = dodx_get_team_score(new_owner);

	// Get CP name
	new cpName[64];
	if (cp_index >= 0 && cp_index < g_cpCount)
		copy(cpName, charsmax(cpName), g_cpName[cp_index]);
	else
		formatex(cpName, charsmax(cpName), "CP_%d", cp_index);

	// Log immediately — only under a live match. g_matchId is deliberately kept
	// populated across the h1->h2 map change, so without this gate a warmup cap
	// (pre-.ready h2 window) would be logged under the prior half's live matchid
	// and misattributed by HLStatsX. Mirrors the g_matchActive counter gate below.
	if (g_matchActive)
		log_message("KTP_CP_CAPTURED (cp ^"%d^") (name ^"%s^") (new_owner ^"%d^") (old_owner ^"%d^") (matchid ^"%s^")",
			cp_index, cpName, new_owner, old_owner, g_matchId);
}

// ============================================================
// Player Score Event
// ============================================================

public dod_score_event(id, score_delta, total_score, cp_index) {
	// Ignore non-CP scores (kill points, etc.)
	if (cp_index < 0)
		return;

	// Guard the id like the stats path below already does — the log line
	// and pending batch would otherwise take garbage ids and emit
	// malformed HLStatsX entries.
	if (id < 1 || id > 32)
		return;

	// If this is for a different CP than pending, flush old batch first
	if (g_pendingCP != cp_index && g_pendingCount > 0)
		flush_capture();

	// The batch's label comes from the event that opens it. The last capture
	// forward can belong to another flag, or the batch it labelled has flushed.
	if (g_pendingCount == 0) {
		g_pendingCP = cp_index;
		g_pendingOwner = get_user_team(id);
	}

	// Add player to batch
	if (g_pendingCount < MAX_CAPPERS) {
		g_pendingPlayers[g_pendingCount] = id;
		g_pendingUserId[g_pendingCount] = get_user_userid(id);  // stable identity for the deferred flush
		g_pendingPoints[g_pendingCount] = score_delta;
		g_pendingCount++;
	}

	new name[32], authid[35], teamName[16];
	get_user_name(id, name, charsmax(name));
	get_user_authid(id, authid, charsmax(authid));
	get_user_team(id, teamName, charsmax(teamName));
	new userId = get_user_userid(id);

	if (g_matchActive)
		record_capture(name, authid, teamName, userId, score_delta);

	new cpName[64];
	if (cp_index >= 0 && cp_index < g_cpCount)
		copy(cpName, charsmax(cpName), g_cpName[cp_index]);
	else
		formatex(cpName, charsmax(cpName), "CP_%d", cp_index);

	// Live-match only — same warmup-misattribution guard as KTP_CP_CAPTURED.
	if (g_matchActive)
		log_message("^"%s<%d><%s><%s>^" triggered ^"ktp_cap_score^" (cp ^"%d^") (cpname ^"%s^") (points ^"%d^") (matchid ^"%s^")",
			name, userId, authid, teamName, cp_index, cpName, score_delta, g_matchId);

	// Schedule batch flush (only on first player in batch)
	if (g_pendingCount == 1) {
		remove_task(TASK_FLUSH_CAPTURE);
		set_task(0.1, "task_flush_capture", TASK_FLUSH_CAPTURE);
	}
}

// ============================================================
// Batch Flush — Outputs capture chat message
// ============================================================

public task_flush_capture() {
	flush_capture();
}

flush_capture() {
	if (g_pendingCount <= 0) return;

	remove_task(TASK_FLUSH_CAPTURE);

	// Build team name
	new teamStr[8];
	if (g_pendingOwner == ALLIES)
		copy(teamStr, charsmax(teamStr), "Allies");
	else if (g_pendingOwner == AXIS)
		copy(teamStr, charsmax(teamStr), "Axis");
	else
		copy(teamStr, charsmax(teamStr), "???");

	// Get CP name
	new cpName[64];
	if (g_pendingCP >= 0 && g_pendingCP < g_cpCount)
		copy(cpName, charsmax(cpName), g_cpName[g_pendingCP]);
	else
		formatex(cpName, charsmax(cpName), "CP_%d", g_pendingCP);

	// "[KTP] Allies captured X: Player1 (+2), Player2 (+2)", split across lines
	// before a line outgrows what one chat message carries.
	new header[96];
	formatex(header, charsmax(header), "[KTP] %s captured %s: ", teamStr, cpName);
	new headerLen = strlen(header);
	new playerList[CHAT_LINE_MAX + 1];
	new pos = 0;
	new entry[64];
	for (new i = 0; i < g_pendingCount; i++) {
		new pName[32];
		// Slots recycle across the 0.1s defer: only trust the live name if the
		// slot is still connected AND still the same player (userid) that scored.
		new slot = g_pendingPlayers[i];
		if (is_user_connected(slot) && get_user_userid(slot) == g_pendingUserId[i])
			get_user_name(slot, pName, charsmax(pName));
		else
			copy(pName, charsmax(pName), "a departed player");

		new entryLen = formatex(entry, charsmax(entry), "%s (+%d)", pName, g_pendingPoints[i]);

		if (pos > 0 && headerLen + pos + 2 + entryLen > CHAT_LINE_MAX) {
			client_print(0, print_chat, "%s%s", header, playerList);
			pos = 0;
		}
		if (pos > 0)
			pos += formatex(playerList[pos], charsmax(playerList) - pos, ", ");
		pos += formatex(playerList[pos], charsmax(playerList) - pos, "%s", entry);
	}

	client_print(0, print_chat, "%s%s", header, playerList);

	// Reset pending state
	g_pendingCP = -1;
	g_pendingCount = 0;
}

// ============================================================
// Match Start / End (KTPMatchHandler forwards)
// ============================================================

public ktp_match_start(const matchId[], const map[], MatchType:matchType, half) {
	// Copy on every start — explicit-OT matches fire their first start with
	// half=101, so gating on half==1 left matchid empty (or stale: .forcereset
	// never fires ktp_match_end). A changed id is the new-match boundary, and
	// half==1 also resets: 1.3-Community ids carry no timestamp, so the same
	// queue restarted after a .forcereset presents an IDENTICAL id — without
	// the half==1 reset the aborted attempt's caps would leak into the restart.
	if (!equal(g_matchId, matchId) || half == 1) {
		copy(g_matchId, charsmax(g_matchId), matchId);
		reset_player_stats();
	}
	g_matchActive = true;
	g_capoutRecoveryDone = false;
	g_lastCPFlipTime = 0.0;
	g_lastCPFlipTeam = 0;
	g_scoreAtLastFlip = 0;
}

public ktp_match_end(const matchId[], const map[], MatchType:matchType, team1Score, team2Score) {
	g_matchActive = false;

	// Flush any pending capture batch
	if (g_pendingCount > 0)
		flush_capture();

	// Output end-of-match summary
	output_match_summary();

	// Reset for next match
	g_matchId[0] = 0;
	reset_player_stats();
}

// No ktp_match_end follows an abort, so without this the plugin stays armed
// under the dead matchid until the next map. No result, so no summary.
public ktp_match_aborted(const matchId[], const map[], MatchType:matchType, const reason[]) {
	g_matchActive = false;

	if (g_pendingCount > 0)
		flush_capture();

	g_matchId[0] = 0;
	reset_player_stats();
}

// ============================================================
// End-of-Match Summary
// ============================================================

output_match_summary() {
	// Players who left before the end still count.
	new order[MAX_TRACKED];
	new count = g_statCount;

	for (new i = 0; i < count; i++)
		order[i] = i;

	if (count == 0) {
		client_print(0, print_chat, "[KTP] === Capture Summary: No captures recorded ===");
		return;
	}

	// Sort by points descending (simple selection sort)
	for (new i = 0; i < count - 1; i++) {
		for (new j = i + 1; j < count; j++) {
			if (g_statPoints[order[j]] > g_statPoints[order[i]]) {
				new tmp = order[i]; order[i] = order[j]; order[j] = tmp;
			}
		}
	}

	// Print header
	client_print(0, print_chat, "[KTP] === Capture Summary ===");

	// Print two players per line
	new line[256];
	for (new i = 0; i < count; i += 2) {
		new a = order[i];
		if (i + 1 < count) {
			new b = order[i + 1];
			formatex(line, charsmax(line), "[KTP] %s: %d caps, %d pts | %s: %d caps, %d pts",
				g_statName[a], g_statCaps[a], g_statPoints[a],
				g_statName[b], g_statCaps[b], g_statPoints[b]);
		} else {
			formatex(line, charsmax(line), "[KTP] %s: %d caps, %d pts",
				g_statName[a], g_statCaps[a], g_statPoints[a]);
		}

		client_print(0, print_chat, "%s", line);
	}

	// Log per-player summary, with the name, userid and team last seen on a capture
	for (new i = 0; i < count; i++) {
		new k = order[i];
		log_message("^"%s<%d><%s><%s>^" triggered ^"ktp_cap_summary^" (captures ^"%d^") (cappoints ^"%d^") (matchid ^"%s^")",
			g_statName[k], g_statUserId[k], g_statAuth[k], g_statTeam[k], g_statCaps[k], g_statPoints[k], g_matchId);
	}
}

// ============================================================
// Timelimit Capout Recovery
// ============================================================

// Fired when DoD logs "Final Scores: Allies: X   Axis: Y" — intermission start.
// At this point g_fGameOver is set in the game DLL, but the engine hasn't
// called changelevel yet. We can still read CP state and modify scores.
public logevent_final_scores() {
	new bool:haveGamerules = bool:dodx_has_gamerules();
#if defined KTP_TEST_MODE
	if (g_testNoGamerules)
		haveGamerules = false;
#endif
	new Float:elapsed = get_gametime() - g_lastCPFlipTime;
	new capoutTeam = check_all_cps_owned();

	// Entry line, unconditional: it is what shows whether a real timelimit's
	// Final Scores reaches this handler before the changelevel latch drops it.
	log_amx("ST_CAPOUT_HANDLER t=%.3f active=%d done=%d cps=%d gamerules=%d since_flip=%.3f flip_team=%d flip_score=%d all_owner=%d scores=%d:%d",
		get_gametime(), g_matchActive, g_capoutRecoveryDone, g_cpCount, haveGamerules,
		(g_lastCPFlipTime == 0.0) ? -1.0 : elapsed, g_lastCPFlipTeam, g_scoreAtLastFlip, capoutTeam,
		dodx_get_team_score(ALLIES), dodx_get_team_score(AXIS));

	if (!g_matchActive)
		return capout_decision("skip", "not_live");

	if (g_capoutRecoveryDone)
		return capout_decision("skip", "already_done");

	if (g_cpCount < 1)
		return capout_decision("skip", "no_cps");

	// This path reads AND writes gamerules scores inside the pre-changelevel
	// window. Without gamerules the write would fail while the read silently
	// falls back to the message-tracked score — bail before deciding anything
	// from mismatched sources.
	if (!haveGamerules) {
		log_amx("[KTPScoreTracker] Capout check skipped: gamerules unavailable at intermission");
		return capout_decision("skip", "no_gamerules");
	}

	// Only recover if a CP flip happened very recently (same frame / within window)
	if (g_lastCPFlipTime == 0.0 || elapsed > CAPOUT_RECOVERY_WINDOW)
		return capout_decision("skip", "no_recent_flip");

	if (capoutTeam == 0)
		return capout_decision("skip", "mixed_owner");

	// Safety: the capout team should match the team that just flipped a CP
	if (capoutTeam != g_lastCPFlipTeam)
		return capout_decision("skip", "owner_not_flip_team");

	// Check if the engine already awarded the capout bonus.
	// Compare current score against our snapshot from the moment of the CP flip.
	// If the score already increased by >= the bonus amount, the engine handled it.
	new bonus = get_capout_bonus(capoutTeam);

	new currentScore = dodx_get_team_score(capoutTeam);
	new scoreDelta = currentScore - g_scoreAtLastFlip;

	if (bonus > 0 && scoreDelta >= bonus) {
		// Score already jumped by at least the bonus amount since the last flip.
		// The engine handled the capout — individual CP points + capout bonus
		// are both included in this delta. No recovery needed.
		log_amx("[KTPScoreTracker] Capout check: %s owns all %d CPs but score already jumped %d (>= bonus %d) since last flip — engine handled it",
			(capoutTeam == ALLIES) ? "Allies" : "Axis", g_cpCount, scoreDelta, bonus);
		return capout_decision("skip", "engine_handled", scoreDelta, bonus);
	}

	// All CPs owned by one team + recent flip + intermission just started
	// + score did NOT include the bonus = capout was stolen by timelimit
	capout_decision("award", "bonus_missing", scoreDelta, bonus);
	award_capout_recovery(capoutTeam);
	return 0;
}

// One greppable verdict per handler run; award_capout_recovery logs the outcome.
capout_decision(const decision[], const reason[], delta = 0, bonus = 0) {
	log_amx("ST_CAPOUT_DECISION %s reason=%s delta=%d bonus=%d", decision, reason, delta, bonus);
	return 0;
}

// Capout bonus for a side. Was duplicated verbatim at two call sites, which is how
// a future edit to one cvar name silently desyncs them.
get_capout_bonus(team) {
	if (team == ALLIES)
		return get_cvar_num("mp_clan_scoring_bonus_allies");
	return get_cvar_num("mp_clan_scoring_bonus_axis");
}

// Returns team ID (ALLIES or AXIS) if all CPs are owned by one team,
// or 0 if ownership is mixed/neutral.
check_all_cps_owned() {
	new firstOwner = 0;

	for (new i = 0; i < g_cpCount; i++) {
		new owner = dodx_objective_get_data(i, CP_owner);

		// Neutral or unowned CP — no capout
		if (owner != ALLIES && owner != AXIS)
			return 0;

		if (firstOwner == 0)
			firstOwner = owner;
		else if (owner != firstOwner)
			return 0;  // Mixed ownership
	}

	return firstOwner;
}

award_capout_recovery(team) {
	g_capoutRecoveryDone = true;

	// Read the capout bonus from the map config cvars
	new bonus = get_capout_bonus(team);

	if (bonus <= 0) {
		log_amx("[KTPScoreTracker] Capout recovery: team %d owns all %d CPs but bonus cvar is %d, skipping",
			team, g_cpCount, bonus);
		return;
	}

	// Read current score and add bonus
	new currentScore = dodx_get_team_score(team);
	new newScore = currentScore + bonus;

	// Build team name string
	new teamStr[8];
	if (team == ALLIES)
		copy(teamStr, charsmax(teamStr), "Allies");
	else
		copy(teamStr, charsmax(teamStr), "Axis");

	// Apply — checked: a failed write must not produce the success
	// broadcast/chat/log below. dodx_set_team_score returns 0 on failure
	// (KTPAMXX 2.7.22+, fleet-live since 07-11), so this is the live failure
	// path, not dead code.
	if (!dodx_set_team_score(team, newScore)) {
		log_amx("[KTPScoreTracker] Capout recovery FAILED: dodx_set_team_score(%d, %d) rejected — no points awarded",
			team, newScore);
		log_message("KTP_CAPOUT_RECOVERY_FAILED (team ^"%s^") (bonus ^"%d^") (matchid ^"%s^")",
			teamStr, bonus, g_matchId);
		return;
	}
	dodx_broadcast_team_score(team, newScore);

	// Notify players
	client_print(0, print_chat, "[KTP] CAPOUT RECOVERY: %s captured all %d flags at timelimit — +%d bonus points awarded",
		teamStr, g_cpCount, bonus);

	// Log for HLStatsX / audit
	log_message("KTP_CAPOUT_RECOVERY (team ^"%s^") (bonus ^"%d^") (old_score ^"%d^") (new_score ^"%d^") (cps ^"%d^") (matchid ^"%s^") (elapsed ^"%.3f^")",
		teamStr, bonus, currentScore, newScore, g_cpCount, g_matchId, get_gametime() - g_lastCPFlipTime);

	log_amx("[KTPScoreTracker] Capout recovery awarded: %s +%d (score %d -> %d), %d CPs, elapsed %.3fs since last flip",
		teamStr, bonus, currentScore, newScore, g_cpCount, get_gametime() - g_lastCPFlipTime);
}

// ============================================================
// Helpers
// ============================================================

reset_player_stats() {
	g_statCount = 0;
	g_statFullLogged = false;
}

// A SteamID survives a reconnect and the halftime map change. Shared values
// (BOT, STEAM_ID_LAN, STEAM_ID_PENDING) would merge players, so those fall
// back to the userid, which survives the map change but not a reconnect.
record_capture(const name[], const authid[], const teamName[], userId, points) {
	new key[40];
	if (contain(authid, ":") != -1)
		copy(key, charsmax(key), authid);
	else
		formatex(key, charsmax(key), "#%d", userId);

	new slot = -1;
	for (new i = 0; i < g_statCount; i++) {
		if (equal(g_statKey[i], key)) {
			slot = i;
			break;
		}
	}

	if (slot == -1) {
		if (g_statCount >= MAX_TRACKED) {
			if (!g_statFullLogged) {
				log_amx("[KTPScoreTracker] Capture stats full (%d players): later cappers are left out of the summary", MAX_TRACKED);
				g_statFullLogged = true;
			}
			return;
		}
		slot = g_statCount++;
		copy(g_statKey[slot], charsmax(g_statKey[]), key);
		g_statPoints[slot] = 0;
		g_statCaps[slot] = 0;
	}

	copy(g_statName[slot], charsmax(g_statName[]), name);
	copy(g_statAuth[slot], charsmax(g_statAuth[]), authid);
	copy(g_statTeam[slot], charsmax(g_statTeam[]), teamName);
	g_statUserId[slot] = userId;
	g_statPoints[slot] += points;
	g_statCaps[slot]++;
}

// ============================================================
// Test mode (Tier 2 only; compiled out of a normal build)
// ============================================================

#if defined KTP_TEST_MODE
// Leaves the same state a real last-flag capture does, then emits DoD's own
// Final Scores line through the engine log, so the registered logevent filter
// is what decides whether logevent_final_scores runs.
public cmd_test_capout(id, level, cid) {
	// register_concmd's level is not enforced at client dispatch.
	if (!cmd_access(id, level, cid, 3))
		return PLUGIN_HANDLED;

	new arg[16], mode[16];
	read_argv(1, arg, charsmax(arg));
	read_argv(2, mode, charsmax(mode));
	new team = str_to_num(arg);

	if (team != ALLIES && team != AXIS) {
		console_print(id, "KTP_SCORE_TEST: ERROR reason=bad_team team=%s", arg);
		return PLUGIN_HANDLED;
	}
	new bool:engineAwarded = bool:equal(mode, "engine");
	new bool:noGamerules = bool:equal(mode, "nogamerules");
	if (!engineAwarded && !noGamerules && !equal(mode, "award")) {
		console_print(id, "KTP_SCORE_TEST: ERROR reason=bad_mode mode=%s", mode);
		return PLUGIN_HANDLED;
	}
	if (g_cpCount < 1) {
		console_print(id, "KTP_SCORE_TEST: ERROR reason=no_cps");
		return PLUGIN_HANDLED;
	}
	// Without real gamerules only the forced-skip case means anything.
	if (!noGamerules && !dodx_has_gamerules()) {
		console_print(id, "KTP_SCORE_TEST: ERROR reason=gamerules_unavailable");
		return PLUGIN_HANDLED;
	}

	test_restore();
	for (new i = 0; i < g_cpCount; i++)
		g_testSavedOwner[i] = dodx_objective_get_data(i, CP_owner);
	g_testSavedScore[ALLIES] = dodx_get_team_score(ALLIES);
	g_testSavedScore[AXIS] = dodx_get_team_score(AXIS);
	g_testArmed = true;

	for (new i = 0; i < g_cpCount; i++)
		dodx_objective_set_data(i, CP_owner, team);

	g_matchActive = true;
	if (!g_matchId[0])
		copy(g_matchId, charsmax(g_matchId), "tier2-capout-test");
	g_capoutRecoveryDone = false;
	g_lastCPFlipTime = get_gametime();
	g_lastCPFlipTeam = team;
	g_scoreAtLastFlip = dodx_get_team_score(team);

	new bonus = get_capout_bonus(team);
	if (engineAwarded)
		dodx_set_team_score(team, g_scoreAtLastFlip + bonus);
	g_testNoGamerules = noGamerules;

	new before = dodx_get_team_score(team);
	log_message("Final Scores: Allies: %d   Axis: %d",
		dodx_get_team_score(ALLIES), dodx_get_team_score(AXIS));
	new after = dodx_get_team_score(team);
	g_testNoGamerules = false;

	console_print(id, "KTP_SCORE_TEST: mode=%s team=%d cps=%d bonus=%d before=%d after=%d done=%d",
		mode, team, g_cpCount, bonus, before, after, g_capoutRecoveryDone);
	return PLUGIN_HANDLED;
}

public cmd_test_reset(id, level, cid) {
	if (!cmd_access(id, level, cid, 1))
		return PLUGIN_HANDLED;

	test_restore();
	console_print(id, "KTP_SCORE_TEST: reset");
	return PLUGIN_HANDLED;
}

test_restore() {
	g_testNoGamerules = false;
	if (!g_testArmed)
		return;

	for (new i = 0; i < g_cpCount; i++)
		dodx_objective_set_data(i, CP_owner, g_testSavedOwner[i]);
	if (dodx_has_gamerules()) {
		dodx_set_team_score(ALLIES, g_testSavedScore[ALLIES]);
		dodx_set_team_score(AXIS, g_testSavedScore[AXIS]);
	}

	g_matchActive = false;
	if (equal(g_matchId, "tier2-capout-test"))
		g_matchId[0] = 0;
	g_capoutRecoveryDone = false;
	g_lastCPFlipTime = 0.0;
	g_lastCPFlipTeam = 0;
	g_scoreAtLastFlip = 0;
	g_testArmed = false;
}
#endif
