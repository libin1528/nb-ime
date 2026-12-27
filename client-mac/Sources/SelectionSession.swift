// 桌面端通用选区会话：解耦于全量 AXValue 状态机，覆盖 AppKit、Chromium/Electron、WebKit/Safari、Qt、Flutter 等各类输入框。
import Cocoa
import Carbon.HIToolbox

struct SelectionSession {
    struct Reading: Equatable {
        enum Source: String {
            case axSelectedText
            case textMarkerRange
            case axValueRange
        }

        let text: String
        let source: Source
        let range: NSRange?
        /// 仅当 AXValue 长度在安全上限内且与 range/text 严格自洽时才保存，用于截取前后消歧上下文。
        let verifiedValue: String?
    }

    struct Editability: Equatable {
        let editable: Bool
        let allowsLineBreaks: Bool
        let reason: String
    }

    struct CaptureResult {
        let session: SelectionSession?
        let hasSelection: Bool
        let reason: String
        let diagnostics: String
    }

    /// 终端 App 一律禁止选区改写，防止误投递或触发命令行执行。
    static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "dev.warp.warp-stable",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "com.raphaelamorim.rio",
    ]

    static let editableRoles: Set<String> = [
        kAXTextAreaRole,
        kAXTextFieldRole,
        kAXComboBoxRole,
        "AXSearchField",
    ]

    private static let containerRoles: Set<String> = [
        kAXWindowRole,
        "AXWebArea",
        kAXScrollAreaRole,
        kAXGroupRole,
        kAXSplitGroupRole,
        "AXLayoutArea",
        kAXUnknownRole,
    ]

    static let maxSelectedUTF16 = 16_384
    static let maxValueUTF16 = 32_768

    let selectedText: String
    let selectionContext: (before: String, after: String)
    let allowsLineBreaks: Bool
    let canWriteViaAX: Bool
    let source: Reading.Source
    let nativeEditor: NativeTextDelivery?
    private let validCheck: () -> Bool
    private let writtenCheck: (String) -> Bool

    init(selectedText: String,
         selectionContext: (before: String, after: String) = ("", ""),
         allowsLineBreaks: Bool = true,
         canWriteViaAX: Bool = false,
         source: Reading.Source = .axSelectedText,
         nativeEditor: NativeTextDelivery? = nil,
         validCheck: @escaping () -> Bool,
         writtenCheck: @escaping (String) -> Bool = { _ in false }) {
        self.selectedText = selectedText
        self.selectionContext = selectionContext
        self.allowsLineBreaks = allowsLineBreaks
        self.canWriteViaAX = canWriteViaAX
        self.source = source
        self.nativeEditor = nativeEditor
        self.validCheck = validCheck
        self.writtenCheck = writtenCheck
    }

    func isValid() -> Bool { validCheck() }

    func acceptsEdit(_ text: String) -> Bool {
        guard NativeTextDelivery.isTextPayload(text, allowsLineBreaks: allowsLineBreaks) else { return false }
        if let nativeEditor {
            return nativeEditor.acceptsEdit(text)
        }
        return text.utf16.count <= Self.maxValueUTF16
    }

    func confirmWritten(_ text: String) -> Bool { writtenCheck(text) }

    // MARK: - 捕获入口

    static func capture(_ focus: PasteFocus) -> CaptureResult {
        let target = focus.target
        let bundle = target.bundleID?.lowercased() ?? ""
        guard !target.isRustDesk, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
            return CaptureResult(session: nil, hasSelection: false, reason: "inactive_or_secure",
                                 diagnostics: "bundle=\(bundle) reason=inactive_or_secure")
        }

        let candidates = candidateElements(focus: focus)
        guard !candidates.isEmpty else {
            return CaptureResult(session: nil, hasSelection: false, reason: "no_element",
                                 diagnostics: "bundle=\(bundle) reason=no_element")
        }

        // 先找真正带有选区的元素；优先使用读出非空选区文本的候选元素。
        var chosenElement: AXUIElement?
        var chosenReading: Reading?
        var fallbackUnreadableElement: AXUIElement?
        var fallbackRange: NSRange?

        for candidate in candidates {
            let role = EditWatcher.role(candidate)
            let range = EditWatcher.selection(candidate)
            // 先做终端和安全拦截，避免触碰密码框或受保护内容正文。
            let security = securityRejection(bundle: bundle, element: candidate)
            if let security {
                if (range?.length ?? 0) > 0 || hasNonEmptyMarkerOrSelectedTextHint(candidate, allowBodyRead: false) {
                    return CaptureResult(session: nil, hasSelection: true, reason: security,
                                         diagnostics: diagnostics(bundle: bundle, target: target, element: candidate,
                                                                  range: range, reading: nil, reason: security,
                                                                  allowValueRead: false))
                }
                continue
            }

            if let reading = readSelection(of: candidate, knownRange: range) {
                chosenElement = candidate
                chosenReading = reading
                break
            }
            if let range, range.length > 0, fallbackUnreadableElement == nil {
                fallbackUnreadableElement = candidate
                fallbackRange = range
            }
            // 非容器的文本控件明确报无选区，继续试下一个候选（如应用焦点叶子）
            _ = role
        }

        guard let element = chosenElement, let reading = chosenReading else {
            if let bad = fallbackUnreadableElement {
                return CaptureResult(session: nil, hasSelection: true, reason: "unreadable_selection",
                                     diagnostics: diagnostics(bundle: bundle, target: target, element: bad,
                                                              range: fallbackRange, reading: nil, reason: "unreadable_selection"))
            }
            return CaptureResult(session: nil, hasSelection: false, reason: "no_selection",
                                 diagnostics: "bundle=\(bundle) reason=no_selection")
        }

        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        AXUIElementSetMessagingTimeout(element, 0.15)
        let window = NativeTextDelivery.node(element, kAXWindowAttribute) ?? NativeTextDelivery.node(app, kAXFocusedWindowAttribute)

        let editability = evaluateEditability(bundle: bundle, target: target, element: element, window: window)
        guard editability.editable else {
            return CaptureResult(session: nil, hasSelection: true, reason: editability.reason,
                                 diagnostics: diagnostics(bundle: bundle, target: target, element: element,
                                                          range: reading.range, reading: reading, reason: editability.reason))
        }

        // 仅当原生 NativeTextDelivery 捕获成功且选区文本与真实选区完全一致时，才附带原生直写能力。
        let nativeCandidate = NativeTextDelivery.capture(target: target, element: element)
        let nativeEditor: NativeTextDelivery? = (nativeCandidate?.selectedText == reading.text) ? nativeCandidate : nil
        let canWriteViaAX = nativeEditor != nil
            && target.editorHost == nil
            && isAttributeSettable(element, kAXSelectedTextAttribute)
            && !hasWebAreaAncestor(element, stopAt: window)

        let context = extractSelectionContext(selectedText: reading.text, value: reading.verifiedValue, range: reading.range)
        let pid = target.pid
        let initialText = reading.text
        let initialRange = reading.range

        let validCheck: () -> Bool = {
            if let nativeEditor {
                // 即使有 nativeEditor，也要防止某些非原生宿主 AXValue 抖动；先走 native，不通过再看是否仅是 AXValue 抖动
                if nativeEditor.selectionUnchanged() { return true }
                if canWriteViaAX { return false }
            }
            return Self.verifyAnchorAndSelection(pid: pid, app: app, element: element, window: window,
                                                 initialText: initialText, initialRange: initialRange)
        }

        let writtenCheck: (String) -> Bool = { result in
            if let nativeEditor, nativeEditor.containsEdit(result) { return true }
            return Self.verifyWritten(pid: pid, app: app, element: element, window: window,
                                      originalText: initialText, initialRange: initialRange, writtenText: result)
        }

        let session = SelectionSession(
            selectedText: reading.text,
            selectionContext: context,
            allowsLineBreaks: editability.allowsLineBreaks,
            canWriteViaAX: canWriteViaAX,
            source: reading.source,
            nativeEditor: nativeEditor,
            validCheck: validCheck,
            writtenCheck: writtenCheck
        )
        let diag = diagnostics(bundle: bundle, target: target, element: element,
                               range: reading.range, reading: reading,
                               reason: "ok(src=\(reading.source.rawValue),axWrite=\(canWriteViaAX),multiline=\(editability.allowsLineBreaks))")
        return CaptureResult(session: session, hasSelection: true, reason: "ok", diagnostics: diag)
    }

    // MARK: - 焦点叶子探测

    private static func candidateElements(focus: PasteFocus) -> [AXUIElement] {
        var result: [AXUIElement] = []
        func appendIfOwned(_ el: AXUIElement?) {
            guard let el else { return }
            var owner: pid_t = 0
            guard AXUIElementGetPid(el, &owner) == .success, owner == focus.target.pid else { return }
            if !result.contains(where: { CFEqual($0, el) }) {
                AXUIElementSetMessagingTimeout(el, 0.15)
                result.append(el)
            }
        }

        let sys = focus.element
        let sysRole = sys.map(EditWatcher.role)
        let sysIsContainer = sysRole.map { containerRoles.contains($0) } ?? true
        // 系统焦点落在容器（AXWindow / AXWebArea 等）或为空时，优先把应用级焦点叶子放前面。
        if sysIsContainer {
            appendIfOwned(RecentRepeat.Context.focused(in: focus.target.pid))
            appendIfOwned(sys)
        } else {
            appendIfOwned(sys)
            appendIfOwned(RecentRepeat.Context.focused(in: focus.target.pid))
        }
        return result
    }

    // MARK: - 三通道选区读取（纯逻辑与 AX 适配器分离，便于单元测试）

    static func readSelection(of element: AXUIElement, knownRange: NSRange? = nil) -> Reading? {
        let range = knownRange ?? EditWatcher.selection(element)
        return resolveReading(
            knownRange: range,
            readSelectedText: { copySelectedText(element) },
            readMarkerSelectedText: { copyMarkerRangeSelectedText(from: element) },
            readCharacterCount: { copyCharacterCount(element) },
            readValue: { EditWatcher.value(element) }
        )
    }

    /// 纯逻辑三通道选区解析：
    /// 1) AXSelectedText（直接取宿主准确选区）
    /// 2) AXSelectedTextMarkerRange -> AXStringForTextMarkerRange（覆盖 WebKit/Safari 及 Chromium 跨段落富文本）
    /// 3) AXValue + AXSelectedTextRange（传统原生兜底）
    /// 注意：若控件明确报告 range.length == 0 且自身 AXSelectedText 为空，绝不向祖先 WebArea 捞历史静态选区。
    static func resolveReading(knownRange: NSRange?,
                               readSelectedText: () -> String?,
                               readMarkerSelectedText: () -> String?,
                               readCharacterCount: () -> Int?,
                               readValue: () -> String?) -> Reading? {
        let validRange: NSRange? = knownRange.flatMap { $0.length > 0 ? $0 : nil }

        // 通道 1：AXSelectedText
        if let selected = readSelectedText(), !selected.isEmpty, selected.utf16.count <= maxSelectedUTF16 {
            let verified = verifiedValue(for: selected, range: validRange,
                                         readCharacterCount: readCharacterCount, readValue: readValue)
            return Reading(text: selected, source: .axSelectedText, range: validRange, verifiedValue: verified)
        }

        // 控件明确报告折叠光标（range.length == 0）且自身无 AXSelectedText：判定无选区，防止误捞网页其他区域的静态选区。
        if let knownRange, knownRange.length == 0 {
            return nil
        }

        // 通道 2：AXSelectedTextMarkerRange -> AXStringForTextMarkerRange
        if let marked = readMarkerSelectedText(), !marked.isEmpty, marked.utf16.count <= maxSelectedUTF16 {
            let verified = verifiedValue(for: marked, range: validRange,
                                         readCharacterCount: readCharacterCount, readValue: readValue)
            return Reading(text: marked, source: .textMarkerRange, range: validRange, verifiedValue: verified)
        }

        // 通道 3：AXSelectedTextRange + AXValue 兜底
        guard let range = validRange, range.length <= maxSelectedUTF16 else { return nil }
        if let count = readCharacterCount(), count > maxValueUTF16 { return nil }
        guard let value = readValue(),
              let state = NativeTextDelivery.State(value: value, selection: range) else { return nil }
        let selected = (state.value as NSString).substring(with: state.selection)
        guard !selected.isEmpty else { return nil }
        return Reading(text: selected, source: .axValueRange, range: range, verifiedValue: state.value)
    }

    /// 只有当 AXValue 与 (range, selectedText) 精确吻合时才接受 AXValue 作为上下文来源，杜绝错位乱码喂给模型。
    private static func verifiedValue(for selectedText: String,
                                      range: NSRange?,
                                      readCharacterCount: () -> Int?,
                                      readValue: () -> String?) -> String? {
        guard selectedText.count <= 24, let range, range.length == selectedText.utf16.count else { return nil }
        if let count = readCharacterCount(), count > maxValueUTF16 { return nil }
        guard let value = readValue(),
              let state = NativeTextDelivery.State(value: value, selection: range) else { return nil }
        let slice = (state.value as NSString).substring(with: state.selection)
        return slice.utf16.elementsEqual(selectedText.utf16) ? state.value : nil
    }

    static func extractSelectionContext(selectedText: String, value: String?, range: NSRange?) -> (before: String, after: String) {
        guard selectedText.count <= 24, let value, let range,
              let span = Range(range, in: value) else { return ("", "") }
        func boundary(_ c: Character) -> Bool { c.isNewline || "。！？!?；;.".contains(c) }
        let left = value[..<span.lowerBound].suffix(20).reversed().prefix { !boundary($0) }
        let right = value[span.upperBound...].prefix(20).prefix { !boundary($0) }
        return (selectedText.first.map(boundary) == true ? "" : String(left.reversed()),
                selectedText.last.map(boundary) == true ? "" : String(right))
    }

    // MARK: - 安全红线与通用可编辑性判定

    private static func securityRejection(bundle: String, element: AXUIElement) -> String? {
        if terminalBundleIDs.contains(bundle) { return "terminal_app" }
        if EditWatcher.isSecure(element) { return "secure_field" }
        if isTerminalElementOrAncestor(element) { return "embedded_terminal" }
        return nil
    }

    private static func hasNonEmptyMarkerOrSelectedTextHint(_ element: AXUIElement, allowBodyRead: Bool) -> Bool {
        guard allowBodyRead else { return false }
        return copySelectedText(element)?.isEmpty == false
    }

    private static func evaluateEditability(bundle: String, target: PasteTarget,
                                            element: AXUIElement, window: AXUIElement?) -> Editability {
        let role = EditWatcher.role(element)
        let readOnly = copyBoolAttribute(element, "AXReadOnly")
        let enabled = copyBoolAttribute(element, kAXEnabledAttribute)
        let editableAttr = copyBoolAttribute(element, "AXEditable")
        let settable = isAttributeSettable(element, kAXSelectedTextAttribute) || isAttributeSettable(element, kAXValueAttribute)
        let domClasses = copyStringArrayAttribute(element, "AXDOMClassList")
        let domIdentifier = copyStringAttribute(element, "AXDOMIdentifier")
        let ancestorInfo = inspectEditableAncestors(element, stopAt: window)
        let clawChatField = target.editorHost == "clawchat" && window.map {
            NativeTextDelivery.isClawChatFieldEditor(element, window: $0)
        } == true

        return evaluateEditability(
            bundle: bundle,
            editorHost: target.editorHost,
            role: role,
            readOnly: readOnly,
            enabled: enabled,
            editableAttr: editableAttr,
            settable: settable,
            domClasses: domClasses,
            domIdentifier: domIdentifier,
            hasEditableAncestor: ancestorInfo.hasEditableAncestor,
            ancestorIsTextArea: ancestorInfo.ancestorIsTextArea,
            ancestorBlocked: ancestorInfo.blocked,
            isClawChatFieldEditor: clawChatField
        )
    }

    /// 纯逻辑可编辑性判定（可被单元测试直接覆盖所有宿主与安全边界）。
    static func evaluateEditability(bundle: String,
                                    editorHost: String?,
                                    role: String,
                                    readOnly: Bool?,
                                    enabled: Bool?,
                                    editableAttr: Bool?,
                                    settable: Bool,
                                    domClasses: [String],
                                    domIdentifier: String?,
                                    hasEditableAncestor: Bool,
                                    ancestorIsTextArea: Bool,
                                    ancestorBlocked: Bool,
                                    isClawChatFieldEditor: Bool) -> Editability {
        if terminalBundleIDs.contains(bundle.lowercased()) {
            return Editability(editable: false, allowsLineBreaks: false, reason: "terminal_app")
        }
        if role == "AXTerminal" || domClasses.contains(where: { $0.lowercased().contains("xterm") }) {
            return Editability(editable: false, allowsLineBreaks: false, reason: "embedded_terminal")
        }
        if enabled == false {
            return Editability(editable: false, allowsLineBreaks: false, reason: "disabled")
        }
        if readOnly == true {
            return Editability(editable: false, allowsLineBreaks: false, reason: "readonly")
        }
        if ancestorBlocked {
            return Editability(editable: false, allowsLineBreaks: false, reason: "ancestor_blocked")
        }

        let isEditableRole = editableRoles.contains(role)
        let editable = isEditableRole || editableAttr == true || settable || hasEditableAncestor
        guard editable else {
            return Editability(editable: false, allowsLineBreaks: false, reason: "not_editable_\(role)")
        }

        // 多行判断：单行输入控件默认禁换行，保护地址栏/搜索框；富文本与 TextArea 允许换行。
        var allowsLineBreaks: Bool
        if role == kAXTextFieldRole || role == kAXComboBoxRole || role == "AXSearchField" {
            allowsLineBreaks = ancestorIsTextArea || isClawChatFieldEditor
        } else if role == kAXTextAreaRole || ancestorIsTextArea || editableAttr == true {
            allowsLineBreaks = true
        } else {
            allowsLineBreaks = true
        }

        // Codex 保持原有约束：仅明确对话编辑器允许换行。
        if editorHost == "codex" {
            allowsLineBreaks = NativeTextDelivery.isWebComposer(classes: domClasses, identifier: domIdentifier)
        } else if editorHost == "clawchat" {
            allowsLineBreaks = isClawChatFieldEditor
        }

        return Editability(editable: true, allowsLineBreaks: allowsLineBreaks, reason: "ok")
    }

    // MARK: - 稳定性校验与写回确认

    private static func verifyAnchorAndSelection(pid: pid_t, app: AXUIElement,
                                                 element: AXUIElement, window: AXUIElement?,
                                                 initialText: String, initialRange: NSRange?) -> Bool {
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }

        if let window, let currentWindow = NativeTextDelivery.node(app, kAXFocusedWindowAttribute),
           !CFEqual(window, currentWindow) {
            return false
        }

        // 检查焦点仍在原输入框（兼容系统焦点停在窗口/WebArea，或微信 Qt 仅系统焦点有效的情况）。
        let sysFocus = EditWatcher.focused()
        let appFocus = NativeTextDelivery.node(app, kAXFocusedUIElementAttribute)
        let focusOK = matchesFocus(candidate: sysFocus, element: element, window: window)
            || matchesFocus(candidate: appFocus, element: element, window: window)
        guard focusOK else { return false }

        guard let current = readSelection(of: element) else { return false }
        guard current.text == initialText else { return false }
        if let initialRange, let currentRange = current.range, currentRange != initialRange {
            return false
        }
        return true
    }

    private static func verifyWritten(pid: pid_t, app: AXUIElement,
                                      element: AXUIElement, window: AXUIElement?,
                                      originalText: String, initialRange: NSRange?,
                                      writtenText: String) -> Bool {
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let sysFocus = EditWatcher.focused()
        let appFocus = NativeTextDelivery.node(app, kAXFocusedUIElementAttribute)
        guard matchesFocus(candidate: sysFocus, element: element, window: window)
            || matchesFocus(candidate: appFocus, element: element, window: window) else { return false }

        // 若选区仍然高亮且原文丝毫未动，说明宿主很可能忽略了粘贴。
        if let current = readSelection(of: element) {
            if current.text == originalText && (initialRange == nil || current.range == initialRange) {
                return false
            }
        }
        // 粘贴替换后选区通常会折叠为光标（长度 0）。若能读到 AXValue 且包含新文本则直接确认；
        // 若 AXValue 不可靠（如多段富文本），选区已折叠且焦点仍在原框同样可视为已提交生效。
        if let value = EditWatcher.value(element), value.contains(writtenText) {
            return true
        }
        if let range = EditWatcher.selection(element) {
            return range.length == 0
        }
        return copySelectedText(element)?.isEmpty != false
    }

    private static func matchesFocus(candidate: AXUIElement?, element: AXUIElement, window: AXUIElement?) -> Bool {
        guard let candidate else { return false }
        if CFEqual(candidate, element) { return true }
        if let window, CFEqual(candidate, window) { return true }
        // 富文本焦点有时在容器（AXWebArea / AXTextArea）与内部子节点之间切换
        let role = EditWatcher.role(candidate)
        if role == "AXWebArea" || editableRoles.contains(role) {
            if isAncestor(candidate, of: element, stopAt: window) || isAncestor(element, of: candidate, stopAt: window) {
                return true
            }
        }
        return false
    }

    // MARK: - AX 辅助查询

    private static func copySelectedText(_ element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &ref) == .success,
           let text = ref as? String, !text.isEmpty {
            return text
        }
        // 部分富文本编辑器焦点落在内部子节点（AXStaticText / AXGroup），AXSelectedText 挂在父级可编辑容器上。
        var current = NativeTextDelivery.node(element, kAXParentAttribute)
        for _ in 0..<4 {
            guard let el = current else { break }
            let role = EditWatcher.role(el)
            if role == kAXWindowRole || role == "AXWebArea" { break }
            if editableRoles.contains(role) || copyBoolAttribute(el, "AXEditable") == true {
                var parentRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &parentRef) == .success,
                   let text = parentRef as? String, !text.isEmpty {
                    return text
                }
            }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
        }
        return nil
    }

    private static func copyMarkerRangeSelectedText(from start: AXUIElement) -> String? {
        var current: AXUIElement? = start
        for _ in 0..<6 {
            guard let el = current else { break }
            var markerRange: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
               let markerRange {
                var textRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, "AXStringForTextMarkerRange" as CFString, markerRange, &textRef) == .success,
                   let text = textRef as? String, !text.isEmpty {
                    return text
                }
            }
            let role = EditWatcher.role(el)
            if role == kAXWindowRole { break }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
            if let next = current { AXUIElementSetMessagingTimeout(next, 0.12) }
        }
        return nil
    }

    private static func copyCharacterCount(_ element: AXUIElement) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.intValue
    }

    private static func copyBoolAttribute(_ element: AXUIElement, _ key: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success else { return nil }
        return ref as? Bool
    }

    private static func copyStringAttribute(_ element: AXUIElement, _ key: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func copyStringArrayAttribute(_ element: AXUIElement, _ key: String) -> [String] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &ref) == .success else { return [] }
        return ref as? [String] ?? []
    }

    private static func isAttributeSettable(_ element: AXUIElement, _ key: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &settable) == .success && settable.boolValue
    }

    private static func isTerminalElementOrAncestor(_ start: AXUIElement) -> Bool {
        var current: AXUIElement? = start
        for _ in 0..<5 {
            guard let el = current else { break }
            let role = EditWatcher.role(el)
            if role == "AXTerminal" { return true }
            let classes = copyStringArrayAttribute(el, "AXDOMClassList")
            if classes.contains(where: { $0.lowercased().contains("xterm") }) { return true }
            if role == kAXWindowRole { break }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
            if let next = current { AXUIElementSetMessagingTimeout(next, 0.08) }
        }
        return false
    }

    private static func inspectEditableAncestors(_ start: AXUIElement, stopAt window: AXUIElement?) -> (hasEditableAncestor: Bool, ancestorIsTextArea: Bool, blocked: Bool) {
        var current = NativeTextDelivery.node(start, kAXParentAttribute)
        var hasEditable = false
        var isTextArea = false
        for _ in 0..<6 {
            guard let el = current else { break }
            if let window, CFEqual(el, window) { break }
            AXUIElementSetMessagingTimeout(el, 0.08)
            let role = EditWatcher.role(el)
            if role == kAXWindowRole { break }
            if role == "AXTerminal" || EditWatcher.isSecure(el) {
                return (false, false, true)
            }
            if copyBoolAttribute(el, "AXReadOnly") == true || copyBoolAttribute(el, kAXEnabledAttribute) == false {
                return (false, false, true)
            }
            if editableRoles.contains(role) || copyBoolAttribute(el, "AXEditable") == true {
                hasEditable = true
                if role == kAXTextAreaRole || copyBoolAttribute(el, "AXEditable") == true {
                    isTextArea = true
                }
            }
            if role == "AXWebArea" { break }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
        }
        return (hasEditable, isTextArea, false)
    }

    private static func hasWebAreaAncestor(_ start: AXUIElement, stopAt window: AXUIElement?) -> Bool {
        if EditWatcher.role(start) == "AXWebArea" { return true }
        var current = NativeTextDelivery.node(start, kAXParentAttribute)
        for _ in 0..<12 {
            guard let el = current else { break }
            if let window, CFEqual(el, window) { break }
            let role = EditWatcher.role(el)
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole { break }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
        }
        return false
    }

    private static func isAncestor(_ ancestor: AXUIElement, of child: AXUIElement, stopAt window: AXUIElement?) -> Bool {
        var current = NativeTextDelivery.node(child, kAXParentAttribute)
        for _ in 0..<12 {
            guard let el = current else { break }
            if CFEqual(el, ancestor) { return true }
            if let window, CFEqual(el, window) { break }
            if EditWatcher.role(el) == kAXWindowRole { break }
            current = NativeTextDelivery.node(el, kAXParentAttribute)
        }
        return false
    }

    private static func diagnostics(bundle: String, target: PasteTarget, element: AXUIElement,
                                    range: NSRange?, reading: Reading?, reason: String,
                                    allowValueRead: Bool = true) -> String {
        let role = EditWatcher.role(element)
        let hasWin = NativeTextDelivery.node(element, kAXWindowAttribute) != nil
        let rangeStr = range.map { "\($0.location):\($0.length)" } ?? "nil"
        let selLen = reading?.text.utf16.count ?? 0
        let valLen = allowValueRead ? (EditWatcher.value(element)?.utf16.count ?? -1) : -2
        let settable = isAttributeSettable(element, kAXSelectedTextAttribute)
        return "bundle=\(bundle) host=\(target.editorHost ?? "nil") role=\(role) hasWin=\(hasWin) range=\(rangeStr) selLen=\(selLen) valLen=\(valLen) axSet=\(settable) reason=\(reason)"
    }
}
