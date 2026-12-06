# Changelog

All notable changes to KTPScoreTracker will be documented in this file.

## [Unreleased]

### CI

**CI now fails when the vendored forward header drifts, and compiles the test
build.** CI builds with `include/ktp_matchhandler.inc`, and the only drift check
was a local `[WARN]` in `compile.sh`, so a forward signature changed in
KTPMatchHandler would have left CI green while the handler here mis-bound. A new
`header-and-test-build` job fetches KTPMatchHandler's header from `main` and
runs `scripts/check_matchhandler_header.py`, which fails on any difference
outside comments and whitespace. The same job compiles the `KTP_TEST_MODE`
variant, which no CI step built before, so an error inside the test-mode block
surfaced only when someone built the Tier 2 runner artifact. The vendored header
is refreshed to KTPMatchHandler's current copy (comments only; the signatures
were already identical).

### Documentation

**A reported CP index-space bug did not reproduce — pinned the invariant so the
"fix" is not attempted again.** The report was that `g_cpName[]` is written by
dodx array slot and read back by DLL `cp_index`, mislabelling capture points.
Measured against the module source instead: dodx enforces
`array position == the SetObj cp_index the DLL uses` (KTPAMXX
`modules/dod/dodx/moduleconfig.cpp`, in the DLL-master resolve), and
`dod_control_point_captured` / `dod_score_event` both dispatch that same array
position — `usermsg.cpp` reads `mObjects.obj[id]` with the very value it
forwards. So the write space and all three read spaces are one space, and the
reads at `dod_control_point_captured`, `dod_score_event` and `flush_capture`
were already correct.

The genuinely confusable value is `CP_index`, which dodx defines as the 1-based
point number (`obj[i].index == i + 1`) and which this plugin never reads.
Remapping the reads onto it would have introduced exactly the off-by-one
mislabelling the report described. Comments now state the space at the cache
site, because nothing on the Pawn side can query it — that gap is what
`afraznein/KTPAMXX#56` asks to close with a queryable index-space native.

No behaviour change; comment-only in the `.sma`.

**Timelimit capout recovery was entirely absent from the README** — the one
feature in this plugin that mutates the final score rather than reporting it.
Shipped in 1.1.0 and hardened since, but a reader would have had no idea the
plugin can award points.

Documented what it does (awards a capout bonus the game DLL drops when the last
CP is captured in the same engine frame `mp_timelimit` fires), its guards
(once per half via `g_capoutRecoveryDone`; skipped rather than half-applied in
the pre-changelevel window), and its log markers `KTP_CAPOUT_RECOVERY` /
`KTP_CAPOUT_RECOVERY_FAILED` — which are the audit trail if a final score is
ever disputed.

**Documented minimum was a version line too low.** README and the source header
both claimed KTPMatchHandler v0.10.1+; the plugin's `ktp_match_start` handler
takes the 4-arg signature with `half`, which landed in **0.10.39**. On
0.10.1–0.10.38 the forward mis-binds. Corrected in `README.md`,
`KTPScoreTracker.sma`, and `CLAUDE.md`.

**Other README gaps closed:**
- `KTP_CP_CAPTURED` / `ktp_cap_score` are gated on `g_matchActive` as of 1.1.4,
  but the log-format section still read as unconditional. Warmup captures
  produce chat output only — now stated above the examples.
- Capout recovery's two log lines now carry their actual field formats, and the
  `mp_clan_scoring_bonus_allies`/`_axis` cvars it reads are named.
- `ktp_version_reporter` added to Requirements (hard build dependency; enrolls
  the plugin in the fleet-wide `amx_ktp_versions` rcon).
- End-of-match summary noted as connected-players-only — a capper who leaves
  before match end appears in neither the chat summary nor `ktp_cap_summary`.
- Added the "No captures recorded" chat variant and the capout-recovery chat line.

**Repo skill:** the constants rule forbade a local `TEAM_ALLIES`/`TEAM_AXIS`
duplicate that the shipped source contains, so it read as violated on first
inspection. Restated as legacy — prefer `ALLIES`/`AXIS`, don't add call sites.

## [1.1.9] - 2026-12-05

### Fixed

