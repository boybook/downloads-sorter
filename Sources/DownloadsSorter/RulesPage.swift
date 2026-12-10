import SwiftUI
import SorterCore

// MARK: - 规则页：中间栏是规则卡片列表，右侧详情栏编辑选中的规则

struct RulesPage: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedRuleID) {
            Section {
                ForEach($model.config.rules) { $rule in
                    RuleCard(rule: $rule)
                        .tag(rule.id)
                        .contextMenu {
                            Button("编辑") { model.selectedRuleID = rule.id }
                            Button(rule.isEnabled ? "停用" : "启用") { rule.isEnabled.toggle() }
                            Button("复制") { model.selectedRuleID = model.duplicateRule(rule.id)?.id }
                            Button("在 Finder 中打开目标目录") { model.openFolder(rule.destination) }
                            Divider()
                            Button("删除…", role: .destructive) { model.selectedRuleID = rule.id; confirmDelete = true }
                        }
                }
                .onMove { model.moveRules(from: $0, to: $1) }
            } footer: {
                Text("\(model.config.rules.count) 条规则 · 从上到下匹配，第一条命中的生效 · 拖动调整顺序")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .onDeleteCommand { if model.selectedRuleID != nil { confirmDelete = true } }
        .onExitCommand { model.selectedRuleID = nil }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("添加规则", systemImage: "plus") {
                    Button("复制选中的规则") { if let id = model.selectedRuleID { model.selectedRuleID = model.duplicateRule(id)?.id } }
                        .disabled(model.selectedRuleID == nil)
                    Button("删除选中的规则…", role: .destructive) { confirmDelete = true }
                        .disabled(model.selectedRuleID == nil)
                    Divider()
                    Button("恢复默认规则…") { confirmReset = true }
                } primaryAction: {
                    model.selectedRuleID = model.addRule().id
                }
                .help("添加规则（右侧箭头有更多操作）")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        .onAppear {
            switch ProcessInfo.processInfo.environment["DOWNLOADS_SORTER_OPEN"] {
            case "edit":
                model.selectedRuleID = model.config.rules.first?.id
            case "edit-delayed":  // 调试：2 秒后模拟点击，用于检查选中后的布局是否稳定
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    withAnimation { model.selectedRuleID = model.config.rules.first?.id }
                }
            default: break
            }
        }
        .confirmationDialog("删除规则「\(selectedRule?.name ?? "")」？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive, action: deleteSelected)
        } message: {
            Text("只删除规则，不会删除目标目录和其中的文件。")
        }
        .confirmationDialog("恢复默认规则？", isPresented: $confirmReset) {
            Button("恢复默认", role: .destructive) {
                model.resetRulesToDefault()
                model.selectedRuleID = nil
            }
        } message: {
            Text("当前所有规则会被替换为默认的 8 条规则。")
        }
    }

    private var selectedRule: SortRule? { model.config.rules.first { $0.id == model.selectedRuleID } }

    private func deleteSelected() {
        guard let id = model.selectedRuleID else { return }
        model.deleteRules([id])
        model.selectedRuleID = nil
    }


}

/// 右侧详情栏：选中规则时显示编辑器
struct RuleDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.selectedRuleID, let binding = binding(for: id) {
            RuleEditor(rule: binding).id(id)
        } else {
            ContentUnavailableView("选择一条规则", systemImage: "slider.horizontal.3",
                                   description: Text("点击左侧的规则后，在这里编辑匹配条件、目标目录和外观。"))
        }
    }

    /// 按 ID 取绑定，删除后不会因下标失效而崩溃
    private func binding(for id: UUID) -> Binding<SortRule>? {
        guard let current = model.config.rules.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.config.rules.first { $0.id == id } ?? current },
            set: { newValue in
                if let i = model.config.rules.firstIndex(where: { $0.id == id }) { model.config.rules[i] = newValue }
            })
    }
}

/// 一条规则的展示：图标、名称、匹配内容、目标目录、启用开关
struct RuleCard: View {
    @Environment(AppModel.self) private var model
    @Binding var rule: SortRule

