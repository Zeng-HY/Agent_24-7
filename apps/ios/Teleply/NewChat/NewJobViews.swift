import SwiftUI
import TeleplyModel
import TeleplyState

/// One row above the list per first message under way and not on screen (web #newJobDock): its source, where it
/// stands and its first words. A tap opens its page, or its conversation once made.
struct NewJobDock: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome

    var body: some View {
        let jobs = model.dockJobs
        if !jobs.isEmpty {
            VStack(spacing: 8) {
                ForEach(jobs) { job in
                    Button(action: chrome.tap { model.openJob(job) }) {
                        Text(newJobDock(job, catalog: model.catalog))
                            .noteFont()
                            .foregroundStyle(job.problem ? Palette.danger : Palette.muted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressScaleStyle())
                }
            }
            .padding(.bottom, 8)
        }
    }
}

/// A new conversation's first message on its page, the line under it saying where it stands (web renderFirst). Shown also after
/// the page became the conversation, until the record has it.
struct NewFirstMessage: View {
    let text: String
    let status: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            UserBubble(message: Message(id: "new-first", role: "user", text: text.isEmpty ? L("请查看这些图片或引用。") : text),
                       actions: MessageActions(select: { _ in }, expand: { _ in }, busy: false))
            if !status.isEmpty {
                Text(verbatim: said(status))
                    .captionFont()
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.trailing)
                    .padding(.trailing, 4)
                    .task(id: status) { AccessibilityNotification.Announcement(said(status)).post() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 20)
    }
}

/// A first message that did not go out: under it what is wrong and what can be done about it right here, in the colours of every
/// other question. Taking it away takes the words with it, so that asks for a second tap.
struct NewTroubleCard: View {
    let model: AppModel
    let job: NewJob
    @Environment(Chrome.self) private var chrome
    @Environment(\.colorScheme) private var scheme
    @State private var sure = false
    /// The computer may need a moment to say what became of it, and may say the same again.
    @State private var asking = false

    var body: some View {
        if let trouble = job.trouble(plain: model.catalog.caps(job.app).newProjectless, catalog: model.catalog) {
            let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    StateSign(mark: trouble.failed ? .failed : .waiting).accessibilityHidden(true)
                    Text(verbatim: said(trouble.title)).font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { answers(trouble, inRow: true) }
                    VStack(spacing: 8) { answers(trouble, inRow: false) }
                }
                .padding(.top, 14)
                drop
            }
            .padding(EdgeInsets(top: 16, leading: 16, bottom: 6, trailing: 16))
            .background(scheme == .light ? Color(white: 0.07) : Color(white: 0.94), in: shape)
            .environment(\.colorScheme, scheme == .light ? .dark : .light)
            .padding(.top, 18)
            .buttonStyle(PressScaleStyle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("new.trouble")
            .onChange(of: job) { sure = false; asking = false }
            .task(id: trouble.title) { AccessibilityNotification.Announcement(said(trouble.title)).post() }
        }
    }

    private func answers(_ trouble: NewTrouble, inRow: Bool) -> some View {
        ForEach(trouble.answers, id: \.self) { answer in
            let first = answer == trouble.answers.first
            Button { act(answer) } label: {
                Text(verbatim: answer.words).font(.body.weight(.semibold))
                    .lineLimit(inRow ? 1 : 2)
                    .fixedSize(horizontal: inRow, vertical: false)
                    .opacity(answer == .check && asking ? 0 : 1)
                    .overlay { if answer == .check && asking { ProgressView() } }
                    .animation(nil, value: asking)
                    .foregroundStyle(first ? Color(uiColor: .systemBackground) : Color.primary)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(first ? Color.primary : Color.primary.opacity(0.13), in: Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityIdentifier("new.answer." + answer.rawValue)
        }
    }

    private var drop: some View {
        let words = job.state == "failed" ? Labels.pick("不发了", english: "Discard") : L("移除")
        return Button {
            if sure { model.removeJob(job) } else { sure = true }
        } label: {
            Text(verbatim: sure ? LF("再点一次，%@", words) : words)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .padding(.top, 3)
        .accessibilityIdentifier("new.answer.drop")
        .task(id: sure) {
            guard sure else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            sure = false
        }
    }

    private func act(_ answer: NewAnswer) {
        guard model.jobs.current(job.request) == job else { return }
        sure = false
        switch answer {
        case .make: model.sendJob(job, into: folderTail(job.folder))
        case .plain: model.sendJob(job, into: "")
        case .folder: restore(.folders)
        case .rename: restore(.rename)
        case .edit: restore(.write)
        case .again: model.sendJobAgain(job)
        case .check: check()
        case .open: model.openJobChat(job)
        }
    }

    /// Back into the panel, which opens where the message has to be changed.
    private func restore(_ entry: NewEntry) {
        chrome.newFromBox = false
        chrome.newEntry = entry
        Task { if !(await model.restoreJob(job)) { chrome.newEntry = nil } }
    }

    private func check() {
        guard !asking else { return }
        asking = true
        model.checkJob(job)
        Task {
            try? await Task.sleep(for: .seconds(4))
            asking = false
        }
    }
}
