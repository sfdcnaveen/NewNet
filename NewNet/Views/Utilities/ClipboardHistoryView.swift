import AppKit
import ImageIO
import SwiftUI

struct ClipboardHistoryView: View {
    @ObservedObject var clipboardService: ClipboardHistoryService
    @State private var copiedItemID: UUID? = nil
    @State private var copyFeedbackTask: Task<Void, Never>?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Section Header
            HStack {
                Text("Clipboard History")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(clipboardService.items.count) item\(clipboardService.items.count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            // Header with search & clear
            searchAndFilterBar

            // History list
            if clipboardService.filteredItems.isEmpty {
                emptyStateView
            } else {
                itemsListView
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Search & Filters

    private var searchAndFilterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    TextField("Search clipboard…", text: $clipboardService.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))

                    if !clipboardService.searchQuery.isEmpty {
                        Button {
                            clipboardService.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .help("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .liquidGlassControl()

                if !clipboardService.items.isEmpty {
                    Button {
                        withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                            clipboardService.clearHistory()
                        }
                    } label: {
                        Text("Clear")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(LiquidGlassButtonStyle())
                    .help("Clear unpinned history")
                }
            }

            // Filter pills
            HStack(spacing: 6) {
                ForEach(ClipboardItemKind.allCases, id: \.self) { kind in
                    let isSelected = clipboardService.selectedFilter == kind
                    Button {
                        withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                            clipboardService.selectedFilter = kind
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: kind.iconName)
                                .font(.system(size: 10))
                            Text(kind.title)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .liquidGlassPill(
                            tint: isSelected ? DesignTokens.Colors.adaptiveAccent(for: colorScheme) : nil,
                            isActive: isSelected
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(kind.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Spacer()
            }
        }
    }

    // MARK: - Items List

    private var itemsListView: some View {
        LazyVStack(spacing: 6) {
            ForEach(clipboardService.filteredItems) { item in
                clipboardRow(item: item)
            }
        }
    }

    private func clipboardRow(item: ClipboardItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Icon or thumbnail
            if item.kind == .image, let data = item.imageThumbnailData {
                ClipboardThumbnailView(itemID: item.id, data: data)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(itemKindColor(item.kind).opacity(0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: item.kind.iconName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(itemKindColor(item.kind))
                }
            }

            // Content text & meta
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Text(TimeFormatting.relativeTimeString(from: item.createdAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    if item.charCount > 0 && item.kind != .image {
                        Text("•")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                        Text("\(item.charCount) chars")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    if item.isPinned {
                        Text("•")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer(minLength: 4)

            // Action buttons
            HStack(spacing: 4) {
                // Pin button
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                        clipboardService.togglePin(item)
                    }
                } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: item.isPinned ? .semibold : .medium))
                        .foregroundStyle(item.isPinned ? .orange : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(isCircular: true))
                .accessibilityLabel(item.isPinned ? "Unpin item" : "Pin item to top")
                .help(item.isPinned ? "Unpin item" : "Pin item to top")

                // Copy button
                Button {
                    clipboardService.copyToPasteboard(item)
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                        copiedItemID = item.id
                    }
                    copyFeedbackTask?.cancel()
                    copyFeedbackTask = Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        guard !Task.isCancelled else { return }
                        if copiedItemID == item.id {
                            withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                                copiedItemID = nil
                            }
                        }
                    }
                } label: {
                    Image(systemName: copiedItemID == item.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: copiedItemID == item.id ? .bold : .medium))
                        .foregroundStyle(copiedItemID == item.id ? .green : .primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(isCircular: true))
                .accessibilityLabel(copiedItemID == item.id ? "Copied" : "Copy to clipboard")
                .help("Copy to clipboard")

                // Delete button
                Button(role: .destructive) {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.transition) {
                        clipboardService.deleteItem(item)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassButtonStyle(isCircular: true))
                .accessibilityLabel("Delete from history")
                .help("Delete from history")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liquidGlassCard()
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text(clipboardService.searchQuery.isEmpty ? "No clipboard items yet" : "No matches found")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            if clipboardService.searchQuery.isEmpty {
                Text("Copied text, links, files, and images will appear here automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .liquidGlassCard()
    }

    // MARK: - Helpers

    private func itemKindColor(_ kind: ClipboardItemKind) -> Color {
        switch kind {
        case .all: return .primary
        case .text: return DesignTokens.Colors.adaptiveAccent(for: colorScheme)
        case .link: return .purple
        case .image: return .green
        case .files: return .orange
        }
    }
}

private struct ClipboardThumbnailView: View {
    private static let cache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 100
        return cache
    }()

    let itemID: UUID
    let data: Data
    @State private var decodedImage: NSImage?

    var body: some View {
        let displayed = decodedImage ?? Self.cache.object(forKey: itemID as NSUUID)
        Group {
            if let nsImg = displayed {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.green.opacity(0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: "photo")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.green)
                }
            }
        }
        .task(id: itemID) {
            if let existing = Self.cache.object(forKey: itemID as NSUUID) {
                decodedImage = existing
                return
            }
            let imageData = data
            let cgImage = await Task.detached(priority: .utility) {
                Self.decodeThumbnailCGImage(from: imageData)
            }.value
            guard !Task.isCancelled else { return }
            let image: NSImage?
            if let cgImage {
                image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } else {
                image = NSImage(data: imageData)
            }
            if let image {
                Self.cache.setObject(image, forKey: itemID as NSUUID)
            }
            decodedImage = image
        }
    }

    nonisolated private static func decodeThumbnailCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 76
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
