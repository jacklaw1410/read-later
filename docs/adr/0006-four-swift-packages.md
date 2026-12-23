# ADR-0006 — Four Swift packages and shared Core types

Status: accepted · Date: 2026-12-23 · Supersedes ADR-0001

## Decision

The Swift code has four packages under `packages/`:

- `ReadLaterCore`: block model, extraction, classifier, spoken plan, speech queue, telemetry, invariant checks and in-process protocols/value types. It imports Foundation, SwiftSoup, Dispatch and `os`; it has no UI, store or pack dependency.
- `ReadLaterPacks`: pack manifest, verifier, index builder, installer state machine and registry client. It is standalone, with Swift Crypto and system compression/SQLite.
- `ReadLaterStore`: GRDB/SQLite schema, migrations, FTS search, raw pages, sync oplog and store operations. Its source target depends on `ReadLaterCore`.
- `ReadLaterUI`: Calm Editorial views, reader surface, lookup, library and settings. Its source target depends on `ReadLaterCore`; its test target also depends on `ReadLaterStore`. Its generated token files live in `Generated/`; hand-written `Theme.swift` lives in `Views/`.

The app target in `apps/apple` is the composition root. App sources import all four packages. There is no `ReadLaterTestKit` package; test support lives in each package's test target and in `apps/apple/TestSupport`, `E2ETests/Support` and the app test bundles. `tools/blockplan` is a separate Swift executable that depends on the local `ReadLaterCore` package.

Two versioned JSON contracts remain explicit seams:

- `contracts/block-plan.v1.json` is the extraction shape shared with the research gate, fixture validation and other consumers. `ReadLaterCore.BlockPlan` mirrors it; renaming a field is a schema version bump.
- `contracts/pack-manifest.v1.json` is the published dictionary-pack manifest shape. `ReadLaterPacks` decodes it for the registry/install path.

Those contracts are not the only connection between Swift modules. Store and UI import `ReadLaterCore` types directly, and the in-process protocols live in Core. `tools/contracts/validate.py` checks the contract fixtures and page-plan source hashes.

## Context

ADR-0001 described five packages, included a `ReadLaterTestKit` package and said packages touch only through JSON contracts. The current tree has four packages and no TestKit; Swift packages share Core value types and protocols directly. The core boundaries that still hold are the versioned extraction contract, no cross-platform UI sharing and the app as composition root.

## Consequences

- Keep `ReadLaterCore` free of UI, store, pack and platform-app imports.
- Change contract fields through a schema version bump and matching fixtures.
- Add shared test helpers where their owning package or app test target can use them; do not add a synthetic test-kit package.
- Fixture loading may cross the contract boundary through files in `fixtures/`; runtime module wiring uses Swift types.
