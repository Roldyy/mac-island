import Foundation

/// Two questions the app must settle BEFORE it starts a replacement copy of itself or wipes its preferences, set
/// once by the app delegate. Features that sit below the app (Settings, the feature runtime) cannot import the
/// terminal feature, so they ask through here.
///
/// Why before: `applicationShouldTerminate` can still be cancelled, but a relaunch has already started the new copy
/// by then, which would leave two copies running.
@MainActor
public enum QuitGate {
    /// Asks whether quitting is fine now (a program is still running in a terminal). True: go on.
    /// Does nothing and answers true until the app delegate sets it.
    public static var confirm: @MainActor () -> Bool = { true }

    /// Called when the app is about to erase its own preferences ("Désinstaller complètement"): whatever would be
    /// written back at quit must be dropped instead.
    public static var willDiscardPreferences: @MainActor () -> Void = {}
}
