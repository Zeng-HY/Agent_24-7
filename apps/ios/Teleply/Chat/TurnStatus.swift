import SwiftUI
import TeleplyModel
import TeleplyState

extension DeskRecord {
    @MainActor func needsCheck(_ desk: DeskLink) -> Bool {
        unverified || stopUnconfirmed || (desk.down && (active || stopping))
    }
}

/// This is the only live stop control in the composer. The square never implies success.
struct TurnDisc: View {
    let model: AppModel
    let rec: DeskRecord
    var size: CGFloat = 50
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(HoldStage.self) private var stage: HoldStage?
    @State private var born = Date()

    var body: some View {
        let check = rec.needsCheck(model.desk)
        let owner = model.desk.bindingID
        if check || rec.active && (rec.canStop || rec.stopping || rec.state == "running") {
            Button {
                guard stage?.tapsAllowed != false, Date().timeIntervalSince(born) >= DeskAnswers.deaf,
                      owner == model.desk.bindingID, let current = model.desk.record(of: model.conversation.key),
                      current.key == rec.key, current.turn == rec.turn else { return }
                if check { model.desk.recheck(rec.key) }
                else if current.canStop, !current.stopping, !current.needsCheck(model.desk) {
                    model.deskAction(owner) { await $0.stop(rec.key, turn: rec.turn) }
                }
            } label: {
                ring(check)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .disabled(!check && (!rec.canStop || rec.stopping))
            .accessibilityLabel(Text(check ? "再问一次" : rec.stopping ? "正在停下" : rec.canStop ? "停下" : "正在做"))
            .accessibilityValue(Text(verbatim: check ? "" : DeskWords.time(rec, now: model.desk.clock)))
            .accessibilityIdentifier(check ? "page.recheck" : rec.stopping ? "page.stopping" : "page.stop")
            .onChange(of: rec.turn) { born = Date() }
            .onChange(of: check) { born = Date() }
            .onAppear { born = Date() }
        }
    }

    private func ring(_ check: Bool) -> some View {
        let progress = rec.plan.map { Double($0.done) / Double(max(1, $0.total)) }
        return TimelineView(.animation(minimumInterval: 1 / 24.0, paused: still || check || (progress != nil && !rec.stopping))) { context in
            let angle = still ? 0.0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) * 150
            ZStack {
                Circle().strokeBorder(.secondary.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: CGFloat(min(1, max(0.035, progress ?? 0.25))))
                    .stroke(check ? Color.secondary : Gilt.gold, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .padding(1.5)
                    .rotationEffect(.degrees(progress == nil && !check ? angle - 90 : -90))
                if check {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                } else if rec.stopping {
                    RoundedRectangle(cornerRadius: 3).trim(from: 0, to: 0.74)
                        .stroke(lineWidth: 2).frame(width: 12, height: 12).rotationEffect(.degrees(angle))
                } else if rec.canStop {
                    RoundedRectangle(cornerRadius: 3).fill(.primary).frame(width: 12, height: 12)
                } else if rec.started > 0 {
                    Text(verbatim: DeskWords.span(max(0, model.desk.clock - rec.started)))
                        .font(.caption2).lineLimit(1).minimumScaleFactor(0.65).padding(5)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
    }
}

struct TurnStatus: View {
    let model: AppModel
    let rec: DeskRecord
    @State private var expanded = false
    @Environment(AttachmentSession.self) private var attachments
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if rec.needsCheck(model.desk) {
                Button { model.desk.recheck(rec.key) } label: {
                    Label(verbatimCheck, systemImage: "wifi.slash").foregroundStyle(.secondary)
                }.frame(minHeight: 44)
            } else if rec.stopping {
                Label("正在停下", systemImage: "stop").foregroundStyle(.secondary)
            } else if rec.state == "stopped" {
                let index: Int? = rec.plan?.items.firstIndex { stepState($0.state) == "now" }
                let at = index.map { $0 + 1 } ?? 0
                Label(at > 0 ? "停在第 \(at) 步" : "停下了", systemImage: "stop").foregroundStyle(.secondary)
                if let item = model.openItem, item.key == rec.key, model.offersSend(item.app) {
                    Button {
                        guard model.openItem?.key == item.key, let now = model.desk.record(item.key),
                              now.turn == rec.turn, now.state == "stopped", !now.needsCheck(model.desk),
                              model.sayBox.words == nil else { return }
                        model.sayBox.propose(.chat(item, quote: ""), L("接着做"), open: false)
                    } label: {
                        Label("接着做", systemImage: "play.fill").padding(.horizontal, 12).frame(minHeight: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(model.sayBox.words != nil || model.desk.down || attachments.busy)
                    .accessibilityIdentifier("page.resume")
                }
            } else if rec.state == "running" {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    let duration = rec.started > 0 ? DeskWords.span(model.desk.clock - rec.started) : ""
                    if !duration.isEmpty { Label(duration, systemImage: "clock").font(.subheadline).foregroundStyle(.secondary) }
                }
                if let plan = rec.plan, !plan.items.isEmpty {
                    Button {
                        withAnimation(still ? nil : Gilt.motion) { expanded.toggle() }
                    } label: {
                        if expanded {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(plan.items.enumerated()), id: \.offset) { _, step in
                                    line(step.text, state: stepState(step.state))
                                }
                            }
                        } else {
                            HStack { line(DeskWords.line(rec), state: "now"); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .accessibilityHint(Text(expanded ? "收起步骤" : "展开步骤"))
                    .accessibilityIdentifier("page.steps")
                } else { line(DeskWords.line(rec), state: "now") }
            }
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
        .padding(.top, 14)
    }

    private var verbatimCheck: String {
        if rec.stopUnconfirmed { return L("停止结果待核实") }
        guard rec.verifiedAt > 0 else { return L("没有新消息，待核实") }
        let time = Date(timeIntervalSince1970: Double(rec.verifiedAt) / 1_000)
        return time.formatted(date: .omitted, time: .shortened) + L(" 之后没有消息")
    }

    private func line(_ text: String, state: String) -> some View {
        let active = state == "now"
        let symbol = ["done": "checkmark", "failed": "xmark", "skipped": "minus", "now": "chevron.right"][state] ?? "circle.fill"
        return HStack(spacing: 10) {
            HStack(spacing: 0) {
                Image(systemName: symbol).font(state == "todo" ? .system(size: 6) : .body.bold())
                if active { Capsule().fill(Gilt.gold).frame(width: 12, height: 5).rotationEffect(.degrees(-12)) }
            }.frame(width: 26)
            Text(verbatim: text).fontWeight(active && expanded ? .semibold : .regular)
        }
        .foregroundStyle(active ? Color.primary : Color.secondary)
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text + DeskWords.colon + stepWord(state)))
    }
}
