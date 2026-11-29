import Foundation

/// Events Dockge pushes to a connected client.
public enum DockgeEvent: Sendable, Hashable {
    case info(ServerInfo)
    /// Dockge has no admin account yet (first run).
    case needsSetup
    /// Dockge has authentication disabled and logged this socket in.
    case autoLogin
    case refresh
    case stackList(agent: String, stacks: [StackSummary])
    case terminalWrite(terminal: String, data: String)
    case terminalExit(terminal: String, exitCode: Int)
    case agentList([AgentInfo])
    case agentStatus(agent: String, status: AgentStatus)
    /// Anything this client doesn't model.
    case other(name: String, args: [JSONValue])

    public init(_ event: SocketIOEvent) {
        self = Self.parse(event) ?? .other(name: event.name, args: event.args)
    }

    private static func parse(_ event: SocketIOEvent) -> DockgeEvent? {
        let args = event.args
        switch event.name {
        case "info":
            return (try? args.first?.decode(ServerInfo.self)).map(DockgeEvent.info)
        case "setup":
            return .needsSetup
        case "autoLogin":
            return .autoLogin
        case "refresh":
            return .refresh
        case "agentList":
            guard let list = args.first?["agentList"]?.objectValue else { return nil }
            let agents = list.compactMap { key, value -> AgentInfo? in
                guard var agent = try? value.decode(AgentInfo.self) else { return nil }
                agent.endpoint = key
                return agent
            }
            return .agentList(agents.sorted { ($0.isLocal ? "" : $0.endpoint) < ($1.isLocal ? "" : $1.endpoint) })
        case "agentStatus":
            guard let endpoint = args.first?["endpoint"]?.stringValue,
                  let status = args.first?["status"]?.stringValue.flatMap(AgentStatus.init(rawValue:))
            else { return nil }
            return .agentStatus(agent: endpoint, status: status)
        case "agent":
            // Agent-scoped events arrive as ("agent", eventName, ...args).
            guard let name = args.first?.stringValue else { return nil }
            return parseAgentEvent(name: name, args: Array(args.dropFirst()))
        default:
            return nil
        }
    }

    private static func parseAgentEvent(name: String, args: [JSONValue]) -> DockgeEvent? {
        switch name {
        case "stackList":
            guard let payload = args.first, let list = payload["stackList"]?.objectValue else { return nil }
            let agent = payload["endpoint"]?.stringValue ?? ""
            let stacks = list.values
                .compactMap { try? $0.decode(StackSummary.self) }
                .map { stack in
                    var stack = stack
                    stack.agent = agent
                    return stack
                }
                .sorted { $0.name < $1.name }
            return .stackList(agent: agent, stacks: stacks)
        case "terminalWrite":
            guard let terminal = args.first?.stringValue, let data = args.dropFirst().first?.stringValue else { return nil }
            return .terminalWrite(terminal: terminal, data: data)
        case "terminalExit":
            guard let terminal = args.first?.stringValue, let code = args.dropFirst().first?.intValue else { return nil }
            return .terminalExit(terminal: terminal, exitCode: code)
        default:
            return .other(name: name, args: args)
        }
    }
}