**The end-of-match capture summary covered the second half only.** Per-player
stats were indexed by player slot and cleared in `client_disconnected`. In
extension mode KTPAMXX fires `client_disconnected` for every player at every map
change, including the halftime one, so every first-half capture was wiped before
the summary printed. A player who reconnected mid-half lost their count the same
way, and the summary left out anyone who had left. Stats are now keyed by SteamID
(by userid for shared ids such as `BOT` or `STEAM_ID_LAN`) and cleared only at
the match boundary, so the disconnect clear is gone. A capper who left still
appears in the chat summary and in `ktp_cap_summary`, with the name, userid and
team last seen on a capture. The log line's format is unchanged.

**A capture line could be labelled with another flag and team.** Only the
capture forward set the pending batch's CP and owner, and score events arrive
from each capper's own PreThink about 0.25 s later. If the other team took a
second flag in that gap, the first flag's cappers were printed under the second
flag's name and team. If one capper's score came in after the batch flushed, it
opened a new batch labelled `CP_-1`. A score event that opens a batch now sets
the CP from its own `cp_index` and the team from the player.

**Long capture lines were cut off in chat.** The player list was built into one
512-byte line, well past what a chat message carries, so the last cappers were
dropped on a big capture with long names. It is now split across lines.

### Changed

- A failed `Final Scores` logevent registration is logged instead of ignored.
- A `KTP_TEST_MODE` build reports its version as `1.1.9-test`, so it cannot be
  mistaken for the production build by `amx_ktp_versions`. Stage it on the Tier 2
  runner with `--version 1.1.9-test`.
- README: the CP-attribution limit is restated for the KTPAMXX build that fixed it,
  the summary is no longer described as connected-players-only, and the capout
  examples use the map configs' bonus.

## [1.1.8] - 2026-12-03

### Added

**Diagnostic log lines for the capout-recovery handler.** The Tier 2 capout case
proves the logevent filter and the handler logic, but it emits its own `Final
Scores` line, so it cannot show three things about a real timelimit: whether the
game DLL's line arrives before KTPAMXX latches the map change (after it, the
logevent is dropped and recovery never runs, silently), whether it arrives
before KTPMatchHandler reads the half scores at its first `pfnChangeLevel`, and
whether a normal capout inside the 2 s window already carries the bonus.

- `ST_CAPOUT_HANDLER` is logged on every entry, before any guard, with
  gametime, `active`, `done`, `cps`, `gamerules`, `since_flip` (-1 if no flip
  this half), `flip_team`, `flip_score`, `all_owner` and `scores=<allies>:<axis>`.
- `ST_CAPOUT_DECISION award|skip reason=<...> delta=<n> bonus=<n>` is logged
  exactly once per entry. The guard returns that used to be silent now say
  which guard fired (`not_live`, `already_done`, `no_cps`, `no_gamerules`,
  `no_recent_flip`, `mixed_owner`, `owner_not_flip_team`, `engine_handled`).

Both go through `log_amx`, so they land in the AMXX log in execution order with
KTPMatchHandler's `event=PFN_CHANGELEVEL_FIRED`. They are not `log_message`
lines and add nothing to the HLStatsX feed. No behaviour change: the guards,
their order and the award path are as in 1.1.7; the gamerules query and the
CP-ownership scan now run before the guards instead of after the first three,
and both are read-only.

## [1.1.7] - 2026-12-02

### Fixed

**Capout recovery never ran.** `register_logevent("logevent_final_scores", 0,
"0=Final Scores")` could not work, for two independent reasons:

- KTPAMXX's `LogEventsMngr::registerLogEvent` returns 0 for an argument count
  below 1, so the logevent was never registered. `register_logevent` returns 0
  with no error, and the plugin ignored the return.
- Logevents dispatch by exact argument count, and DoD's line
  (`Final Scores: Allies: %d   Axis: %d`, read from `dod_i386.so`) has no
  quotes or parens, so it parses as one argument holding the whole line,
  newline included. `=` is an exact `strcmp` against that, so it could not match.

Now `register_logevent("logevent_final_scores", 1, "0&Final Scores:")`. The
plugin is enabled nowhere, so nothing live changes.

### Added

**`KTP_TEST_MODE` build for the Tier 2 capout case.** `KTP_TEST_MODE=1 bash
compile.sh` builds to `compiled/test/` and is never staged. It adds:

- `amx_ktp_score_test_capout <1|2> <award|engine|nogamerules>`: saves CP owners
  and team scores, sets every CP to the team, arms the same state a last-flag
  capture leaves, and logs DoD's `Final Scores` line through the engine log. So
  the registered filter decides whether the handler runs. `engine` pre-adds the
  bonus to the team score; `nogamerules` makes the handler see gamerules as
  unavailable. Replies `KTP_SCORE_TEST: mode=... before=... after=... done=...`.
