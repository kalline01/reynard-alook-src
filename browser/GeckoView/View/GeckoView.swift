//
//  GeckoView.swift
//  Reynard
//
//  Created by Minh Ton on 1/2/26.
//

import ObjectiveC.runtime
import UIKit

public class GeckoView: UIView {
    private weak var engineView: UIView?

    public weak var interactionDelegate: GeckoViewInteractionDelegate? {
        didSet {
            session?.window?.setInteractionDelegate(interactionDelegate)
        }
    }
    
    public weak var keyCommandDelegate: GeckoViewKeyCommandDelegate? {
        didSet {
            session?.window?.setKeyCommandDelegate(keyCommandDelegate)
        }
    }
    
    public var session: GeckoSession? {
        didSet {
            oldValue?.window?.setInteractionDelegate(nil)
            oldValue?.window?.setKeyCommandDelegate(nil)
            embedSessionView()
            session?.window?.setInteractionDelegate(interactionDelegate)
            session?.window?.setKeyCommandDelegate(keyCommandDelegate)
        }
    }

    /// True while the web content is in a text interaction (selection drag,
    /// caret drag, loupe, handle drag) or already holds a non-empty selection.
    /// Used by the anywhere-swipe-back gesture so dragging a text selection
    /// does not trigger back navigation.
    public var hasActiveTextInteraction: Bool {
        guard let engineView else { return false }
        return GeckoTextSelectionSync.isInteractingWithText(engineView)
            || GeckoTextSelectionSync.hasTextSelection(engineView)
    }
    
