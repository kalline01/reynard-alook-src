//
//  SelectionActionPresenter.swift
//  Reynard
//
//  Created by Minh Ton on 16/6/26.
//

import GeckoView
import QuartzCore
import UIKit

@MainActor
final class SelectionActionPresenter: SelectionActionPresenting {
    private var menuHosts: [ObjectIdentifier: SelectionActionMenuHostView] = [:]
    private var loupes: [ObjectIdentifier: SelectionLoupeView] = [:]
    private var snapshotRequestsInFlight = Set<ObjectIdentifier>()
    private var cachedSnapshot: CachedSelectionSnapshot?
    private let onMenuDismissed: (GeckoSession) -> Void
    private let onFindInPage: (GeckoSession, String) -> Void
    
    // MARK: - Lifecycle
    
    init(
        onMenuDismissed: @escaping (GeckoSession) -> Void,
        onFindInPage: @escaping (GeckoSession, String) -> Void
    ) {
        self.onMenuDismissed = onMenuDismissed
        self.onFindInPage = onFindInPage
        _ = Self.systemUIDismissalHook
    }
    
    func show(_ request: SelectionActionRequest, for session: GeckoSession) {
        // Non-editable page selections now use UIKit's native text interaction
        // and system edit menu. Presenting this custom menu host would take
        // first-responder status away from ChildView and deactivate the native
        // selection grabbers/loupe.
        guard request.editable == true,
              !request.selection.isEmpty,
              let targetView = session.engineView,
              let selectionRect = localRect(for: request.clientRect, in: targetView) else {
            existingMenuHost(for: session)?.hideMenu()
            return
        }
        
        let host = menuHost(for: session)
        host.present(
            on: targetView,
            session: session,
            actionId: request.actionId,
            anchorRect: selectionRect,
            selection: request.selection,
            actions: request.actions
        )
        
        // Prefetch a clean Gecko-only snapshot while the selection menu is
        // visible so the loupe can appear without waiting for a readback as
        // soon as the user grabs a handle.
        requestSnapshot(for: session)
    }
    
    func hide(for session: GeckoSession) {
        existingMenuHost(for: session)?.hideMenu()
    }
    
    func showMagnifier(for session: GeckoSession, at screenPoint: CGPoint) {
        guard let targetView = session.engineView,
              let window = targetView.window,
              targetView.bounds.width > 0,
              targetView.bounds.height > 0 else {
            return
        }
        
        let scale = window.screen.scale
        guard scale > 0 else { return }
        let localPoint = CGPoint(x: screenPoint.x / scale, y: screenPoint.y / scale)
        guard localPoint.x.isFinite, localPoint.y.isFinite else { return }
        
        let key = ObjectIdentifier(session)
        let loupe = loupes[key] ?? {
            let view = SelectionLoupeView()
            loupes[key] = view
            return view
        }()
        
        let now = CACurrentMediaTime()
        let cached = cachedSnapshot?.sessionKey == key ? cachedSnapshot : nil
        let cacheFresh = cached.map { now - $0.timestamp < 2.0 } ?? false
        
        if !loupe.isActive {
            loupe.begin(
                in: window,
                targetView: targetView,
                localPoint: localPoint,
                image: cacheFresh ? cached?.image : nil
            )
        } else {
            loupe.update(in: window, targetView: targetView, localPoint: localPoint)
        }
        
        if !cacheFresh {
            requestSnapshot(for: session)
        }
    }
    
    func hideMagnifier(for session: GeckoSession) {
        loupes[ObjectIdentifier(session)]?.dismiss()
    }
    
    // MARK: - Selection Snapshot
    
    private func requestSnapshot(for session: GeckoSession) {
        let key = ObjectIdentifier(session)
        guard !snapshotRequestsInFlight.contains(key) else { return }
        snapshotRequestsInFlight.insert(key)
        
        session.snapshot(scale: 1.5) { [weak self] image in
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshotRequestsInFlight.remove(key)
                guard let image else { return }
                self.cachedSnapshot = CachedSelectionSnapshot(
                    sessionKey: key,
                    image: image,
                    timestamp: CACurrentMediaTime()
                )
                self.loupes[key]?.setImage(image)
            }
        }
    }
    
    // MARK: - System UI Dismissal
    
    private static let systemUIDismissalHook: Void = {
        let dismissSelector = NSSelectorFromString("sessionDidDismiss")
        guard let serviceClass = NSClassFromString("_UITextServiceSession"),
              let dismissMethod = class_getInstanceMethod(serviceClass, dismissSelector),
              let sourceIvar = class_getInstanceVariable(serviceClass, "_contextView") else {
            return
        }
        
        typealias DismissService = @convention(c) (AnyObject, Selector) -> Void
        let dismiss = unsafeBitCast(method_getImplementation(dismissMethod), to: DismissService.self)
        
        let dismissHook: @convention(block) (AnyObject) -> Void = { service in
            let source = object_getIvar(service, sourceIvar)
            dismiss(service, dismissSelector)
            NotificationCenter.default.post(name: .selectionSystemUIDidDismiss, object: source)
        }
        method_setImplementation(dismissMethod, imp_implementationWithBlock(dismissHook))
    }()
    
    // MARK: - Hosts
    
    private func existingMenuHost(for session: GeckoSession) -> SelectionActionMenuHostView? {
        menuHosts[ObjectIdentifier(session)]
    }
    
    private func menuHost(for session: GeckoSession) -> SelectionActionMenuHostView {
        let key = ObjectIdentifier(session)
        if let host = menuHosts[key] {
            return host
        }
        
        let host = SelectionActionMenuHostView(
            onDismissed: onMenuDismissed,
            onFindInPage: onFindInPage
        )
        menuHosts[key] = host
        return host
    }
    
    // MARK: - Geometry
    
    private func localRect(for clientRect: CGRect, in view: UIView) -> CGRect? {
        let window = (view as? UIWindow) ?? view.window
        guard let window else { return nil }
        
        let scale = window.screen.scale
        let localRect = CGRect(
            x: clientRect.origin.x / scale,
            y: clientRect.origin.y / scale,
            width: clientRect.size.width / scale,
            height: clientRect.size.height / scale
        )
        
        let clippedRect = localRect.intersection(view.bounds)
        guard !clippedRect.isNull, !clippedRect.isEmpty else {
            return nil
        }
        
        return clippedRect
    }
}

