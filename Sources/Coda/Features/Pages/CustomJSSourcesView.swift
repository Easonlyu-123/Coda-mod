import SwiftUI
#if os(iOS)
import UniformTypeIdentifiers
#endif

/// 「我的 → 设置 → 自定义音源（JS）」：导入洛雪格式 JS 音源脚本并调整优先级。
struct CustomJSSourcesView: View {
    @ObservedObject private var store = CustomJSSourceStore.shared
    @State private var editing: CustomJSSource?
    @State private var showsEditor = false
    @State private var pendingDeletion: CustomJSSource?

    var body: some View {
        Form {
            Section {
                Picker("音源优先级", selection: Binding(
                    get: { store.priority },
                    set: { store.setPriority($0) }
                )) {
                    ForEach(CustomSourcePriority.allCases) { priority in
                        Text(priority.displayName).tag(priority)
                    }
                }
                .pickerStyle(.inline)
                Text("选择「优先自定义音源」会先尝试下面的脚本，再尝试洛雪等内置音源；选择「优先软件自带音源」则相反。多个自定义音源按列表从上到下依次尝试。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("优先级")
            }

            Section {
                if store.sources.isEmpty {
                    Text("尚未添加 JS 自定义音源")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.sources.enumerated()), id: \.element.id) { index, entry in
                        sourceRow(entry, index: index, total: store.sources.count)
                    }
                }
            } header: {
                Text("自定义音源")
            } footer: {
                Text("支持洛雪音乐（lx-music）JS 自定义音源格式，由 JavaScriptCore 执行，仅用于获取播放直链。把最常用的音源移到最上面即可设为首选。")
            }

            Section {
                Button {
                    editing = nil
                    showsEditor = true
                } label: {
                    Label("添加 JS 音源", systemImage: "plus.circle")
                }
            }
        }
        .navigationTitle("自定义音源")
        .pageFormStyle()
        .sheet(isPresented: $showsEditor) {
            CustomJSSourceEditor(entry: editing) { name, script in
                if let existing = editing {
                    store.update(CustomJSSource(id: existing.id, name: name, script: script, enabled: existing.enabled))
                } else {
                    _ = store.add(name: name, script: script)
                }
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
        .confirmationDialog("删除自定义音源", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let entry = pendingDeletion { store.remove(id: entry.id) }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text(pendingDeletion.map { "确定删除「\($0.name)」吗？" } ?? "")
        }
    }

    @ViewBuilder
    private func sourceRow(_ entry: CustomJSSource, index: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { entry.enabled },
                    set: { store.update(CustomJSSource(id: entry.id, name: entry.name, script: entry.script, enabled: $0)) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.body)
                        if !entry.subtitle.isEmpty {
                            Text(entry.subtitle)
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .toggleStyle(.switch)
            }
            HStack(spacing: 12) {
                if index > 0 {
                    Button {
                        store.makeFirst(id: entry.id)
                    } label: {
                        Label("设为首选", systemImage: "arrow.up.to.line")
                            .font(Theme.Typography.caption)
                    }
                    .buttonStyle(.borderless)
                }
                Button {
                    store.move(id: entry.id, to: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(index == 0)
                .buttonStyle(.borderless)
                Button {
                    store.move(id: entry.id, to: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .disabled(index == total - 1)
                .buttonStyle(.borderless)
                Spacer()
                Button {
                    editing = entry
                    showsEditor = true
                } label: {
                    Text("编辑")
                        .font(Theme.Typography.caption)
                }
                .buttonStyle(.borderless)
                Button(role: .destructive) {
                    pendingDeletion = entry
                } label: {
                    Text("删除")
                        .font(Theme.Typography.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CustomJSSourceEditor: View {
    let entry: CustomJSSource?
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var script: String
    @State private var showsFileImporter = false
    @State private var importError: String?
    @Environment(\.dismiss) private var dismiss

    init(entry: CustomJSSource?, onSave: @escaping (String, String) -> Void, onCancel: @escaping () -> Void) {
        self.entry = entry
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: entry?.name ?? "")
        _script = State(initialValue: entry?.script ?? "")
    }

    private var parsedInfo: CustomJSSourceRuntime.ScriptInfo {
        CustomJSSourceRuntime.scriptInfo(script)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField(parsedInfo.name ?? "音源名称", text: $name)
                    if let desc = parsedInfo.description, !desc.isEmpty {
                        Text(desc)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let version = parsedInfo.version, !version.isEmpty {
                        Text("脚本版本：\(version)")
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextEditor(text: $script)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 280)
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                } header: {
                    Text("JS 脚本")
                } footer: {
                    Text(importError ?? "粘贴洛雪格式 JS 音源代码，或从文件导入 .js 脚本。")
                        .foregroundStyle(importError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                }
                Section {
                    Button {
                        showsFileImporter = true
                    } label: {
                        Label("从文件导入 .js", systemImage: "doc.badge.plus")
                    }
                }
            }
            .navigationTitle(entry == nil ? "添加音源" : "编辑音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(name, script)
                        dismiss()
                    }
                    .disabled(script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .pageFormStyle()
            #if os(iOS)
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.javaScript, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
            #endif
        }
    }

    #if os(iOS)
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            guard url.startAccessingSecurityScopedResource() else {
                importError = "无法读取所选文件"
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 2 * 1024 * 1024 else {
                    importError = "脚本过大（上限 2 MB）"
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    importError = "无法以 UTF-8 文本读取该脚本"
                    return
                }
                script = text
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    name = CustomJSSourceRuntime.scriptInfo(text).name ?? url.deletingPathExtension().lastPathComponent
                }
                importError = nil
            } catch {
                importError = "读取失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            importError = "导入失败：\(error.localizedDescription)"
        }
    }
    #endif
}
