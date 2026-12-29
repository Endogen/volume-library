import SwiftUI
import VolumeCore

struct MenuPanel: View {
    @Bindable var model: AppModel
    let controller: AppController
    @State private var listHeight: CGFloat = 0
    /// Longer lists scroll, so the commands stay on screen.
    private let maximumListHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Volumes").font(.system(size: 26, weight: .bold))
                    Text(model.statusSummary)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.demo { DemoLabel() }
            }.padding(.bottom, 18)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let message = model.setupMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Setup needs attention", systemImage: "info.circle")
                                .font(.system(size: 13, weight: .semibold))
                            Text(message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("Check Setup…", action: controller.showSettings)
                        }
                    }
                    if !model.mountedVolumes.isEmpty || !model.externalMounts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Mounted")
                            ForEach(model.mountedVolumes) { volume in
                                VolumeRow(model: model, controller: controller, volume: volume, compact: true)
                            }
                            ForEach(model.externalMounts, id: \.container) { mount in
                                ExternalMountRow(model: model, controller: controller, mount: mount, compact: true)
                            }
                        }
                    }
                    if !model.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionTitle("Favorites")
                            ForEach(model.favorites) { volume in
                                VolumeRow(model: model, controller: controller, volume: volume, compact: true)
                            }
                        }
                    }
                    if model.mountedVolumes.isEmpty && model.externalMounts.isEmpty && model.favorites.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.volumes.isEmpty ? "No saved volumes" : "No favorites").font(.system(size: 14, weight: .medium))
                            Text(model.volumes.isEmpty ? "Create a volume or add an existing container."
                                 : "Open the library to unlock a volume or add it to your favorites.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .frame(height: min(listHeight, maximumListHeight))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)

            // Outside the list, where a long one can't push it out of sight.
            if let notice = model.notice {
                NoticeBar(text: notice) { model.notice = nil }.padding(.top, 14)
            }

            Divider().padding(.vertical, 14)
            VStack(alignment: .leading, spacing: 2) {
                action("New Volume…", symbol: "doc.badge.plus", run: controller.newVolume)
                    .disabled(!model.canCreate)
                action("Add Volume…", symbol: "plus", run: controller.addVolume)
                action("Open Volume Library", symbol: "rectangle.on.rectangle", run: controller.showLibrary)
                action("Eject All…", symbol: "eject", run: controller.confirmEjectAll)
                    .disabled(model.managedMounts.isEmpty || !model.canOperate)
                action("Settings…", symbol: "gearshape", run: controller.showSettings)
                action("Quit…", symbol: "power", run: controller.requestQuit)
            }
        }
        .padding(22)
        .frame(width: 352)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
    private func action(_ title: String, symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 29).contentShape(Rectangle())
        }
        .buttonStyle(MenuCommandStyle())
        .font(.system(size: 14))
        .padding(.horizontal, -7)
    }
}

private struct MenuCommandStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && hovered
        return configuration.label
            .padding(.horizontal, 7)
            .background(.primary.opacity(enabled && configuration.isPressed ? 0.16 : highlighted ? 0.09 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: highlighted)
    }
}

struct DemoLabel: View {
    var body: some View {
        Text("DEMO").font(.system(size: 9, weight: .bold, design: .rounded))
            .tracking(0.6).padding(.horizontal, 7).padding(.vertical, 4)
            .foregroundStyle(.secondary).background(.quaternary, in: Capsule())
            .accessibilityLabel("Demo mode. No real volumes are changed.")
    }
}

struct ExternalMountRow: View {
    @Bindable var model: AppModel
    let controller: AppController
    let mount: Mount
    var compact = false

    var body: some View {
        let name = URL(fileURLWithPath: mount.container).deletingPathExtension().lastPathComponent
        HStack(spacing: 10) {
            VolumeSymbol(mounted: true, fresh: model.state.isFresh, compact: compact)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: compact ? 15 : 14, weight: compact ? .regular : .medium)).lineLimit(1)
                if mount.mountPoint == nil || !compact {
                    RowDetail(status: model.busyPath == mount.container ? model.activity?.label ?? "" : mount.mountPoint == nil ? "Partially attached" : "Mounted",
                              location: compact ? nil : mount.container)
                }
            }.help(mount.container)
            Spacer(minLength: 4)
            MountedActions(model: model, controller: controller, mount: mount, name: name)
        }.padding(.vertical, compact ? 9 : 12)
    }
}

private struct VolumeSymbol: View {
    let mounted: Bool
    let fresh: Bool
    let compact: Bool

