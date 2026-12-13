import CoreSpotlight
import EventKit
import EventKitUI
import Flutter
import UIKit
import WidgetKit
import UniformTypeIdentifiers

final class DesktopBridge: NSObject, EKEventEditViewDelegate {
  static let shared = DesktopBridge()
  private let group = UserDefaults(suiteName: "group.cc.enthusjast.notifai")
  private let store = EKEventStore()
  private var channel: FlutterMethodChannel?
  private var pending = [String]()
  private let searchID = "cc.enthusjast.notifai.search"

  func attach(_ messenger: FlutterBinaryMessenger) {
    let bridge = FlutterMethodChannel(name: "notifai/desktop", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { return reply(FlutterMethodNotImplemented) }
      switch call.method {
      case "drain":
        if let item = self.group?.dictionary(forKey: "sharedNotice") {
          self.group?.removeObject(forKey: "sharedNotice")
          if let url = item["url"] as? String, let created = item["created"] as? Date,
             (0...3600).contains(Date().timeIntervalSince(created)) {
            self.pending.append("share:" + url)
          }
        }
        reply(self.pending)
        self.pending.removeAll()
      case "hasWidget":
        WidgetCenter.shared.getCurrentConfigurations { configurations in
          let active = (try? configurations.get())?.contains { $0.kind == "DeadlineWidget" } ?? false
          DispatchQueue.main.async { reply(active) }
        }
      case "deadline":
        self.group?.set(["deadline": call.arguments as? String ?? "", "updated": Date()] as [String: Any],
                        forKey: "campus")
        WidgetCenter.shared.reloadTimelines(ofKind: "DeadlineWidget")
        reply(nil)
      case "calendar":
        self.edit(call.arguments as? [String: String], reply: reply)
      default: reply(FlutterMethodNotImplemented)
      }
    }
    // Index a static action, never notice metadata, private searches or an account.
    let attributes = CSSearchableItemAttributeSet(contentType: .text)
    attributes.title = "搜索科大通知"
    attributes.keywords = ["NotifAI", "通知", "搜索"]
    let item = CSSearchableItem(uniqueIdentifier: searchID, domainIdentifier: nil, attributeSet: attributes)
    item.expirationDate = .distantFuture
    CSSearchableIndex.default().indexSearchableItems([item])
  }

  @discardableResult func handleSearch(_ activity: NSUserActivity) -> Bool {
    guard activity.activityType == CSSearchableItemActionType,
          activity.userInfo?[CSSearchableItemActivityIdentifier] as? String == searchID else { return false }
    return enqueue("search")
  }

  @discardableResult func enqueue(_ action: String) -> Bool {
    guard ["search", "calendar", "favorites"].contains(action) else { return false }
    if pending.count >= 8 { pending.removeFirst() }
    pending.append(action)
    channel?.invokeMethod("available", arguments: nil)
    return true
  }

  private func edit(_ args: [String: String]?, reply: @escaping FlutterResult) {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let args = args, let start = formatter.date(from: args["date"] ?? ""),
          let end = formatter.date(from: args["nextDate"] ?? "") else {
      return reply(FlutterError(code: "invalid", message: nil, details: nil))
    }
    let presentDraft = {
      guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
        root.presentedViewController == nil else {
        return reply(FlutterError(code: "busy", message: nil, details: nil))
      }
      let draft = EKEvent(eventStore: self.store)
      draft.title = args["title"]
      draft.url = URL(string: args["link"] ?? "")
      draft.isAllDay = true
      draft.startDate = start
      draft.endDate = end
      let editor = EKEventEditViewController()
      editor.eventStore = self.store
      editor.event = draft
      editor.editViewDelegate = self
      root.present(editor, animated: true)
      reply(nil)
    }
    if #available(iOS 17.0, *) {
      presentDraft() // Out-of-process editor requires no calendar access.
    } else {
      store.requestAccess(to: .event) { granted, _ in
        DispatchQueue.main.async {
          if granted { presentDraft() }
          else { reply(FlutterError(code: "denied", message: nil, details: nil)) }
        }
      }
    }
  }

  func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
    controller.dismiss(animated: true)
  }
}
