import AppKit
import PulseKeyCore
import SwiftUI

struct ProcessPickerPopover: View {
    @Environment(\.dismiss) private var dismiss
    let store: PulseKeyStore
    @State private var query = ""
    @State private var showHelpers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    TextField("SEARCH APPS", text: $query)
                        .textFieldStyle(.plain)
                        .help("搜索应用或进程")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .help("清除搜索")
                    }
                }
                .scopeField()

                Button { showHelpers.toggle() } label: {
                    Text("HELPERS")
                }
                .buttonStyle(ScopePushButtonStyle(active: showHelpers))
                .help("显示子进程")
                .accessibilityAddTraits(showHelpers ? .isSelected : [])
            }

            let candidates = store.selectableProcessSamples(searchText: query, includeHelpers: showHelpers)
            if candidates.isEmpty {
                Text("NO APPS FOUND")
                    .scopeLegend()
                    .help("无可选进程")
                    .foregroundStyle(ScopePalette.muted)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(candidates) { sample in
                            candidateRow(sample)
                        }
                    }
                }
                .frame(height: min(CGFloat(candidates.count) * 52, 252))
                .padding(3)
                .scopeSection()
            }
        }
        .modifier(ScopeChassis())
        .frame(width: 344)
    }

    private func candidateRow(_ sample: ProcessSample) -> some View {
        let treeCPU = store.treeCPUPercent(for: sample)
        return Button {
            store.enrollProcess(sample)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                processIcon(for: sample)
                    .frame(width: 19, height: 19)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: sample.name).scopeListTitle()
                    if let bundle = sample.bundleIdentifier {
                        Text(verbatim: bundle)
                            .font(ScopePalette.readoutFont)
                            .foregroundStyle(ScopePalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if treeCPU >= 0.5 {
                    Text(String(format: "%.0f%%", treeCPU))
                        .font(ScopePalette.readoutFont)
                        .foregroundStyle(ScopePalette.muted)
                        .fixedSize()
                }
                Image(systemName: "plus").foregroundStyle(ScopePalette.ink).accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minHeight: 40)
            .background(ScopePalette.panel, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("添加到受监控的进程")
    }

    @ViewBuilder
    private func processIcon(for sample: ProcessSample) -> some View {
        if let app = NSRunningApplication(processIdentifier: sample.pid), let icon = app.icon {
            Image(nsImage: icon).resizable().scaledToFit()
        } else {
            Image(systemName: sample.isGUIApp ? "app" : "terminal")
                .foregroundStyle(ScopePalette.muted)
        }
    }
}
