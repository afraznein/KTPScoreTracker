# KTP Score Tracker v1.1.9

Verbose capture scoring plugin for KTP Day of Defeat servers. Outputs real-time capture notifications to chat and logs detailed HLStatsX-compatible entries to the server log.

## Features

- Real-time chat notifications when flags are captured (who captured, how many points)
- Batched multi-player capture display (all cappers in one line, split across lines when long)
- Per-player capture stats tracked across the match, both halves, keyed by SteamID so a reconnect or the halftime map change does not reset them
- End-of-match capture summary printed to chat, including cappers who left before the end
- HLStatsX-compatible server log entries for future stats integration
- **Timelimit capout recovery** — awards a capout bonus the engine drops (see below)

### Timelimit Capout Recovery

⚠️ **This mutates the final score.** It is the one feature here that does more
than report.

When a team captures the last control point in the *same engine frame* that
`mp_timelimit` fires, the game DLL never processes the capout bonus — the team
caps out but is not awarded for it. This plugin detects that case (CP ownership
change within `CAPOUT_RECOVERY_WINDOW`, 2.0s, of the timelimit) and awards the
missing bonus via DODX, announcing it in chat.

Guarded so it can fire at most once per half (`g_capoutRecoveryDone`), and
hardened for the pre-changelevel window where gamerules may already be torn down
— if the award cannot be made safely it is skipped rather than half-applied.

Outcomes are logged either way: `KTP_CAPOUT_RECOVERY` on success,
`KTP_CAPOUT_RECOVERY_FAILED` when the bonus could not be awarded. If a final
score is ever disputed, grep for these first.

The bonus amount comes from `mp_clan_scoring_bonus_allies` /
`mp_clan_scoring_bonus_axis` (read only — map configs set them). Recovery is
skipped when the relevant cvar is `<= 0`. The map configs set 60; `basicdraft.cfg` sets 1000.

⚠️ **Before 1.1.7 this never ran.** The `Final Scores` logevent was registered
with an argument count AMXX rejects, so the handler was never called and nothing
logged an error. 1.1.7 fixes the registration. It still has to pass the Tier 2
capout case before the plugin is enabled anywhere, and one real half has to
run to the timelimit with the plugin loaded: the Tier 2 case injects its own
`Final Scores` line, so it cannot show where the game DLL's real line falls
against the map-change latch. Every run of the handler logs
`ST_CAPOUT_HANDLER` (its inputs) and exactly one `ST_CAPOUT_DECISION`
(`award` or `skip` with a reason) to the AMXX log, which is what that half is
read by.

A `KTP_TEST_MODE=1 bash compile.sh` build (output in `compiled/test/`, never
staged; its version carries a `-test` suffix) adds two rcons for that case: `amx_ktp_score_test_capout <1|2>
<award|engine|nogamerules>` stages a capout and logs DoD's `Final Scores` line
through the engine log, and `amx_ktp_score_test_reset` puts CP owners, team
scores and match state back.

## Requirements

- **DODX module with CP tracking** (controlpoints_init, dod_control_point_captured, dod_score_event forwards)
- **KTPMatchHandler v0.10.39+** (for ktp_match_start/ktp_match_end forwards) — 0.10.39 is the real floor, not 0.10.1: that release added the 4th `half` parameter to `ktp_match_start` and made it fire on every half. Against 0.10.1–0.10.38 this plugin mis-binds the forward. `ktp_match_aborted` (1.1.6+) needs **0.10.188+**; on an older handler it never fires, and an aborted match stays armed until the next map as before.
- **`ktp_matchhandler.inc` at build time** — the forward signatures. `compile.sh` takes it from a sibling `KTPMatchHandler` checkout (or `KTPMATCHHANDLER_ROOT`) and otherwise uses the vendored `include/ktp_matchhandler.inc`, which is what CI builds with. Refresh the vendored copy when KTPMatchHandler changes a forward; `compile.sh` warns when they differ, and CI fails when they differ in anything but comments (`scripts/check_matchhandler_header.py`).
- **`ktp_version_reporter` shared include** (KTPAMXX) — enrolls the plugin in the fleet-wide `amx_ktp_versions` rcon (ADMIN_RCON); also a hard build dependency

## Installation