    var body: some View {
        Image(systemName: mounted ? "externaldrive.fill" : "externaldrive")
            .font(.system(size: compact ? 19 : 25))
            .foregroundStyle(mounted && fresh ? Color.green : Color.secondary)
            .frame(width: compact ? 24 : 34)
            .accessibilityHidden(true)
    }
}

/// Status always stays readable. The container's folder gives way first.
private struct RowDetail: View {
    let status: String
    let location: String?

    var body: some View {
        HStack(spacing: 4) {
            Text(status).lineLimit(1).layoutPriority(1)
            if let location {
                Text("·").accessibilityHidden(true)
                Text(((location as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
            }
        }.font(.system(size: 12)).foregroundStyle(.secondary)
    }
}

private struct MountedActions: View {
    @Bindable var model: AppModel
    let controller: AppController
    let mount: Mount
    let name: String

    var body: some View {
        if model.busyPath == mount.container {
            ProgressView().controlSize(.small).frame(width: 28).accessibilityLabel("Working on \(name)")
        } else {
            Button { model.openInFinder(mount) } label: { Image(systemName: "folder") }
                .help("Open \(name) in Finder").accessibilityLabel("Open \(name) in Finder")
                .disabled(!model.state.isFresh || mount.mountPoint == nil)
            if model.state.managedPaths.contains(mount.container) {
                Button { Task { _ = await model.eject(mount); controller.updateStatusIcon() } }
                    label: { Image(systemName: "eject") }
                    .help("Eject \(name)").accessibilityLabel("Eject \(name)")
                    .disabled(!model.canOperate)
            } else {
                Button("Manage…") { controller.adopt(mount) }.disabled(!model.canOperate)
                    .help("Mounted outside this app. Manage it to eject it here.")
                    .accessibilityLabel("Manage \(name)")
            }
        }
    }
}

struct VolumeRow: View {
    @Bindable var model: AppModel
    let controller: AppController
    let volume: SavedVolume
    var compact = false

    private var mount: Mount? { model.mount(for: volume) }
    private var status: String { model.subtitle(for: volume) }
    /// The popover stays quiet unless a row needs explaining.
    private var showsDetail: Bool { !compact || !["Mounted", "Mounted read-only", "Locked", "Unavailable"].contains(status) }

    var body: some View {
        HStack(spacing: 10) {
            VolumeSymbol(mounted: mount != nil, fresh: model.state.isFresh, compact: compact)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(volume.name).font(.system(size: compact ? 15 : 14, weight: compact ? .regular : .medium)).lineLimit(1)
                    if !compact && volume.favorite {
                        Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                            .help("Shown in the menu bar").accessibilityLabel("Favorite")
                    }
                }
                if showsDetail { RowDetail(status: status, location: compact ? nil : volume.path) }
            }
            Spacer(minLength: 4)
            rowAction
            if !compact {
                Menu { commands } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .help("More actions for \(volume.name)").accessibilityLabel("More actions for \(volume.name)")
            }
        }
        .padding(.vertical, compact ? 9 : 12)
        .contentShape(Rectangle())
        .help(volume.path)
        .contextMenu { commands }
    }

    @ViewBuilder private var commands: some View {
        Button(volume.favorite ? "Remove from Favorites" : "Add to Favorites") {
            model.update(volume.id) { $0.favorite.toggle() }
        }
        Button("Rename…") { controller.rename(volume) }
        Button("Show Container in Finder") { controller.revealContainer(volume) }
            .disabled(model.demo || !model.isAvailable(volume))
        Button("Locate…") { controller.chooseVolume(replacing: volume.id) }
            .disabled(mount != nil || model.busyPath != nil)
        Divider()
        Button("Remove from Library…") { controller.remove(volume) }
            .disabled(mount != nil || model.busyPath != nil)
    }

    @ViewBuilder private var rowAction: some View {
        if let mount {
            MountedActions(model: model, controller: controller, mount: mount, name: volume.name)
        } else if model.busyPath == volume.path {
            ProgressView().controlSize(.small).frame(width: 28).accessibilityLabel("Working on \(volume.name)")
        } else if !model.isAvailable(volume) {
            if compact { Text("Unavailable").font(.system(size: 12)).foregroundStyle(.secondary) }
            else {
                Button("Locate…") { controller.chooseVolume(replacing: volume.id) }
                    .disabled(model.busyPath != nil).accessibilityLabel("Locate \(volume.name)")
            }
        } else {
            Button("Unlock") { controller.showUnlock(volume) }
                .buttonStyle(.borderedProminent).disabled(!model.canOperate)
                .accessibilityLabel("Unlock \(volume.name)")
        }
    }
}
