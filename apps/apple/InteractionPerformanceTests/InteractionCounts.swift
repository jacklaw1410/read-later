import Foundation

/// Validated interaction counts for the Developer smoke.
///
/// The bounds match `LaunchOptions`: `--debug.warmups` accepts `0 ... 1_000`
/// and `--debug.interactions` accepts `4 ... 10_000`. A run also needs at least
/// one measured sample above its warm-up count.
struct InteractionCounts: Equatable {
    static let warmupRange = 0 ... 1_000
    static let iterationRange = 4 ... 10_000

    let warmups: Int
    let measured: Int

    var iterations: Int { warmups + measured }

    init(warmups: Int, measured: Int) throws {
        guard Self.warmupRange.contains(warmups) else {
            throw Error.warmupsOutOfRange(warmups)
        }
        guard measured > 0 else {
            throw Error.measuredOutOfRange(measured)
        }
        let iterations = warmups + measured
        guard Self.iterationRange.contains(iterations) else {
            throw Error.iterationsOutOfRange(iterations)
        }
        guard iterations > warmups else {
            throw Error.iterationsNotAboveWarmups(iterations: iterations, warmups: warmups)
        }
        self.warmups = warmups
        self.measured = measured
    }

    enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case warmupsOutOfRange(Int)
        case measuredOutOfRange(Int)
        case iterationsOutOfRange(Int)
        case iterationsNotAboveWarmups(iterations: Int, warmups: Int)

        var description: String {
            switch self {
            case let .warmupsOutOfRange(value):
                return "warm-ups must be in \(InteractionCounts.warmupRange); got \(value)"
            case let .measuredOutOfRange(value):
                return "measured samples must be greater than zero; got \(value)"
            case let .iterationsOutOfRange(value):
                return "interactions must be in \(InteractionCounts.iterationRange); got \(value)"
            case let .iterationsNotAboveWarmups(iterations, warmups):
                return "interactions (\(iterations)) must exceed warm-ups (\(warmups))"
            }
        }
    }
}
