import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ProcessRow: Identifiable {
    let pid: Int32?
    let name: String
    let primary: String
    var identity: String? = nil
    var detailItems: [ProcessRowDetail] = []

    var id: String {
        identity ?? pid.map { "pid:\($0):\(name)" } ?? "name:\(name)"
    }
}

struct ProcessRowDetail: Identifiable {
    let systemImage: String
    let text: String

    var id: String {
        "\(systemImage):\(text)"
    }
}

struct ProcessListCard: View {
    let title: String
    let systemImage: String
    let rows: [ProcessRow]
    var emptyText = "暂无采样数据"
    var sampleStatus: String?
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)

            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(sampleStatus ?? emptyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .center)
            } else {
                if let sampleStatus {
                    Text(sampleStatus).font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 8) {
                    ForEach(rows) { row in
                        HStack(spacing: 10) {
                            ProcessIcon(pid: row.pid, name: row.name)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)

                                if !row.detailItems.isEmpty {
                                    HStack(spacing: 8) {
                                        ForEach(row.detailItems) { item in
                                            Label(item.text, systemImage: item.systemImage)
                                                .labelStyle(.iconOnlyText)
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                }
                            }

                            Spacer(minLength: 8)

                            Text(row.primary)
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, row.detailItems.isEmpty ? 6 : 7)
                        .frame(minHeight: row.detailItems.isEmpty ? 36 : 48)
                        .lightBackground(cornerRadius: 14)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(12)
        .hoverableLightBackground()
    }
}

private struct ProcessIcon: View {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    let pid: Int32?
    let name: String

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .frame(width: 22, height: 22)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var icon: NSImage {
        let cacheKey = pid.map { "pid:\($0):\(name)" } ?? "name:\(name)"
        if let cached = Self.cache.object(forKey: cacheKey as NSString) {
            return cached
        }

        let resolvedIcon = resolveIcon()
        Self.cache.setObject(resolvedIcon, forKey: cacheKey as NSString)
        return resolvedIcon
    }

    private func resolveIcon() -> NSImage {
        if let pid, let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon {
            return icon
        }

        if let app = NSWorkspace.shared.runningApplications.first(where: { app in
            let candidates = [
                app.localizedName,
                app.bundleURL?.deletingPathExtension().lastPathComponent,
                app.executableURL?.deletingPathExtension().lastPathComponent,
                app.executableURL?.lastPathComponent
            ].compactMap { $0?.lowercased() }
            let normalizedName = name.lowercased()
            return candidates.contains(normalizedName)
        }), let icon = app.icon {
            return icon
        }

        return NSWorkspace.shared.icon(for: .application)
    }
}

private struct IconOnlyTextLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

private extension LabelStyle where Self == IconOnlyTextLabelStyle {
    static var iconOnlyText: IconOnlyTextLabelStyle {
        IconOnlyTextLabelStyle()
    }
}
