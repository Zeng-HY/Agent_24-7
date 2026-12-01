import SwiftUI
import TeleplyState

struct Introduction: View {
    let model: AppModel
    var replay = false
    let close: () -> Void
    @State private var page = 0

    private let titles = ["电脑上的 AI 编程助手，装进口袋", "要和电脑一起用", "只连你自己的电脑"]
    private let captions = ["助手要你批准、做完的时候，锁屏上就能看到，点一下就回。",
                            "在电脑上装遥应电脑端，用同一个账号登录，点「绑定这台电脑」。",
                            "对话在你的手机和你的电脑之间转发，服务器不保存对话内容。"]

    var body: some View {
        VStack {
            HStack { Spacer(); Button("跳过", action: close) }.padding(.horizontal)
            TabView(selection: $page) {
                ForEach(titles.indices, id: \.self) { index in
                    ScrollView {
                        VStack(spacing: 20) {
                            Group {
                                if index == 0 { ApprovalIllustration() }
                                else {
                                    Image(systemName: index == 1 ? "laptopcomputer.and.iphone" : "lock.shield")
                                        .font(.system(size: 76, weight: .light))
                                }
                            }
                            .frame(minHeight: 160)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                            Text(LK(titles[index])).font(.largeTitle.bold())
                            Text(LK(captions[index])).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.center).padding(24)
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 8) {
                ForEach(titles.indices, id: \.self) { index in
                    Circle().fill(Color.primary.opacity(index == page ? 0.8 : 0.2)).frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: 10) {
                if page < 2 {
                    Button("下一页") { withAnimation { page += 1 } }.buttonStyle(PillStyle(kind: .primary))
                } else if replay {
                    Button("完成", action: close).buttonStyle(PillStyle(kind: .primary))
                } else {
                    signup
                    Button("我有账号，登录") { model.showForm(.login); close() }.buttonStyle(PillStyle())
                    Button("先看看示例") { close(); model.openDemo() }
                }
            }.padding()
        }
        .frame(maxWidth: 480)
        .onAppear { if !replay { model.signupPageShown() } }
    }

    @ViewBuilder private var signup: some View {
        let notice = signupNotice(model.signupFlag, reading: model.signupReading)
        switch notice {
        case .forms:
            Button("创建账号") { model.showForm(.register); close() }.buttonStyle(PillStyle(kind: .primary))
        case .recheck:
            Button(LK(notice.text ?? "")) { model.recheckSignup() }
        case .closed, .checking:
            Text(LK(notice.text ?? "")).foregroundStyle(.secondary)
        }
    }
}

private struct ApprovalIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var phase = 0

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
            HStack {
                Image(systemName: "bell.badge")
                Text("遥应").font(.headline)
                Spacer()
                Text(phase == 2 ? LK("已批准") : LK("批准"))
                    .padding(8).background(.thinMaterial, in: Capsule())
                    .overlay(alignment: .bottomTrailing) {
                        if phase == 1 { Image(systemName: "hand.tap.fill").offset(x: 6, y: 13) }
                    }
            }
            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .offset(x: phase == 0 ? 35 : 0).opacity(phase == 0 ? 0 : 1)
        }
        .frame(maxWidth: 320)
        .task(id: reduced) {
            if reduced { phase = 2; return }
            do {
                while !Task.isCancelled {
                    phase = 0
                    try await Task.sleep(for: .milliseconds(450))
                    withAnimation { phase = 1 }
                    try await Task.sleep(for: .seconds(1))
                    withAnimation { phase = 2 }
                    try await Task.sleep(for: .seconds(2))
                }
            } catch {}
        }
    }
}

struct GuideSettings: View {
    let model: AppModel
    @State private var replay = false
    @State private var reset = false
    @AppStorage("guide.tipGeneration") private var generation = 0

    var body: some View {
        List {
            Button("重看三页介绍") { replay = true }
            Button("重置小提示") { generation += 1; reset = true }
            if reset { Text("小提示已重置").foregroundStyle(.secondary) }
        }
        .navigationTitle("新手指引")
        .sheet(isPresented: $replay) {
            Introduction(model: model, replay: true) { replay = false }
        }
    }
}
