import XCTest

/// One screenshot helper for every journey. Checkpoints use stable names so
/// two runs compare by name and against committed references under
/// `E2ETests/__Snapshots__/<venue>/<checkpoint>.png`. Lifetime is keepAlways so
/// the result bundle and the CI export keep them.
enum Artefacts {
    static func capture(
        _ app: XCUIApplication,
        name: String,
        in test: XCTestCase,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actualPNG = app.screenshot().pngRepresentation
        let store = CheckpointReferenceStore()
        let update: CheckpointUpdate
        do {
            update = try store.update(
                actualPNG: actualPNG,
                venue: .current,
                checkpoint: name,
                selection: CheckpointSelection()
            )
        } catch {
            add(actualPNG, named: "\(name)-actual.png", to: test)
            XCTFail(
                "could not record checkpoint \(name): \(error)",
                file: file,
                line: line
            )
            return
        }

        switch update {
        case .recorded, .skipped:
            add(actualPNG, named: "\(name)-actual.png", to: test)
        case let .compared(comparison):
            switch comparison {
            case .matched:
                add(actualPNG, named: "\(name)-actual.png", to: test)
            case let .missingReference(path):
                add(actualPNG, named: "\(name)-actual.png", to: test)
                XCTFail(
                    "missing checkpoint reference for \(name) in \(CheckpointVenue.current.rawValue) "
                        + "at \(path); record with \(CheckpointSelection.recordKey)=1",
                    file: file,
                    line: line
                )
            case let .unreadableReference(path):
                add(actualPNG, named: "\(name)-actual.png", to: test)
                XCTFail(
                    "checkpoint reference for \(name) in \(CheckpointVenue.current.rawValue) "
                        + "is not a PNG: \(path)",
                    file: file,
                    line: line
                )
            case .unreadableCapture:
                XCTFail(
                    "captured checkpoint PNG for \(name) in \(CheckpointVenue.current.rawValue) "
                        + "could not be decoded",
                    file: file,
                    line: line
                )
            case let .mismatch(message, attachments):
                for attachment in attachments {
                    add(attachment.data, named: attachment.name, to: test)
                }
                XCTFail(
                    "checkpoint \(name) in \(CheckpointVenue.current.rawValue) differs "
                        + "at precision \(VisualTolerance.suiteWide): \(message)",
                    file: file,
                    line: line
                )
            }
        }
    }

    private static func add(_ data: Data, named name: String, to test: XCTestCase) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}
