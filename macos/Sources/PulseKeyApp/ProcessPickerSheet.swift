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
                        .foregroundStyle(ScopePalette.muted)
                    TextField("搜索应用或进程", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .scopeField()

                Button { showHelpers.toggle() } label: {
                    Label("子进程", systemImage: "line.3.horizontal.decrease")
                }
                .buttonStyle(ScopeKeyStyle(active: showHelpers))
                .accessibilityAddTraits(showHelpers ? .isSelected : [])
            }

            let candidates = store.selectableProcessSamples(searchText: query, includeHelpers: showHelpers)
            if candidates.isEmpty {
                Text("无可选进程")
                    .font(ScopePalette.body)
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
                .frame(height: min(CGFloat(candidates.count) * 41, 252))
                .padding(3)
                .scopeWell(cornerRadius: 7)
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
                    Text(sample.name).font(ScopePalette.body).lineLimit(1)
                    if let bundle = sample.bundleIdentifier {
                        Text(bundle)
                            .font(ScopePalette.silk)
                            .foregroundStyle(ScopePalette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 2)

                if treeCPU >= 0.5 {
                    Text(String(format: "%.0f%%", treeCPU))
                        .font(ScopePalette.silk)
                        .foregroundStyle(ScopePalette.muted)
                }
                Image(systemName: "plus").foregroundStyle(ScopePalette.amber).accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(ScopePalette.panel, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("添加到受监控的进程")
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
