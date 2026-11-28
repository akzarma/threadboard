import Foundation

public enum SessionSurface: String, Codable, Sendable {
    case terminal, app, unknown
}

public enum SessionLocation: String, Codable, Sendable {
    case local, ssh, remote, unknown
}

public struct SessionContext: Equatable, Sendable {
    public let surface: SessionSurface
    public let location: SessionLocation

    public init(surface: SessionSurface = .unknown, location: SessionLocation = .unknown) {
        self.surface = surface
        self.location = location
    }

    func merging(_ other: Self) -> Self {
        let locations = [location, other.location]
        let selected = [SessionLocation.ssh, .remote, .local, .unknown].first { locations.contains($0) } ?? .unknown
        return Self(surface: other.surface == .unknown ? surface : other.surface, location: selected)
    }

    static func codex(source: Any?, originator: String?, metadata: Record = [:]) -> Self {
        let kind = (source as? String)?.lowercased() ?? ""
        let origin = originator?.lowercased() ?? ""
        let surface: SessionSurface
        if ["vscode", "desktop", "app", "appserver", "app-server", "web", "cloud"].contains(kind)
            || origin.contains("desktop") || origin.contains("vscode") {
            surface = .app
        } else if ["cli", "exec", "terminal"].contains(kind)
            || origin.contains("_cli") || origin.contains("_exec") || origin.contains("_sdk") {
            surface = .terminal
        } else {
            surface = .unknown
        }
        let location = executionLocation(metadata)
            ?? (kind == "ssh" ? .ssh : ["cloud", "remote", "web"].contains(kind) ? .remote : nil)
            ?? (surface == .unknown ? .unknown : .local)
        return Self(surface: surface, location: location)
    }

    static func claudeDesktop(_ metadata: Record) -> Self {
        Self(surface: .app, location: executionLocation(metadata) ?? .local)
    }

    static func claudeTranscript(_ metadata: Record) -> Self? {
        let entrypoint = (metadata["entrypoint"] as? String)?.lowercased() ?? ""
        let surface: SessionSurface
        if ["claude-desktop", "desktop", "local-agent"].contains(entrypoint) {
            surface = .app
        } else if ["cli", "sdk-cli", "sdk-ts", "sdk-py", "terminal", "daemon"].contains(entrypoint) {
            surface = .terminal
        } else {
            surface = .unknown
        }
        let location = executionLocation(metadata)
        guard surface != .unknown || location != nil else { return nil }
        return Self(surface: surface, location: location ?? .local)
    }

    private static func executionLocation(_ metadata: Record) -> SessionLocation? {
        let ssh = metadata["sshConfig"] as? Record
        if nonempty(ssh?["sshHost"]) != nil || nonempty(metadata["sshHost"]) != nil
            || nonempty(metadata["ssh_host"]) != nil || nonempty(metadata["sshRemoteTranscriptPath"]) != nil {
            return .ssh
        }
        if nonempty(metadata["cloudSessionId"]) != nil || nonempty(metadata["remoteSessionId"]) != nil {
            return .remote
        }
        return nil
    }
}

public enum SurfaceFilter: String, CaseIterable, Codable, Sendable {
    case all, terminal, app, unknown

    public var title: String {
        switch self {
        case .all: "All interfaces"
        case .terminal: "Terminal only"
        case .app: "App only"
        case .unknown: "Unknown"
        }
    }

    public func includes(_ surface: SessionSurface) -> Bool {
        self == .all || rawValue == surface.rawValue
    }
}

public enum LocationFilter: String, CaseIterable, Codable, Sendable {
    case all, local, ssh, remote, unknown

    public var title: String {
        switch self {
        case .all: "All locations"
        case .local: "Local only"
        case .ssh: "SSH only"
        case .remote: "Remote only"
        case .unknown: "Unknown"
        }
    }

    public func includes(_ location: SessionLocation) -> Bool {
        self == .all || rawValue == location.rawValue || (self == .remote && location == .ssh)
    }
}

public enum BoardPage: String, Codable, Sendable {
    case board, review, backlog
}

public struct BoardPreferences: Codable, Equatable, Sendable {
    public var query: String
    public var source: ChatSource?
    public var dateFilter: DateFilter
    public var surfaceFilter: SurfaceFilter
    public var locationFilter: LocationFilter
    public var page: BoardPage

    public init(
        query: String = "", source: ChatSource? = nil, dateFilter: DateFilter = .allTime,
        surfaceFilter: SurfaceFilter = .all, locationFilter: LocationFilter = .all, page: BoardPage = .board
    ) {
        self.query = query
        self.source = source
        self.dateFilter = dateFilter
        self.surfaceFilter = surfaceFilter
        self.locationFilter = locationFilter
        self.page = page
    }

    private enum CodingKeys: String, CodingKey {
        case query, source, dateFilter, surfaceFilter, locationFilter, page
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        query = (try? values.decode(String.self, forKey: .query)) ?? ""
        source = try? values.decode(ChatSource.self, forKey: .source)
        dateFilter = (try? values.decode(DateFilter.self, forKey: .dateFilter)) ?? .allTime
        surfaceFilter = (try? values.decode(SurfaceFilter.self, forKey: .surfaceFilter)) ?? .all
        locationFilter = (try? values.decode(LocationFilter.self, forKey: .locationFilter)) ?? .all
        page = (try? values.decode(BoardPage.self, forKey: .page)) ?? .board
    }

    public func includes(_ chat: Chat, activityDate: Date, now: Date = Date()) -> Bool {
        (source == nil || source == chat.source)
            && dateFilter.includes(activityDate, now: now)
            && surfaceFilter.includes(chat.context.surface)
            && locationFilter.includes(chat.context.location)
    }

    public mutating func resetFilters() {
        query = ""
        source = nil
        dateFilter = .allTime
        surfaceFilter = .all
        locationFilter = .all
    }
}

public struct BoardPreferencesStore {
    private let defaults: UserDefaults
    private static let key = "boardViewPreferences.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> BoardPreferences {
        guard let data = defaults.data(forKey: Self.key),
              let preferences = try? JSONDecoder().decode(BoardPreferences.self, from: data) else {
            return BoardPreferences()
        }
        return preferences
    }

    public func save(_ preferences: BoardPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

public enum SearchDebounce {
    public static func value(for query: String) async throws -> String {
        if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
        try Task.checkCancellation()
        return query
    }
}
