# ADR-0007 — Speech callbacks and recorded plan validation

Status: accepted · Date: 2026-12-23 · Supersedes ADR-0003

## Decision

- The karaoke wash follows `AVSpeechSynthesizerDelegate.speechSynthesizer(_:willSpeakRangeOfSpeechString:utterance:)`. `SpeechQueue` maps the reported `NSRange` into a block word slot. `SpeechController.speak(sentences:prefetch:)` defaults prefetch to `SpeechQueue.prefetch` (2); `AVSpeechController` enforces a minimum prefetch window of one utterance.
- Ordered-list items speak their ordinal prefix on the first spoken sentence, and a definition (`dd`) following a term (`dt`) speaks the term as a prefix. The stored `Sentence` remains an exact slice of `Block.text`; `OrdinalWash` adjusts reported ranges to account for the spoken prefix.
- `SpokenPlanBuilder.build` counts sentences that are not exact slices of their block text and stores the count in `BlockPlan.validationFailures`. It returns the plan with that count. `SpokenPlanInvariant.violations(in:)` exposes the same check to tests and callers. The app does not reject a plan at load time and does not block playback when the count is non-zero. `tools/blockplan` writes the plan and exits zero.
- Pull quotes get spoken sentences from the reader's effective plan (`effectiveBlocks` / `Block.resolvedSpokenSentences`), while the extracted plan marks pull quotes as having no body speech. Table captions are spoken when present; table bodies are not.

## Context

ADR-0003 claimed a load-time invariant check that blocked playback, a non-zero exit without writing from the plan tool, and specific empirical timing figures. Current code records the violation count and continues; the plan tool does not fail on that count; the UI and readers resolve pull quotes separately from `SpokenPlanEngine.neverSpoken`. The empirical figures are not encoded in current source or tests. ADR-0003 remains as decision history.

## Consequences

- Wash highlighting remains callback-driven, with prefix adjustment for ordered-list and definition utterances.
- A malformed slice plan is observable through `validationFailures` and `SpokenPlanInvariant`, but calling code must check it to enforce zero failures. Fixtures and tests assert zero violations where required; playback does not fail closed.
- Any future enforcement at load time or in the plan tool is a behavior change that needs a new decision.
