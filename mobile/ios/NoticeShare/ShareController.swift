import UIKit
import UniformTypeIdentifiers

// A share extension may not launch its host. Stage one validated public link
// for the next foreground transition, never the original message or attachment.
final class ShareController: UIViewController {
  private var started = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    view.backgroundColor = .systemBackground
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }
    guard providers.count == 1, let provider = providers.first,
          let type = [UTType.url, .plainText].first(where: {
            provider.hasItemConformingToTypeIdentifier($0.identifier)
          }) else { return finish(nil) }
    provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { [weak self] item, _ in
      let text = (item as? URL)?.absoluteString ?? (item as? String)
      DispatchQueue.main.async { self?.finish(text.flatMap(Self.publicLink)) }
    }
  }

  static func publicLink(_ text: String) -> String? {
    guard text.utf16.count <= 16384,
          text.range(of: #"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]"#, options: .regularExpression) == nil,
          let pattern = try? NSRegularExpression(pattern: #"(?:^|[\s【】（(])([a-zA-Z][\w+.-]*://[^\s）)]+)"#) else { return nil }
    let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    guard matches.count == 1, let range = Range(matches[0].range(at: 1), in: text) else { return nil }
    let url = String(text[range])
    guard url.range(of: #"^https://notifai\.top/(?:#/)?(?:detail|n)/[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"#,
                    options: .regularExpression) != nil else { return nil }
    return url
  }

  private func finish(_ link: String?) {
    let group = "group.cc.enthusjast.notifai"
    let ready = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
    let message = link == nil ? "请分享单条可信的 NotifAI HTTPS 通知链接。" :
      (ready ? "请在一小时内打开 NotifAI 查看这条通知。仅保留最后一次导入。" : "无法访问共享空间。请检查应用权限。")
    let alert = UIAlertController(title: "导入通知", message: message, preferredStyle: .alert)
    if let link = link, ready {
      alert.addAction(UIAlertAction(title: "导入", style: .default) { _ in
        UserDefaults(suiteName: group)?.set(["url": link, "created": Date()] as [String: Any], forKey: "sharedNotice")
        self.extensionContext?.completeRequest(returningItems: nil)
      })
    }
    alert.addAction(UIAlertAction(title: "关闭", style: .cancel) { _ in
      self.extensionContext?.completeRequest(returningItems: nil)
    })
    present(alert, animated: true)
  }
}
