# ADR-0005 — Document logic leaves AppModel

Status: accepted · Date: 2026-11-29

## Decision

`RootView.swift` holds views only. Three units replace the one `AppModel`
class:

- `DocumentController` owns the store, the recorder, and every path that
  opens, closes, resolves, refetches, releases, or forgets a document. It
  imports no SwiftUI and writes no user-facing string. It returns typed
  outcomes: `OpenOutcome` (with `OpenNotice` and `LibraryActionError`) and
  `LibraryUpdate`.
- `StoreBootstrap` owns the store directory, the store open, and the debug
  seed.
- `AppModel` owns all observable state (`session`, `library`,
  `libraryMessage`, `readerSource`, `openToken`, `readerNotice`), the two
  sheet flags, and every `LibraryCopy` mapping. Views keep calling `AppModel`
  only.

The recorder-drain-before-delete rule lives once, in `DocumentController`, so
`releaseCopy` and `forget` cannot drift apart. The controller never imports
SwiftUI, so it cannot raise a view or read a view value.

`LibraryActionError.reported` carries an ingest failure message that
`ArticleIngress` already wrote. The controller passes that text through as
data; it authors no wording of its own.

## Context

`AppModel` mixed four concerns: observable state, service wiring, store and
recorder ordering, and document lifecycle. The open paths carried the
failure-order comments, and the library actions reached the same store and
recorder. One class made a reader bounce between it, `Store`, and
`ReaderSession` to understand one flow.

The app target has no second implementation of the store or the speech
controller, and the views already call `AppModel` for every action. The split
moves code by ownership; it adds no protocol and no dependency-injection
container.

## Consequences

- `AppModel` is a thin facade. It applies a typed outcome to observable state
  and maps `OpenNotice` / `LibraryActionError` to `LibraryCopy`.
- The first-failure-wins rules move with the operations, expressed as
  `outcome.error == nil` instead of `libraryMessage == nil`. The wording stays
  in `AppModel`.
- `openLatestSavedPlace` names a failed store read unconditionally; that path
  passes `forceError` to the model.
- No test file changes and no behavior change. The demo and library open
  paths, the rewrite notice, the supersede rescue, and the position flush keep
  their order.
- No view split. `ReaderScreen` and `ReaderChrome` stay in `RootView.swift`.

## Rejected

- `LibraryController`. Library actions need the same recorder drain as close.
  A second controller would either duplicate that rule or take ownership of
  the recorder away from document logic, while `AppModel` would have to keep
  the observable `library` and `libraryMessage` anyway.
- A protocol seam for the controller. There is one store and one speech
  stack; a protocol would add a second name for the same object with no
  substitute.
- Splitting the views in the same change. The issue is document logic; a view
  move adds diff noise and no seam.
