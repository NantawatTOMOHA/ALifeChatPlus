# B42.22.2 performance patch — ALifeChatPlus

Date: 2026-12-02  
Target: Project Zomboid B42.22.2, single-player  
Scope: low-risk Lua-side overhead reductions based on the 2026-12-02 05:29 Rukx capture and current source.  
Safety: source only; no save, Workshop installation, or live game files are changed.

## Evidence from the 2026-12-02 05:29 capture

This capture is useful for identifying non-horde hitches, but it does **not** reproduce the user's large-horde case.

- 05:30:23 — 2,025.7 ms frame, 2,023.9 ms attributed to Lua. Vanilla `MainScreen.lua:1667` accounts for 1,628.9 ms; `KnoxMenuScene.lua:3278` 311.3 ms; EscapeFromZomboidFirearms 44.3 ms.
- 05:30:24 — 556.3 ms frame, with `TIYLFullClothingUIFix.lua:3284` at 492.9 ms.
- 05:32:11 — 6,570.3 ms frame, 3,090.3 ms Lua and 3,480.0 ms engine. `A-Qo-Life/PublicMapServer.lua:3` accounts for 1,321.1 ms; vanilla WorldGen attachments 669.1 ms; ProjectALife runtime module load 162.9 ms.
- 05:34:14 — 16,573.6 ms frame, 10,692.5 ms Lua and 5,881.0 ms engine. ProjectALife server bootstrap startup is 3,215.3 ms; ALifeHandlers runner is 634.3 ms across 24,038 calls; WaterRestoration is 578.5 ms across 24,037 calls; BulkPallets is 521.0 ms across 24,037 calls; Railroader is 404.8 ms across 24,037 calls. The matching call counts suggest a high-volume event fan-out during load, but the exact event still needs attribution.
- 05:34:20 — 1,254.8 ms frame, 947.7 ms Lua. ProjectALifeJimmy Residents Adopt is 162.1 ms, Manage 94.7 ms, Stores 92.1 ms, Residents Server 69.7 ms, and ALifeCampKit 62.5 ms.
- The capture records Lua/GC and engine-only pauses, including GC readings up to about 1.76 s and engine-only frames above 1.6 s. These cannot be fixed solely by editing ALifeChatPlus Lua.
- The log reports zero zombies at 05:33:50 and four at 05:34:14. It therefore cannot validate performance with 1,000–3,000 zombies.

## Source changes in this branch

1. **ALifeHealth timing sampler**
   - Exact successful-call counts are retained.
   - Elapsed time is sampled once per eight successful calls by default and extrapolated.
   - The reported maximum is the largest sampled call, not a guaranteed maximum over every invocation.
   - This removes two engine-clock reads from seven out of every eight hot callback calls.

2. **ALifeFx profiling becomes opt-in**
   - `fxPerf` defaults to false.
   - Normal painter execution no longer performs per-painter clock calls.
   - The existing painter profiler remains available for targeted diagnostic runs.

3. **Head glyphs and edge arrows**
   - Iterate the already cached party rows directly.
   - Avoid allocating a new filtered list every render frame.
   - Preserve the existing display filters and drawing logic.

4. **RTS overlay idle path**
   - When there is no selected NPC, no drag, no active middle-button press, and no order mark, skip player/mouse lookups and party-row refresh.
   - Input handling and selected-NPC rendering remain unchanged.

## What this patch does not claim

- It does not prove that the user's large-horde movement stutter is fixed.
- It does not fix the engine-only or GC pauses by itself.
- It does not modify ProjectALifeJimmy, ProjectALifeNPCs, A-Qo-Life, WaterRestoration, BulkPallets, Railroader, TIYLFullClothingUIFix, or KnoxInventoryBeta. Their source-level hotspots require separate review and runtime checks.
- The 8 changed Lua files passed the Lua 5.1 syntax workflow in GitHub Actions run `47008674838`. No Lua runtime test, game launch, save-load, or horde benchmark has been run in this environment.

## Required validation

1. Apply this branch only to a copy of the mod and back up the save.
2. Run the same B42.22.2 save and mod list with the same route and camera.
3. Capture the four Rukx files from one session: console, stutters, summary, and totals.
4. Compare frame-time spikes and GC readings before/after.
5. Repeat at 1,000, 2,000, and 3,000 zombies. The current 05:29 capture is not a substitute for this test.
6. Enable `fxPerf` only for a separate diagnostic capture if painter attribution is needed; leave it off for the normal performance comparison.

Static Lua syntax checks now pass. Keep this PR unmerged until game launch, UI interaction, party overlay, RTS orders, save-load regressions, and the horde benchmark pass.


## Follow-up source changes from the 05:28 DebugLog

The same 2026-12-02 capture reports these background maxima:
- `ALifeTalk_PermanentNPCs:tick`: 253.5 ms
- `ALifeLLMTalk_Main:events`: 97.2 ms
- `ALifeLLMTalk_Settlers:tick`: 56.4 ms

