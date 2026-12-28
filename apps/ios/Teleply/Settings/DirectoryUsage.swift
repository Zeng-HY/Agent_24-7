import SwiftUI
import TeleplyModel
import TeleplyState

struct DirectoryUsage: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var apps: [String] { (model.knownApps ?? []).filter { model.showsUsage($0) } }

    var body: some View {
        let quota = model.directoryQuota
        let voice = model.account?.voice
        VStack(alignment: .leading, spacing: 6) {
            if !apps.isEmpty || (voice?.cap ?? 0) > 0 {
                HStack {
                    Text("剩余").font(.caption2)
                    Spacer()
                    if model.device?.connectable == false { Image(systemName: "wifi.slash") }
                }
                .foregroundStyle(HomeInk.dim)
                ViewThatFits(in: .vertical) {
                    meters.fixedSize(horizontal: false, vertical: true)
                    ScrollView { meters }.scrollIndicators(.hidden)
                }
                .frame(maxHeight: 164, alignment: .bottom)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 5)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("directory.usage")
        .task(id: model.homePlace) { await model.refreshDevicePresence() }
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
        VStack(spacing: 9) {
            ForEach(apps, id: \.self) { app in
                let value = model.directoryQuota.values[app]
                let windows = value?.windows ?? []
                HStack(alignment: .top, spacing: 10) {
                    SourceMark(app: app, size: 17, color: HomeInk.text)
                        .frame(width: 20, height: 23)
                        .accessibilityLabel(Text(verbatim: model.catalog.name(app)))
                    if windows.isEmpty {
                        Text(verbatim: value?.text.isEmpty == false ? (value?.text ?? "") : model.catalog.name(app))
                            .lineLimit(1).foregroundStyle(HomeInk.dim)
                        Spacer()
                        Text(verbatim: "—").foregroundStyle(HomeInk.dim)
                    } else {
                        VStack(spacing: 7) {
                            ForEach(Array(stride(from: 0, to: windows.count, by: 2)), id: \.self) { first in
                                HStack(spacing: 12) {
                                    ForEach(first..<min(first + 2, windows.count), id: \.self) { i in
                                        let w = windows[i]
                                        let left = max(0, min(100, 100 - w.usedPercent))
                                        meter(w.name.isEmpty ? model.catalog.name(app) : w.name, left, "\(left)%")
                                    }
                                }
                            }
                        }
                    }
                    if model.directoryQuota.failed.contains(app) {
                        Image(systemName: value == nil ? "icloud.slash" : "clock")
                            .font(.caption2).foregroundStyle(HomeInk.dim)
                            .accessibilityLabel(value == nil ? Text("暂时不可用") : Text("上次读取"))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let voice = model.account?.voice, voice.cap > 0 {
                let left = max(0, voice.cap - voice.used)
                let percent = Int((Double(left) / Double(voice.cap) * 100).rounded())
                let minutes = left > 0 && left < 60 ? "<1" : "\(left / 60)"
                HStack(spacing: 10) {
                    Image(systemName: "mic").frame(width: 20)
                    meter("\(minutes) / \(max(1, voice.cap / 60)) " + L("分钟"), percent, "\(percent)%")
                }
                .accessibilityElement(children: .combine)
            }
        }.font(.caption).foregroundStyle(HomeInk.text)
    }

    private func meter(_ label: String, _ percent: Int, _ amount: String) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(verbatim: label).foregroundStyle(HomeInk.dim).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text(verbatim: amount).monospacedDigit().fontWeight(.medium).fixedSize()
            }
            GeometryReader { proxy in
                Capsule().fill(HomeInk.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [
                            Color(red: 0.76, green: 0.54, blue: 0.14), Gilt.gold, Color(red: 0.90, green: 0.68, blue: 0.19)
                        ], startPoint: .leading, endPoint: .trailing))
                        .frame(width: proxy.size.width * CGFloat(percent) / 100)
                    }
            }
            .frame(height: 4)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: percent)
        }
        .frame(maxWidth: .infinity)
    }
}

