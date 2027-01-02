//
//  SelectionActionDelegate.swift
//  Reynard
//
//  Created by Minh Ton on 26/5/26.
//

import Foundation

// MARK: - Selection Action Delegate

public protocol SelectionActionDelegate: AnyObject {
    @MainActor
    func onShowSelectionAction(session: GeckoSession, request: SelectionActionRequest)
    @MainActor
    func onHideSelectionAction(session: GeckoSession)
    @MainActor
    func onHideSelectionAction(session: GeckoSession, reason: String?)
    @MainActor
    func onShowMagnifier(session: GeckoSession, point: CGPoint)
    @MainActor
    func onHideMagnifier(session: GeckoSession)
}

public extension SelectionActionDelegate {
    @MainActor
    func onShowSelectionAction(session: GeckoSession, request: SelectionActionRequest) {}
    
    @MainActor
    func onHideSelectionAction(session: GeckoSession) {}
    @MainActor
    func onHideSelectionAction(session: GeckoSession, reason: String?) {
        onHideSelectionAction(session: session)
    }
    @MainActor
    func onShowMagnifier(session: GeckoSession, point: CGPoint) {}
    @MainActor
    func onHideMagnifier(session: GeckoSession) {}
}

// MARK: - Selection Action Events

private enum SelectionActionEvent: String, CaseIterable {
    case show = "GeckoView:ShowSelectionAction"
    case hide = "GeckoView:HideSelectionAction"
    case pageSelectionState = "GeckoView:PageSelectionState"
    case showMagnifier = "GeckoView:ShowMagnifier"
    case hideMagnifier = "GeckoView:HideMagnifier"
}

// MARK: - Selection Action Handler

func newSelectionActionHandler(_ session: GeckoSession) -> GeckoSessionHandler {
    GeckoSessionHandler(
        moduleName: "GeckoViewSelectionAction",
        events: SelectionActionEvent.allCases.map(\.rawValue),
        session: session
    ) { @MainActor session, delegate, type, message in
        guard let event = SelectionActionEvent(rawValue: type) else {
            throw GeckoHandlerError("unknown message \(type)")
        }
        
        let delegate = delegate as? SelectionActionDelegate
        switch event {
        case .show:
            guard let request = parseSelectionActionRequest(message) else {
                delegate?.onHideSelectionAction(session: session)
                return nil
            }
            delegate?.onShowSelectionAction(session: session, request: request)
            
        case .hide:
            delegate?.onHideSelectionAction(
                session: session,
                reason: message?["reason"] as? String
            )
            
        case .showMagnifier:
            if let point = parseMagnifierPoint(message?["screenPoint"] ?? nil) {
                delegate?.onShowMagnifier(session: session, point: point)
            }
            
        case .hideMagnifier:
            delegate?.onHideMagnifier(session: session)
            
        case .pageSelectionState:
            if let state = parsePageSelectionState(message) {
                if state.active {
                    session.pageSelectionState = state
                } else {
                    session.pageSelectionState = nil
                }
                GeckoTextSelectionSync.showPageSelectionState(state)
            }
        }
        
        return nil
    }
}
