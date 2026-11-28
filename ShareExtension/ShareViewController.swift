#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

/// Native iOS Share Extension allowing users to send DeepSeek `.zip` / `.json` exports or PDF/DOCX/code files
/// from the iOS Share Sheet directly into NovaSeek (works with both App Groups AND Sideloadly Free Apple IDs!).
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
        var stagedPasteboardName: String?

        for item in extensionItems {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                    group.enter()
                    provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { tempURL, _ in
                        defer { group.leave() }
                        guard let tempURL else { return }
                        let fileName = tempURL.lastPathComponent
                        if let dir = sharedContainer {
                            let dest = dir.appendingPathComponent(fileName)
                            try? FileManager.default.removeItem(at: dest)
                            try? FileManager.default.copyItem(at: tempURL, to: dest)
                        } else if let data = try? Data(contentsOf: tempURL), data.count <= 30 * 1024 * 1024 {
                            // Sideloadly Free Apple ID fallback when custom App Group is not provisioned
                            UIPasteboard.general.setData(data, forPasteboardType: "com.novaseek.shared.payload")
                            stagedPasteboardName = fileName
                        }
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.statusLabel.text = "Файл передан в NovaSeek ✓"
            if let name = stagedPasteboardName,
               let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "novaseek://shared-pasteboard?name=\(encoded)") {
                self?.openMainApp(url: url)
            } else if sharedContainer != nil, let url = URL(string: "novaseek://shared-inbox") {
                self?.openMainApp(url: url)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                self?.completeRequest()
            }
        }
    }

    private func openMainApp(url: URL) {
        var responder: UIResponder? = self
        let selector = sel_registerName("openURL:")
        while let current = responder {
            if current.responds(to: selector) {
                _ = current.perform(selector, with: url)
                break
            }
            responder = current.next
        }
    }

    private func completeRequest() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
#endif
