import SwiftUI

/// A shared contact card shows only the person identified by the link. It
/// does not load their archive, activity, contacts, suggested peers or map.
struct FriendContactCard: View {
    @ObservedObject var store: BackendStore
    let user: User
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.canMessage(user.id) {
                    VStack(alignment: .leading, spacing: 22) {
                        FriendPassIdentity(user: user, caption: "MapFlick ID")
                        FriendRelationshipAction(store: store, user: user, placement: .card)
                            .id(user.id)
                    }
                    .padding(18)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(20)
                } else {
                    Text("This friend card isn’t available.").foregroundStyle(.secondary).padding(20)
                }
            }
            .background(Color(.systemBackground))
            .navigationTitle("Friend card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
        }
        .tint(.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct FriendRelationshipAction: View {
    enum Placement { case profile, card }

    @ObservedObject var store: BackendStore
    let user: User
    let placement: Placement
    @Environment(\.scenePhase) private var phase
    @State private var available = false
    @State private var relation: BackendFriendshipState?
    @State private var busy = false
    @State private var failed = false
    @State private var unsupported = false
    @State private var issue: String?
    @State private var confirmRemoval = false
    @State private var refreshToken = 0

    @ViewBuilder private var control: some View {
        if available, let relation {
            let label = switch relation {
            case .none: ("Add friend", "person.badge.plus", "friend.add")
            case .incoming: ("Accept request", "person.badge.plus", "friend.accept")
            case .outgoing: ("Requested", "clock", "friend.requested")
            case .friends: ("Friends", "person.2", "friend.connected")
            }
            if relation == .friends || relation == .outgoing {
                Menu {
                    Button(role: .destructive) { confirmRemoval = true } label: {
                        Text(relation == .friends ? "Remove friend" : "Cancel request")
                    }
                } label: { actionLabel(label.0, icon: label.1, quiet: true) }
                .buttonStyle(.plain)
                .accessibilityIdentifier(label.2)
                .disabled(busy)
            } else {
                Button { perform(relation == .none ? .request : .accept) } label: {
                    actionLabel(label.0, icon: label.1, quiet: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(label.2)
                .disabled(busy)
                if placement == .card, relation == .incoming {
                    Button("Decline request") { confirmRemoval = true }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .disabled(busy)
                }
            }
        } else if placement == .card {
            if unsupported {
                Text("Friend requests aren’t available on this server yet.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if failed {
                Button("Try again") { refreshToken &+= 1 }
                    .font(.subheadline)
                    .accessibilityLabel("Friend options unavailable. Try again.")
            } else {
                ProgressView().accessibilityLabel("Loading friend card")
            }
        }
    }

    @ViewBuilder private func actionLabel(_ title: String, icon: String, quiet: Bool) -> some View {
        if placement == .profile {
            ProfileActionLabel(title: title, systemImage: icon, style: .quiet)
        } else {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(quiet ? Color.primary : Color(.systemBackground))
                .background(quiet ? Color(.systemBackground) : Color.primary, in: Capsule())
                .contentShape(Capsule())
        }
    }

    private var removalLabel: String {
        if relation == .friends { return "Remove friend" }
        if relation == .incoming { return "Decline request" }
        return "Cancel request"
    }
    private var removalQuestion: String {
        if relation == .friends { return "Remove @\(user.handle) from Friends?" }
        if relation == .incoming { return "Decline this friend request?" }
        return "Cancel this friend request?"
    }

    var body: some View {
        // A direct EmptyView with a .task may not be inserted at all. Give the
        // probe a stable, zero-width anchor; on old servers it adds no button.
        Group {
            if available && relation != nil || placement == .card {
                control
            } else {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .task(id: ReadKey(active: phase == .active && store.canMessage(user.id), token: refreshToken)) {
            guard phase == .active, store.canMessage(user.id) else { return }
            do {
                let supported = try await store.mutualFriendsAvailable()
                guard !Task.isCancelled, store.canMessage(user.id) else { return }
                available = supported
                unsupported = !supported
                guard supported else { failed = false; relation = nil; return }
                let value = try await store.friendship(user.id)
                try Task.checkCancellation()
                guard store.canMessage(user.id), !busy else { return }
                relation = value
                failed = false
            } catch {
                guard !Task.isCancelled, !busy else { return }
                unsupported = false; failed = true; relation = nil
            }
        }
        .confirmationDialog(removalQuestion, isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(removalLabel, role: .destructive) { perform(.remove) }
            Button("Keep", role: .cancel) {}
        }
        .alert("Friends", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }

    private struct ReadKey: Equatable { let active: Bool; let token: Int }
    private enum Action { case request, accept, remove }
    private func perform(_ action: Action) {
        guard !busy, store.canMessage(user.id) else { return }
        busy = true
        Task {
            defer { busy = false; refreshToken &+= 1 }
            do {
                switch action {
                case .request: try await store.requestFriend(peerID: user.id)
                case .accept: try await store.acceptFriend(user.id)
                case .remove: try await store.removeFriend(user.id)
                }
                // The next read is authoritative, including crossed requests
                // and generic acknowledgements. Never infer a friendship here.
                relation = nil
            } catch {
                guard !Task.isCancelled, store.canMessage(user.id) else { return }
                issue = "Couldn’t update this friendship. Try again."
            }
        }
    }
}
