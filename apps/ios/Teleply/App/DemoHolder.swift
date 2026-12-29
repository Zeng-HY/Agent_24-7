import Synchronization
import TeleplyDemo
import TeleplyModel

extension LaunchOptions {
    /// How the app talks to the service; for the screenshots a demo service that is down.
    static func transport() -> any RelayTransport {
        unreachable ? DemoTransport(unreachable: true) : LoggedTransport.service()
    }
}

/// The local demo's computer for this run of the app (开发者选项 → 本地示例): each opening starts a fresh one;
/// 示例网络 changes how it answers, also for the one in use.
nonisolated final class DemoHolder: Sendable {
    static let shared = DemoHolder()
    private let world = Mutex<DemoWorld?>(nil)
    private let chosen = Mutex(DemoNetwork.instant)

    func fresh() -> any RelayTransport {
        let next = LaunchOptions.siteShots
            ? DemoWorld(site: DemoSite(english: LaunchOptions.english))
            : DemoWorld(store: LaunchOptions.globalShots ? DemoStore(english: LaunchOptions.english) : nil, testingAgent: LaunchOptions.agentsDemo, filesDemo: LaunchOptions.filesDemo,
                        desk: LaunchOptions.oldLook ? nil : DemoDesk(english: LaunchOptions.english, pace: LaunchOptions.unhurried ? 12 : 1))
        next.network = chosen.withLock { $0 }
        world.withLock { $0 = next }
        return DemoTransport(world: next)
    }

    var network: DemoNetwork {
        get { chosen.withLock { $0 } }
        set {
            chosen.withLock { $0 = newValue }
            world.withLock { $0?.network = newValue }
        }
    }
}
