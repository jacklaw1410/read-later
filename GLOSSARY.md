# Read Later

A reading app for people who read in a language they are learning. The reader pastes an article, hears it read aloud with a moving highlight, and taps a word for a short gloss in their own language without leaving the page. This glossary defines the terms the code and the UI use. Each concept has one term.

## The reader's experience

**Flow**:
The reader's uninterrupted attention on the text. Product decisions are judged by whether they preserve flow.
_Avoid_: immersion, engagement, focus

**Flow break**:
Any interruption to the act of reading: an unknown word, a lost place, a link, or an app switch.

**MVP**:
The smallest build that preserves flow. Saving articles and footnote notes are included.
_Avoid_: v1, first release, phase 1

**Wash**:
The moving highlight that marks the word being spoken, so the reader can follow the audio and stay in flow.
_Avoid_: highlight, marker, cursor, karaoke

**Wash lead**:
How far, in words, the wash runs ahead of the voice.
_Avoid_: offset, latency

**Following**:
The state in which auto-scroll keeps the wash in view. Turning following off enters Hold. Turning following on ends Hold.
_Avoid_: follow toggle

**Follow dot**:
The control that turns following on and off.
_Avoid_: follow button

**Hold**:
The state where the page no longer follows the wash, so auto-scroll stops. Hold applies whether or not playback runs. The reader enters Hold by moving the page more than `HoldRules.autoScrollTolerance` (140 points) from the gesture baseline while following and driving, or by turning following off, while playing or paused. Hold-by-scroll uses the platform scroll delegate (`willStartLiveScroll`/`didEndLiveScroll` on macOS, scroll-view drag and deceleration callbacks on iOS) and works on iOS 17 and macOS 14. Hold ends by Resume, by the Hold resume control or the wash resume control when they are shown, or by turning following on. While in Hold, Play does not move the page.
_Avoid_: pause (that is audio), lock, detach

**No-yank**:
The rule that auto-scroll never overrides the reader's own scroll.
_Avoid_: sticky scroll, follow

**Resume**:
Ending Hold. The page follows the wash again and brings the wash back into view at once. Playback is unchanged. Restarting audio after a lookup is not Resume; the card says Close.
Invariant: leaving Hold brings the wash back into view immediately.
_Avoid_: return, unhold

**Return**:
Returning the wash to its position after a lookup, note or link, with playback and hold restored. The current build restores playback after a lookup, not the wash position.
_Avoid_: resume

## App states

**App state**:
A state of the app the reader moves between, such as Entry and Reader.
_Avoid_: screen, view, page

**Entry**:
The app state where the reader pastes a link or text to open an article.
_Avoid_: view, paste screen, screen

**Reader**:
The app state showing one document: article body, playback controls, and overlays. Capitalized: the app state; lowercase 'reader' is the person.
_Avoid_: view, reading view, screen

## Playback

**Spoken word numbering**:
The numbering of words that are actually spoken. Progress, time left and scrubbing are computed here. Skipped regions have no number.
_Avoid_: timeline, word count

**Spoken-only progress**:
Progress and time left count spoken words only. The contrast is skipped content, which adds no words and no seconds. A page of tables cannot claim time it never speaks.
_Avoid_: accurate progress, honest denominator

**Skip**:
The wash jumps over a non-prose region without speaking it. The region adds no time to time left.
_Avoid_: mute, hide, omit

**Skipped region**:
A contiguous run of non-prose that the wash hops over. The meta line counts them as "M regions skipped by audio".
_Avoid_: gap, hole, dead zone

**Utterance**:
One string handed to the speech engine, normally one sentence. The engine's unit, not the linguist's.
_Avoid_: sentence (reserve that for text), chunk, phrase

**Spoken plan**:
The exact utterances handed to the speech engine for one document, with their offsets. The first spoken sentence of an ordered-list item gets its ordinal prefix (for example `3. `), and the first sentence of a definition (`dd`) following a term (`dt`) gets the term as a prefix; the stored sentence remains an exact slice of the block. The reader's effective plan also resolves pull quotes to spoken sentences. The input to speech, as distinct from the extracted text.
_Avoid_: utterance plan, script, transcript, segment list

**Spoken plan invariant**:
The check that every stored spoken sentence is an exact slice of its block's text. The builder records the violation count in `validation_failures`; `SpokenPlanInvariant.violations` exposes the check. Zero failures is the pass condition.
_Avoid_: karaoke invariant, validator, sanity check

**Drift**:
The gap between the wash's actual word and the word the Wash lead prescribes for the voice's current word. The target is zero: the wash keeps the prescribed lead. A recording of the screen and the audio together, made on a device, is the decisive evidence. Unit tests and desktop harness runs support it, but do not replace that recording. The spoken plan invariant does not measure drift: it checks that utterances slice their blocks.
_Avoid_: lag, desync, offset

## Playback controls

**Scrub**:
Dragging the progress control to preview a place; the audio seek commits on release.
_Avoid_: drag

