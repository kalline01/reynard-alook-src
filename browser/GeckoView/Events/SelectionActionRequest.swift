//
//  SelectionActionRequest.swift
//  Reynard
//
//  Created by Minh Ton on 16/6/26.
//

import CoreGraphics
import Foundation

public struct SelectionActionRequest {
    public let actionId: String
    public let actions: [String]
    public let selection: String
    public let editable: Bool
    public let clientRect: CGRect
}

public enum SelectionActionCommand {
    public static let copy = "org.mozilla.geckoview.COPY"
    public static let selectAll = "org.mozilla.geckoview.SELECT_ALL"
}

/// State of a non-editable page selection reported by Gecko while the
/// AccessibleCaret selection handles are on screen.
public struct PageSelectionState {
    /// Selection bounding rect in widget device pixels (same space as
    /// `SelectionActionRequest.clientRect`).
    public let clientRect: CGRect?
    /// True while a non-editable page selection/caret is active.
    public let active: Bool
    /// Reason reported by Gecko's `mozcaretstatechanged` event, e.g.
    /// "updateposition", "presscaret", "releasecaret", "invisibleselection".
    public let reason: String
    /// Touch point reported by Gecko for press events, in CSS pixels.
    public let pressPoint: CGPoint
}
