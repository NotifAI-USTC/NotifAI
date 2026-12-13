import SwiftUI
import WidgetKit

struct DeadlineEntry: TimelineEntry {
  let date: Date
  var label = "打开日历更新"
}

struct DeadlineProvider: TimelineProvider {
  func placeholder(in context: Context) -> DeadlineEntry { DeadlineEntry(date: Date()) }
  func getSnapshot(in context: Context, completion: @escaping (DeadlineEntry) -> Void) {
    completion(current())
  }
  private func current() -> DeadlineEntry {
    var entry = DeadlineEntry(date: Date())
    if let item = UserDefaults(suiteName: "group.cc.enthusjast.notifai")?.dictionary(forKey: "campus"),
       let date = item["deadline"] as? String, let updated = item["updated"] as? Date,
       Calendar.current.isDateInToday(updated) {
      entry.label = date.isEmpty ? "30 天内暂无截止" : date
    }
    return entry
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<DeadlineEntry>) -> Void) {
    let entry = current()
    let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: entry.date))!
    completion(Timeline(entries: [entry, DeadlineEntry(date: midnight)], policy: .atEnd))
  }
}

@main struct DeadlineWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "DeadlineWidget", provider: DeadlineProvider()) { entry in
      let content = VStack(alignment: .leading, spacing: 8) {
        Label("全校近期截止", systemImage: "calendar").font(.subheadline)
        Text(entry.label).font(.headline).minimumScaleFactor(0.8).privacySensitive()
      }.widgetURL(URL(string: "notifai://calendar"))
      if #available(iOS 17.0, *) {
        content.containerBackground(.background, for: .widget)
      } else {
        content.padding()
      }
    }
    .configurationDisplayName("全校近期截止")
    .description("仅显示应用更新的最近公开截止日期，不显示通知标题。")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
