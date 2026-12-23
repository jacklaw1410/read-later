# Telemetry and sync oplog

Two logs with one job each. `TelemetryLog` records measurements and diagnostics as JSONL files. `SyncOplog` records durable local domain changes as SQLite rows. Neither replaces the other; see [ADR-0004](adr/0004-two-logs.md).

## Telemetry

Source: `packages/ReadLaterCore/Sources/ReadLaterCore/TelemetryLog.swift` and `TelemetryHub.swift`.

### Event shape

Each JSONL line is a `TelemetryEvent`:

| Field | Type | Meaning |
|---|---|---|
| `t` | `Double` | Monotonic seconds since process start (`clock() - originUptime`). |
| `iso` | `String` | Wall-clock time in ISO 8601 with fractional seconds. It has no trailing `Z`; parsers must not require one. |
| `session` | `String` | Short per-process session id. |
| `event` | `String` | Event name. Constants live in `TelemetryName`. |
| `fields` | `[String: String]` | String-valued details. Missing keys mean absent, not zero. |

Event names and field meanings are defined by `TelemetryName` and the call sites. This document does not duplicate the event table.

### Files, buffering and rotation

- Default file: `telemetry.jsonl` under `Application Support/Telemetry/` unless a debug directory overrides it.
- `record(_:fields:)` builds a line, appends it to pending output, updates the in-memory ring and schedules a flush after the flush delay (default 1.0 s). Encoding failure or a write error drops that line instead of throwing to the caller.
- `flushNow()` drains pending lines and writes synchronously. `TelemetryHub.configure()` registers observers for iOS background/foreground and macOS resign/become active notifications; each calls `flushNow()`. `flushIfDue()` writes only when the scheduled deadline has passed.
- Files rotate when the next write would exceed the byte limit (default 1 MiB). Up to 5 files are kept: the current `telemetry.jsonl` plus the newest rotated `telemetry.1.jsonl`, then `telemetry.2.jsonl` up to `telemetry.4.jsonl`; older rotations are dropped. `logFiles()` lists the current file first, then existing rotations.
- `tail(_:)` returns recent events from the in-memory ring (default capacity 200); `pendingCount` counts lines waiting to flush; `contains(event:atOrAfter:)` checks the ring.

### Hub and signposts

`TelemetryHub.shared` owns one `TelemetryLog` and one `SignpostEmitter`:

- `record(_:fields:)` writes to the JSONL log and drives signpost intervals. `launch.process_start` begins the `launch` interval; `launch.first_frame` ends it. `entry.tap` begins the `ttfw` run interval and closes an active run with outcome `superseded`; `speech.first_word` ends the run. Other named events emit signpost points inside the active interval.
- `endRunIfActive(outcome:)` writes `run.end` and ends the active run only if one exists.
- `markEntryReady()` records `launch.entry_ready` and then `launch.first_frame` on the main queue. `markReaderEntered(source:)` records `reader.entered` on the main queue.
- `beginInteraction(_:)` and `endInteraction(_:)` bracket signpost interaction intervals. `flush()` delegates to `flushNow()`.

On platforms without `os` signposts, the emitter keeps only the active-run boolean; the JSONL log still works.

## Sync oplog

Source: `packages/ReadLaterStore/Sources/ReadLaterStore/SyncOplog.swift`, `Schema.swift` and `Store.swift`; row type `SyncOplogEntry` in `packages/ReadLaterCore/Sources/ReadLaterCore/Model.swift`.

The `syncoplog` table is the durable local sync domain log:

```sql
CREATE TABLE syncoplog(
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    device TEXT NOT NULL,
    "at" REAL NOT NULL,
    op TEXT NOT NULL,
    payload TEXT NOT NULL
);
```

`SyncOplogEntry` holds `seq`, `device`, `at: Date`, `op` and `payload: String`. The `at` column stores seconds since the 2001 reference date. `device` identifies the writer. `payload` is a JSON string whose shape belongs to the writer.

`SyncOplog.entries(after:limit:)` reads rows in ascending `seq` order. `SyncOplog.append(op:payload:at:)` inserts a row and records a `store.write` telemetry event with the elapsed milliseconds. It is the testing and manual path.

Production writes insert their oplog row inside the same SQLite write transaction as the domain change:

- `Store.save(document:)` inserts `document.save`.
- `Store.delete(documentID:)` and the supersede cleanup insert `document.delete`.
- Phrase saves insert `phrase.save`.
- Occurrence inserts insert `occurrence.record`.

Those inserts use `SyncOplog.insert(in:device:op:payload:at:)` inside `Store.timedWrite` or another write block. A domain write and its oplog row therefore commit or roll back together. The log is local; no remote mirror consumes it in this repository yet.

## Diagnostics export

`apps/apple/Sources/App/DiagnosticsExport.swift` copies the telemetry JSONL files into a temporary diagnostics folder and writes `summary.json` with schema `rl-diagnostics-2`. `DiagnosticsAdapter` supplies the source path, file count, pending count and pull command to the Settings Diagnostics panel. The panel is available in `Debug` and `Developer` builds. See `apps/apple/README.md`.

## Reading the logs

Files are JSONL; one event per line:

```bash
# Count events by name
jq -r '.event' telemetry.jsonl | sort | uniq -c

# Show one session's events in monotonic order
jq -c 'select(.session == "SESSION_ID") | {t, event, fields}' telemetry.jsonl

# Inspect slow store writes
jq -c 'select(.event == "store.write") | select((.fields.ms // "0" | tonumber) > 16)' telemetry.jsonl

# Inspect the sync oplog in SQLite
sqlite3 store.sqlite 'SELECT seq, device, at, op, payload FROM syncoplog ORDER BY seq;'
```

Telemetry files are diagnostic measurements, not sync input. Never derive durable state or replay work from them.
