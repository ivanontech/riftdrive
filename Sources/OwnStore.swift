import Foundation

/// The folder and the Keychain name of what this app keeps: its own bundle ID. Queue.mm has the same rule.
/// Private builds up to 40.1 keep theirs under "Open Dive". This app never looks there, so it cannot read, change or lock it.
enum OwnStore { static let name = Bundle.main.bundleIdentifier ?? "riftdrive-no-id" }
