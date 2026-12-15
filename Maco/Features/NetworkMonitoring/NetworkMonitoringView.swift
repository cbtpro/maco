import SwiftUI

struct NetworkMonitoringView: View {
    @ObservedObject private var store: MonitorStore
    @State private var showingSettings = false
    @State private var showingProfiles = false
    @State private var showingNewProfile = false
    @State private var newProfileName = ""
    @State private var renameProfileId: MonitoringProfile.ID?
    @State private var renameText = ""
    @Environment(\.openWindow) private var openWindow

    init(store: MonitorStore? = nil) {
        self.store = store ?? MonitorStore.shared
    }

    var body: some View {
        DebugComponentBoundary("NetworkMonitoringView") {
            VStack(spacing: 0) {
                MacoPageHeader(title: "网络与连接", subtitle: "查看连通性、延迟与网络趋势，按配置组织监控目标。") {
                    HStack {
                        Button(L10n.tr("监控配置")) { showingProfiles = true }
                            .popover(isPresented: $showingProfiles) { sidebarContent.frame(width: 290, height: 510).macoTheme() }
                        Button(L10n.tr(showingSettings ? "返回监控" : "监控设置")) { showingSettings.toggle() }
                    }
                }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 8)
                if showingSettings { SettingsView(store: store) }
                else { DashboardView(store: store) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .init("ShowSettings"))) { _ in
                showingSettings = true
            }
        }
    }

    // MARK: - Sidebar

    private var profileList: some View {
        List(selection: profileSelection) {
            Section(L10n.tr("配置")) {
                ForEach(store.profiles) { profile in
                    ProfileRow(
                        profile: profile,
                        isActive: profile.id == store.activeProfileId
                    )
                    .tag(profile.id)
                    .contextMenu {
                        profileContextMenu(for: profile)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func profileContextMenu(for profile: MonitoringProfile) -> some View {
        Group {
            Button {
                renameProfileId = profile.id
                renameText = profile.name
            } label: {
                Label(L10n.tr("重命名"), systemImage: "pencil")
            }

            if store.profiles.count > 1 {
                Divider()
                Button(role: .destructive) {
                    store.deleteProfile(id: profile.id)
                } label: {
                    Label(L10n.tr("删除"), systemImage: "trash")
                }
            }
        }
    }

    private var profileSelection: Binding<UUID?> {
        Binding(
            get: { store.activeProfileId },
            set: { newId in
                guard let id = newId, id != store.activeProfileId else { return }
                store.switchToProfile(id)
                showingSettings = false
            }
        )
    }

    private var sidebarBottom: some View {
        VStack(spacing: 0) {
            Divider()

            Button {
                newProfileName = L10n.format("配置 %@", String(store.profiles.count + 1))
                showingNewProfile = true
            } label: {
                Label(L10n.tr("新建配置"), systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            Divider()

            Button {
                showingSettings.toggle()
            } label: {
                Label(L10n.tr("全局设置"), systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(showingSettings ? Color.accentColor.opacity(0.15) : .clear)
        }
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            profileList
            sidebarBottom
        }
        .navigationSplitViewColumnWidth(min: 160, ideal: 200)
        .navigationTitle(L10n.tr("网络监控"))
        .sheet(isPresented: $showingNewProfile) {
            newProfileSheet
        }
        .alert(L10n.tr("重命名配置"), isPresented: Binding(
            get: { renameProfileId != nil },
            set: { if !$0 { renameProfileId = nil } }
        )) {
            TextField(L10n.tr("名称"), text: $renameText)
            Button(L10n.tr("确定")) {
                if let id = renameProfileId, !renameText.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.renameProfile(id: id, name: renameText.trimmingCharacters(in: .whitespaces))
                }
                renameProfileId = nil
            }
            Button(L10n.tr("取消"), role: .cancel) {
                renameProfileId = nil
            }
        }
    }

    private var newProfileSheet: some View {
        ModalSheet(
            title: L10n.tr("新建配置"),
            width: 400,
            buttons: {
                HStack {
                    Button(L10n.tr("取消")) { showingNewProfile = false }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L10n.tr("创建")) {
                        let trimmed = newProfileName.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty {
                            store.addProfile(name: trimmed)
                            if let newId = store.profiles.last?.id {
                                store.switchToProfile(newId)
                            }
                        }
                        showingNewProfile = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            },
            content: {
                VStack(alignment: .leading, spacing: 16) {
                    TextField(L10n.tr("名称"), text: $newProfileName)
                        .textFieldStyle(.roundedBorder)
                }
            }
        )
    }
}

// MARK: - Profile Row

private struct ProfileRow: View {
    let profile: MonitoringProfile
    let isActive: Bool

    var body: some View {
        DebugComponentBoundary("ProfileRow") {
            HStack(spacing: 8) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(isActive ? Color.accentColor : .secondary)
                Text(profile.name)
                    .lineLimit(1)
                Spacer()
            }
        }
    }
}

#if DEBUG
@available(macOS 14.0, *)
#Preview("网络监控") {
    NetworkMonitoringView(store: PreviewFixtures.network())
        .frame(width: 900, height: 620)
}
#endif
