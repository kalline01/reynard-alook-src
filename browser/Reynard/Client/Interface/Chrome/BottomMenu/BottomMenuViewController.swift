//
//  BottomMenuViewController.swift
//  Reynard
//
//  Alook-style bottom menu card: header (favicon + title + more), a paged
//  4x2 grid of icon actions, page dots, and a collapse chevron.
//

import UIKit

final class BottomMenuViewController: UIViewController, UIScrollViewDelegate {
    struct Item {
        enum Kind: String {
            case bookmarks
            case history
            case websiteMode
            case downloads
            case toggleBookmark
            case reload
            case share
            case translate
            case webImages
            case pageFind
            case pageZoom
            case reader
            case settings
        }
        
        let kind: Kind
        let title: String
        let symbolName: String
        let isEnabled: Bool
        let handler: () -> Void
    }
    
    struct State {
        let title: String
        let favicon: UIImage?
        let items: [Item]
        let moreActions: [UIMenuElement]
    }
    
    private enum UX {
        static let cardCornerRadius: CGFloat = 20
        static let headerHeight: CGFloat = 44
        static let headerTopInset: CGFloat = 18
        static let contentHorizontalInset: CGFloat = 16
        static let contentBottomInset: CGFloat = 8
        static let stackSpacing: CGFloat = 14
        static let itemHeight: CGFloat = 92
        static let itemsPerPage = 8
        static let columnsPerPage = 4
        static let rowsPerPage = 2
        static let symbolPointSize: CGFloat = 24
        static let titleFontSize: CGFloat = 13
        static let dismissThreshold: CGFloat = 120
        static let dismissVelocity: CGFloat = 600
    }
    
    private let state: State
    private let dimControl = UIControl()
    private let cardView = UIView()
    private let faviconView = UIImageView()
    private let titleLabel = UILabel()
    private let moreButton = UIButton(type: .system)
    private let pagesScrollView = UIScrollView()
    private let pagesStackView = UIStackView()
    private let pageControl = UIPageControl()
    private let collapseButton = UIButton(type: .system)
    private var isDismissing = false
    
    init(state: State) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: - Lifecycle
    
    override func viewDidLoad() {
        super.viewDidLoad()
        configureHierarchy()
        configureContent()
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pageControl.currentPage = 0
    }
    
    // MARK: - Setup
    
