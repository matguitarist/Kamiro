import AppKit
import KamiroKit
import Observation
import SwiftUI

/// Tracks whether macOS has granted Kamiro Full Disk Access so the app can ask once
/// instead of triggering per-folder prompts for Desktop, Documents, Downloads, and drives.
@MainActor @Observable
final class FullDiskAccessStore {
    static let shared = FullDiskAccessStore()
    static let grantedNotification = Notification.Name("KamiroFullDiskAccessGranted")

    private(set) var isGranted: Bool
    private(set) var isBannerDismissed: Bool
    /// Override for tests and snapshots so they never depend on host TCC state.
    @ObservationIgnored var testOverride: Bool?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var activeWatchers = 0
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: (any NSObjectProtocol)?

    var shouldShowBanner: Bool { !isGranted && !isBannerDismissed }

    private init() {
        isBannerDismissed = Prefs.defaults.bool(forKey: Prefs.fullDiskAccessBannerDismissed)
        // Test runs default to granted so snapshots and self-tests stay deterministic unless overridden.
        isGranted = Store.isOverridden ? true : FullDiskAccess.isGranted()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if !Store.isOverridden { schedulePolling() }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    func refresh() {
        let now = testOverride ?? (Store.isOverridden ? true : FullDiskAccess.isGranted())
        let becameGranted = !isGranted && now
        if isGranted != now {
            isGranted = now
            if !Store.isOverridden { schedulePolling() }
        }
        if becameGranted {
            NotificationCenter.default.post(name: Self.grantedNotification, object: nil)
        }
    }

    func dismissBanner() {
        isBannerDismissed = true
        Prefs.defaults.set(true, forKey: Prefs.fullDiskAccessBannerDismissed)
    }

    func resetBanner() {
        isBannerDismissed = false
        Prefs.defaults.removeObject(forKey: Prefs.fullDiskAccessBannerDismissed)
    }

    func openSettings() {
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
    }

    /// Settings › General calls this while open so the status updates promptly when toggled.
    func beginWatching() {
        activeWatchers += 1
        refresh()
        if !Store.isOverridden { schedulePolling() }
    }

    func endWatching() {
        activeWatchers = max(0, activeWatchers - 1)
        if !Store.isOverridden { schedulePolling() }
    }

    /// Checks every 2 s while missing or while Settings is visible; every 20 s otherwise.
    private func schedulePolling() {
        pollTask?.cancel()
        let fast = !isGranted || activeWatchers > 0
        let interval: Duration = fast ? .seconds(2) : .seconds(20)
        let tolerance: Duration = fast ? .milliseconds(250) : .seconds(5)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval, tolerance: tolerance)
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }
}

/// One-time calm banner at the top of the window inviting the user to grant Full Disk Access once.
struct FullDiskAccessBanner: View {
    let store: FullDiskAccessStore

    var body: some View {
        HStack(spacing: Space.md) {
            Image(systemName: "lock.shield")
                .font(.title3)
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow Full Disk Access")
                    .font(.callout.weight(.semibold))
                Text("Grant permission once to browse Desktop, Documents, Downloads, and drives without being asked for each folder.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    // No fixedSize: measured at no width, the text would ask for one line per word,
                    // and the window's columns would grow taller than the window.
            }
            Spacer(minLength: Space.sm)
            Button("Open Settings…") { store.openSettings() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.sm)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
