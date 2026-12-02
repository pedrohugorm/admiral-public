import SwiftUI
import UniformTypeIdentifiers
import AdmiralCore

/// The shared New Claude Code / New Bash form: name the session and choose the working
/// directory (type a path or browse). `model.newSessionMode` decides which kind is
/// created. A "New Bash" just opens a plain `zsh` login shell in the folder. A claude session
/// can instead run on a configured ACP agent (the agent picker): its folder is the agent's,
/// and the CC Switch model does not apply — the agent brings its own.
struct NewTerminalForm: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var agentName = ""
    @State private var folder = "~/"
    @State private var picking = false
    /// Off = this tab talks to Anthropic exactly as before. On = it launches on `provider`,
    /// and on that alone: no other tab, running or future, is touched.
    @State private var useCustomModel = false
    /// Starts at the Settings → Sessions choice; the chevron lets this one tab deviate.
    @State private var providerID: String?
    @State private var showingProviderPicker = false
    /// Starts at the Settings → Bridge & API "new tabs are scratch" choice.
    @State private var scratch = false
    /// Settings → Agents, read when the form opens; nil choice = Claude Code on this Mac.
    @State private var agents: [AcpAgentConfig] = []
    @State private var agentID: UUID?
    /// Import sessions…: nil = not asked; the list once the agent answered.
    @State private var imported: [(acpSessionID: String, title: String?)]?
    /// Settings → Profiles, read when the form opens; nil = the default profile (preselected).
    @State private var profiles: [ClaudeProfile] = []
    @State private var profileSlug: String?
    /// Picked by hand (or given to `init`). Until then the picker follows the folder: the profile
    /// marked in Settings as used when none is chosen, where its folders allow, else default.
    @State private var profileChosen = false
    @State private var importing = false
    @FocusState private var nameFocused: Bool

    /// Opens on the default profile (nil) unless told otherwise — the probe draws a chosen one.
    init(profile: String? = nil, folder: String = "~/") {
        _profileSlug = State(initialValue: profile)
        _profileChosen = State(initialValue: profile != nil)
        _folder = State(initialValue: folder)
    }

    private var isBash: Bool { model.newSessionMode == .bash }
    private var agent: AcpAgentConfig? { isBash ? nil : agents.first { $0.id == agentID } }

    /// A plain shell carries no `--settings` file, so there is nothing to inject a provider
    /// through — the control belongs to claude sessions only.
    private var canUseCustomModel: Bool { !isBash && agent == nil && !model.ccSwitchProviders.isEmpty }
    private var provider: CCSwitchProvider? { model.ccSwitchProvider(id: providerID) }

    private var expandedFolder: String { (folder as NSString).expandingTildeInPath }
    /// The folder is a path on this Mac: a claude/bash tab, or an ACP agent that runs here.
    private var folderIsOnMac: Bool { agent.map { $0.workspace == .thisMac } ?? true }
    /// The folder as an ACP tab gets it: `~` expanded only when the agent runs on this Mac.
    private var agentFolder: String {
        (folderIsOnMac ? expandedFolder : folder).trimmingCharacters(in: .whitespaces)
    }
    private var folderValid: Bool {
        // An agent's folder may be on its side (elsewhere), so only its shape is checked.
        if agent != nil { return agentFolder.hasPrefix("/") }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: expandedFolder, isDirectory: &isDir) && isDir.boolValue
    }
    /// A profile runs claude on this Mac, so a bash tab or an ACP agent's tab has none to pick.
    /// Shown even with only the default profile, so where to choose one is never hidden.
    private var offersProfiles: Bool { !isBash && agent == nil }
    private var chosenProfile: ClaudeProfile? {
        offersProfiles ? profiles.first { $0.slug == profileSlug } : nil
    }
    /// Why the chosen profile will not open in this folder; nil when it will.
    private var profileRefusal: String? {
        folderValid ? chosenProfile?.refusal(cwd: expandedFolder) : nil
    }
    private var canCreate: Bool {
        !agentName.trimmingCharacters(in: .whitespaces).isEmpty && folderValid && profileRefusal == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isBash ? "New Bash" : agent.map { "New \($0.name) Session" } ?? "New Claude Code")
                .font(.system(size: 15, weight: .semibold))
            if !isBash && !agents.isEmpty { agentPicker }

            labeled("Name", required: true) {
                TextField(isBash ? "e.g. shell" : "e.g. worker-1", text: $agentName)
                    .textFieldStyle(.plain).focused($nameFocused)
                    .onSubmit { if canCreate { create() } }
            }
            labeled(folderIsOnMac ? "Folder" : "Folder, as the agent sees it", required: true) {
                HStack(spacing: 8) {
                    TextField(agent == nil ? "~/" : "/path/to/project", text: $folder).textFieldStyle(.plain)
                    if folderIsOnMac { Button("Choose…") { picking = true } }
                }
            }
            if !folder.isEmpty && !folderValid {
                Text(agent == nil ? "Not a folder: \(expandedFolder)" : "Must be an absolute path")
                    .font(.system(size: 11)).foregroundStyle(.red)
            }
            if offersProfiles { profilePicker }
            if profileRefusal != nil, let profile = chosenProfile {
                let folders = profile.allowedFolders.map { ($0 as NSString).abbreviatingWithTildeInPath }
                let names = profile.allowedFolders.map { ($0 as NSString).lastPathComponent }
                Label(folders.isEmpty
                        ? "\(profile.slug) has no folders yet — add one in Settings → Profiles."
                        : "\(profile.slug) opens only in \(names.joined(separator: ", ")). Choose one of those folders or another profile.",
                      systemImage: "lock.fill")
                    .font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(folders.joined(separator: "\n"))
                    .accessibilityIdentifier("new-session-profile-refusal")
            }
            if canUseCustomModel { customModelRow }
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: $scratch) {
                    Text("Scratch tab").font(.system(size: 12))
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("new-session-scratch")
                Text("Small row at the bottom of the sidebar, not restored on relaunch, closed after "
                     + "\(model.scratchTabIdleMinutes) min idle once its goals are done. Promote it to keep it.")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let agent, model.acpListsSessions(agent) != false { importSection(agent) }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.contentBackground)
        .onAppear {
            nameFocused = true
            // CC Switch is edited next door while Admiral runs, so the list is read when the
            // form opens, not once at launch. The Settings choice is the starting point.
            model.refreshCCSwitchProviders()
            providerID = model.launchOptionsStore.load().providerID
            scratch = model.scratchByDefault
            agents = model.acpAgents
            profiles = model.claudeProfiles
            if let slug = profileSlug, !profiles.contains(where: { $0.slug == slug }) { profileSlug = nil }
            followFallback()
            if !isBash, let start = model.acpAgentStore.defaultAgent() {
                agentID = start.id
                folder = start.cwd
            }
        }
        .onChange(of: agentID) {
            imported = nil
            folder = agent?.cwd ?? "~/"
        }
        .onChange(of: folder) { followFallback() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first { folder = url.path }
        }
    }

    /// The provider's name rides on the checkbox itself, so you know what you are about to
    /// launch without opening Settings. The chevron deviates for this tab only.
    @ViewBuilder
    private var customModelRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Toggle(isOn: $useCustomModel) {
                    Text("Use custom model")
                        .font(.system(size: 12))
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("new-session-custom-model")

                if let provider {
                    Text("— \(provider.name)")
                        .font(.system(size: 12))
                        .foregroundStyle(useCustomModel ? Theme.primaryText : Theme.secondaryText)
                        .lineLimit(1)
                }
                Button {
                    showingProviderPicker.toggle()
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .help("Use a different CC Switch config for this tab")
                .accessibilityIdentifier("new-session-provider-chevron")
                .popover(isPresented: $showingProviderPicker, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.ccSwitchProviders) { candidate in
                            Button {
                                providerID = candidate.id
                                useCustomModel = true
                                showingProviderPicker = false
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: candidate.id == providerID ? "checkmark" : "")
                                        .font(.system(size: 9, weight: .bold)).frame(width: 10)
                                    Text(candidate.name).font(.system(size: 12))
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10).frame(minWidth: 220)
                }
                Spacer(minLength: 0)
            }
            if useCustomModel, let url = provider?.baseURL {
                Text("→ \(url)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    /// Until a profile is picked by hand, the one Settings marks as used when none is chosen —
    /// where its folders allow this folder — else the default login (`ClaudeProfiles.resolve`,
    /// the same rule an MCP commission with no profile follows).
    private func followFallback() {
        guard !profileChosen else { return }
        profileSlug = ClaudeProfiles.resolve(nil, cwd: expandedFolder, among: profiles)
    }

    /// The Claude account this tab bills: the default one, or one of Settings → Profiles.
    private var profilePicker: some View {
        let account = ClaudeProfiles.account(slug: profileSlug, defaultHome: model.sessions.claudeHome)
        let followsFallback = !profileChosen && profileSlug != nil
        return VStack(alignment: .leading, spacing: 5) {
            labeled("Profile", required: false) {
                HStack(spacing: 8) {
                    ProfileAvatar(slug: profileSlug, size: 18)
                    Picker("", selection: Binding(get: { profileSlug },
                                                  set: { profileSlug = $0; profileChosen = true })) {
                        Text("default").tag(String?.none)
                        ForEach(profiles) { Text($0.slug).tag(String?.some($0.slug)) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("new-session-profile")
                    Button("Manage\u{2026}") {
                        dismiss()
                        model.openSettings(.profiles)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("new-session-manage-profiles")
                    Spacer(minLength: 0)
                }
            }
            Group {
                if let account {
                    Text((followsFallback ? "Used for this folder by default · " : "")
                         + "Bills \(account.email)\(account.organization.map { " · \($0)" } ?? "")")
                        .foregroundStyle(Theme.secondaryText)
                } else if profileSlug != nil {
                    Text("Not signed in yet — claude asks you to log in when the tab opens.")
                        .foregroundStyle(.orange)
                } else if profiles.isEmpty {
                    Text("Add profiles for other Claude accounts in Settings → Profiles.")
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .font(.system(size: 10.5))
            .lineLimit(1).truncationMode(.middle)
            .accessibilityIdentifier("new-session-profile-account")
        }
    }

    /// "Claude Code (this Mac)" — today's PTY tab — or one of Settings → Agents.
    private var agentPicker: some View {
        labeled("Agent", required: false) {
            Picker("", selection: $agentID) {
                Text("Claude Code (this Mac)").tag(UUID?.none)
                ForEach(agents) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityIdentifier("new-session-agent")
        }
    }

    /// Import sessions…: the agent's sessions in its folder that no tab holds yet; Open
    /// restores one in a new tab (or selects the tab that holds it, if one opened since).
    @ViewBuilder
    private func importSection(_ agent: AcpAgentConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Import Sessions\u{2026}") { loadImports(agent) }
                    .disabled(importing)
                    .accessibilityIdentifier("new-session-import")
                if importing { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let imported {
                if imported.isEmpty {
                    Text("No sessions to import in \(agent.cwd).")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(imported, id: \.acpSessionID) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.title ?? entry.acpSessionID)
                                        .font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: 6)
                                    Button("Open") {
                                        model.openImportedACP(agent: agent, acpSessionID: entry.acpSessionID,
                                                              title: entry.title)
                                        dismiss()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                }
            }
        }
    }

    private func loadImports(_ agent: AcpAgentConfig) {
        importing = true
        Task {
            imported = await model.sessions.importACPSessions(agent: agent)
            importing = false
        }
    }

    private func create() {
        if let agent {
            model.newACPSession(agent: agent, name: agentName, cwd: agentFolder, scratch: scratch)
            dismiss()
            return
        }
        model.newSession(
            name: agentName, cwd: expandedFolder,
            provider: useCustomModel ? provider : nil,
            scratch: scratch,
            claudeProfile: chosenProfile?.slug
        )
        dismiss()
    }

    @ViewBuilder
    private func labeled<Content: View>(
        _ title: String, required: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondaryText)
                if required { Text("*").font(.system(size: 11)).foregroundStyle(.red) }
            }
            content()
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.chipBackground))
        }
    }
}
