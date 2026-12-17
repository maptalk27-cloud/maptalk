#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Compare the existing tab with both audiences of the simple profile.
/// The separately installed bundle uses demo storage, never BackendStore.
struct MyMapLayoutComparisonPreview: View {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("--mymap-layout-comparison") ||
        Bundle.main.bundleIdentifier == "dev.mapflick.MyMapCompare"
    }

    @State private var environment = AppEnvironment.bootstrap()
    private enum Layout: Hashable { case original, friend, owner }
    @State private var layout: Layout = ProcessInfo.processInfo.arguments.contains("--compare-friend") ? .friend : .owner

    var body: some View {
        VStack(spacing: 0) {
            if !ProcessInfo.processInfo.arguments.contains("--compare-fullscreen") {
                comparisonPicker
                Divider()
            }
            switch layout {
            case .original:
                PersonalProfileView(environment: environment)
            case .friend:
                PersonalProfileView(environment: environment, presentation: .friendPreview(onBack: { layout = .owner }))
            case .owner:
                PersonalProfileView(environment: environment, presentation: .simpleOwner(onPreviewFriend: { layout = .friend }))
            }
        }
        .appEnvironment(environment)
        .tint(.primary)
    }

    private var comparisonPicker: some View {
        VStack(spacing: 6) {
                HStack {
                    Text("MyMap 对照").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("示例内容 · 仅模拟器")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Picker("页面版本", selection: $layout) {
                    Text("A · 现有版").tag(Layout.original)
                    Text("B · 朋友看我").tag(Layout.friend)
                    Text("C · 我的新版").tag(Layout.owner)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("mymap-comparison.layout")
        }
        .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 8)
    }
}
#endif
