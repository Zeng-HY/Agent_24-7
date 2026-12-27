import Observation
import TeleplyModel

/// Which runs of steps stand open in one conversation (Android StepFolds.kt). What the person did stays, until he does something
/// else: a run is known again by any of its steps, for its first one changes when earlier messages are read, or when a long turn
/// pushes it off the page (that lost his choice until 12-23, and the steps closed by themselves). And what he is reading does not
/// close under his eyes when the assistant is through with it; it does when he follows the end of the page.
@Observable
public final class StepFolds {
    private var chosen: [String: Bool] = [:]
    private var read: Set<String> = []
    /// step → its run; only [run] reads and writes it, while the page is drawn.
    @ObservationIgnored private var runs: [String: String] = [:]

    public init() {}

    /// The name of the run that [steps] are: the one it was first seen with.
    public func run(_ steps: ArraySlice<Message>) -> String {
        var name = steps.first?.id ?? ""
        search: for step in steps {
            for known in [step.id] + step.aliases {
                if let found = runs[known] {
                    name = found
                    break search
                }
            }
        }
        for step in steps { runs[step.id] = name }
        return name
    }

    public func isOpen(_ run: String, live: Bool) -> Bool { chosen[run] ?? (live || read.contains(run)) }

    public func turn(_ run: String, open: Bool) { chosen[run] = open }

    /// [run] is under way and stands open. [reading]: the person looks at something above the end of the page.
    public func reading(_ run: String, _ reading: Bool) {
        guard reading != read.contains(run) else { return }
        if reading { read.insert(run) } else { read.remove(run) }
    }

    /// The conversation is opened: what was unfolded by hand still is, everything else that is over is one line again.
    public func arrive() { if !read.isEmpty { read = [] } }
}
