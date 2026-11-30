import Foundation

nonisolated struct PluginOperationError: Codable, Sendable, Equatable {
    let code: String
    let message: String
}

nonisolated struct PluginOperationState: Codable, Sendable, Equatable {
    let opID: String
    let kind: String
    let stage: String
    let error: PluginOperationError?

    var isRunning: Bool {
        stage != "ready" && stage != "failed"
    }

    enum CodingKeys: String, CodingKey {
        case opID = "op_id"
        case kind
        case stage
        case error
    }
}

nonisolated struct HostPluginItem: Codable, Sendable, Identifiable, Equatable {
    let name: String
    let version: String
    let description: String
    var enabled: Bool
    let commands: [String]
    let runtime: String
    let status: String
    let issue: String?
    let updateAvailable: String?
    let remoteNamespaces: [String]
    let skills: [String]
    var operation: PluginOperationState?

    var id: String { name }
    var isHealthy: Bool { status == "ready" && (issue ?? "").isEmpty }

    enum CodingKeys: String, CodingKey {
        case name
        case version
        case description
        case enabled
        case commands
        case runtime
        case status
        case issue
        case updateAvailable = "update_available"
        case remoteNamespaces = "remote_namespaces"
        case skills
        case operation
    }

    init(
        name: String,
        version: String,
        description: String = "",
        enabled: Bool,
        commands: [String] = [],
        runtime: String = "executable",
        status: String = "ready",
        issue: String? = nil,
        updateAvailable: String? = nil,
        remoteNamespaces: [String] = [],
        skills: [String] = [],
        operation: PluginOperationState? = nil
    ) {
        self.name = name
        self.version = version
        self.description = description
        self.enabled = enabled
        self.commands = commands
        self.runtime = runtime
        self.status = status
        self.issue = issue
        self.updateAvailable = updateAvailable
        self.remoteNamespaces = remoteNamespaces
        self.skills = skills
        self.operation = operation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        commands = try c.decodeIfPresent([String].self, forKey: .commands) ?? []
        runtime = try c.decodeIfPresent(String.self, forKey: .runtime) ?? "executable"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "ready"
        issue = try c.decodeIfPresent(String.self, forKey: .issue)
        updateAvailable = try c.decodeIfPresent(String.self, forKey: .updateAvailable)
        remoteNamespaces = try c.decodeIfPresent([String].self, forKey: .remoteNamespaces) ?? []
        skills = try c.decodeIfPresent([String].self, forKey: .skills) ?? []
        operation = try c.decodeIfPresent(PluginOperationState.self, forKey: .operation)
    }
}

nonisolated struct CatalogPluginItem: Codable, Sendable, Identifiable, Equatable {
    let name: String
    let latestVersion: String
    let description: String
    let installed: Bool
    let commands: [String]
    var operation: PluginOperationState?

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case latestVersion = "latest_version"
        case description
        case installed
        case commands
        case operation
    }

    init(
        name: String,
        latestVersion: String = "",
        description: String = "",
        installed: Bool = false,
        commands: [String] = [],
        operation: PluginOperationState? = nil
    ) {
        self.name = name
        self.latestVersion = latestVersion
        self.description = description
        self.installed = installed
        self.commands = commands
        self.operation = operation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        latestVersion = try c.decodeIfPresent(String.self, forKey: .latestVersion) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        commands = try c.decodeIfPresent([String].self, forKey: .commands) ?? []
        operation = try c.decodeIfPresent(PluginOperationState.self, forKey: .operation)
    }
}

nonisolated struct PathPluginItem: Codable, Sendable, Identifiable, Equatable {
    let command: String
    let entrypoint: String

    var id: String { command }
}

nonisolated struct HostPluginsSnapshot: Codable, Sendable, Equatable {
    let version: String
    let healthy: Bool
    let skillSyncBackend: String?
    var plugins: [HostPluginItem]
    var catalog: [CatalogPluginItem]
    var pathPlugins: [PathPluginItem]

    enum CodingKeys: String, CodingKey {
        case version
        case healthy
        case skillSyncBackend = "skill_sync_backend"
        case plugins
        case catalog
        case pathPlugins = "path_plugins"
    }

    init(
        version: String = "",
        healthy: Bool = true,
        skillSyncBackend: String? = nil,
        plugins: [HostPluginItem] = [],
        catalog: [CatalogPluginItem] = [],
        pathPlugins: [PathPluginItem] = []
    ) {
        self.version = version
        self.healthy = healthy
        self.skillSyncBackend = skillSyncBackend
        self.plugins = plugins
        self.catalog = catalog
        self.pathPlugins = pathPlugins
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        healthy = try c.decodeIfPresent(Bool.self, forKey: .healthy) ?? true
        skillSyncBackend = try c.decodeIfPresent(String.self, forKey: .skillSyncBackend)
        plugins = try c.decodeIfPresent([HostPluginItem].self, forKey: .plugins) ?? []
        catalog = try c.decodeIfPresent([CatalogPluginItem].self, forKey: .catalog) ?? []
        pathPlugins = try c.decodeIfPresent([PathPluginItem].self, forKey: .pathPlugins) ?? []
    }

    static func decode(from payload: Any) throws -> HostPluginsSnapshot {
        guard JSONSerialization.isValidJSONObject(payload) else {
            throw DecodingError.typeMismatch(
                [String: Any].self,
                .init(codingPath: [], debugDescription: "Expected JSON object for HostPluginsSnapshot")
            )
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(HostPluginsSnapshot.self, from: data)
    }
}

nonisolated struct CachedHostPlugins: Codable, Sendable, Equatable {
    let hostID: String
    let snapshot: HostPluginsSnapshot
    let savedAt: Date
}

nonisolated enum HostPluginsPresentationState: Equatable, Sendable {
    case loading
    case hostUnsupported
    case ready(HostPluginsSnapshot)
    case failed(String)
}
