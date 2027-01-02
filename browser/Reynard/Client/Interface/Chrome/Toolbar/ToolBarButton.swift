//
//  ToolbarButton.swift
//  Reynard
//
//  Created by Minh Ton on 10/6/26.
//

import UIKit

final class ToolbarButton: UIButton {
    private enum UX {
        static let toolbarButtonCornerRadius: CGFloat = 10
        static let pointerHighlightSideLength: CGFloat = 40
        static let minimumTouchTargetSideLength: CGFloat = 44
        static let downloadButtonSideLength: CGFloat = 44
        static let downloadIconSize: CGFloat = 24
        static let downloadIconVerticalOffset: CGFloat = -1
        static let downloadProgressTrackWidth: CGFloat = 18
        static let downloadProgressTrackHeight: CGFloat = 2.5
        static let downloadProgressTrackBottomInset: CGFloat = 1
        static let downloadProgressTrackCornerRadius: CGFloat = 1.25
        static let standardButtonSideLength: CGFloat = 30
        static let standardSymbolPointSize: CGFloat = 20
        static let newTabSymbolPointSize: CGFloat = 20
        static let downloadSymbolPointSize: CGFloat = 17
    }
    
    enum ButtonType: Equatable {
        case item(ToolbarItem)
        case sidebar
    }
    
