import UIKit
import UniformTypeIdentifiers

/// A local-only handoff. The extension never reads the user's login, chooses a
/// computer or sends a message. Only the containing app can attach a staged file.
@MainActor
final class ShareViewController: UIViewController {
    private let nameLabel = UILabel()
    private let note = UILabel()
    private let action = UIButton(type: .system)
    private let cancel = UIButton(type: .system)
    private let progress = UIProgressView(progressViewStyle: .default)
    private var files: [(NSItemProvider, String)] = []
    private var pending: Task<Void, Never>?
    private var providerProgress: Progress?
    private var saved = false
    private var closed = false

    private func words(_ zh: String, _ en: String) -> String {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? zh : en
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 390, height: 295)
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .headline)
        title.text = words("遥应", "Teleply")
        cancel.setTitle(words("取消", "Cancel"), for: .normal)
        cancel.addTarget(self, action: #selector(dismissHost), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, UIView(), cancel])
        header.alignment = .center
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        nameLabel.font = .preferredFont(forTextStyle: .title3)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.numberOfLines = 2
        note.font = .preferredFont(forTextStyle: .subheadline)
        note.textColor = .secondaryLabel
        note.numberOfLines = 0
        [nameLabel, note, title].forEach { $0.adjustsFontForContentSizeCategory = true }
        progress.progressTintColor = UIColor(red: 231/255, green: 191/255, blue: 67/255, alpha: 1)
        progress.isHidden = true
        var style = UIButton.Configuration.filled()
        style.cornerStyle = .capsule
        style.baseBackgroundColor = .black
        style.baseForegroundColor = progress.progressTintColor
        style.title = words("添加到遥应", "Add to Teleply")
        style.image = UIImage(systemName: "paperclip")
        style.imagePadding = 8
        action.configuration = style
        action.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        action.addTarget(self, action: #selector(save), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [header, nameLabel, note, progress, action])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -44)
        ])
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            let candidates = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter {
                $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .directory) &&
                (!$0.conforms(to: .plainText) || provider.suggestedName != nil)
            }
            let type = candidates.first { $0.conforms(to: .audio) || $0.conforms(to: .movie) }
                ?? candidates.first { $0.preferredFilenameExtension != nil } ?? candidates.first
            if let type { files.append((provider, type.identifier)) }
            else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                files.append((provider, UTType.fileURL.identifier))
            }
        }
        action.isEnabled = (1...MediaInbox.fileLimit).contains(files.count)
        if files.isEmpty {
            nameLabel.text = words("没有可添加的文件", "No files to add")
            action.isHidden = true
            return
        }
        let names = files.map { pair in
            pair.0.suggestedName ?? UTType(pair.1)?.localizedDescription ?? words("文件", "File")
        }
        nameLabel.text = names.count == 1 ? names[0] : words("\(names.count) 个附件", "\(names.count) attachments")
        note.text = action.isEnabled
            ? words("添加后，打开遥应选择对话。", "Open Teleply to choose a conversation after adding.")
            : words("每次最多 20 个附件。", "Choose up to 20 files at a time.")
    }

    private func copy(_ provider: NSItemProvider, type: String, into store: MediaInbox, folder: URL, index: Int) async throws {
        let suggested = provider.suggestedName
        defer { providerProgress = nil }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            providerProgress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else { continuation.resume(throwing: error ?? MediaInbox.Failure.invalid); return }
                do {
                    // The provider can remove its file immediately after this callback.
                    try store.copy(url, name: suggested, type: UTType(type), to: folder, index: index)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    @objc private func save() {
        if saved { dismissHost(); return }
        guard !closed, pending == nil, action.isEnabled else { return }
        action.isEnabled = false
        isModalInPresentation = true
        progress.isHidden = false
        progress.progress = 0
        pending = Task { [weak self] in
            guard let self else { return }
            defer {
                self.pending = nil
                self.progress.isHidden = true
                self.isModalInPresentation = false
                self.action.isEnabled = true
            }
            do {
                let inbox = try MediaInbox.open()
                let folder = try inbox.begin(count: files.count)
                defer { if !saved { inbox.discard(folder) } }
                for (index, pair) in files.enumerated() {
                    try Task.checkCancellation()
                    try await copy(pair.0, type: pair.1, into: inbox, folder: folder, index: index)
                    progress.setProgress(Float(index + 1) / Float(files.count), animated: true)
                }
                try Task.checkCancellation()
                try inbox.finish(folder, count: files.count)
                saved = true
                cancel.isHidden = true
                nameLabel.text = words("已添加", "Added")
                note.text = words("打开遥应，选择对话后添加到草稿。", "Open Teleply and choose a conversation to attach to its draft.")
                action.configuration?.title = words("完成", "Done")
                action.configuration?.image = UIImage(systemName: "checkmark")
            } catch MediaInbox.Failure.tooLarge {
                note.text = words("单个文件不能超过 64 MB。", "Each file must be 64 MB or smaller.")
            } catch MediaInbox.Failure.occupied {
                note.text = words("请先到遥应处理待添加的附件。", "Open Teleply to review the pending files first.")
            } catch {
                note.text = words("无法添加，请先下载原文件或从「文件」重新选取。", "Download the file first or select it in Files.")
            }
        }
    }

    @objc private func dismissHost() {
        guard !closed else { return }
        closed = true
        pending?.cancel()
        providerProgress?.cancel()
        if saved {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }
}
