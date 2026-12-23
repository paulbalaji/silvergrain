import SwiftUI
import Grain

struct StatisticsSheet: View {
    let photos: [Photo]
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var field = MetadataField.focalLength
    @ViewState private var report: ShootingStats?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shooting statistics").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("\(scope)   /   \(photos.count) photos after filters").foregroundStyle(.secondary).lineLimit(1)
            Divider()
            if photos.isEmpty {
                ContentUnavailableView("No photos in this view", systemImage: "chart.bar",
                                       description: Text("Change the current filters or collection."))
            } else {
                if let report {
                    HStack(spacing: 30) {
                        metric("Keeper rate", percent(report.overall.keeperRate))
                        metric("Picked", "\(report.overall.picks)")
                        metric("Rejected", "\(report.rejected)")
                        metric("Unflagged", "\(report.unflagged)")
                    }
                }
                HStack {
                    Picker("Group by", selection: $field) {
                        ForEach(MetadataField.allCases.filter { $0 != .flag && $0 != .capture }, id: \.self) {
                            Text($0.rawValue)
                        }
                    }.frame(width: 200)
                    Spacer()
                    columns("Photos", "Picks", "Keeper rate").foregroundStyle(.secondary)
                }
                if let report, report.field == field, report.overall.total == photos.count {
                    table(report)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Keeper rate = picks / all photos in the group, including unflagged photos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20).frame(width: 560, height: 430)
        .task(id: Request(field: field, total: photos.count)) {
            let selected = field
            let result = await Task.detached(priority: .userInitiated) { [photos] in
                ShootingStats(photos, by: selected)
            }.value
            if !Task.isCancelled { report = result }
        }
    }

    private struct Request: Equatable {
        let field: MetadataField
        let total: Int
    }

    private func percent(_ rate: Double?) -> String {
        rate?.formatted(.percent.precision(.fractionLength(1))) ?? "N/A"
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2).monospacedDigit()
        }
    }

    private func columns(_ total: String, _ picked: String, _ rate: String) -> some View {
        HStack {
            Text(total).frame(width: 62, alignment: .trailing)
            Text(picked).frame(width: 55, alignment: .trailing)
            Text(rate).frame(width: 78, alignment: .trailing)
        }.font(.callout).monospacedDigit()
    }

    private func table(_ report: ShootingStats) -> some View {
        let keys = report.counts.keys.sorted()
        let peak = report.counts.values.map(\.total).max() ?? 1
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(keys, id: \.self) { key in
                    if let count = report.counts[key] {
                        Divider()
                        HStack {
                            Text(field.label(key)).lineLimit(1).truncationMode(.middle).help(field.label(key))
                                .frame(width: 170, alignment: .leading)
                            GeometryReader { geo in
                                Rectangle().fill(Color(white: 0.42))
                                    .frame(width: geo.size.width * CGFloat(count.total) / CGFloat(peak))
                                Rectangle().fill(Color.amber)
                                    .frame(width: geo.size.width * CGFloat(count.picks) / CGFloat(peak))
                            }.frame(height: 7)
                            columns("\(count.total)", "\(count.picks)", percent(count.keeperRate))
                        }.frame(height: 26)
                    }
                }
            }
        }
    }
}
