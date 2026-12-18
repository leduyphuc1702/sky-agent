import SwiftUI

struct ComposerRootView: View {
    @ObservedObject var model: AppModel
    var onSizeChange: (CGSize) -> Void

    private var contentWidth: CGFloat {
        let base: CGFloat
        switch model.composer.form {
        case .collapsed: base = SkyMetrics.collapsedWidth
        case .expanded: base = SkyMetrics.expandedWidth
        case .orb: base = SkyMetrics.orbWidth
        }
        if let notice = model.notice, notice.actionTitle != nil, model.composer.form != .expanded {
            return max(base, 640)
        }
        return base
    }

    private var showsPlatter: Bool {
        if model.isReconnecting { return true }
        guard model.composer.form != .orb else { return false }
        return model.activityTitle != nil
    }

    var body: some View {
        VStack(spacing: SkyMetrics.platterGap) {
            if model.composer.form == .orb {
                VoiceOrbView(model: model)
            } else {
                GlassComposerView(model: model)
            }

            if showsPlatter {
                ActivityPlatterView(model: model)
            }

            if case .countdown(let seconds) = model.takeoverPhase {
                TakeoverCountdownPill(model: model, seconds: seconds)
            }

            if let notice = model.notice {
                GlassNoticePill(model: model, notice: notice)
            }
        }
        .frame(width: contentWidth)
        .animation(SkyMotion.glassMorph, value: model.composer.form)
        .animation(SkyMotion.platter, value: model.activityTitle)
        .animation(SkyMotion.notice, value: model.notice)
        .animation(SkyMotion.notice, value: model.takeoverPhase)
        .padding(20)
        .reportSize(onSizeChange)
    }
}
