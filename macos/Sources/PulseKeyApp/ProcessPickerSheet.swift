import AppKit
import PulseKeyCore
import SwiftUI

struct ProcessPickerPopover: View {
    @Environment(\.dismiss) private var dismiss
    let store: PulseKeyStore
    @State private var query: String = ""

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索运行中应用或进程", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

            let candidates = store.selectableProcessSamples(searchText: query)
            if candidates.isEmpty {
                ContentUnavailableView(
                    "无可选进程",
                    systemImage: "app.dashed"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(candidates) { sample in
                    Button {
                        store.enrollProcess(sample)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            processIcon(for: sample)
                                .frame(width: 20, height: 20)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(sample.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                if let bundle = sample.bundleIdentifier {
                                    Text(bundle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            if sample.cpuPercent >= 0.5 {
                                Text(String(format: "%.0f%%", sample.cpuPercent))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "plus.circle")
                                .foregroundStyle(Color.accentColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 300, height: 320)
    }

    @ViewBuilder
    private func processIcon(for sample: ProcessSample) -> some View {
        if let app = NSRunningApplication(processIdentifier: sample.pid), let icon = app.icon {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: sample.isGUIApp ? "app.fill" : "terminal.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }
}
