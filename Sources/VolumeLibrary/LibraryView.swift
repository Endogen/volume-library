import SwiftUI
import VolumeCore

struct LibraryView: View {
    @Bindable var model: AppModel
    let controller: AppController
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your volumes").font(.system(size: 25, weight: .bold))
                    Text(model.statusSummary)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.demo { DemoLabel() }
                Button("New Volume…", systemImage: "doc.badge.plus", action: controller.newVolume)
                    .disabled(!model.canCreate)
                Button("Add Volume…", systemImage: "plus", action: controller.addVolume)
            }.padding(24)
            if let message = model.setupMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Setup…", action: controller.showSettings)
                }.padding(14).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 24).padding(.bottom, 12)
            }
            ScrollView {
                if model.volumes.isEmpty {
                    ContentUnavailableView {
                        Label("A place for your private files", systemImage: "externaldrive")
                    } description: {
                        Text("Create a volume, or drop an existing VeraCrypt container here.")
                    } actions: {
                        HStack {
                            Button("New Volume…", action: controller.newVolume).disabled(!model.canCreate)
                            Button("Add Volume…", action: controller.addVolume)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 26)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(model.volumes) { volume in
                            VolumeRow(model: model, controller: controller, volume: volume)
                            Divider()
                        }
                    }.padding(.horizontal, 24)
                }
                if !model.externalMounts.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Mounted outside this library").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.bottom, 4)
                        ForEach(model.externalMounts, id: \.container) { mount in
                            ExternalMountRow(model: model, controller: controller, mount: mount)
                            Divider()
                        }
                    }.padding(24)
                }
            }
            if let notice = model.notice {
                NoticeBar(text: notice) { model.notice = nil }.padding(.horizontal, 24).padding(.vertical, 12)
            }
            Divider()
            HStack {
                Image(systemName: model.state.isFresh ? "checkmark.circle" : "questionmark.circle")
                    .foregroundStyle(model.state.isFresh ? Color.green : Color.secondary)
                Text(model.demo ? "Demo · Simulated volumes" : (model.backendInfo.map { "VeraCrypt \($0.version) · \($0.flavor)" } ?? (model.setupMessage == nil ? "Checking VeraCrypt…" : "Setup required")))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button { Task { await model.refresh(); controller.updateStatusIcon() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh status").accessibilityLabel("Refresh status").disabled(model.busyPath != nil)
                Button("Move to Menu Bar", systemImage: "menubar.rectangle", action: controller.moveToMenuBar)
                    .help("Hide the windows and Dock icon").disabled(model.busyPath != nil)
                Button { controller.showSettings() } label: { Image(systemName: "gearshape") }
                    .help("Settings").accessibilityLabel("Settings")
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { !$0.hasDirectoryPath }
            files.forEach { model.add($0) }
            if files.isEmpty { model.notice = "Drop a container file. Folders can’t be added." }
            return !files.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4).allowsHitTesting(false)
            }
        }
    }
}

struct NoticeBar: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark").contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Dismiss").accessibilityLabel("Dismiss message")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}
