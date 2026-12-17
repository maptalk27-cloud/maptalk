import SwiftUI

/// A heart is a write; the number is a read. Neither action changes the
/// selected Post, the current detent, or the identity of a playing video.
struct PostLikeControls: View {
    let postID: UUID
    var seed: PostLikeSummary?
    let demoIDs: [UUID]
    let tint: Color
    @Environment(\.appEnv) private var environment
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @State private var presentationID = UUID()
    @State private var showsPeople = false
    @State private var issue: String?

    var body: some View {
        let row = environment.postReactions.row(id: postID, seed: seed, demoIDs: demoIDs,
                                                me: environment.currentUser.id)
        let value = row.visible
        HStack(spacing: 0) {
            Button {
                Task {
                    do { try await row.toggle(backend: environment.backend) }
                    catch is CancellationError {}
                    catch { issue = error.localizedDescription }
                }
            } label: {
                Image(systemName: value?.liked == true ? "heart.fill" : "heart")
                    .font(.system(size: 19))
                    .foregroundStyle(value?.liked == true ? Color.pink : tint)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(value?.liked == true ? "Unlike post" : "Like post")
            .accessibilityValue(value.map { "\($0.count)" } ?? "")
            .accessibilityIdentifier("experience.real.toggle-like.\(postID.uuidString)")
            Button { showsPeople = true } label: {
                Text(value.map { ExperienceDetailView.formatCount($0.count) } ?? "–")
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .foregroundStyle(tint)
                    .padding(.leading, 6)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("View likes")
            .accessibilityValue(value.map { "\($0.count)" } ?? "")
            .accessibilityIdentifier("experience.real.likes.\(postID.uuidString)")
        }
        .buttonStyle(.plain)
        .fixedSize()
        .task(id: postID) { try? await row.refresh(backend: environment.backend) }
        .onChange(of: row.invalidated) { _, invalid in if invalid { showsPeople = false } }
        .onChange(of: postID) { _, _ in showsPeople = false; issue = nil }
        .onChange(of: showsPeople) { _, shown in childPresentationChanged?(presentationID, shown) }
        .sheet(isPresented: $showsPeople) {
            PostLikersSheet(row: row, demoIDs: demoIDs)
                .appEnvironment(environment)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .onDisappear { childPresentationChanged?(presentationID, false) }
        }
        .alert("Couldn’t update like", isPresented: .init(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }
}

private struct PostLikersSheet: View {
    let row: PostReaction
    let demoIDs: [UUID]
    @Environment(\.appEnv) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var people: [User] = []
    @State private var nextCursor: String?
    @State private var loaded = false
    @State private var loading = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(people) { person in
                    HStack(spacing: 12) {
                        UserAvatarView(user: person, size: 36)
                        Text(person.handle)
                    }
                }
                if let issue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                    Button("Try again") { Task { await load() } }
                } else if loading || !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else if people.isEmpty {
                    Text("No likes yet").foregroundStyle(.secondary)
                } else if nextCursor != nil {
                    Button("Show more") { Task { await load() } }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Likes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: row.id) { await load() }
        .onChange(of: row.invalidated) { _, invalid in if invalid { dismiss() } }
        // A list of real people belongs to this foreground read. Reopening
        // after a background interval always checks the current audience.
        .onChange(of: scenePhase) { _, phase in
            if !row.isDemo, phase == .background { dismiss() }
        }
    }

    private func load() async {
        guard !loading, !row.invalidated, !loaded || nextCursor != nil else { return }
        loading = true; issue = nil
        defer { loading = false }
        let me = environment.currentUser
        guard !row.isDemo else {
            var ids = demoIDs.filter { $0 != me.id }
            if row.visible?.liked == true { ids.insert(me.id, at: 0) }
            var seen = Set<UUID>()
            people = ids.filter { seen.insert($0).inserted }.compactMap { $0 == me.id ? me : environment.user(for: $0) }
            loaded = true
            return
        }
        guard let backend = environment.backend, backend.isActive else { return }
        do {
            guard backend.supportsPostLikes != false else {
                throw BackendClientError.message("Post likes aren’t available on this server yet.")
            }
            let page = try await backend.api.postLikers(row.id, cursor: nextCursor)
            try Task.checkCancellation()
            guard backend.isActive, !row.invalidated else { return }
            guard page.nextCursor == nil || page.nextCursor != nextCursor else {
                throw BackendClientError.message("Couldn’t load more likes.")
            }
            var ids = Set(people.map(\.id))
            people.append(contentsOf: page.items.filter {
                ($0.id == me.id || backend.canMessage($0.id)) && ids.insert($0.id).inserted
            }.map(\.user))
            nextCursor = page.nextCursor
            loaded = true
        } catch is CancellationError {} catch {
            if case let BackendClientError.http(status, _, _) = error, [401, 403, 404, 410].contains(status) {
                people = []; loaded = false; nextCursor = nil
            }
            issue = error.localizedDescription
        }
    }
}
