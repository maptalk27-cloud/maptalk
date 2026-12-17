import SwiftUI
import UIKit

struct PostVideoReader {
    let id: UUID
    let surface: PostVideoSurface
}

extension EnvironmentValues {
    @Entry var postVideoReader: PostVideoReader? = nil
}

/// Owned by the authorized reader, not the application or the feed. Sharing
/// ends when the reader closes; only its selected single-video Post opts in.
struct PostVideoReaderScope: ViewModifier {
    let selectedPostID: UUID?
    @State private var surface = PostVideoSurface()

    func body(content: Content) -> some View {
        content.environment(\.postVideoReader, selectedPostID.map { PostVideoReader(id: $0, surface: surface) })
    }
}

/// Changing the sheet detent swaps layout trees. Reparent the existing
/// AVPlayerLayer itself so the incoming card keeps the decoded frame, player
/// clock and audio owner; never instantiate a second decoder for the handoff.
@MainActor
final class PostVideoSurface {
    typealias Renderer = ExperienceDetailView.LoopingVideoPlayerView.PlayerContainerView
    private var renderer: Renderer?
    private var currentPostID: UUID?
    private weak var host: UIView?

    func attach(to view: UIView, postID: UUID) {
        if currentPostID != postID { renderer?.cleanup() }
        currentPostID = postID
        let renderer = self.renderer ?? Renderer()
        self.renderer = renderer
        host = view
        if renderer.superview !== view {
            renderer.frame = view.bounds
            renderer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(renderer)
        }
    }

    func update(in view: UIView, postID: UUID, video: ExperienceDetailView.LoopingVideoPlayerView) {
        // An outgoing host may still receive SwiftUI updates after transfer.
        guard host === view, let renderer else { return }
        if currentPostID != postID { attach(to: view, postID: postID) }
        renderer.onReady = video.onReady
        renderer.configure(with: video.url, muted: video.isMuted, videoGravity: video.videoGravity)
        renderer.setPlaying(video.shouldPlay)
    }

    func detach(from view: UIView) {
        guard host === view else { return }
        host = nil
        renderer?.onReady = nil
        renderer?.setPlaying(false)
        renderer?.removeFromSuperview()
    }
}

struct ContinuingPostVideo: UIViewRepresentable {
    let video: ExperienceDetailView.LoopingVideoPlayerView
    let surface: PostVideoSurface
    let postID: UUID

    final class Host: UIView {
        var surface: PostVideoSurface?
    }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.isUserInteractionEnabled = false
        host.surface = surface
        surface.attach(to: host, postID: postID)
        return host
    }

    func updateUIView(_ host: Host, context: Context) {
        if host.surface !== surface {
            host.surface?.detach(from: host)
            host.surface = surface
            surface.attach(to: host, postID: postID)
        }
        surface.update(in: host, postID: postID, video: video)
    }

    static func dismantleUIView(_ host: Host, coordinator: ()) {
        host.surface?.detach(from: host)
        host.surface = nil
    }
}
