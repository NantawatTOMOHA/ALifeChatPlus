# Stutter diagnostics patch — B42.22.2

This branch adds **measurement only**. It does not change NPC decisions, schedules, painter order, callback cadence, save data, or A-Life feature settings.

## What one capture records

### Existing Rukx Stutter Watch files
The current collector already records:
- logic-frame duration, worst frame, and count above its 40 ms threshold;
- Lua time grouped by mod and function for game-update and UI/render;
- garbage-collection time;
- rolling 10-second summaries and whole-session totals;
- individual stutter events with timestamps (when the installed collector writes them).

Keep all four outputs from the same run:
- `console.txt`
- `stutters_YYYY-MM-DD_HH-MM.log`
- `summary_YYYY-MM-DD_HH-MM.log`
- `totals_latest.txt`

Do not mix files from different sessions.

### New ALifeFx instrumentation
Every 10 seconds, `[ALifeFxPerf]` reports:
- number of world-layer frames measured;
- total, average, and worst time spent in the complete ALifeFx painter layer;
- per-painter calls, total, average, and worst time;
- painter errors.

This decomposes the previously expensive `ALifeFx.lua:runPainters` aggregate into the individual registered painters (head glyphs, edge arrows, camp marks, fight strip, RTS).

### New camp hourly instrumentation
Whenever the in-game hour changes, `[ALifeCampKitPerf]` reports:
- in-game hour;
- callbacks completed / registered;
- total callback time;
- each callback's individual elapsed time, including callbacks below 1 ms;
- disabled callbacks and errors.

This isolates the callbacks previously aggregated at `ALifeCampKit.lua:K.beat`.

## One-run capture procedure

1. Back up the save before testing. This patch is intended to be behavior-preserving, but any modded game test should use a backup.
2. Use the same B42.22.2 build, mod list, save, location, camera mode, and A-Life settings that normally reproduce the hitch. Do not toggle Head Glyphs, Edge Arrows, RTS, or other features during the capture.
3. Start a fresh game session so all four collector outputs belong to one run.
4. Load into the save and allow the game to settle for 60 seconds.
5. Reproduce the normal problem: walk and run the same route, with the usual nearby NPCs and zombie density. Do not deliberately open heavy menus unless they are part of the normal reproduction.
6. Continue for at least 10 real minutes or until several representative hitches have occurred. Let at least one in-game hour pass naturally if possible, so the hourly callback report is emitted. Do not force time forward just to trigger it.
7. Exit normally so logs are flushed. Copy the four Rukx files and retain the console lines containing `[ALifeFxPerf]` and `[ALifeCampKitPerf]` (they may already be inside `console.txt`).

## What to send back

Send the four files above from this single session. No screenshots or manually copied excerpts are needed if the full files are available.

## Interpretation limits

This is a comprehensive capture for the **Lua-side** investigation, including the previously identified ALifeFx and camp callback hot spots. It cannot by itself prove that every hitch is caused by Lua: Java/native engine work, GPU stalls, driver stalls, disk I/O, and operating-system scheduling are not fully attributed by these Lua reports. If the global frame report shows a hitch but no matching Lua work, that is useful evidence that we must investigate outside Lua rather than add more Lua probes.

## Branch safety

- Branch: `perf/stutter-diagnostics-2026-11-30`
- Base: `main`
- `main` is not modified and this branch is not merged.
- Remove this diagnostic instrumentation after the root cause is identified and the targeted performance fix is validated.
