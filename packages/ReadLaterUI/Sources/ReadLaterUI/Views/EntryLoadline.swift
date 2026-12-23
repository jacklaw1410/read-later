import ReadLaterCore
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The Entry loadline: compact three-marker row before 2 s, then a vertical
/// checklist with active detail, elapsed clock and honest long-wait copy.
/// Ready resolves to checks, holds briefly when the dock was already visible,
/// and then hands off to Reader.
struct EntryLoadline: View {
    let stage: EntryStage
    let startedAt: Date
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasRevealed = false

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let presentation = EntryLoadlineTiming.presentation(
                stage: stage,
                elapsed: elapsed
            )
            dock(presentation)
                .opacity(presentation.isVisible ? 1 : 0)
                .animation(
                    reduceMotion ? nil : ThemeMotion.entryProgress,
                    value: presentation.isVisible
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.entryLoadline)
                .accessibilityHidden(!presentation.isVisible)
                .onChange(of: presentation.isVisible) { _, visible in
                    guard visible, !hasRevealed else { return }
                    hasRevealed = true
                    announceLoadline("\(stage.label). \(stage.detail)")
                }
                .onChange(of: presentation.showsLongWait) { _, isLong in
                    guard isLong, hasRevealed else { return }
                    announceLoadline(EntryCopy.loadlineStillWorking)
                }
        }
        .onChange(of: stage) { _, newStage in
            guard hasRevealed else { return }
            announceLoadline("\(newStage.label). \(newStage.detail)")
        }
    }

    // MARK: - Dock

    @ViewBuilder
    private func dock(_ presentation: EntryLoadlinePresentation) -> some View {
        if presentation.isExpanded {
            expandedDock(presentation)
        } else {
            compactDock
        }
    }

    private var compactDock: some View {
        HStack(spacing: Theme.controlGap) {
            HStack(spacing: Theme.inlineGap) {
                ForEach(EntryStage.allCases, id: \.rawValue) { item in
                    Circle()
                        .fill(markerFill(for: item))
                        .frame(width: Theme.stageMarker, height: Theme.stageMarker)
                }
            }
            .accessibilityHidden(true)
            BreathingLabel(
                text: stage.label,
                isActive: stage != .ready,
                font: Theme.footnote(),
                weight: .medium,
                color: Theme.ink
            )
        }
        .frame(minHeight: Theme.stageMarkerBox)
        .padding(.top, Theme.stackGap)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func expandedDock(_ presentation: EntryLoadlinePresentation) -> some View {
        VStack(alignment: .leading, spacing: Theme.inlineGap) {
            HStack(spacing: Theme.controlGap) {
                Text(EntryCopy.loadlineOverline)
                    .font(Theme.eyebrow())
                    .tracking(Theme.eyebrowTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.inkSecondary)
                    .accessibilityHidden(true)
                Spacer(minLength: Theme.inlineGap)
                if presentation.showsTimer {
                    Text(presentation.elapsedText)
                        .font(Theme.mono())
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(EntryStage.allCases, id: \.rawValue) { item in
                    stageRow(item)
                }
            }
            .padding(.top, Theme.controlGap)
            stageDetail
            if let message = presentation.message {
                Text(message)
                    .font(Theme.caption())
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, detailIndent)
                    .padding(.top, Theme.inlineGap)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if presentation.showsLongWait {
                longWaitRow
            }
        }
        .padding(.top, Theme.stackGap)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stageRow(_ item: EntryStage) -> some View {
        let done = stage == .ready || item.rawValue < stage.rawValue
        let active = stage != .ready && item == stage
        return HStack(spacing: Theme.controlGap) {
            marker(done: done, active: active)
            if active {
                BreathingLabel(
                    text: item.label,
                    isActive: true,
                    font: Theme.footnote(),
                    weight: .semibold,
                    color: Theme.ink
                )
            } else {
                Text(item.label)
                    .font(Theme.footnote())
                    .foregroundStyle(done ? Theme.ink : Theme.inkSecondary)
            }
        }
        .padding(.vertical, Theme.inlineGap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel(for: item, done: done, active: active))
        .accessibilityIdentifier(item.accessibilityIdentifier)
    }

    private var stageDetail: some View {
        Text(stage.detail)
            .font(Theme.caption())
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, detailIndent)
            .padding(.top, Theme.inlineGap)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private var longWaitRow: some View {
        HStack(spacing: Theme.controlGap) {
            Text(EntryCopy.loadlineStillWorking)
                .font(Theme.caption())
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer(minLength: Theme.inlineGap)
            Button(action: onCancel) {
                Text(EntryCopy.loadlineCancel)
                    .font(Theme.caption())
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Theme.stackGap)
                    .frame(minHeight: Theme.minTarget)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius)
                            .fill(Theme.ghostFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius)
                            .stroke(Theme.line, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Theme.buttonRadius))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(EntryCopy.loadlineCancelLabel)
            .accessibilityIdentifier(AccessibilityID.entryLoadlineCancel)
        }
        .frame(minHeight: Theme.minTarget)
        .padding(.leading, detailIndent)
        .padding(.top, Theme.inlineGap)
    }

    // MARK: - Parts

    private var detailIndent: CGFloat {
        Theme.stageMarkerBox + Theme.controlGap
    }

    private func markerFill(for item: EntryStage) -> Color {
        if stage == .ready || item.rawValue <= stage.rawValue {
            return Theme.brand
        }
        return Theme.line
    }

    private func marker(done: Bool, active: Bool) -> some View {
        ZStack {
            if done {
                Text("✓")
                    .font(.system(size: Theme.stageMarker, weight: .bold))
                    .foregroundStyle(Theme.brand)
            } else {
                Circle()
                    .fill(active ? Theme.brand : Theme.line)
                    .frame(width: Theme.stageMarker, height: Theme.stageMarker)
            }
        }
        .frame(width: Theme.stageMarkerBox, height: Theme.stageMarkerBox)
        .accessibilityHidden(true)
    }

    private func rowLabel(for item: EntryStage, done: Bool, active: Bool) -> String {
        if done { return "\(item.label), done" }
        if active { return "\(item.label), in progress" }
        return item.label
    }
}