- `amx_ktp_score_test_reset`: restores CP owners, team scores and match state.

Both are `ADMIN_RCON` and `cmd_access`-checked. A normal build contains neither,
nor the gamerules override in `logevent_final_scores`.

## [1.1.6] - 2026-12-02

### Fixed

- **An aborted match left the plugin armed.** KTPMatchHandler 0.10.188 added
  `ktp_match_aborted` for a second-half `.cancel`, a `.forcereset` and an abandoned half,
  none of which fires `ktp_match_end`. `g_matchActive` stayed set until the next map, so
  every later capture on that map was counted into match stats and logged under the
  aborted matchid. The new handler clears `g_matchActive`, flushes the pending capture
  batch, clears the matchid and resets per-player stats. It prints no summary.

### Changed

- **The plugin includes `ktp_matchhandler.inc`**, so its forward handlers are checked
  against KTPMatchHandler's signatures at compile time instead of mis-binding at runtime.
  The local `MatchType` enum stays as the tag the header expects. `compile.sh` prefers a
  sibling `KTPMatchHandler` checkout (or `KTPMATCHHANDLER_ROOT`) and falls back to the
  vendored `include/ktp_matchhandler.inc`, warning when the two differ.

### Documentation

- README states that a score event's CP is resolved by DODX and can take the most
  recently flipped CP when two flags fall within about 0.25 s.

## [1.1.5] - 2026-08-09

### Fixed

- **ST-05 — a comment claimed a live branch was dead.** It said dodx *raises a native error* on
  failure, so the checked branch "only becomes live once dodx_set_team_score honors its
  return-0 contract". That contract shipped in **KTPAMXX 2.7.22** and has been fleet-live since
  07-11, so the branch has been the live failure path for weeks. ⚠️ The stale phrase spans a line
  break, so a single-line grep for it returns a false zero — it has to be read, not grepped.

### Changed

- **ST-04 — retired the local `TEAM_ALLIES`/`TEAM_AXIS` defines.** `dodconst.inc` already defines
  `ALLIES`/`AXIS` with the same values, and `flush_capture` was already using those, so the file
  carried two symbol sets for one value — which is how they silently desync. Values identical, so
  compiled logic is unchanged.
- **ST-03 — deduped the capout-bonus lookup** into `get_capout_bonus()`. The two call sites were
  byte-identical; a future edit to one cvar name would have desynced them.

## [1.1.4] - 2026-07-18

### Fixed
- **ST-01: warmup control-point captures were logged under the live matchid.** `dod_control_point_captured` (`KTP_CP_CAPTURED`) and `dod_score_event` (`ktp_cap_score`) called `log_message` unconditionally with `g_matchId`, which is deliberately kept populated across the h1→h2 map change. During the h2 warmup window (post-map-change, pre-`.ready`) ordinary caps were tagged with the prior half's live matchid and were indistinguishable from official in-match captures to any HLStatsX consumer correlating by matchid. Both log lines are now gated on `g_matchActive`, mirroring the counter gate the in-memory stats already had (the leak v1.1.3 closed for counters but not for log output). Chat feedback is unaffected.
- **ST-02: deferred capture-flush read the player name by a stale slot.** `dod_score_event` batches the scoring slot id and flushes 0.1s later via `set_task`; `flush_capture` called `get_user_name()` on the stored slot with no connection/identity check, so a disconnect (or a new player landing in the recycled slot) within that window could print a blank or wrong name. Now snapshots the userid at add time and, at flush, only trusts the live name when the slot is still connected and still that userid; otherwise falls back to "a departed player".

## [1.1.3] - 2026-07-08

