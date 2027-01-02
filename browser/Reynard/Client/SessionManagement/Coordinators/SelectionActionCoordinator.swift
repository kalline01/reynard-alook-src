//
//  SelectionActionCoordinator.swift
//  Reynard
//
//  Created by Minh Ton on 16/6/26.
//

import GeckoView

@MainActor
protocol SelectionActionPresenting {
    func show(_ request: SelectionActionRequest, for session: GeckoSession)
    func hide(for session: GeckoSession)
    func showMagnifier(for session: GeckoSession, at point: CGPoint)
    func hideMagnifier(for session: GeckoSession)
}

@MainActor
final class SelectionActionCoordinator: SelectionActionDelegate {
    private let presenter: SelectionActionPresenting
    
    init(presenter: SelectionActionPresenting) {
        self.presenter = presenter
    }
    
    func onShowSelectionAction(session: GeckoSession, request: SelectionActionRequest) {
        presenter.show(request, for: session)
    }
    
    func onHideSelectionAction(session: GeckoSession) {
        onHideSelectionAction(session: session, reason: nil)
    }
    
    func onHideSelectionAction(session: GeckoSession, reason: String?) {
        presenter.hide(for: session)
        // Gecko dispatches ShowMagnifier before HideSelectionAction for
        // "presscaret"; keep the loupe alive for that reason.
        if reason != "presscaret" {
            presenter.hideMagnifier(for: session)
        }
    }
    
    func onShowMagnifier(session: GeckoSession, point: CGPoint) {
        presenter.showMagnifier(for: session, at: point)
    }
    
    func onHideMagnifier(session: GeckoSession) {
        presenter.hideMagnifier(for: session)
    }
}
