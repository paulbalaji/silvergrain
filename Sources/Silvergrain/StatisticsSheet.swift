import SwiftUI
import Grain

struct StatisticsSheet: View {
    let photos: [Photo]
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var field = MetadataField.focalLength
    @ViewState private var report: ShootingStats?

    var body: some View {
        StudioPresentation { space in
            let width = min(space.width, min(920, max(500, space.width * 0.72)))
            let height = min(space.height, min(820, max(360, space.height * 0.82)))
            statistics(width: width, compact: height < 400 || width < 540)
                .frame(width: width, height: height).background(Color.panel)
        }
        .task(id: Request(field: field, total: photos.count)) {
            let selected = field
            let result = await Task.detached(priority: .userInitiated) { [photos] in
                ShootingStats(photos, by: selected)
            }.value
            if !Task.isCancelled { report = result }
        }
    }

    private func statistics(width: CGFloat, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            HStack {
                Text("Shooting statistics").font(.system(size: 16, weight: .medium))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(StudioButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
            }
            Text("\(scope)   /   \(photos.count) photos after filters").foregroundStyle(.secondary).lineLimit(1)
            Divider()
            if photos.isEmpty {
                ContentUnavailableView("No photos in this view", systemImage: "chart.bar",
                                       description: Text("Change the current filters or collection."))
            } else {
                if let report {
                    HStack(spacing: compact ? 10 : 30) {
                        metric("Keeper rate", percent(report.overall.keeperRate))
                        metric("Picked", "\(report.overall.picks)")
                        metric("Rejected", "\(report.rejected)")
                        metric("Unflagged", "\(report.unflagged)")
                    }
                }
                HStack {
                    if width >= 480 { Text("Group by") }
                    StudioPicker("Group by", selection: $field,
                                 options: MetadataField.allCases.filter { $0 != .flag && $0 != .capture },
                                 title: { $0.rawValue }).frame(maxWidth: 145)
                    Spacer()
                    columns("Photos", "Picks", "Keeper rate").foregroundStyle(.secondary)
                }
                if let report, report.field == field, report.overall.total == photos.count {
                    table(report, width: width)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Keeper rate = picks / all photos in the group, including unflagged photos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12)).padding(compact ? 12 : 20)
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func columns(_ total: String, _ picked: String, _ rate: String) -> some View {
        HStack {
            Text(total).frame(width: 62, alignment: .trailing)
            Text(picked).frame(width: 55, alignment: .trailing)
            Text(rate).frame(width: 78, alignment: .trailing)
        }.font(.callout).monospacedDigit()
    }

    private func table(_ report: ShootingStats, width: CGFloat) -> some View {
        let keys = report.counts.keys.sorted()
        let peak = report.counts.values.map(\.total).max() ?? 1
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(keys, id: \.self) { key in
                    if let count = report.counts[key] {
                        Divider()
                        HStack {
                            Text(field.label(key)).lineLimit(1).truncationMode(.middle).help(field.label(key))
                                .frame(width: min(290, width * 0.3), alignment: .leading)
                            GeometryReader { geo in
                                Rectangle().fill(Color(white: 0.42))
                                    .frame(width: geo.size.width * CGFloat(count.total) / CGFloat(peak))
                                Rectangle().fill(Color.selectionInk)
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
