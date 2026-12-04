import CoreSpotlight
import Foundation

// Removes every Spotlight entry of the calling identity.
//
// The app indexed mail in Spotlight while it was called Shide and Kitte. Core
// Spotlight lets only the identity that indexed an entry delete it, and for
// this kind of app that identity is the code-signing identifier. package.sh
// puts one copy of this tool per former name in the app bundle, each signed
// with that name's identifier (app.kitte.mail, app.shide.mail); Rimu runs each
// once (see LegacySpotlightCleanup). It takes no arguments and exits with 0
// when Spotlight accepted the request.

/// How long to wait for Spotlight's answer.
let timeout: DispatchTimeInterval = .seconds(60)

/// Whether Spotlight reported a failure; written before `done` is signalled, read after.
nonisolated(unsafe) var failed: Bool = false
let done: DispatchSemaphore = DispatchSemaphore(value: 0)

// Entries are scoped to the identity, not to the index name, but the name the
// app used is given anyway.
CSSearchableIndex(name: "mail").deleteAllSearchableItems { error in
    if let error {
        FileHandle.standardError.write(Data("rimu-legacy-spotlight: \(error.localizedDescription)\n".utf8))
        failed = true
    }
    done.signal()
}
if done.wait(timeout: .now() + timeout) == .timedOut {
    FileHandle.standardError.write(Data("rimu-legacy-spotlight: no answer from Spotlight\n".utf8))
    exit(2)
}
exit(failed ? 1 : 0)