private struct CachedSelectionSnapshot {
    let sessionKey: ObjectIdentifier
    let image: UIImage
    let timestamp: CFTimeInterval
}

/// iOS-style circular text loupe shown above the finger while an
/// AccessibleCaret handle is pressed or dragged.
@MainActor
private final class SelectionLoupeView: UIView {
    private let diameter: CGFloat = 96
    private let magnification: CGFloat = 1.9
    private let caretHeight: CGFloat = 58
    private let contentClipView = UIView()
    private let imageView = UIImageView()
    private let caretView = UIView()
    private weak var targetView: UIView?
    private var localPoint: CGPoint = .zero
    private var windowPoint: CGPoint = .zero
    private(set) var generation = 0
    private(set) var isActive = false
    private var hasImage = false
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.cornerRadius = diameter / 2
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(white: 0, alpha: 0.18).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.24
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.masksToBounds = false
        
        contentClipView.isUserInteractionEnabled = false
        contentClipView.backgroundColor = .white
        contentClipView.layer.masksToBounds = true
        addSubview(contentClipView)
        
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        imageView.layer.anchorPoint = .zero
        contentClipView.addSubview(imageView)
        
        caretView.isUserInteractionEnabled = false
        caretView.backgroundColor = UIColor(red: 0, green: 119 / 255, blue: 224 / 255, alpha: 1)
        caretView.layer.cornerRadius = 1.5
        addSubview(caretView)
        
        isHidden = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: - Lifecycle
    
    func begin(
        in window: UIWindow,
        targetView: UIView,
        localPoint: CGPoint,
        image: UIImage?
    ) {
        generation += 1
        isActive = true
        self.targetView = targetView
        self.localPoint = localPoint
        self.windowPoint = targetView.convert(localPoint, to: window)
        
        if superview !== window {
            removeFromSuperview()
            window.addSubview(self)
        }
        
        if let image {
            applyImage(image)
        } else {
            imageView.image = nil
            hasImage = false
            isHidden = true
        }
        
        position(in: window)
        layoutContent()
    }
    
    func update(in window: UIWindow, targetView: UIView, localPoint: CGPoint) {
        guard isActive else { return }
        self.targetView = targetView
        self.localPoint = localPoint
        self.windowPoint = targetView.convert(localPoint, to: window)
        if superview !== window {
            removeFromSuperview()
            window.addSubview(self)
        }
        position(in: window)
        layoutContent()
    }
    
    func setImage(_ image: UIImage) {
        guard isActive else { return }
        applyImage(image)
        layoutContent()
        isHidden = false
    }
    
    func dismiss() {
        isActive = false
        generation += 1
        isHidden = true
        removeFromSuperview()
        imageView.image = nil
        hasImage = false
    }
    
    // MARK: - Layout
    
    private func applyImage(_ image: UIImage) {
        let size = targetView?.bounds.size ?? image.size
        imageView.transform = .identity
        imageView.layer.anchorPoint = .zero
        imageView.layer.bounds = CGRect(origin: .zero, size: size)
        imageView.layer.position = .zero
        imageView.image = image
        imageView.transform = CGAffineTransform(scaleX: magnification, y: magnification)
        hasImage = true
        isHidden = false
    }
    
    private func layoutContent() {
        guard hasImage else { return }
        let bounds = targetView?.bounds ?? CGRect(origin: .zero, size: imageView.layer.bounds.size)
        let sourcePoint = CGPoint(
            x: localPoint.x - bounds.minX,
            y: localPoint.y - bounds.minY
        )
        imageView.layer.position = CGPoint(
            x: diameter / 2 - sourcePoint.x * magnification,
            y: diameter / 2 - sourcePoint.y * magnification
        )
    }
    
    private func position(in window: UIWindow) {
        let insets = window.safeAreaInsets
        let margin: CGFloat = 6
        let above = windowPoint.y - 18 - diameter
        let y: CGFloat
        if above >= insets.top + margin {
            y = above
        } else {
            let lower = windowPoint.y + 18
            let maximum = window.bounds.height - insets.bottom - diameter - margin
            y = min(max(lower, insets.top + margin), max(insets.top + margin, maximum))
        }
        let minX = insets.left + margin
        let maxX = window.bounds.width - insets.right - diameter - margin
        let x = min(max(windowPoint.x - diameter / 2, minX), max(minX, maxX))
        
        frame = CGRect(x: x, y: y, width: diameter, height: diameter)
        setNeedsLayout()
        layoutIfNeeded()
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        contentClipView.frame = bounds
        contentClipView.layer.cornerRadius = bounds.width / 2
        caretView.frame = CGRect(
            x: bounds.midX - 1.5,
            y: bounds.midY - caretHeight / 2,
            width: 3,
            height: caretHeight
        )
        layoutContent()
    }
}
