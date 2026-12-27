import SwiftUI
import TeleplyModel
import TeleplyState

/// Not part of the app: each piece of FilePage.scrolled by itself, to learn which one the compiler cannot explain.
private struct Probe: View {
    let model: AppModel
    @State private var rendered = true

    var body: some View { EmptyView() }

    @ViewBuilder func a() -> some View {
        let workspace = model.workspace
        if workspace.paneBusy { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
    }

    @ViewBuilder func b() -> some View {
        let workspace = model.workspace
        if let error = workspace.paneError {
            Text(L(error)).noteFont().foregroundStyle(Palette.danger)
        }
    }

    func c(_ text: String) -> MarkdownView {
        MarkdownView(source: text, resources: true, math: false)
    }

    func d(_ text: String) -> MarkdownView {
        let workspace = model.workspace
        let loader: ((String) async -> Data?)? = rendered ? { await workspace.previewResource(for: workspace.data, path: $0) } : nil
        return MarkdownView(source: text, resources: true, resource: loader, math: false)
    }

    func e(_ text: String) -> CodePanel {
        CodePanel(label: text, code: text, copyLabel: "复制文件内容")
    }

    @ViewBuilder func f(_ text: String) -> some View {
        if rendered {
            MarkdownView(source: text)
        } else {
            CodePanel(label: text, code: text, copyLabel: "复制文件内容")
        }
    }

    @ViewBuilder func g(_ name: String, picture: UIImage?) -> some View {
        let workspace = model.workspace
        let loaded = !workspace.paneBusy && workspace.paneError == nil
        if loaded && picture == nil { Text(name) }
        if !workspace.fileNote.isEmpty {
            Text(L(workspace.fileNote)).noteFont().foregroundStyle(Palette.muted).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder func h(_ name: String) -> some View {
        let workspace = model.workspace
        let newMarkdown = rendered && workspace.data["view"].string() == "markdown"
        let text = workspace.fileText
        if !text.isEmpty {
            if newMarkdown && rendered { Text(text) } else { Text(name) }
        }
    }

    @ViewBuilder func i(_ text: String) -> some View {
        let newMarkdown = rendered
        MarkdownView(source: text, resources: newMarkdown, resource: newMarkdown ? folder : nil, math: false)
    }

    private func folder(_ path: String) async -> Data? {
        await model.workspace.previewResource(for: model.workspace.data, path: path)
    }
}
