import SwiftUI

/// The organizer acts on one concrete Post, never a pin or the contents of a folder.
struct MapPostDeletionTarget: Identifiable {
    let id: UUID
    let title: String

    init(_ record: MapEditablePostRecord) {
        id = record.id
        title = String(record.notebookDisplayTitle.prefix(80))
    }
}

struct MapPostRemoveButton: View {
    let title: String
    let recordID: UUID
    let action: () -> Void

    var body: some View {
        Control(title: "Delete \(title)", recordID: recordID, action: action)
            .frame(width: 32, height: 32)
    }

    // A real control lets the map distinguish this tap from starting a pin drag.
    private struct Control: UIViewRepresentable {
        let title: String
        let recordID: UUID
        let action: () -> Void

        final class Coordinator {
            var action: () -> Void
            init(_ action: @escaping () -> Void) { self.action = action }
            @objc func pressed() { action() }
        }
        func makeCoordinator() -> Coordinator { Coordinator(action) }
        func makeUIView(context: Context) -> UIButton {
            let button = UIButton(type: .system)
            let disc = CALayer()
            disc.frame = CGRect(x: 7.5, y: 7.5, width: 17, height: 17)
            disc.cornerRadius = 8.5
            disc.backgroundColor = UIColor(white: 0.97, alpha: 1).cgColor
            disc.borderWidth = 0.5
            disc.borderColor = UIColor(white: 0, alpha: 0.15).cgColor
            let stroke = CALayer()
            stroke.frame = CGRect(x: 4.5, y: 7.5, width: 8, height: 2)
            stroke.cornerRadius = 1
            stroke.backgroundColor = UIColor(white: 0.23, alpha: 1).cgColor
            disc.addSublayer(stroke)
            button.layer.addSublayer(disc)
            button.addTarget(context.coordinator, action: #selector(Coordinator.pressed), for: .touchUpInside)
            return button
        }
        func updateUIView(_ button: UIButton, context: Context) {
            context.coordinator.action = action
            button.accessibilityLabel = title
            button.accessibilityIdentifier = "maptalk.organizer.delete.\(recordID.uuidString)"
        }
    }
}

enum MapPostConfirmation {
    case delete(MapPostDeletionTarget)
    case discard
    case share(UUID, hasBubbles: Bool)

    var copy: (title: String, message: String, confirm: String, cancel: String, role: ButtonRole?) {
        switch self {
        case .delete(let entry):
            ("Delete this Post?", "“\(entry.title)” will be deleted, including any shared version. Other Posts won’t change.",
             "Delete Post", "Cancel", .destructive)
        case .discard:
            ("Discard changes?", "Your original Post won’t change.", "Discard Changes", "Keep Editing", .destructive)
        case .share(_, let hasBubbles):
            ("Share with friends?", hasBubbles ? "Friends will be able to see this Post and its Bubbles." : "Friends will be able to see this Post.",
             "Share", "Cancel", nil)
        }
    }
}

struct MapPostPrompt: ViewModifier {
    @Binding var target: MapPostConfirmation?
    var keepEditing: () -> Void = {}
    let perform: @MainActor (MapPostConfirmation) async throws -> Void
    @State private var isPerforming = false
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .alert(target?.copy.title ?? "", isPresented: Binding(
                get: { target != nil }, set: { if !$0 { target = nil } }
            ), presenting: target) { item in
                Button(item.copy.confirm, role: item.copy.role) {
                    guard !isPerforming else { return }
                    isPerforming = true
                    Task { @MainActor in
                        defer { isPerforming = false }
                        do { try await perform(item) }
                        catch is CancellationError { }
                        catch { errorMessage = error.localizedDescription }
                    }
                }
                Button(item.copy.cancel, role: .cancel) {
                    if case .discard = item { keepEditing() }
                }
            } message: { Text($0.copy.message) }
            .alert("Couldn’t update this Post", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "Try again in a moment.") }
    }
}