    private func configureHierarchy() {
        view.backgroundColor = .clear
        
        dimControl.translatesAutoresizingMaskIntoConstraints = false
        dimControl.backgroundColor = UIColor.black.withAlphaComponent(0.36)
        dimControl.addTarget(self, action: #selector(dimTapped), for: .touchUpInside)
        view.addSubview(dimControl)
        
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = .systemBackground
        cardView.layer.cornerRadius = UX.cardCornerRadius
        cardView.layer.cornerCurve = .continuous
        cardView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        cardView.clipsToBounds = true
        view.addSubview(cardView)
        
        NSLayoutConstraint.activate([
            dimControl.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimControl.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimControl.topAnchor.constraint(equalTo: view.topAnchor),
            dimControl.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            cardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handleCardPan(_:)))
        panGesture.cancelsTouchesInView = false
        cardView.addGestureRecognizer(panGesture)
    }
    
    private func configureContent() {
        let contentStack = UIStackView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = UX.stackSpacing
        cardView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: UX.headerTopInset),
            contentStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: UX.contentHorizontalInset),
            contentStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -UX.contentHorizontalInset),
            contentStack.bottomAnchor.constraint(equalTo: cardView.safeAreaLayoutGuide.bottomAnchor, constant: -UX.contentBottomInset),
        ])
        
        contentStack.addArrangedSubview(makeHeader())
        contentStack.addArrangedSubview(makePages())
        contentStack.addArrangedSubview(makePageControl())
        contentStack.addArrangedSubview(makeCollapseButton())
    }
    
    private func makeHeader() -> UIView {
        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 10
        
        faviconView.translatesAutoresizingMaskIntoConstraints = false
        faviconView.contentMode = .scaleAspectFit
        faviconView.clipsToBounds = true
        faviconView.layer.cornerRadius = 4
        if let favicon = state.favicon {
            faviconView.image = favicon
            faviconView.tintColor = nil
        } else {
            faviconView.image = UIImage(
                systemName: "globe",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular))
            faviconView.tintColor = .secondaryLabel
        }
        faviconView.widthAnchor.constraint(equalToConstant: 20).isActive = true
        faviconView.heightAnchor.constraint(equalToConstant: 20).isActive = true
        
        titleLabel.text = state.title
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButton.setImage(
            UIImage(
                systemName: "ellipsis",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)),
            for: .normal)
        moreButton.tintColor = .label
        moreButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        moreButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        if #available(iOS 14.0, *), !state.moreActions.isEmpty {
            moreButton.showsMenuAsPrimaryAction = true
            moreButton.menu = UIMenu(title: "", children: state.moreActions)
        } else {
            moreButton.isHidden = true
        }
        
        header.addArrangedSubview(faviconView)
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(moreButton)
        header.heightAnchor.constraint(equalToConstant: UX.headerHeight).isActive = true
        return header
    }
    
    private func makePages() -> UIView {
        pagesScrollView.translatesAutoresizingMaskIntoConstraints = false
        pagesScrollView.isPagingEnabled = true
        pagesScrollView.showsHorizontalScrollIndicator = false
        pagesScrollView.showsVerticalScrollIndicator = false
        pagesScrollView.bounces = false
        pagesScrollView.clipsToBounds = true
        pagesScrollView.delegate = self
        
        pagesStackView.translatesAutoresizingMaskIntoConstraints = false
        pagesStackView.axis = .horizontal
        pagesStackView.alignment = .fill
        pagesStackView.distribution = .fill
        pagesStackView.spacing = 0
        pagesScrollView.addSubview(pagesStackView)
        NSLayoutConstraint.activate([
            pagesStackView.leadingAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.leadingAnchor),
            pagesStackView.trailingAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.trailingAnchor),
            pagesStackView.topAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.topAnchor),
            pagesStackView.bottomAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.bottomAnchor),
            pagesStackView.heightAnchor.constraint(equalTo: pagesScrollView.frameLayoutGuide.heightAnchor),
            pagesScrollView.heightAnchor.constraint(equalToConstant: UX.itemHeight * CGFloat(UX.rowsPerPage)),
        ])
        
        let pageCount = max(1, Int(ceil(Double(state.items.count) / Double(UX.itemsPerPage))))
        for pageIndex in 0..<pageCount {
            let page = makePage(pageIndex: pageIndex)
            pagesStackView.addArrangedSubview(page)
            page.widthAnchor.constraint(equalTo: pagesScrollView.frameLayoutGuide.widthAnchor).isActive = true
        }
        return pagesScrollView
    }
    
    private func makePage(pageIndex: Int) -> UIView {
        let page = UIView()
        page.translatesAutoresizingMaskIntoConstraints = false
        
        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        rowsStack.alignment = .fill
        rowsStack.distribution = .fillEqually
        rowsStack.spacing = 0
        page.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            rowsStack.topAnchor.constraint(equalTo: page.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        
        for rowIndex in 0..<UX.rowsPerPage {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.alignment = .fill
            rowStack.distribution = .fillEqually
            rowStack.spacing = 0
            for columnIndex in 0..<UX.columnsPerPage {
                let itemIndex = pageIndex * UX.itemsPerPage + rowIndex * UX.columnsPerPage + columnIndex
                if itemIndex < state.items.count {
                    let item = state.items[itemIndex]
                    rowStack.addArrangedSubview(makeItemControl(item))
                } else {
                    rowStack.addArrangedSubview(UIView())
                }
            }
            rowsStack.addArrangedSubview(rowStack)
        }
        return page
    }
    
    private func makeItemControl(_ item: Item) -> UIControl {
        let control = MenuItemControl(item: item)
        control.addTarget(self, action: #selector(itemTapped(_:)), for: .touchUpInside)
        return control
    }
    
    private func makePageControl() -> UIView {
        pageControl.translatesAutoresizingMaskIntoConstraints = false
        pageControl.numberOfPages = max(1, Int(ceil(Double(state.items.count) / Double(UX.itemsPerPage))))
        pageControl.currentPageIndicatorTintColor = .label
        pageControl.pageIndicatorTintColor = .tertiaryLabel
        pageControl.isUserInteractionEnabled = false
        return pageControl
    }
    
    private func makeCollapseButton() -> UIView {
        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        collapseButton.setImage(
            UIImage(
                systemName: "chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)),
            for: .normal)
        collapseButton.tintColor = .secondaryLabel
        collapseButton.addTarget(self, action: #selector(dimTapped), for: .touchUpInside)
        collapseButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return collapseButton
    }
    
    // MARK: - Actions
    
    @objc private func itemTapped(_ sender: UIControl) {
        guard let control = sender as? MenuItemControl else {
            return
        }
        let handler = control.item.handler
        dismissMenu(then: handler)
    }
    
    @objc private func dimTapped() {
        dismissMenu()
    }
    
    @objc private func handleCardPan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: view)
        let velocity = recognizer.velocity(in: view).y
        switch recognizer.state {
        case .changed:
            cardView.transform = CGAffineTransform(translationX: 0, y: max(0, translation.y))
        case .ended, .cancelled:
            if translation.y > UX.dismissThreshold || velocity > UX.dismissVelocity {
                dismissMenu()
            } else {
                UIView.animate(withDuration: 0.2) {
                    self.cardView.transform = .identity
                }
            }
        default:
            break
        }
    }
    
    private func dismissMenu(then action: (() -> Void)? = nil) {
        guard !isDismissing else {
            return
        }
        isDismissing = true
        dismiss(animated: true) {
            action?()
        }
    }
    
    // MARK: - UIScrollViewDelegate
    
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else {
            return
        }
        let page = Int(round(scrollView.contentOffset.x / width))
        if pageControl.currentPage != page {
            pageControl.currentPage = page
        }
    }
}

// MARK: - Menu Item Control

private final class MenuItemControl: UIControl {
    let item: BottomMenuViewController.Item
    
    private enum UX {
        static let symbolPointSize: CGFloat = 24
        static let titleFontSize: CGFloat = 13
        static let stackSpacing: CGFloat = 8
        static let symbolHeight: CGFloat = 30
    }
    
    init(item: BottomMenuViewController.Item) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isEnabled = item.isEnabled
        configureContent()
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.45 : 1
        }
    }
    
    private func configureContent() {
        let symbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: UX.symbolPointSize,
            weight: .regular
        )
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .center
        imageView.image = UIImage(systemName: item.symbolName, withConfiguration: symbolConfiguration)
        imageView.tintColor = item.isEnabled ? .label : .tertiaryLabel
        imageView.heightAnchor.constraint(equalToConstant: UX.symbolHeight).isActive = true
        
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = item.title
        titleLabel.font = .systemFont(ofSize: UX.titleFontSize, weight: .regular)
        titleLabel.textColor = item.isEnabled ? .label : .tertiaryLabel
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.75
        
        let stack = UIStackView(arrangedSubviews: [imageView, titleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = UX.stackSpacing
        stack.isUserInteractionEnabled = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -8),
        ])
    }
    
    @objc private func handleTouchDown() {
        guard isEnabled else {
            return
        }
        alpha = 0.45
    }
    
    @objc private func handleTouchUp() {
        alpha = 1
    }
}