**Step**:
Moving the wash by one utterance, normally one sentence.
_Avoid_: word step, sentence step, sentence navigation

**Speed**:
The speech speed, chosen from the fixed steps.
_Avoid_: tempo, rate, pace

## Text and extraction

**Block**:
A unit of extracted content with a kind (prose, heading, list, quote, CJK, code, table, image, figure, math, embed, navigation, pull quote, aside, footnote marker or footnote body) and a confidence. The unit the reader renders and the speech queue consumes.
_Avoid_: node, element, chunk

**Non-prose**:
Content that carries no body speech: code, table bodies (captions are spoken), images, figures, math, embeds, navigation, asides, and footnote markers and bodies. Headings and pull quotes are spoken.
_Avoid_: junk, noise

**Page chrome** (*chrome*):
Page furniture outside the article: navigation, ads, cookie banners and "skip to main content". Extraction removes it. The reader does not skip it. Write *page chrome* where "chrome" could mean the browser.
_Avoid_: boilerplate, clutter

**Pin**:
A copy of a page's HTML, stored so that extraction can be replayed byte for byte.
_Avoid_: fixture, snapshot, capture, sample

**Title repeat**:
A first body block that repeats the title, compared ignoring case, whitespace and trailing `:`, `—` or `.`. Extraction drops it once; the header still shows the title.
_Avoid_: duplicate title, title echo

## Lookup and dictionaries

**Gloss**:
A short meaning in the gloss language, shown in place, without leaving the text. Not a definition, and not a sentence translation. The MVP gloss language is Traditional Chinese (zh_HK).
_Avoid_: definition, translation, meaning

**Language pair**:
The source language and the gloss language, set as one parameter. The MVP pair is English to Traditional Chinese (zh_HK). The vision is every pair.
_Avoid_: locale, direction

**Built-in dictionary**:
The Apple dictionary for the chosen pair, already installed on the device, where the OS returns its text. In the MVP it is available on macOS only. It costs nothing to ship. Availability varies by device.
_Avoid_: system dictionary, Apple dictionary

**Capability pack**:
Downloadable data that adds a capability, such as a dictionary. Installed once, then used locally.
_Avoid_: bundle, add-on, plugin, extension

**Lexical pack**:
The one dictionary pack. It holds the headword, the Chinese gloss, the phonetic and the part of speech in one file. There is no smaller variant.
_Avoid_: glossary pack, gloss-only pack, lite/full, basic/pro

**Headword**:
The form a dictionary stores an entry under. A word on the page is not always a headword.
_Avoid_: lemma, entry, key

**Pointer gloss**:
A gloss that names another word instead of giving a meaning, for example `vi., vt. ovate的變形`. Lookup follows the pointer to the other word.
_Avoid_: cross-reference, stub entry

**Tail**:
The long tail of rare, unranked headwords. Readers tap them.
_Avoid_: long tail (say *tail*), rare words

**Miss** / **miss state**:
A miss is a tap whose lookup returns no gloss. The miss state is what the card shows: not in dictionary or no network. A tap on text that is not a word shows the not in dictionary state with other copy. An accent variant match is a hit, shown with a note that the gloss belongs to the unaccented form. A miss describes the result, not the reader or the word.
_Avoid_: error, failure, unknown word

## Packs

**Decline**:
The reader's permanent choice to end the install offer on this device. After a decline, the offer card does not return. The pack stays installable from pack management.
_Avoid_: dismiss, reject

**Installed**:
A pack present locally and used for lookups.
_Avoid_: enabled, active

**Update**:
A newer pack available for an already installed one. Checked when pack management opens, not at launch.
_Avoid_: upgrade, new version

**Pack management**:
The place where packs are installed, updated, or removed. The screen is labeled Dictionaries.
_Avoid_: dictionaries, add-ons, plugins

## Surfaces

**App chrome**:
The app-level bar of an app state: title, back, and/or action controls as needed. App chrome is the app's top bar; page chrome is page furniture outside the article.
_Avoid_: page chrome, header, toolbar, top bar


**Strip**:
The panel on the entry app state showing the detected kind. The paste control appears when the field is empty and the clipboard is non-empty.
_Avoid_: status strip, banner

**Loadline**:
The progress indicator through Fetch, Clean, and Ready on the entry app state.
_Avoid_: progress bar, stepper

**Rail**:
The playback control column beside the reader: speed and scrub.
_Avoid_: sidebar

**Bottom transport**:
The bottom playback controls: play, pause, and steps.
_Avoid_: bottom bar, player bar, transport bar

**Hold resume control**:
The control shown during playback while in Hold. Activating it ends Hold.
_Avoid_: hold indicator, hold badge, hold strip, auto-scroll badge

**Wash resume control**:
The control shown when the wash is off-screen while playback is paused. Activating it ends Hold and brings the wash back into view.
_Avoid_: wash control, return pill, return button, resume pill

