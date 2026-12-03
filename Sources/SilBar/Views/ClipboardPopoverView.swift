import SwiftUI

struct ClipboardPopoverView: View {
    @ObservedObject var store: ClipboardHistoryStore
    @State private var showsCopyConfirmation = false
    @State private var confirmationTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 10)

                history
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) {
                if showsCopyConfirmation {
                    Label("已复制", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showsCopyConfirmation)
            .onDisappear {
                confirmationTask?.cancel()
                showsCopyConfirmation = false
            }
        }
    }

    private var header: some View {
        HStack {
            Label("剪贴板历史", systemImage: "clipboard")
                .font(.headline)
            Spacer()
            Button("清空") { store.clear() }
                .buttonStyle(PanelActionButtonStyle())
                .disabled(store.entries.isEmpty)
        }
    }

    @ViewBuilder
    private var history: some View {
        if store.entries.isEmpty {
            Text("复制文本后会显示在这里")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
                .lightBackground(cornerRadius: 18)
                .padding(.horizontal, 14)
                .padding(.top, 4)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(store.entries) { entry in
                            Button {
                                if store.copy(entry) {
                                    showCopyConfirmation()
                                }
                            } label: {
                                ClipboardHistoryRow(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .id(entry.id)
                        }
                    }
                }
                .contentMargins(.top, 8, for: .scrollContent)
                .contentMargins(.bottom, 12, for: .scrollContent)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .scrollClipDisabled(false)
                .clipped()
                .padding(.horizontal, 14)
                .onChange(of: store.presentationID) { _, _ in
                    if let firstID = store.entries.first?.id {
                        proxy.scrollTo(firstID, anchor: .top)
                    }
                }
            }
        }
    }

    private func showCopyConfirmation() {
        confirmationTask?.cancel()
        showsCopyConfirmation = true
        confirmationTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else {
                return
            }
            showsCopyConfirmation = false
        }
    }
}

private struct ClipboardHistoryRow: View {
    let entry: ClipboardEntry
    @State private var isHovered = false

    var body: some View {
        Text(entry.preview)
            .font(.system(size: 15))
            .multilineTextAlignment(.leading)
            .lineLimit(8)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.primary.opacity(isHovered ? 0.12 : 0))
            }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
