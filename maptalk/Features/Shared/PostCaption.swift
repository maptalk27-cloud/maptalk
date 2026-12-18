import Foundation

/// A caption is authored text, never a generated media or visibility label.
enum PostCaption {
    /// A display fallback only; never save the date into the authored title.
    static func displayTitle(_ title: String?, createdAt: Date) -> String {
        visibleText(title) ?? createdAt.formatted(.dateTime.month(.abbreviated).day())
    }

    static func visibleText(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