**Lookup card**:
The overlay panel for a lookup that resolved to a gloss. Never a SwiftUI sheet.
_Avoid_: gloss card, sheet, modal, popup, popover, hit card

**Miss card**:
The overlay panel for a lookup with no gloss, showing the miss state and available actions. Never a SwiftUI sheet.
_Avoid_: sheet, modal, popup, popover, error card, failure card

## Library

**Library**:
The sheet listing started articles, with 'saved' as a flag on each row.
_Avoid_: saved list, history, browse list

**Canonical URL**:
The one address the app treats as an article's identity: the final URL after redirects, with the host lowercased, the default port and the fragment dropped, tracking keys removed, and the remaining query sorted. Two links that canonicalize the same are one article.
_Avoid_: clean URL, normalized link

**Pasted link**:
The link exactly as the reader pasted it, kept beside the canonical URL. A refetch prefers it, because stripping a site's own `ref` or `source` key can fetch a different resource.
_Avoid_: source link, raw link

**Reading position**:
Where reading stands in an article: its place, saved flag, and finished flag. Seeded into the wash on reopen. The place is the spoken word index. One Entry holds the article identity and one Version holds each extraction's place, so a later copy of the same link finds the earlier place.
_Avoid_: row, record, entry

**Anchor**:
The sentence under the wash when the reader stops, stored as a hash and its first five words. It survives a re-split: when the sentence is still present on reopen, the place resumes at that sentence.
_Avoid_: marker, position hint

**Furthest**:
The last spoken word the wash reached, never lowered by a rewind. Finished is derived from it, so scrubbing back does not clear finished.
_Avoid_: high-water mark, max word

**Saved**:
A reader-chosen flag on a reading position, shown as the filled icon on the library row.
_Avoid_: bookmark, starred

**Finished**:
An article whose furthest reached spoken word is the last one (`reachedEnd`), or one the reader marked done (`markedDone`). The library checkmark shows either. Skipped regions add no spoken words. The `Mark finished` control sets the human signal, and undo clears it. The derived signal stays.
_Avoid_: completed, done

**Mark finished**:
The reading-menu control that sets the human finished signal. It is one item beside `Restart from the first word`, and it reads `Undo mark finished` while `markedDone` is set. Undo clears `markedDone` and sets `marked_at` to null. It does not clear a checkmark that `reachedEnd` supplies. `marked_at` holds the latest mark, or null when the article is not marked.
_Avoid_: done, complete, archive

**Raw page**:
The fetched HTML an article was planned from, gzipped with its status and final URL. Local only: it holds no headers or cookies, and it is deleted with the article. On reopen, if the stored extractor version is older than the current one and a raw page exists, the app extracts it again. A replacement plan is accepted only when extraction succeeds and the source SHA-256 matches; otherwise the stored plan remains.
_Avoid_: snapshot, page cache

**Extractor version**:
The version of the code that built a plan, stored on the reading position. With the same bytes and total, a matching version keeps the exact word; a different version needs one exact anchor hit to prove the word stream.
_Avoid_: parser version, build number

**Schema version**:
The block-plan contract version a plan follows, stored in the plan. The app rejects a plan whose version it does not support.
_Avoid_: plan version, API version

**Refresh**:
Dropping the article's copy (its plan and raw page) while keeping the reading position, so the next open fetches it again. In code the action is `releaseCopy`; the library button reads Refresh.
_Avoid_: cache bust, reload

**Remove**:
Dropping the article, its plan, its raw page, and its reading position together. In code the action is `forget`; the library button reads Remove. Removing a pack is a Pack management action, not Remove.
_Avoid_: delete

## Measurement

**Venue**:
Where a run happens. On iOS, the **simulator** (Xcode Simulator on a Mac) emulates the app, and a **physical device** (an iPhone) runs it. On macOS, the Mac is the physical device, so no simulator venue applies. The venue follows where the app runs, not which tool records it.
_Avoid_: device (alone), target, platform

**Evidence level**:
How much a run records. Level 1 is the telemetry alone. Level 2 is pure audio or pure screen plus the telemetry. Level 3 is screen and audio plus the timeline telemetry.
_Avoid_: tier (the MVP tiers already use it), grade, strength

**Telemetry**:
The app's timestamped measurement log, one JSON line per event. In code the type is `TelemetryLog` and the files are `telemetry*.jsonl`.
_Avoid_: oplog (that name belongs to the sync log), trace, log

**Oplog**:
The append-only log of sync operations, replayed to bring a store up to date. It records changes, not measurements. In code the type is `SyncOplog` and the table is `syncoplog`.
_Avoid_: telemetry, measurement log, changelog

**Timeline telemetry**:
Telemetry whose timestamps share a clock with a recording, so each event maps to a moment in the recording.
_Avoid_: synced log, timeline oplog

**Screen recording**, **audio recording**:
A recording of the picture alone, or of the sound alone. A recording of both is a screen and audio recording.
_Avoid_: video (unclear whether it has sound)