/// M1 motion: only the active stage label breathes; Reduce Motion keeps it
/// static while the checklist and clock stay readable.
private struct BreathingLabel: View {
    let text: String
    let isActive: Bool
    let font: Font
    let weight: Font.Weight
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    private var breathes: Bool {
        isActive && !reduceMotion
    }

    var body: some View {
        Text(text)
            .font(font)
            .fontWeight(weight)
            .foregroundStyle(color)
            .opacity(breathes && dimmed ? 0.35 : 1)
            .onAppear { updateBreathing() }
            .onChange(of: breathes) { _, _ in updateBreathing() }
    }

    private func updateBreathing() {
        if breathes {
            dimmed = false
            withAnimation(ThemeMotion.entryBreathe.repeatForever(autoreverses: true)) {
                dimmed = true
            }
        } else {
            dimmed = false
        }
    }
}

private extension EntryStage {
    var accessibilityIdentifier: String {
        switch self {
        case .fetching: return AccessibilityID.entryStepFetch
        case .stripping: return AccessibilityID.entryStepClean
        case .ready: return AccessibilityID.entryStepReady
        }
    }
}

/// Polite VoiceOver announcement for stage changes and the long-wait message.
@MainActor
private func announceLoadline(_ message: String) {
    guard !message.isEmpty else { return }
    #if os(iOS)
    UIAccessibility.post(notification: .announcement, argument: message)
    #elseif os(macOS)
    NSAccessibility.post(
        element: NSApp as Any,
        notification: .announcementRequested,
        userInfo: [
            NSAccessibility.NotificationUserInfoKey.announcement: message,
            NSAccessibility.NotificationUserInfoKey.priority:
                NSAccessibilityPriorityLevel.medium.rawValue,
        ]
    )
    #endif
}