    public override init(frame: CGRect) {
        super.init(frame: frame)
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
    
    deinit {
        session?.window?.setInteractionDelegate(nil)
        session?.window?.setKeyCommandDelegate(nil)
    }
    
    public func setContentTranslation(_ translation: CGPoint, clipTop: CGFloat) {
        session?.window?.setContentTranslation(translation, clipTop: clipTop)
    }
    
    private func embedSessionView() {
        engineView = nil
        subviews.forEach { $0.removeFromSuperview() }
        
        guard let session else {
            return
        }
        
        guard let window = session.window else {
            NSLog("GeckoView: session window is unavailable during assignment")
            return
        }
        
        guard let engineView = window.view() else {
            NSLog("GeckoView: session window has no view!")
            return
        }
        
        if engineView.superview != nil {
            fatalError("attempt to assign GeckoSession to multiple GeckoView instances")
        }
        
        engineView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(engineView)
        self.engineView = engineView
        
        NSLayoutConstraint.activate([
            engineView.topAnchor.constraint(equalTo: topAnchor),
            engineView.leadingAnchor.constraint(equalTo: leadingAnchor),
            engineView.bottomAnchor.constraint(equalTo: bottomAnchor),
            engineView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        
        GeckoTextSelectionSync.install(on: engineView)
        GeckoTextSelectionSync.attachHUD(to: self)
        
        setNeedsLayout()
        layoutIfNeeded()
    }
}

/// Keeps UIKit's own selection model (UITextSelection) in sync with Gecko's
/// selection after Gecko-driven caret moves (space bar trackpad cursor drag,
/// arrow-key commands, programmatic selection changes), so the native caret
/// is redrawn at the new position immediately instead of staying behind.
final class GeckoTextSelectionSync {
    private static var installedClass: AnyClass?
    private static weak var hudLabel: UILabel?
    private static var hudHideWorkItem: DispatchWorkItem?
    private static var pendingViews = NSHashTable<UIView>.weakObjects()
    private static var moveLeftCount = 0
    private static var moveRightCount = 0
    private static var setSelectionCount = 0
    private static var geometryCount = 0
    private static var syncCount = 0
    private static var staleCount = 0
    private static var lastStatus = "idle"

    static func isInteractingWithText(_ view: UIView) -> Bool {
        let sel = NSSelectorFromString("isInteractingWithText")
        guard view.responds(to: sel) else { return false }
        typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(view.method(for: sel), to: BoolFn.self)(view, sel)
    }

    static func hasTextSelection(_ view: UIView) -> Bool {
        guard let input = view as? UITextInput,
              let range = input.selectedTextRange else {
            return false
        }
        return !range.isEmpty
    }

    static func install(on view: UIView) {
        guard let cls: AnyClass = object_getClass(view) else { return }
        if installedClass === cls { return }
        installedClass = cls

        let moveNames = [
            "_moveLeft:withHistory:",
            "_moveRight:withHistory:",
            "_moveUp:withHistory:",
            "_moveDown:withHistory:",
        ]
        for name in moveNames {
            let sel = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(cls, sel) else { continue }
            typealias MoveFn = @convention(c) (AnyObject, Selector, Bool, AnyObject?) -> Unmanaged<AnyObject>?
            let original = unsafeBitCast(method_getImplementation(method), to: MoveFn.self)
            let isBackward = name.contains("Left") || name.contains("Up")
            let block: @convention(block) (AnyObject, Bool, AnyObject?) -> AnyObject? = { target, extending, history in
                let result = original(target, sel, extending, history)
                if isBackward {
                    moveLeftCount += 1
                } else {
                    moveRightCount += 1
                }
                if let targetView = target as? UIView {
                    scheduleResync(targetView)
                }
                showHUD()
                return result?.takeUnretainedValue()
            }
            method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self)))
        }

        let setSel = NSSelectorFromString("setSelectedTextRange:")
        if let method = class_getInstanceMethod(cls, setSel) {
            typealias SetFn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: SetFn.self)
            let block: @convention(block) (AnyObject, AnyObject?) -> Void = { target, range in
                original(target, setSel, range)
                setSelectionCount += 1
                if let targetView = target as? UIView {
                    scheduleResync(targetView)
                }
                showHUD()
            }
            method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self)))
        }

        let geo = NSSelectorFromString("selectionGeometryChanged")
        if let method = class_getInstanceMethod(cls, geo) {
            typealias GeoFn = @convention(c) (AnyObject, Selector) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: GeoFn.self)
            let block: @convention(block) (AnyObject) -> Void = { target in
                original(target, geo)
                geometryCount += 1
                if let targetView = target as? UIView {
                    scheduleResync(targetView)
                }
            }
            method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(block, to: AnyObject.self)))
        }
    }

    private static func scheduleResync(_ view: UIView) {
        if pendingViews.contains(view) { return }
        pendingViews.add(view)
        DispatchQueue.main.async {
            pendingViews.remove(view)
            resync(view)
        }
    }

    private static func resync(_ view: UIView) {
        guard view.isFirstResponder,
              let input = view as? UITextInput,
              let freshRange = input.selectedTextRange else {
            return
        }
        if isInteractingWithText(view) {
            lastStatus = "skip:interacting"
            return
        }
        if let marked = input.markedTextRange, !marked.isEmpty {
            lastStatus = "skip:marked"
            return
        }

        let freshStart = input.offset(from: input.beginningOfDocument, to: freshRange.start)
        let freshEnd = input.offset(from: input.beginningOfDocument, to: freshRange.end)

        guard let assistant = objectValue(view, "interactionAssistant"),
              let selection = textSelectionObject(assistant) else {
            lastStatus = "no-uitkit-selection"
            return
        }

        let setterSel = NSSelectorFromString("setSelectedRange:")
        if let current = objectValue(selection, "selectedRange") as? UITextRange {
            let currentStart = input.offset(from: input.beginningOfDocument, to: current.start)
            let currentEnd = input.offset(from: input.beginningOfDocument, to: current.end)
            if currentStart == freshStart, currentEnd == freshEnd {
                lastStatus = "ok \(freshStart)-\(freshEnd)"
                return
            }
            if !selection.responds(to: setterSel) {
                lastStatus = "stale-no-setter \(currentStart)-\(currentEnd) vs \(freshStart)-\(freshEnd)"
                showHUD()
                return
            }
            staleCount += 1
            lastStatus = "stale \(currentStart)-\(currentEnd) -> \(freshStart)-\(freshEnd)"
        } else if !selection.responds(to: setterSel) {
            lastStatus = "no-selection-range"
            showHUD()
            return
        }

        syncCount += 1
        call(selection, "setSelectedRange:", freshRange)
        call(selection, "setBase:", freshRange)
        call(selection, "setInitialExtent:", freshRange)
        call(selection, "selectionChanged")
        call(assistant, "selectionChanged")
        call(assistant, "notifyKeyboardSelectionChanged")
        if let selectionView = objectValue(assistant, "textSelectionView") {
            call(selectionView, "updateSelectionRects")
        }
        if let keyboardClass = NSClassFromString("UIKeyboardImpl"),
           let keyboard = classValue(keyboardClass, "activeInstance") {
            call(keyboard, "updateForChangedSelection")
        }
        showHUD()
    }

    private static func textSelectionObject(_ assistant: NSObject) -> NSObject? {
        if let controller = objectValue(assistant, "activeSelectionController"),
           let selection = objectValue(controller, "selection") {
            return selection
        }
        if let selectionView = objectValue(assistant, "textSelectionView"),
           let selection = objectValue(selectionView, "selection") {
            return selection
        }
        return nil
    }

    private static func objectValue(_ object: NSObject, _ name: String) -> NSObject? {
        let sel = NSSelectorFromString(name)
        guard object.responds(to: sel) else { return nil }
        return object.perform(sel)?.takeUnretainedValue() as? NSObject
    }

    private static func call(_ object: NSObject, _ name: String) {
        let sel = NSSelectorFromString(name)
        guard object.responds(to: sel) else { return }
        _ = object.perform(sel)
    }

    private static func call(_ object: NSObject, _ name: String, _ argument: AnyObject?) {
        let sel = NSSelectorFromString(name)
        guard object.responds(to: sel) else { return }
        _ = object.perform(sel, with: argument)
    }

    private static func classValue(_ cls: AnyClass, _ name: String) -> NSObject? {
        let sel = NSSelectorFromString(name)
        guard let meta = object_getClass(cls) else { return nil }
        let imp = class_getMethodImplementation(meta, sel)
        typealias ClassFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(imp, to: ClassFn.self)
        return fn(cls as AnyObject, sel)?.takeUnretainedValue() as? NSObject
    }

    static func attachHUD(to host: UIView) {
        if host.viewWithTag(0x5E1E) != nil { return }
        let label = UILabel()
        label.tag = 0x5E1E
        label.font = UIFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        label.textColor = .white
        label.backgroundColor = UIColor(white: 0.0, alpha: 0.62)
        label.numberOfLines = 0
        label.layer.cornerRadius = 5
        label.layer.masksToBounds = true
        label.isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 6),
            label.topAnchor.constraint(equalTo: host.topAnchor, constant: 6),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
        ])
        hudLabel = label
    }

    private static func showHUD() {
        guard let label = hudLabel else { return }
        let line1 = "mvL \(moveLeftCount) mvR \(moveRightCount) set \(setSelectionCount) geo \(geometryCount)"
        let line2 = "sync \(syncCount) stale \(staleCount) | \(lastStatus)"
        presentHUD(" \(line1)\n \(line2) ", on: label)
    }

    /// Diagnostic overlay for the page selection state reported by Gecko
    /// (`GeckoView:PageSelectionState`). `rect` is in widget device pixels.
    static func showPageSelectionState(_ state: PageSelectionState) {
        guard let label = hudLabel else { return }
        var text = " sel 0 \(state.reason) "
        if state.active {
            if let rect = state.clientRect {
                text = " sel 1 \(state.reason) @\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)) p\(Int(state.pressPoint.x)),\(Int(state.pressPoint.y)) "
            } else {
                text = " sel 1 \(state.reason) @- p\(Int(state.pressPoint.x)),\(Int(state.pressPoint.y)) "
            }
        }
        presentHUD(text, on: label)
    }

    private static func presentHUD(_ text: String, on label: UILabel) {
        label.text = text
        label.isHidden = false
        label.superview?.bringSubviewToFront(label)
        hudHideWorkItem?.cancel()
        let item = DispatchWorkItem { label.isHidden = true }
        hudHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: item)
    }
}