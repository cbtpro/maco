import SwiftUI

/// Shared presentation for overview metadata and background monitoring samples.
struct StorageVolumeCard: View {
    let volume: StorageVolume
    var diskActivity: DiskIOActivity? = nil
    var diskTrend: DiskIOTrend? = nil
    var minimumContentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: volume.isInternal == true ? "internaldrive" : "externaldrive")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(volume.name).font(.headline).textSelection(.enabled)
                    HStack(spacing: 8) {
                        Text(L10n.tr(volume.isInternal == true ? "内置存储卷" : volume.isInternal == false ? "外置存储卷" : "本地存储卷"))
                        if let format = volume.format { Text(format) }
                        if volume.isReadOnly == true { Text(L10n.tr("只读")) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if diskActivity == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(storageString(volume.space.available))
                        .font(.system(size: 39, weight: .regular, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
                    Text(L10n.tr("可用空间")).font(.caption).foregroundStyle(MacoPalette.secondary)
                }
            }
            if let fraction = volume.usedFraction {
                ProgressView(value: fraction)
                    .accessibilityLabel(L10n.tr("磁盘已用空间"))
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { metrics }
                VStack(alignment: .leading, spacing: 8) { metrics }
            }

            if let diskActivity {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) { speedMetrics(diskActivity) }
                    VStack(alignment: .leading, spacing: 8) { speedMetrics(diskActivity) }
                }
                if let diskTrend { DiskIOChart(trend: diskTrend) }
                Text(L10n.tr("整盘读写速度，包含该磁盘上的所有卷。"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text(volume.url.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
                .help(volume.url.path)
        }
        .frame(minHeight: minimumContentHeight, maxHeight: .infinity, alignment: .top)
        .macoCard()
    }

    @ViewBuilder
    private var metrics: some View {
        metric("总容量", volume.space.capacity)
        metric("已用空间", volume.used)
        if diskActivity != nil { metric("可用空间", volume.space.available) }
    }

    private func metric(_ title: String, _ bytes: Int64?) -> some View {
        HStack(spacing: 6) {
            Text(L10n.tr(title)).foregroundStyle(.secondary)
            Text(storageString(bytes)).monospacedDigit()
        }
        .font(.callout)
        .fixedSize()
    }

    @ViewBuilder
    private func speedMetrics(_ activity: DiskIOActivity) -> some View {
        speedMetric("读取速度", activity, read: true)
        speedMetric("写入速度", activity, read: false)
    }

    private func speedMetric(_ title: String, _ activity: DiskIOActivity, read: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(L10n.tr(title), systemImage: read ? "arrow.down" : "arrow.up")
                .font(.caption).foregroundStyle(read ? MacoPalette.accent : MacoPalette.danger)
            Text(speedString(activity, read: read)).font(.system(size: 24, weight: .regular, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func speedString(_ activity: DiskIOActivity, read: Bool) -> String {
        switch activity {
        case .waiting: return L10n.tr("采样中…")
        case .unavailable: return L10n.tr("不可用")
        case .active(let rate):
            let value = read ? rate.readBytesPerSecond : rate.writeBytesPerSecond
            guard value.isFinite, value >= 0, value < Double(Int64.max) else { return L10n.tr("不可用") }
            if value == 0 { return "0 B/s" }
            return ByteCountFormatter.string(fromByteCount: Int64(value.rounded(.down)), countStyle: .file) + "/s"
        }
    }

    private func storageString(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return L10n.tr("不可用") }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
