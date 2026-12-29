import AppKit
import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// Saved ways of doing things that the assistant can follow.
struct SkillsPageView: View {
    let store: MacStore
    let context: PageContext

    private var page: SkillsPageModel {
        store.resourceView.model(context, "skills") { SkillsPageModel($0) }
    }

    var body: some View {
        let page = page
        Group {
            if let open = store.resourceView.skillForm {
                SkillFormView(store: store, page: page, open: open)
            } else if let skill = page.open {
                SkillDetailView(store: store, page: page, skill: skill)
            } else {
                list(page)
            }
        }
        .task(id: ObjectIdentifier(page)) { await page.load() }
    }

    private func list(_ page: SkillsPageModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("Type @name in a chat to use a skill. Otherwise the assistant picks one when it fits."))
                    .textFont(12).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("Import a Zip…")) { choose(page) }.disabled(page.busy)
                Button(L("New Skill")) {
                    store.resourceView.skillForm = SkillForm(id: nil,
                        form: ResourceForm(page.context, SkillsPageModel.template))
                }
            }
            ResourceProblemLine(problem: page.problem)
            ListStates(phase: page.phase, empty: page.skills.isEmpty,
                       nothing: L("No skills yet. Write one as a SKILL.md file: a short header, then the steps."),
                       retry: { Task { await page.load() } }) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(page.own) { row(page, $0) }
                        if !page.provided.isEmpty {
                            Text(L("Built in (read only)")).textFont(12, .semibold).foregroundStyle(Color.inkMuted)
                                .padding(.top, 12).padding(.leading, 10).accessibilityAddTraits(.isHeader)
                            ForEach(page.provided) { row(page, $0) }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func row(_ page: SkillsPageModel, _ skill: Skill) -> some View {
        var tags: [ResourceTag] = []
        if !skill.enabled { tags.append(ResourceTag(text: L("Off"))) }
        if !skill.files.isEmpty { tags.append(ResourceTag(text: skill.files.count == 1 ? L("1 file") : L("\(skill.files.count) files"))) }
        return ResourceRow(title: skill.name, detail: skill.description ?? "", tags: tags,
                           open: { Task { await page.show(skill.id) } }) {
            if skill.own {
                Toggle(L("Use \(skill.name)"), isOn: Binding(get: { skill.enabled },
                                                              set: { on in Task { await page.setEnabled(skill.id, on) } }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
    }

    private func choose(_ page: SkillsPageModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { Task { await page.importZip(url) } }
    }
}

private struct SkillDetailView: View {
    let store: MacStore
    let page: SkillsPageModel
    let skill: Skill
    @State private var deleting = false
    @State private var removing: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Skills")) { Task { await page.show(nil) } }
                head
                ResourceProblemLine(problem: page.problem)
                instructions
                files
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .confirmationDialog(L("Delete “\(skill.name)”?"), isPresented: $deleting) {
            Button(L("Delete"), role: .destructive) { Task { await page.delete(skill.id) } }
            Button(L("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("Remove “\(removing ?? "")”?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { path in
            Button(L("Remove"), role: .destructive) { Task { await page.removeFile(path) } }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: skill.name).textFont(17, .semibold).textSelection(.enabled)
            if let text = skill.description {
                Text(verbatim: text).textFont(13).foregroundStyle(Color.inkMuted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if skill.own {
                Toggle(L("Use this skill"), isOn: Binding(get: { skill.enabled },
                                                          set: { on in Task { await page.setEnabled(skill.id, on) } }))
                    .toggleStyle(.switch)
                HStack(spacing: 8) {
                    Button(L("Edit")) {
                        if let content = page.detail?.content {
                            store.resourceView.skillForm = SkillForm(id: skill.id,
                                form: ResourceForm(page.context, content))
                        }
                    }
                    .disabled(page.detail?.content == nil)
                    Button(L("Delete…"), role: .destructive) { deleting = true }.disabled(page.busy)
                }
            } else {
                Text(L("Built in. It can't be changed here.")).textFont(12).foregroundStyle(Color.inkMuted)
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        if let content = page.detail?.content {
            Text(verbatim: content).textFont(12, design: .monospaced).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        } else if page.problem == nil {
            ProgressView().controlSize(.small)
        } else {
            Button(L("Try Again")) { Task { await page.show(skill.id) } }
        }
    }

    @ViewBuilder private var files: some View {
        let paths = page.detail?.files ?? skill.files
        if !paths.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Bundled files (\(paths.count))")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
                ForEach(paths, id: \.self) { path in
                    HStack(spacing: 8) {
                        Text(verbatim: path).textFont(12, design: .monospaced).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button(page.file?.path == path ? L("Hide") : L("View")) {
                            Task { await page.showFile(page.file?.path == path ? nil : path) }
                        }
                        .controlSize(.small)
                        if skill.own {
                            Button(L("Remove…"), role: .destructive) { removing = path }
                                .controlSize(.small).disabled(page.busy)
                        }
                    }
                    if let file = page.file, file.path == path {
                        fileText(file)
                    }
                }
            }
        }
    }

    @ViewBuilder private func fileText(_ file: SkillFile) -> some View {
        if file.isText {
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: String(file.content.prefix(50_000))).textFont(11, design: .monospaced)
                    .textSelection(.enabled).padding(8)
            }
            .frame(maxWidth: .infinity, maxHeight: 260, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        } else {
            Text(L("This file is not text.")).textFont(12).foregroundStyle(Color.inkMuted)
        }
    }
}

private struct SkillFormView: View {
    let store: MacStore
    let page: SkillsPageModel
    let open: SkillForm

    var body: some View {
        @Bindable var form = open.form
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ResourceBackButton(title: L("All Skills"), asks: form.dirty) { close() }
                Text(verbatim: open.id == nil ? L("New Skill") : L("Edit Skill")).textFont(17, .semibold)
                ResourceFormField(title: "SKILL.md",
                                  help: L("Start with a header holding the name and the description, then write the steps."),
                                  problem: form.refused("content") ? L("Check the header and the name.") : nil) {
                    ResourceTextArea(label: "SKILL.md", text: $form.value, height: 320, monospaced: true)
                }
                ResourceFormBar(save: open.id == nil ? L("Create") : L("Save"),
                                canSave: !form.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    && (open.id == nil || form.dirty),
                                canDiscard: true, saving: form.saving, problem: form.failure,
                                onSave: { save() }, discard: form.dirty ? L("Discard") : L("Close"),
                                onDiscard: { close() })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func close() { store.resourceView.skillForm = nil }

    private func save() {
        let id = open.id
        Task { @MainActor in
            let saved = await open.form.save { try await page.save($0, id: id) }
            if saved, store.resourceView.skillForm?.form === open.form { store.resourceView.skillForm = nil }
        }
    }
}
