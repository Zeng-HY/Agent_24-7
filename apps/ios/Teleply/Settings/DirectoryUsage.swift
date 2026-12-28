import SwiftUI
import TeleplyModel
import TeleplyState

struct DirectoryUsage: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var apps: [String] { (model.knownApps ?? []).filter { model.showsUsage($0) } }

    static func any(_ model: AppModel) -> Bool {
        (model.account?.voice.cap ?? 0) > 0 || (model.knownApps ?? []).contains { model.showsUsage($0) }
    }

    var body: some View {
        let quota = model.directoryQuota
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        ViewThatFits(in: .vertical) {
            meters.fixedSize(horizontal: false, vertical: true)
            ScrollView { meters }
        }
        .background(Look.pair(0xFCFCFA, 0x262522))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Look.pair(0x181610, 0xFFFFFF).opacity(0.09), lineWidth: 0.5))
        .shadow(color: Look.pair(0x181610, 0x000000).opacity(0.16), radius: 22, y: 10)
        .accessibilityElement(children: .contain)
        .task(id: apps) {
            while !Task.isCancelled {
                quota.refresh(model)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onChange(of: model.device?.connectable) { _, online in
            if online == true { quota.refresh(model) }
        }
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("剩余")
                Spacer()
                if model.device?.connectable == false { Image(systemName: "wifi.slash") }
            }
            .scaledFont(13).foregroundStyle(HomeInk.dim).frame(minHeight: 18)
            VStack(spacing: 15) {
                ForEach(apps, id: \.self) { app in assistant(app) }
                voiceMeter
            }
        }
        .foregroundStyle(HomeInk.text)
        .padding(.top, 16).padding(.horizontal, 20).padding(.bottom, 20)
    }

    private func assistant(_ app: String) -> some View {
        let value = model.directoryQuota.values[app]
        let windows = value?.windows ?? []
        let name = model.catalog.name(app)
        let stale = model.directoryQuota.failed.contains(app) || isOld(value)
        let symbol = stale ? (value == nil ? "icloud.slash" : "clock") : nil
        return HStack(alignment: .top, spacing: 12) {
            SourceMark(app: app, size: 18, color: HomeInk.text)
                .frame(width: 20, height: 20)
                .accessibilityLabel(Text(verbatim: name))
            if windows.isEmpty {
                meter(value?.text.isEmpty == false ? (value?.text ?? "") : name, nil, symbol)
            } else {
                VStack(spacing: 10) {
                    ForEach(windows.indices, id: \.self) { index in
                        let window = windows[index]
                        let left = max(0, min(100, 100 - window.usedPercent))
                        meter(window.name.isEmpty ? name : window.name, left, index == 0 ? symbol : nil)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func isOld(_ value: AgentUsage?) -> Bool {
        guard let value, value.asOf > 0 else { return false }
        let seconds = value.asOf > 100_000_000_000 ? Double(value.asOf) / 1000 : Double(value.asOf)
        return Date().timeIntervalSince1970 - seconds > 300
    }

    @ViewBuilder private var voiceMeter: some View {
        if let voice = model.account?.voice, voice.cap > 0 {
            let left = max(0, voice.cap - voice.used)
            let percent = Int((Double(left) / Double(voice.cap) * 100).rounded())
            let minutes = left > 0 && left < 60 ? "<1" : "\(left / 60)"
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "mic").font(.system(size: 18)).frame(width: 20, height: 20)
                meter("\(minutes) / \(max(1, voice.cap / 60)) " + L("分钟"), percent)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func meter(_ label: String, _ percent: Int?, _ symbol: String? = nil) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: label).scaledFont(13.5).foregroundStyle(HomeInk.dim).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if let symbol {
                    Image(systemName: symbol).font(.caption2).foregroundStyle(HomeInk.dim)
                        .accessibilityLabel(symbol == "icloud.slash" ? Text("暂时不可用") : Text("上次读取"))
                }
                if let percent {
                    Text(verbatim: "\(percent)%").scaledFont(15, .semibold).monospacedDigit().fixedSize()
                } else {
                    Text(verbatim: "—").scaledFont(15).foregroundStyle(HomeInk.dim)
                }
            }
            .frame(minHeight: 20)
            if let percent {
                GeometryReader { proxy in
                    Capsule().fill(HomeInk.track)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Gilt.gold)
                                .frame(width: proxy.size.width * CGFloat(max(0, min(100, percent))) / 100)
                        }
                }
                .frame(height: 6)
                .animation(reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.34), value: percent)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