    var body: some View {
        HStack(spacing: 14) {
            RuleIcon(icon: rule.icon, color: rule.color, size: 36)
                .saturation(rule.isEnabled ? 1 : 0)
                .opacity(rule.isEnabled ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.name.isEmpty ? "未命名" : rule.name)
                    .font(.headline)
                    .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                Text(matchSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                destinationLine
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Toggle("启用", isOn: $rule.isEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .help(rule.isEnabled ? "停用这条规则" : "启用这条规则")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var destinationLine: some View {
        if model.issues.contains(where: { $0.ruleID == rule.id && $0.severity == .error }) {
            Label("配置有误，点击查看", systemImage: "exclamationmark.octagon.fill")
        } else if rule.isEnabled, model.directoryState(rule.destination) != .exists {
            Label("目标目录不存在：\(rule.destination)", systemImage: "exclamationmark.triangle.fill")
        } else {
            Label(rule.destination, systemImage: "arrow.turn.down.right")
        }
    }

    private var matchSummary: String {
        if !rule.isEnabled && rule.isCatchAll { return "已停用 · 其余所有文件" }
        var parts: [String] = []
        if !rule.isEnabled { parts.append("已停用") }
        if rule.isCatchAll {
            parts.append("其余所有文件")
        } else {
            if !rule.extensions.isEmpty {
                let shown = rule.extensions.prefix(6).map { "." + $0 }.joined(separator: " ")
                parts.append(rule.extensions.count > 6 ? "\(shown) 等 \(rule.extensions.count) 种" : shown)
            }
            if !rule.conditions.isEmpty {
                parts.append(rule.conditions.map { "\($0.kind.title) \($0.value)" }.joined(separator: rule.logic == .all ? " 且 " : " 或 "))
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 详情：规则编辑

struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var rule: SortRule

    var body: some View {
        let issues = model.issues.filter { $0.ruleID == rule.id }
        Form {
            if !issues.isEmpty {
                Section {
                    ForEach(issues) { issue in
                        Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                    }
                }
            }

            Section {
                TextField("名称", text: $rule.name)
                Toggle("启用", isOn: $rule.isEnabled)
            }

            Section {
                TextField("文件后缀", value: $rule.extensions, format: .extensionList, prompt: Text("不限"))
                ForEach($rule.conditions) { $cond in
                    ConditionRow(condition: $cond) { rule.conditions.removeAll { $0.id == cond.id } }
                }
                if rule.conditions.count > 1 {
                    Picker("多个条件", selection: $rule.logic) {
                        ForEach(SortRule.Logic.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                LabeledContent("") {
                    Menu("添加条件") {
                        ForEach(MatchCondition.Kind.allCases, id: \.self) { kind in
                            Button(kind.title) { rule.conditions.append(MatchCondition(kind: kind, value: "")) }
                        }
                    }
                    .fixedSize()
                }
            } header: {
                Text("匹配")
            } footer: {
                Text(matchFooter).foregroundStyle(.secondary)
            }

            Section("移动到") {
                PathField(title: "目标目录", path: $rule.destination)
                LabeledContent("Finder 图标") {
                    HStack(spacing: 10) {
                        FolderIconPreview(symbol: rule.icon, color: rule.color, size: 40)
                        Spacer()
                        Button("应用到文件夹") { model.applyFolderIcon(ruleID: rule.id) }
                            .help("把下方“外观”里的图标和颜色设为 Finder 中这个文件夹的图标")
                        Button("还原", systemImage: "arrow.uturn.backward") { model.removeFolderIcon(ruleID: rule.id) }
                            .labelStyle(.iconOnly)
                            .help("恢复系统默认的文件夹图标")
                    }
                    .disabled(PathUtil.state(of: rule.destination) != .exists)
                }
            }

            Section("外观") {
                Picker("图标", selection: $rule.icon) {
                    if !presetIcons.contains(rule.icon) {
                        Label(rule.icon, systemImage: isValidSymbol(rule.icon) ? rule.icon : "questionmark.square.dashed")
                            .tag(rule.icon)
                    }
                    ForEach(presetIcons, id: \.self) { Label($0, systemImage: $0).tag($0) }
                }
                TextField("自定义符号", text: Binding(
                    get: { presetIcons.contains(rule.icon) ? "" : rule.icon },
                    set: { if isValidSymbol($0) { rule.icon = $0 } }), prompt: Text("输入任意 SF Symbol 名称"))
                ColorPicker("颜色", selection: Binding(
                    get: { RuleColor.color(rule.color) },
                    set: { rule.color = RuleColor.hex($0) }), supportsOpacity: false)
            }
        }
        .formStyle(.grouped)
    }

    private var matchFooter: String {
        if rule.isCatchAll { return "没有后缀和条件，会匹配所有剩余文件，请放在列表最后。" }
        if rule.conditions.isEmpty { return "多个后缀用逗号分隔，支持 tar.gz。" }
        return rule.extensions.isEmpty ? "文件需满足条件。" : "后缀命中，并且满足条件。"
    }
}

struct ConditionRow: View {
    @Binding var condition: MatchCondition
    let onDelete: () -> Void

    var body: some View {
        LabeledContent {
            HStack {
                TextField(condition.kind.title, text: $condition.value, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .font(condition.kind == .nameRegex ? .body.monospaced() : .body)
                if let problem {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).help(problem)
                }
                Button("删除条件", systemImage: "minus.circle.fill", role: .destructive, action: onDelete)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        } label: {
            Picker("条件", selection: $condition.kind) {
                ForEach(MatchCondition.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var placeholder: String {
        switch condition.kind {
        case .nameContains, .nameNotContains: "截图"
        case .nameRegex: #"^IMG_\d+"#
        case .sizeGreaterMB, .sizeLessMB: "MB"
        case .sourceURLContains: "github.com"
        }
    }

    private var problem: String? {
        let v = condition.value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return "请填写内容" }
        if condition.kind.isNumeric, Double(v) == nil { return "需要填数字" }
        if condition.kind == .nameRegex, !RuleMatcher.isValidRegex(v) { return "正则表达式无效" }
        return nil
    }
}