### Fixed
- **Match linkage restored for explicit-OT matches** (2026-07-06 wave-2 plugin assessment). `ktp_match_start` copied `matchId` only when `half == 1`, but `.ktpOT`/`.draftOT` matches fire their first start with half=101 (halves are 1, 2, or 100+round) — so every `KTP_CP_CAPTURED`/`ktp_cap_score`/`ktp_cap_summary`/capout line in an explicit-OT match carried `matchid=""`. Worse variant (confirmed reachable): `.forcereset` does not fire `ktp_match_end`, so the *previous* match's id survived and the next explicit-OT match logged all its captures under the stale id. Now the id is copied on every `ktp_match_start`, and per-match stats reset on a changed id OR half==1 — the half==1 arm covers 1.3-Community ids, which carry no timestamp and repeat identically when the same queue restarts after a `.forcereset` (a changed-id-only boundary would leak the aborted attempt's caps into the restart).
- **Substitutes no longer inherit a leaver's capture stats.** Per-player cap stats are slot-indexed with no disconnect reset — a sub joining into a leaver's slot mid-match inherited their caps/points and was credited with them in the end-of-match summary and `ktp_cap_summary` log lines. The slot's stats now clear in `client_disconnected`.
- **Half-2 pre-live warmup caps no longer count as match stats.** `g_matchActive` persisted across the h1→h2 map change (globals survive map changes in extension mode), so caps during half-2 warmup — before the half went live — accumulated into match stats under the live matchid. `plugin_init` now disarms match attribution (and clears the pending capture batch) at every map boundary; `ktp_match_start` re-arms it when the half goes live. `g_matchId` intentionally still carries across the mid-match map change.

## [1.1.2] - 2026-07-06

### Fixed
- **Capout recovery hardened for the pre-changelevel window** (2026-07-05 full-stack review #13). `award_capout_recovery` runs from the "Final Scores" log event — timelimit expiry, BEFORE changelevel, the exact window the project's score-restoration warning covers. Old defects: no `dodx_has_gamerules()` guard, so the recovery decision could be computed from mixed sources (`dodx_get_team_score` silently falls back to the message-tracked score when gamerules is unavailable, while the write path needs real gamerules), and the code relied on dodx's native-error abort semantics instead of an explicit checked contract — a failure would surface as AMXX runtime-error spam in the intermission window rather than a clean audit line. Now: `logevent_final_scores` bails early (with a log line) if gamerules is unavailable, and the `dodx_set_team_score` write is explicitly checked — the failure branch logs `KTP_CAPOUT_RECOVERY_FAILED` and awards nothing. (Note: the checked branch becomes fully live once dodx honors its documented return-0 contract instead of raising a native error — queued module-side; either way no failure can produce the success broadcast/chat/log.)
- **`dod_score_event` guards the player id** before logging/batching — matches the guard the stats path already had; prevents malformed HLStatsX `ktp_cap_score` lines on edge ids. Also fixes a real pre-existing wedge: a garbage id was appended to the pending batch *before* `get_user_name` raised its runtime error, and every later flush attempt then aborted before the state reset — permanently poisoning the capture batch until map change.

### Docs
- In-file header/version comment synced (was stale at 1.1.0); missing 1.1.0 CHANGELOG entry below restored; README version footer corrected (was 1.0.0).

## [1.1.1] - 2026-04-25

### Added
- **Adopted `ktp_version_reporter` shared include** — plugin now registers with the fleet-wide `amx_ktp_versions` rcon command (ADMIN_RCON). Output reports name, version, build SHA, and build time alongside other KTP plugins. See KTPMatchHandler 0.10.116 for the canary release introducing the include.
- **`compile.sh` build-info generation** — git short SHA + UTC build time written to `build_info.inc` and baked into the .amxx so the rcon command can report what's actually deployed.

## [1.1.0] - 2026-04-01

### Added
- **Timelimit capout recovery** — detects when a team captures all control points in the same engine frame that timelimit fires (which prevents the game DLL from processing the capout bonus). Hooks the "Final Scores" log event to catch intermission start, reads `CP_owner` for all CPs via DODX, compares the team score against a snapshot taken at the last CP flip, and awards the stolen `mp_clan_scoring_bonus_allies/axis` via `dodx_set_team_score` + `dodx_broadcast_team_score` when the engine didn't. One-shot per half; logs `KTP_CAPOUT_RECOVERY` for HLStatsX/audit.

_(This entry was reconstructed 2026-07-06 — the 1.1.0 release shipped without a CHANGELOG entry; details from the in-file changelog.)_

## [1.0.0] - 2026-02-26

### Added
- **Initial release** - Verbose capture scoring plugin
- Real-time chat notifications for flag captures with player + point attribution
- Batched multi-player capture display (all cappers shown in one message)
- Per-player capture stats tracked across the match
- End-of-match capture summary sorted by points
- HLStatsX-compatible server log entries: `KTP_CP_CAPTURED`, `ktp_cap_score`, `ktp_cap_summary`
- Match state integration via KTPMatchHandler forwards (ktp_match_start/ktp_match_end)
