import Foundation
import SwiftUI
#if os(iOS)
import UniformTypeIdentifiers
#endif

/// 「我的 → 设置 → 自定义音源」：统一管理内置音源与 JS 自定义音源的播放顺序，
/// 并导入/编辑洛雪格式 JS 音源脚本。
struct CustomJSSourcesView: View {
    @ObservedObject private var store = CustomJSSourceStore.shared
    @State private var editing: CustomJSSource?
    @State private var showsEditor = false
    @State private var pendingDeletion: CustomJSSource?

    var body: some View {
        Form {
            Section {
                Text("下面把软件自带音源和自定义 JS 音源混在一起统一排序：播放时会严格从上到下逐个尝试，一个不行立刻换下一个，直到成功或全部试完。拖动手柄或点箭头即可调整。")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(store.orderedIDs.enumerated()), id: \.element) { index, rawID in
                    orderRow(rawID: rawID, index: index, total: store.orderedIDs.count)
                }
                .onMove { from, to in
                    guard let from = from.first, to >= 0, to <= store.orderedIDs.count else { return }
                    store.moveSource(id: store.orderedIDs[from], to: to)
                }
                Button("恢复默认顺序") { store.resetOrder() }
                    .font(Theme.Typography.caption)
            } header: {
                Text("音源顺序（内置 + 自定义）")
            } footer: {
                Text("当前可用音源共 \(store.orderedIDs.count) 个；自定义音源可在下方单独启用或停用。")
                    .font(Theme.Typography.caption)
            }

            Section {
                if store.sources.isEmpty {
                    Text("尚未添加 JS 自定义音源")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.sources.enumerated()), id: \.element.id) { _, entry in
                        sourceRow(entry)
                    }
                }
            } header: {
                Text("自定义音源（JS）")
            } footer: {
                Text("支持洛雪音乐（lx-music）JS 自定义音源格式，由 JavaScriptCore 执行，用于获取播放直链。")
                    .font(Theme.Typography.caption)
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
        .navigationTitle("音源设置")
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
    private func orderRow(rawID: String, index: Int, total: Int) -> some View {
        let sourceID = AudioSourceID(rawValue: rawID)
        let isCustom = sourceID?.isCustom ?? false
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(sourceID?.displayName ?? rawID)
                        .font(.body)
                    Text(isCustom ? "自定义" : "内置")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if isCustom, let entry = store.sources.first(where: { AudioSourceID.custom($0.id).rawValue == rawID }),
                   !entry.enabled {
                    Text("已停用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Button {
                    store.moveSource(id: rawID, to: 0)
                } label: {
                    Image(systemName: "arrow.up.to.line")
                }
                .disabled(index == 0)
                .buttonStyle(.borderless)
                Button {
                    store.moveSourceBy(rawID, offset: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(index == 0)
                .buttonStyle(.borderless)
                Button {
                    store.moveSourceBy(rawID, offset: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .disabled(index == total - 1)
                .buttonStyle(.borderless)
            }
            .font(.caption)
            .labelStyle(.iconOnly)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func sourceRow(_ entry: CustomJSSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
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
            HStack(spacing: 12) {
                Button {
                    store.makeFirst(id: AudioSourceID.custom(entry.id).rawValue)
                } label: {
                    Label("设为首选", systemImage: "arrow.up.to.line")
                        .font(Theme.Typography.caption)
                }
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
            // .item (public.item) 覆盖文件 App 中 .js / .txt / 无扩展名等所有文件，
            // 避免 UTType 判定差异导致点文件选不中。
            .fileImporter(
                isPresented: $showsFileImporter,
                allowedContentTypes: [.item],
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
                guard let text = Self.decodeScript(data) else {
                    importError = "无法以文本读取该脚本"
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

    private static func decodeScript(_ data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030) ?? String(data: data, encoding: .utf16)
    }
    #endif
}