1. Compile the plugin (see Build below)
2. Copy `KTPScoreTracker.amxx` to `addons/ktpamx/plugins/`
3. Add `KTPScoreTracker.amxx` to `addons/ktpamx/configs/plugins.ini`

> This plugin is **per-instance opt-in**, and the KTP fleet's canonical
> `plugins.ini` deliberately leaves it commented out — so it is staged and
> version-tracked everywhere while running almost nowhere. Anyone verifying a
> deploy by looking for it in a running server's plugin list will correctly find
> nothing and wrongly conclude the deploy failed. On the fleet, the md5 on disk
> is the check that means something.

## Build

```bash
wsl bash -c "cd '/mnt/n/Nein_/KTP Git Projects/KTPScoreTracker' && bash compile.sh"
```

## Chat Output Examples

**During match (flag capture):**
```
[KTP] Axis captured POINT_ANZIO_PLAZA: kroD- (+2), haha look at this. (+2), CHIRIMBOLOIDE (+2)
[KTP] Allies captured POINT_ANZIO_STREET: soul! CrankinHawg (+2)
```

**End of match:**
```
[KTP] === Capture Summary ===
[KTP] kroD-: 5 caps, 12 pts | soul! CrankinHawg: 4 caps, 10 pts
[KTP] haha look at this.: 3 caps, 8 pts | CHIRIMBOLOIDE: 2 caps, 4 pts
```

With no captures on record the summary collapses to a single line:
```
[KTP] === Capture Summary: No captures recorded ===
```

**Capout recovery:**
```
[KTP] CAPOUT RECOVERY: Allies captured all 5 flags at timelimit — +60 bonus points awarded
```

## Server Log Format

`KTP_CP_CAPTURED` and `ktp_cap_score` are emitted **only while a match is live**.
Warmup captures — including the pre-`.ready` half-2 window, where the matchid is
deliberately still populated — produce chat output but no log entry. An aborted
match (`.forcereset`, a second-half `.cancel`, an abandoned half) disarms the plugin
through `ktp_match_aborted` (1.1.6+): the matchid and per-player stats are cleared and
no summary is printed.

`ktp_cap_summary` carries the name, userid and team last seen on that player's most
recent capture, so a player who left before the end is still listed.

**The CP on a score event comes from DODX.** It is exact from the KTPAMXX build
carrying `6b460a0a4`, which records the pending CP per player when SetObj arrives.
On an older DODX, two flags taken by the same side within about 0.25 s give both
sets of cappers the second flag's index in `ktp_cap_score` and in chat. Since 1.1.9
the chat line takes its flag and team from the score event that opens the batch,
not from the last capture forward, so it follows the same `cp_index` as the log.

**CP ownership change:**
```
KTP_CP_CAPTURED (cp "3") (name "POINT_ANZIO_PLAZA") (new_owner "2") (old_owner "1") (matchid "1772072225-ATL5")
```

**Per-player score:**
```
"kroD-<17><STEAM_0:1:443810><Axis>" triggered "ktp_cap_score" (cp "3") (cpname "POINT_ANZIO_PLAZA") (points "2") (matchid "1772072225-ATL5")
```

**End-of-match summary:**
```
"kroD-<17><STEAM_0:1:443810><Axis>" triggered "ktp_cap_summary" (captures "5") (cappoints "12") (matchid "1772072225-ATL5")
```

**Capout recovery** (awarded):
```
KTP_CAPOUT_RECOVERY (team "Allies") (bonus "60") (old_score "12") (new_score "72") (cps "5") (matchid "1772072225-ATL5") (elapsed "0.031")
```

**Capout recovery** (write rejected — nothing awarded):
```
KTP_CAPOUT_RECOVERY_FAILED (team "Allies") (bonus "60") (matchid "1772072225-ATL5")
```

These two are the audit trail for any score the plugin changed.

## Related Projects

- [KTPMatchHandler](https://github.com/afraznein/KTPMatchHandler) - Match workflow (provides match start/end forwards)
- [KTPAMXX](https://github.com/afraznein/KTPAMXX) - Scripting platform with DODX module (provides CP forwards)

## Version

Current: v1.1.9

See [CHANGELOG.md](CHANGELOG.md) for full version history.
