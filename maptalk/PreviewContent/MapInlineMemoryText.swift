import SwiftUI
import UIKit

/// One UTF-16 object-replacement character per bubble. The prose never holds a
/// display title or URL; editing a title cannot shift the user's selection.
struct MapInlineMemoryDocument: Equatable, Codable {
    static let token = "\u{FFFC}"
    private(set) var text: String
    private(set) var groups: [[UUID]]

    init(text: String = "", groups: [[UUID]] = []) {
        let parts = text.components(separatedBy: Self.token)
        var result = parts[0]
        var valid: [[UUID]] = []
        for (i, suffix) in parts.dropFirst().enumerated() {
            if groups.indices.contains(i), !groups[i].isEmpty {
                result += Self.token
                valid.append(groups[i])
            }
            result += suffix
        }
        self.text = result
        self.groups = valid
    }

    /// The server and older Post readers see plain caption text. One authored
    /// group is anchored between UTF-16 characters; equal offsets preserve
    /// order (two bubbles may sit beside one another).
    init(caption: String, inlineBubbles: [MapPostInlineBubble]) {
        let prose = caption as NSString
        var cursor = 0, value = ""
        var members: [[UUID]] = []
        for bubble in inlineBubbles {
            let i = bubble.offset
            guard !bubble.memberIds.isEmpty, i >= cursor, i <= prose.length,
                  i == prose.length || prose.rangeOfComposedCharacterSequence(at: i).location == i else { continue }
            value += prose.substring(with: NSRange(location: cursor, length: i - cursor))
                .replacingOccurrences(of: Self.token, with: "")
            value += Self.token
            members.append(bubble.memberIds)
            cursor = i
        }
        value += prose.substring(from: cursor).replacingOccurrences(of: Self.token, with: "")
        self.init(text: value, groups: members)
    }

    var plainCaption: String { text.replacingOccurrences(of: Self.token, with: "") }

    var inlineBubbles: [MapPostInlineBubble] {
        var offset = 0
        return zip(text.components(separatedBy: Self.token), groups).map { prefix, members in
            offset += prefix.utf16.count
            return MapPostInlineBubble(offset: offset, memberIds: members)
        }
    }

    /// A plain text field edits only the words, never the attachments. Leave
    /// anchors in unchanged text, slide suffix anchors with their words, and
    /// keep trailing attachments after the caption as the author types.
    func replacingPlainCaption(_ value: String) -> Self {
        let prose = value.replacingOccurrences(of: Self.token, with: "")
        guard !groups.isEmpty else { return Self(text: prose) }
        let previous = plainCaption
        guard !previous.utf16.elementsEqual(prose.utf16) else { return self }
        let old = previous as NSString, new = prose as NSString
        let common = min(old.length, new.length)
        var prefix = 0, suffix = 0
        while prefix < common, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        while suffix < common - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) {
            suffix += 1
        }
        let adjusted = inlineBubbles.map { bubble in
            let i = bubble.offset
            let target: Int
            if i == old.length { target = new.length }
            else if i <= prefix { target = i }
            else if i >= old.length - suffix { target = new.length - (old.length - i) }
            else { target = min(i, new.length - suffix) }
            var anchor = target
            if target > 0, target < new.length {
                let cluster = new.rangeOfComposedCharacterSequence(at: target)
                let left = cluster.location, right = NSMaxRange(cluster)
                anchor = target - left < right - target ? left : right
            }
            return MapPostInlineBubble(offset: anchor, memberIds: bubble.memberIds)
        }
        return Self(caption: prose, inlineBubbles: adjusted)
    }

    /// UIKit's selection and attachment ranges are in UTF-16, not Character offsets.
    /// An active selection means "after these words", never delete selected prose.
    func insertionOffset(for selection: NSRange) -> Int {
        let s = text as NSString
        let start = min(max(0, selection.location), s.length)
        let end = start + min(max(0, selection.length), s.length - start)
        guard end > 0, end < s.length else { return end }
        let cluster = s.rangeOfComposedCharacterSequence(at: end)
        return end == cluster.location ? end : NSMaxRange(cluster)
    }

    @discardableResult
    mutating func insert(_ ids: [UUID], at range: NSRange) -> Bool {
        guard !ids.isEmpty else { return false }
        let offset = insertionOffset(for: range)
        let s = text as NSString
        let i = s.substring(to: offset).components(separatedBy: Self.token).count - 1
        groups.insert(ids, at: i)
        text = s.replacingCharacters(in: NSRange(location: offset, length: 0), with: Self.token)
        return true
    }

    @discardableResult
    mutating func setGroup(_ ids: [UUID], at index: Int) -> Bool {
        guard groups.indices.contains(index) else { return false }
        if ids.isEmpty {
            let parts = text.components(separatedBy: Self.token)
            let offset = parts.prefix(index + 1).reduce(index) { $0 + $1.utf16.count }
            text = (text as NSString).replacingCharacters(in: NSRange(location: offset, length: 1), with: "")
            groups.remove(at: index)
        } else {
            groups[index] = ids
        }
        return true
    }

    private enum CodingKeys: String, CodingKey { case text, groups }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(text: try values.decode(String.self, forKey: .text),
                  groups: try values.decode([[UUID]].self, forKey: .groups))
    }
}

