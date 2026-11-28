#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

/// Native iOS Share Extension allowing users to send DeepSeek `.zip` / `.json` exports or PDF/DOCX/code files
/// from the iOS Share Sheet directly into NovaSeek (Section 4.2).
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.text = "Передача файла в NovaSeek…"
        statusLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        processSharedItems()
    }

    private func processSharedItems() {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            completeRequest()
            return
        }

        let sharedContainer = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.novaseek.shared")?
            .appendingPathComponent("SharedInbox", isDirectory: true)

        if let sharedContainer {
            try? FileManager.default.createDirectory(at: sharedContainer, withIntermediateDirectories: true)
        }

        let group = DispatchGroup()
        for item in extensionItems {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { tempURL, _ in
                        defer { group.leave() }
                        guard let tempURL, let dir = sharedContainer else { return }
                        let dest = dir.appendingPathComponent(tempURL.lastPathComponent)
                        try? FileManager.default.removeItem(at: dest)
                        try? FileManager.default.copyItem(at: tempURL, to: dest)
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.statusLabel.text = "Файл передан в NovaSeek ✓"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.completeRequest()
            }
        }
    }

    private func completeRequest() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
#endif
