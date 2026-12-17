import WidgetKit
import SwiftUI

struct ScooterEntry: TimelineEntry {
    let date: Date
    let speed: Double
    let battery: Int
    let rangeKm: Double
    let odoKm: Double
}

struct ScooterProvider: TimelineProvider {
    func placeholder(in context: Context) -> ScooterEntry {
        ScooterEntry(date: .now, speed: 0, battery: 82, rangeKm: 45, odoKm: 124.5)
    }

    func getSnapshot(in context: Context, completion: @escaping (ScooterEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ScooterEntry>) -> Void) {
        let entry = loadEntry()
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: .now) ?? .now
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func loadEntry() -> ScooterEntry {
        let d = UserDefaults.standard
        return ScooterEntry(
            date: .now,
            speed: d.double(forKey: "widget_speed"),
            battery: d.object(forKey: "widget_battery") == nil ? 100 : d.integer(forKey: "widget_battery"),
            rangeKm: d.object(forKey: "widget_range") == nil ? 75 : d.double(forKey: "widget_range"),
            odoKm: d.double(forKey: "widget_odo")
        )
    }
}

struct KuKirinWidgetView: View {
    var entry: ScooterEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("KuKirin G4")
                .font(.caption.bold())
                .foregroundStyle(.orange)
            Text(String(format: "%.0f км/год", entry.speed))
                .font(.title2.bold().monospacedDigit())
            Text(String(format: "Батарея: %d%% • ~%.0f км", entry.battery, entry.rangeKm))
                .font(.caption2.monospacedDigit())
            Text(String(format: "ODO: %.1f км", entry.odoKm))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main
struct KuKirinG4Widget: Widget {
    let kind = "KuKirinG4Widget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ScooterProvider()) { entry in
            KuKirinWidgetView(entry: entry)
        }
        .configurationDisplayName("KuKirin G4")
        .description("Швидкість, батарея, запас ходу та ODO.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