The nearby zombie samples in this capture were small (about 4–13); this is not a 1,000–3,000 zombie stress test.

### Permanent NPC copies

The original refresh loop called `ModData.add` from `store()` for each NPC. Since ModData serializes the complete copies table, a batch of N records could serialize the growing table N times. The branch now marks the table dirty and flushes once per batch (or at most once every five seconds while a long batch is in progress); the death hook still flushes immediately.

The protect/capture pass is now a queue processed across ALifeTick invocations with a 1 ms per-call budget and a 4-item hard ceiling. Nearby discovery is reduced to once every 15 seconds, and its registry scan now rejects clearly distant records using their last known position before resolving live shells. Between those capture passes, the stored-copy refresh skips the live-registry traversal entirely. Heavy and respawn phases have separate profiler labels. Respawn scans also cache the single-player coordinates once per scan rather than calling player getters for every saved NPC.

The per-record refresh is budgeted, but the initial nearby discovery call and the respawn table scan are still measured in the next run; do not assume their worst-case cost is eliminated yet.

### Ambient horde-event counting

When `ProjectALife.Perception.snapshotFor` is available, `ALifeLLMTalk_Events` now reuses its recent zombie snapshot and cached coordinates rather than making a second full `getZombieList()` pass with Java position/UID queries for every loaded zombie. It retains the old scan as a fallback when the A-Life snapshot API is unavailable. Dead and A-Life-owned shells are still filtered before the ambient horde count is recorded.

### Settlers

The Settlers base check remains on its existing 30-second interval. Its 56.4 ms maximum may be the one-time load repair or a base-rehome pass; the patch does not reduce its cadence blindly because that could delay settler home/party state reconciliation.


## 2026-12-04 follow-up: measured A-Life overlay frame-time hot paths

The 2026-12-03 `sutter_log/log_01/re/hord/console_001.txt` contains direct `[ALifeFxPerf]` painter timings. Across repeated 10-second windows, the full overlay layer (`ALifeFx.lua` prerender) averaged roughly 25–94 ms per rendered frame. The dominant painters included:

- `fightStrip`: commonly about 20–54 ms per call, worst samples around 75 ms.
- `rts`: commonly about 3–24 ms per call, worst samples around 76 ms.
- `headGlyphs`: commonly about 2–23 ms per call, worst samples around 75 ms.
- `edgeArrows` and `campMarks` were negligible in these windows.

This is actionable evidence for the client overlay, not proof of the 1,000–3,000 zombie scenario: the capture's live zombie count was not consistently available for the painter windows. The earlier source review also found `ALifeFxFight.partyUp()` was called before the poll interval check, causing `partyRows()` to be queried every UI frame. This branch already caches party presence for one second.

### Additional changes in this follow-up

- `ALifeFxFight`: keep the one-second party-presence cache and the existing 500 ms active / 3,000 ms idle fight-view polling; no combat or NPC decision logic changes.
- `ALifeFxGlyphs`: cache actor world positions, glyph selection, textures and world-to-screen projection for 100 ms; continue drawing each UI frame and keep hover suppression live.
- `ALifeFxArrows`: cache player/party world-to-screen projections and arrow state for 100 ms; continue drawing and hit/hover calculations each UI frame.
- `ALifeFx`: check screen dimensions at most twice per second instead of crossing the Java bridge on every frame.

The 100 ms cache intentionally trades at most 100 ms of marker-position freshness for fewer repeated shell lookups and Java projection calls. It does not throttle NPC AI, combat, threat detection, or movement. Lua 5.1 CI and in-game UI interaction tests are required before merge. No save or installed Workshop files are changed by these source edits.

- `ALifeFxRTS`: cache selected NPC shell positions and world-to-screen projections for 100 ms; continue drawing the selected-area highlight and name text every UI frame. Selection changes invalidate the cache immediately.

## 2026-12-04 follow-up: fight-strip text metric cache

- The latest painter capture repeatedly attributes about 32–49 ms per frame to `fightStrip`, making it the dominant measured painter in that capture.
- `ALifeFxFight.paint` now reuses the TextManager reference, Medium-font height, and measured label widths. Widths are cached by rendered label, with a bounded 128-entry cache that resets when full.
- Fight state polling, fade age/alpha, draw calls, layout position, and per-frame visual updates are unchanged. No NPC AI, combat, movement, detection, or save data is changed.
- This removes repeated font-height and string-width measurement bridge calls for stable labels. It is a narrow source-level optimization; its frame-time benefit is not yet measured and must not be described as a verified fix.
- Validation still required: Lua 5.1 CI for this follow-up, B42.22.2 UI runtime test (fight start/end, multiple lines, fade, screen resize), and same-scene before/after Rukx capture. The horde benchmark remains outstanding.