/// A UIKit editor so Insert Memory lives beside the *system* Cut/Copy/Paste
/// actions. Native text storage handles typing, selection, IME and undo.
struct MapInlineMemoryText: UIViewRepresentable {
    @Binding var document: MapInlineMemoryDocument
    var isEditable: Bool
    let bubbleLabel: ([UUID]) -> String
    let bubbleBadge: ([UUID], Bool, CGFloat) -> UIImage?
    let onInsert: (NSRange) -> Void
    let onBubble: (Int) -> Void
    var focus: Binding<Bool>?
    var textStyle: UIFont.TextStyle = .body
    var plainAlbumCaption = false
    var lineLimit: Int?
    var accessibilityID = "inline-memory.body"
    var accessibilityName = "Post body"
    var insertCommandTitle = "Insert Memory"
    var insertionAllowed = true
    var onProseTap: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(document: Binding<MapInlineMemoryDocument>, isEditable: Bool,
         bubbleLabel: @escaping ([UUID]) -> String = { $0.count == 1 ? "Memory" : "Memory · \($0.count)" },
         bubbleBadge: @escaping ([UUID], Bool, CGFloat) -> UIImage?,
         onInsert: @escaping (NSRange) -> Void, onBubble: @escaping (Int) -> Void) {
        _document = document
        self.isEditable = isEditable
        self.bubbleLabel = bubbleLabel
        self.bubbleBadge = bubbleBadge
        self.onInsert = onInsert
        self.onBubble = onBubble
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.tintColor = .label
        view.isScrollEnabled = false
        view.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.accessibilityIdentifier = accessibilityID
        view.accessibilityLabel = accessibilityName
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapBubble(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        // The notebook publishes several changes during one synchronous edit.
        // One render can still carry the pre-keystroke text. Replaying that
        // snapshot into UIKit resets the insertion point (or the IME range).
        if coordinator.writingToStore { return }
        if isEditable, view.isFirstResponder, let base = coordinator.unacknowledgedBase,
           document == base, coordinator.visible != base { return }
        coordinator.unacknowledgedBase = nil
        if view.isEditable != isEditable { view.isEditable = isEditable }
        let limit = isEditable ? 0 : (lineLimit ?? 0)
        if view.textContainer.maximumNumberOfLines != limit {
            view.textContainer.maximumNumberOfLines = limit
            view.textContainer.lineBreakMode = limit == 0 ? .byWordWrapping : .byTruncatingTail
            view.invalidateIntrinsicContentSize()
        }
        if let focus, let last = coordinator.focusRequested, last != focus.wrappedValue || (focus.wrappedValue && !view.isFirstResponder) {
            coordinator.focusRequested = focus.wrappedValue
            if isEditable, focus.wrappedValue, !view.isFirstResponder {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.window != nil, view.isEditable, focus.wrappedValue else { return }
                    view.becomeFirstResponder()
                }
            } else if view.isFirstResponder, !focus.wrappedValue { view.resignFirstResponder() }
        } else if let focus, coordinator.focusRequested == nil {
            coordinator.focusRequested = false
            if focus.wrappedValue {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.window != nil, view.isEditable, focus.wrappedValue else { return }
                    view.becomeFirstResponder()
                }
            }
        }
        let labels = document.groups.map(bubbleLabel)
        let changed = coordinator.visible != document
        let modeChanged = coordinator.editing != isEditable
        coordinator.editing = isEditable
        guard changed || coordinator.labels != labels || coordinator.scheme != scheme
                || coordinator.typeSize != dynamicTypeSize else {
            // Same inline attachments and line breaks; only their tap actions change.
            if modeChanged { coordinator.updateAccessibility(view) }
            return
        }
        // SwiftUI may update unrelated state while a Chinese/Japanese IME is
        // composing. Do not destroy its marked range by replacing attributedText.
        if view.markedTextRange != nil, view.isFirstResponder { return }
        let old = view.selectedRange
        let pending = coordinator.pending
        let matchesInsert = changed && pending.map { request in
            let s = request.document.text as NSString
            let expected = s.replacingCharacters(in: NSRange(location: request.offset, length: 0),
                                                  with: MapInlineMemoryDocument.token)
            return document.text == expected && document.groups.count == request.document.groups.count + 1
        } == true
        if changed { coordinator.pending = nil }
        coordinator.visible = document
        coordinator.labels = labels
        coordinator.scheme = scheme
        coordinator.typeSize = dynamicTypeSize
        let font = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: view.traitCollection)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        if plainAlbumCaption {
            // Set the empty editor's base font as well as its attributed runs. UIKit
            // otherwise has no run to inherit after deleting the final character.
            view.font = font
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            attrs[.paragraphStyle] = paragraph
        }
        let content = NSMutableAttributedString(string: "")
        for (i, part) in document.text.components(separatedBy: MapInlineMemoryDocument.token).enumerated() {
            if i > 0 {
                let ids = document.groups[i - 1]
                let badge = bubbleBadge(ids, scheme == .dark, max(1, view.traitCollection.displayScale))
                let attachment = MemoryAttachment(ids: ids, title: labels[i - 1],
                                                  font: font, dark: scheme == .dark, badge: badge)
                content.append(NSAttributedString(attachment: attachment))
            }
            content.append(NSAttributedString(string: part, attributes: attrs))
        }
        view.attributedText = content
        if matchesInsert, let pending {
            view.selectedRange = NSRange(location: pending.offset + 1, length: 0)
            if pending.focused, isEditable, !view.isFirstResponder {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.window != nil, view.isEditable else { return }
                    view.becomeFirstResponder()
                }
            }
        } else {
            let start = min(old.location, content.length)
            view.selectedRange = NSRange(location: start, length: min(old.length, content.length - start))
        }
        view.typingAttributes = attrs
        coordinator.updateAccessibility(view)
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // Give the empty prompt a real text-view hit area, not padding around
        // an otherwise tiny tappable view. Keep reader and populated sizes.
        let minimum: CGFloat = isEditable && (plainAlbumCaption || document.text.isEmpty) ? 44 : 32
        return CGSize(width: width, height: max(minimum, ceil(size.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: MapInlineMemoryText
        var visible: MapInlineMemoryDocument?
        var labels: [String] = []
        var scheme: ColorScheme?
        var typeSize: DynamicTypeSize?
        var editing: Bool?
        var focusRequested: Bool?
        var writingToStore = false
        var unacknowledgedBase: MapInlineMemoryDocument?
        var pending: (document: MapInlineMemoryDocument, offset: Int, focused: Bool)?
        init(_ parent: MapInlineMemoryText) { self.parent = parent }

        func textViewDidBeginEditing(_ textView: UITextView) {
            focusRequested = true
            if let focus = parent.focus, !focus.wrappedValue { focus.wrappedValue = true }
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            unacknowledgedBase = nil
            focusRequested = false
            if let focus = parent.focus, focus.wrappedValue { focus.wrappedValue = false }
        }

        func textViewDidChange(_ textView: UITextView) {
            let storage = textView.textStorage
            var groups: [[UUID]] = []
            var text = ""
            var foreign: [NSRange] = []
            let original = storage.string as NSString
            // Enumerate *characters*, not attribute runs. Typed text next to a
            // chip may inherit attributes; a raw pasted U+FFFC is not a memory.
            var cursor = 0
            while cursor < original.length {
                let rest = NSRange(location: cursor, length: original.length - cursor)
                let range = original.range(of: MapInlineMemoryDocument.token, options: .literal, range: rest)
                guard range.location != NSNotFound else { text += original.substring(from: cursor); break }
                text += original.substring(with: NSRange(location: cursor, length: range.location - cursor))
                if let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil)
                        as? MemoryAttachment, !attachment.ids.isEmpty {
                    groups.append(attachment.ids)
                    text += MapInlineMemoryDocument.token
                } else {
                    foreign.append(range)
                }
                cursor = NSMaxRange(range)
            }
            let new = MapInlineMemoryDocument(text: text, groups: groups)
            // Do not rerender on normal typing (it breaks IME and native undo).
            visible = foreign.isEmpty ? new : nil
            labels = new.groups.map(parent.bubbleLabel)
            pending = nil
            if parent.document != new {
                if unacknowledgedBase == nil { unacknowledgedBase = parent.document }
                writingToStore = true
                parent.document = new
                writingToStore = false
                // A rejected write (e.g. permission changed) isn't a stale echo.
                if parent.document != new { unacknowledgedBase = nil }
            }
            if !foreign.isEmpty && textView.markedTextRange == nil {
                // No state change is needed when the only edit was a pasted
                // external placeholder. Remove just that character in UIKit too.
                for r in foreign.reversed() { storage.deleteCharacters(in: r) }
                visible = new
            }
            updateAccessibility(textView)
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard parent.isEditable, parent.insertionAllowed else { return nil }
            let action = UIAction(title: parent.insertCommandTitle, image: UIImage(systemName: "bubble.left")) {
                [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.requestInsertion(range, view: textView)
            }
            return UIMenu(children: [action] + suggestedActions)
        }

        private func requestInsertion(_ range: NSRange, view: UITextView) {
            let doc = parent.document
            pending = (doc, doc.insertionOffset(for: range), view.isFirstResponder)
            parent.onInsert(range)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view as? UITextView else { return false }
            return (!parent.isEditable && parent.onProseTap != nil) || groupIndex(at: touch.location(in: view), in: view) != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc func tapBubble(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view as? UITextView else { return }
            if let i = groupIndex(at: tap.location(in: view), in: view) { parent.onBubble(i) }
            else if !parent.isEditable { parent.onProseTap?() }
        }

        private func groupIndex(at point: CGPoint, in view: UITextView) -> Int? {
            guard let p = view.closestPosition(to: point) else { return nil }
            let offset = view.offset(from: view.beginningOfDocument, to: p)
            let source = view.textStorage.string as NSString
            for i in [offset, offset - 1] where i >= 0 && i < source.length {
                guard source.character(at: i) == 0xFFFC,
                      view.textStorage.attribute(.attachment, at: i, effectiveRange: nil) is MemoryAttachment,
                      let start = view.position(from: view.beginningOfDocument, offset: i),
                      let end = view.position(from: start, offset: 1),
                      let range = view.textRange(from: start, to: end),
                      view.firstRect(for: range).insetBy(dx: -1, dy: -2).contains(point) else { continue }
                let index = source.substring(to: i).components(separatedBy: MapInlineMemoryDocument.token).count - 1
                if parent.document.groups.indices.contains(index) { return index }
            }
            return nil
        }

        func updateAccessibility(_ view: UITextView) {
            var actions: [UIAccessibilityCustomAction] = []
            if parent.isEditable, parent.insertionAllowed {
                actions.append(UIAccessibilityCustomAction(name: parent.insertCommandTitle) { [weak self, weak view] _ in
                    guard let self, let view else { return false }
                    self.requestInsertion(view.selectedRange, view: view)
                    return true
                })
            }
            for (i, label) in labels.enumerated() {
                let name = (parent.isEditable ? "Edit " : "Open ") + label
                actions.append(UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    guard let self, self.parent.document.groups.indices.contains(i) else { return false }
                    self.parent.onBubble(i)
                    return true
                })
            }
            view.accessibilityCustomActions = actions
            if parent.isEditable { view.accessibilityValue = nil }
            else {
                var spoken = ""
                for (i, part) in parent.document.text.components(separatedBy: MapInlineMemoryDocument.token).enumerated() {
                    if i > 0, labels.indices.contains(i - 1) { spoken += "[\(labels[i - 1])]" }
                    spoken += part
                }
                view.accessibilityValue = spoken
            }
        }
    }

    /// NSTextAttachment is one atomic character for UIKit's selection, delete
    /// and undo machinery, regardless of how many POIs live in this bubble.
    @objc(MapInlineMemoryChipAttachment)
    private final class MemoryAttachment: NSTextAttachment {
        let ids: [UUID]
        init(ids: [UUID], title: String, font: UIFont, dark: Bool, badge: UIImage?) {
            self.ids = ids
            super.init(data: nil, ofType: nil)
            accessibilityLabel = title
            if let badge {
                image = badge
                bounds = CGRect(origin: CGPoint(x: 0, y: floor((font.capHeight - badge.size.height) / 2)),
                                size: badge.size)
                return
            }
            let chipFont = UIFont.systemFont(ofSize: font.pointSize * 0.80, weight: .semibold)
            let ink = dark ? UIColor(red: 0.60, green: 0.94, blue: 0.83, alpha: 1)
                           : UIColor(red: 0.06, green: 0.36, blue: 0.30, alpha: 1)
            let fill = dark ? UIColor(red: 0.10, green: 0.25, blue: 0.22, alpha: 1)
                            : UIColor(red: 0.86, green: 0.95, blue: 0.91, alpha: 1)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: chipFont, .foregroundColor: ink, .paragraphStyle: style]
            let label = title as NSString
            let h = ceil(max(font.lineHeight, chipFont.lineHeight + 5))
            let iconWidth = ceil(chipFont.pointSize)
            let w = ceil(min(label.size(withAttributes: attrs).width, font.pointSize * 10) + iconWidth + 19)
            let size = CGSize(width: w, height: h)
            image = UIGraphicsImageRenderer(size: size).image { _ in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 0.6)
                fill.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2).fill()
                let symbol = UIImage(systemName: "bubble.left.fill")?.withTintColor(ink, renderingMode: .alwaysOriginal)
                symbol?.draw(in: CGRect(x: 7, y: (h - iconWidth) / 2, width: iconWidth, height: iconWidth))
                label.draw(in: CGRect(x: 11 + iconWidth, y: (h - chipFont.lineHeight) / 2,
                                      width: w - iconWidth - 17, height: ceil(chipFont.lineHeight)),
                           withAttributes: attrs)
            }
            bounds = CGRect(x: 0, y: floor(font.descender), width: w, height: h)
        }

        // No note or account IDs are published to the system pasteboard.
        // A deserialized foreign/pasted attachment is ignored by the editor.
        required init?(coder: NSCoder) { ids = []; super.init(coder: coder) }
    }
}
