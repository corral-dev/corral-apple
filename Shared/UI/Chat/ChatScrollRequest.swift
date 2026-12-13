import SwiftUI

/// One request to scroll a conversation to a message; the token makes a
/// repeated request for the same message fire again.
struct ChatScrollRequest: Hashable {
    let messageID: String
    let token = UUID()
}

/// One request to insert prompt text into a session's composer; the token makes
/// repeated inserts of the same prompt fire again.
struct ComposerInsertRequest: Hashable {
    let text: String
    let token = UUID()
}