    private lazy var downloadIconView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.contentMode = .scaleAspectFit
        view.tintColor = .label
        view.clipsToBounds = false
        view.isHidden = true
        return view
    }()
    
    private lazy var downloadProgressTrackView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = UX.downloadProgressTrackCornerRadius
        view.isHidden = true
        return view
    }()
    
    private lazy var downloadProgressFillView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .label
        view.layer.cornerRadius = UX.downloadProgressTrackCornerRadius
        view.isHidden = true
        return view
    }()
    
    private lazy var downloadProgressFillWidthConstraint = downloadProgressFillView.widthAnchor.constraint(equalToConstant: 0)
    private let tabCountLabel = UILabel()
    private var tabCountWidthConstraint: NSLayoutConstraint?
    
    let toolbarButtonType: ButtonType
    private(set) var isShowingDownloads = false
    
    // MARK: - Lifecycle
    
    init(buttonType: ButtonType, target: AnyObject, action: Selector) {
        toolbarButtonType = buttonType
        super.init(frame: .zero)
        if #available(iOS 13.4, *) {
            isPointerInteractionEnabled = true
            pointerStyleProvider = { _, proposedEffect, _ in
                let preview = proposedEffect.preview
                let sideLength = UX.pointerHighlightSideLength
                let frame = CGRect(
                    x: preview.target.center.x - sideLength / 2,
                    y: preview.target.center.y - sideLength / 2,
                    width: sideLength,
                    height: sideLength
                )
                return UIPointerStyle(
                    effect: .highlight(preview),
                    shape: .roundedRect(frame, radius: UX.toolbarButtonCornerRadius)
                )
            }
        }
        configureAppearance()
        configureImage()
        configureTarget(target, action: action)
        configureDownloadViewsIfNeeded()
        configureTabCountBadgeIfNeeded()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isUserInteractionEnabled, !isHidden, alpha > 0 else {
            return false
        }
        
        let horizontalInset = min(0, (bounds.width - UX.minimumTouchTargetSideLength) / 2)
        let verticalInset = min(0, (bounds.height - UX.minimumTouchTargetSideLength) / 2)
        let hitFrame = bounds.insetBy(dx: horizontalInset, dy: verticalInset)
        
        return hitFrame.contains(point)
    }
    
    override var intrinsicContentSize: CGSize {
        let sideLength = toolbarButtonType == .item(.downloads)
        ? UX.downloadButtonSideLength
        : UX.standardButtonSideLength
        return CGSize(width: sideLength, height: sideLength)
    }
    
    // MARK: - Updates
    
    func applyDownloadSummary(_ summary: DownloadStoreSummary) {
        guard toolbarButtonType == .item(.downloads) else {
            return
        }
        
        let shouldShowDownloads = summary.showsToolbarButton
        if shouldShowDownloads != isShowingDownloads {
            isShowingDownloads = shouldShowDownloads
            if shouldShowDownloads {
                playDownloadBounceAnimation()
            }
        }
        
        let progress = min(max(CGFloat(summary.aggregateProgress), 0), 1)
        let showsProgress = summary.activeCount > 0
        downloadProgressTrackView.isHidden = !showsProgress
        downloadProgressFillView.isHidden = !showsProgress
        downloadProgressFillWidthConstraint.constant = UX.downloadProgressTrackWidth * progress
        accessibilityLabel = NSLocalizedString("Downloads", comment: "")
    }
    
    func setTabCount(_ count: Int) {
        guard toolbarButtonType == .item(.tabOverview) else {
            return
        }
        let displayCount = min(max(count, 0), 999)
        tabCountLabel.text = displayCount > 99 ? "99+" : "\(displayCount)"
        tabCountLabel.isHidden = displayCount == 0
        let digits = tabCountLabel.text?.count ?? 1
        tabCountWidthConstraint?.constant = max(16, CGFloat(digits) * 7 + 7)
        accessibilityValue = String(displayCount)
    }

    private func configureTabCountBadgeIfNeeded() {
        guard toolbarButtonType == .item(.tabOverview) else {
            return
        }
        tabCountLabel.translatesAutoresizingMaskIntoConstraints = false
        tabCountLabel.font = .systemFont(ofSize: 10, weight: .bold)
        tabCountLabel.textColor = .systemBackground
        tabCountLabel.backgroundColor = .label
        tabCountLabel.textAlignment = .center
        tabCountLabel.layer.cornerRadius = 8
        tabCountLabel.layer.masksToBounds = true
        tabCountLabel.isHidden = true
        tabCountLabel.isUserInteractionEnabled = false
        addSubview(tabCountLabel)
        let width = tabCountLabel.widthAnchor.constraint(equalToConstant: 16)
        tabCountWidthConstraint = width
        NSLayoutConstraint.activate([
            tabCountLabel.topAnchor.constraint(equalTo: topAnchor, constant: -1),
            tabCountLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 1),
            tabCountLabel.heightAnchor.constraint(equalToConstant: 16),
            width,
        ])
    }

    // MARK: - View Setup
    
    private func configureAppearance() {
        translatesAutoresizingMaskIntoConstraints = false
        tintColor = .label
        layer.cornerRadius = UX.toolbarButtonCornerRadius
        layer.cornerCurve = .continuous
    }
    
    private func configureImage() {
        guard toolbarButtonType != .item(.downloads) else {
            return
        }
        setImage(UIImage(named: symbolName) ?? UIImage(systemName: symbolName), for: .normal)
        let pointSize = toolbarButtonType == .item(.newTab)
        ? UX.newTabSymbolPointSize
        : UX.standardSymbolPointSize
        setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular),
            forImageIn: .normal
        )
    }
    
    private func configureTarget(_ target: AnyObject, action: Selector) {
        addTarget(target, action: action, for: .touchUpInside)
    }
    
    private func configureDownloadViewsIfNeeded() {
        guard toolbarButtonType == .item(.downloads) else {
            return
        }
        
        let configuration = UIImage.SymbolConfiguration(pointSize: UX.downloadSymbolPointSize, weight: .regular)
        downloadIconView.image = UIImage(named: "reynard.arrow.down.circle", in: .main, with: configuration)
        
        layer.masksToBounds = false
        clipsToBounds = false
        contentHorizontalAlignment = .center
        contentVerticalAlignment = .center
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        downloadIconView.isHidden = false
        addSubview(downloadIconView)
        addSubview(downloadProgressTrackView)
        addSubview(downloadProgressFillView)
        
        NSLayoutConstraint.activate([
            downloadIconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            downloadIconView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: UX.downloadIconVerticalOffset),
            downloadIconView.widthAnchor.constraint(equalToConstant: UX.downloadIconSize),
            downloadIconView.heightAnchor.constraint(equalToConstant: UX.downloadIconSize),
            
            downloadProgressTrackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            downloadProgressTrackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UX.downloadProgressTrackBottomInset),
            downloadProgressTrackView.widthAnchor.constraint(equalToConstant: UX.downloadProgressTrackWidth),
            downloadProgressTrackView.heightAnchor.constraint(equalToConstant: UX.downloadProgressTrackHeight),
            
            downloadProgressFillView.leadingAnchor.constraint(equalTo: downloadProgressTrackView.leadingAnchor),
            downloadProgressFillView.centerYAnchor.constraint(equalTo: downloadProgressTrackView.centerYAnchor),
            downloadProgressFillView.heightAnchor.constraint(equalTo: downloadProgressTrackView.heightAnchor),
            downloadProgressFillWidthConstraint,
        ])
    }
    
    // MARK: - Button
    
    private var symbolName: String {
        switch toolbarButtonType {
        case .item(let item): return item.symbolName
        case .sidebar: return "reynard.sidebar.left"
        }
    }
    
    private func playDownloadBounceAnimation() {
        if #available(iOS 17.0, *) {
            downloadIconView.addSymbolEffect(.bounce)
        }
    }
}
