import Foundation

public enum ProviderChatAction: String, Sendable {
    case archive, unarchive, delete

    var method: String {
        switch self {
        case .archive: "thread/archive"
        case .unarchive: "thread/unarchive"
        case .delete: "thread/delete"
        }
    }

    public var title: String {
        switch self {
        case .archive: "Archive"
        case .unarchive: "Unarchive"
        case .delete: "Delete"
        }
    }
}

public enum ProviderActionFailure: LocalizedError {
    case unsupported, active, unconfirmed

    public var errorDescription: String? {
        switch self {
        case .unsupported: "This chat must be managed in its provider app. Threadboard won’t edit private provider files."
        case .active: "Finish or stop the active session in its provider before changing or deleting it."
        case .unconfirmed: "Codex didn’t confirm completion. Check the chat in Codex and refresh before retrying; Threadboard hasn’t hidden it locally."
        }
    }
}

public actor ProviderActions {
    public init() {}

    public static func supportsNative(_ chat: Chat) -> Bool {
        chat.source == .codex && chat.context.location == .local
    }

    public func perform(_ action: ProviderChatAction, on chat: Chat) async throws {
        guard Self.supportsNative(chat), case .codex(let session) = chat.destination else { throw ProviderActionFailure.unsupported }
        guard chat.activity != .running && chat.activity != .checkSession else { throw ProviderActionFailure.active }
        guard let executable = ProviderCLI.executable(for: .codex) else { throw ProviderActionFailure.unsupported }
        let query = ProviderRPC(executable: executable, source: .codex, request: .chat(action, session))
        guard await query.read() != nil else { throw ProviderActionFailure.unconfirmed }
    }
}
