//
//  WebImagesViewController.swift
//  Reynard
//

import GeckoView
import Photos
import UIKit

final class WebImagesViewController: UIViewController {
    private struct Item {
        let url: URL
        let alt: String
        let width: Int
        let height: Int
        var image: UIImage?
        var isLoading = false
        var selected = false
    }
    
    private let sourceTab: Tab
    private let requestId = UUID().uuidString
    private var items: [Item] = []
    private var hasReceivedResult = false
    private var isSaving = false
    private var timeoutWorkItem: DispatchWorkItem?
    
    private let collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .systemGroupedBackground
        view.alwaysBounceVertical = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let loadingContainer = UIView()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private let loadingLabel = UILabel()
    private let emptyLabel = UILabel()
    private let bottomBar = UIView()
    private let selectAllButton = UIButton(type: .system)
    private let countLabel = UILabel()
    private let saveButton = UIButton(type: .system)
    
    init(tab: Tab) {
        self.sourceTab = tab
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("Web Images", comment: "")
        view.backgroundColor = .systemGroupedBackground
        configureNavigation()
        configureCollectionView()
        configureBottomBar()
        configureLoadingState()
        sourceTab.session.pageImagesDelegate = self
        startScan()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            timeoutWorkItem?.cancel()
            if sourceTab.session.pageImagesDelegate === self {
                sourceTab.session.pageImagesDelegate = nil
            }
        }
    }
    
    // MARK: - Setup
    
    private func configureNavigation() {
        if #available(iOS 26.0, *) {
            let button = UIBarButtonItem(
                barButtonSystemItem: .close,
                target: self,
                action: #selector(closePanel)
            )
            button.tintColor = .label
            navigationItem.rightBarButtonItem = button
            return
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(closePanel)
        )
    }
    
    private func configureCollectionView() {
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(WebImageCell.self, forCellWithReuseIdentifier: "WebImageCell")
        collectionView.isHidden = true
        view.addSubview(collectionView)
        
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
        ])
    }
    
    private func configureBottomBar() {
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.backgroundColor = .systemBackground
        view.addSubview(bottomBar)
        
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        bottomBar.addSubview(separator)
        
        selectAllButton.translatesAutoresizingMaskIntoConstraints = false
        selectAllButton.titleLabel?.font = .systemFont(ofSize: 15)
        selectAllButton.setTitle(NSLocalizedString("Select All", comment: ""), for: .normal)
        selectAllButton.addTarget(self, action: #selector(toggleSelectAll), for: .touchUpInside)
        bottomBar.addSubview(selectAllButton)
        
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 13)
        countLabel.textColor = .secondaryLabel
        countLabel.textAlignment = .center
        bottomBar.addSubview(countLabel)
        
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        saveButton.setTitle(NSLocalizedString("Save", comment: ""), for: .normal)
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        bottomBar.addSubview(saveButton)
        
        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 54),
            
            separator.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            separator.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
            
            selectAllButton.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 16),
            selectAllButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            selectAllButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            
            saveButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -16),
            saveButton.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            
            countLabel.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            countLabel.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: selectAllButton.trailingAnchor, constant: 8),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -8),
        ])
        updateBottomBar()
    }
    
    private func configureLoadingState() {
        loadingContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingContainer)
        
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.hidesWhenStopped = true
        loadingContainer.addSubview(loadingIndicator)
        
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        loadingLabel.font = .systemFont(ofSize: 15)
        loadingLabel.textColor = .secondaryLabel
        loadingLabel.textAlignment = .center
        loadingLabel.numberOfLines = 0
        loadingLabel.text = NSLocalizedString("Scanning page images…", comment: "")
        loadingContainer.addSubview(loadingLabel)
        
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.text = NSLocalizedString("No images found", comment: "")
        emptyLabel.isHidden = true
        view.addSubview(emptyLabel)
        
        NSLayoutConstraint.activate([
            loadingContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingContainer.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            loadingContainer.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            loadingContainer.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            
            loadingIndicator.topAnchor.constraint(equalTo: loadingContainer.topAnchor),
            loadingIndicator.centerXAnchor.constraint(equalTo: loadingContainer.centerXAnchor),
            
            loadingLabel.topAnchor.constraint(equalTo: loadingIndicator.bottomAnchor, constant: 12),
            loadingLabel.leadingAnchor.constraint(equalTo: loadingContainer.leadingAnchor),
            loadingLabel.trailingAnchor.constraint(equalTo: loadingContainer.trailingAnchor),
            loadingLabel.bottomAnchor.constraint(equalTo: loadingContainer.bottomAnchor),
            
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
        loadingIndicator.startAnimating()
    }
    
    // MARK: - Scanning
    
    private func startScan() {
        hasReceivedResult = false
        items = []
        collectionView.reloadData()
        collectionView.isHidden = true
        emptyLabel.isHidden = true
        loadingContainer.isHidden = false
        loadingLabel.text = NSLocalizedString("Scanning page images…", comment: "")
        loadingIndicator.startAnimating()
        
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.hasReceivedResult else {
                return
            }
            self.finishScan()
        }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: workItem)
        
        sourceTab.session.collectPageImages(requestId: requestId)
    }
    
    private func finishScan() {
        loadingIndicator.stopAnimating()
        loadingContainer.isHidden = true
        let isEmpty = items.isEmpty
        collectionView.isHidden = isEmpty
        emptyLabel.isHidden = !isEmpty
        updateBottomBar()
    }
    
    // MARK: - Actions
    
    @objc private func closePanel() {
        navigationController?.dismiss(animated: true)
    }
    
    @objc private func toggleSelectAll() {
        guard !items.isEmpty else {
            return
        }
        let allSelected = items.allSatisfy { $0.selected }
        for index in items.indices {
            items[index].selected = !allSelected
        }
        collectionView.reloadData()
        updateBottomBar()
    }
    
    @objc private func saveTapped() {
        guard !isSaving else {
            return
        }
        let targets = items.enumerated().compactMap { index, item -> (Int, URL, UIImage?)? in
            guard item.selected else {
                return nil
            }
            return (index, item.url, item.image)
        }
        guard !targets.isEmpty else {
            return
        }
        isSaving = true
        updateBottomBar()
        
        let sourceTab = self.sourceTab
        Task { [weak self] in
            let authorized = await WebImagesViewController.requestPhotoAddAuthorization()
            guard authorized else {
                await MainActor.run {
                    self?.finishSaving(saved: 0, failed: targets.count, denied: true)
                }
                return
            }
            
            var saved = 0
            var failed = 0
            for (_, url, cachedImage) in targets {
                let image: UIImage?
                if let cachedImage {
                    image = cachedImage
                } else {
                    image = await ImagePreviewLoader.image(from: url, in: sourceTab)
                }
                guard let image else {
                    failed += 1
                    continue
                }
                let success = await WebImagesViewController.saveImageToAlbum(image)
                if success {
                    saved += 1
                } else {
                    failed += 1
                }
            }
            await MainActor.run {
                self?.finishSaving(saved: saved, failed: failed, denied: false)
            }
        }
    }
    
    private func finishSaving(saved: Int, failed: Int, denied: Bool) {
        isSaving = false
        updateBottomBar()
        if denied {
            let alert = UIAlertController(
                title: NSLocalizedString("Photo Access Needed", comment: ""),
                message: NSLocalizedString("Allow access to Photos in Settings to save images.", comment: ""),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
            present(alert, animated: true)
            return
        }
        var lines: [String] = []
        if saved > 0 {
            lines.append(String(format: NSLocalizedString("Saved %d images to Photos", comment: ""), saved))
        }
        if failed > 0 {
            lines.append(String(format: NSLocalizedString("Failed to save %d images", comment: ""), failed))
        }
        let alert = UIAlertController(
            title: saved > 0 ? NSLocalizedString("Saved", comment: "") : NSLocalizedString("Save Failed", comment: ""),
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        present(alert, animated: true)
    }
    
    private func updateBottomBar() {
        let selectedCount = items.filter { $0.selected }.count
        let allSelected = !items.isEmpty && selectedCount == items.count
        selectAllButton.setTitle(
            allSelected
                ? NSLocalizedString("Deselect All", comment: "")
                : NSLocalizedString("Select All", comment: ""),
            for: .normal
        )
        selectAllButton.isEnabled = !items.isEmpty && !isSaving
        countLabel.text = String(
            format: NSLocalizedString("Selected %d/%d", comment: ""),
            selectedCount,
            items.count
        )
        saveButton.setTitle(
            isSaving
                ? NSLocalizedString("Saving…", comment: "")
                : NSLocalizedString("Save", comment: ""),
            for: .normal
        )
        saveButton.isEnabled = selectedCount > 0 && !isSaving
        bottomBar.isHidden = items.isEmpty && !isSaving
    }
    
    // MARK: - Photos
    
    private static func requestPhotoAddAuthorization() async -> Bool {
        if #available(iOS 14.0, *) {
            return await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    continuation.resume(returning: status == .authorized || status == .limited)
                }
            }
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
    
    private static func saveImageToAlbum(_ image: UIImage) async -> Bool {
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

// MARK: - Page Images Delegate

extension WebImagesViewController: PageImagesDelegate {
    func onPageImages(session: GeckoSession, requestId: String, images: [PageImageInfo]) {
        guard requestId == self.requestId, !hasReceivedResult else {
            return
        }
        hasReceivedResult = true
        timeoutWorkItem?.cancel()
        var seen = Set<String>()
        var result: [Item] = []
        for image in images {
            guard !seen.contains(image.url), let url = URL(string: image.url) else {
                continue
            }
            seen.insert(image.url)
            result.append(Item(url: url, alt: image.alt, width: image.width, height: image.height))
        }
        items = result
        finishScan()
        collectionView.reloadData()
    }
}

// MARK: - Collection View

extension WebImagesViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return items.count
    }
    
    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: "WebImageCell",
            for: indexPath
        ) as! WebImageCell
        let item = items[indexPath.item]
        cell.configure(image: item.image, selected: item.selected, isLoading: item.isLoading)
        if item.image == nil && !item.isLoading {
            loadImage(at: indexPath.item)
        }
        return cell
    }
    
    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let insets: CGFloat = 8 * 2 + 4 * 2
        let side = floor((collectionView.bounds.width - insets) / 3.0)
        return CGSize(width: max(side, 60), height: max(side, 60))
    }
    
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !isSaving, items.indices.contains(indexPath.item) else {
            return
        }
        items[indexPath.item].selected.toggle()
        collectionView.reloadItems(at: [indexPath])
        updateBottomBar()
    }
    
    private func loadImage(at index: Int) {
        guard items.indices.contains(index), !items[index].isLoading, items[index].image == nil else {
            return
        }
        items[index].isLoading = true
        let url = items[index].url
        let sourceTab = self.sourceTab
        Task { [weak self] in
            let image = await ImagePreviewLoader.image(from: url, in: sourceTab)
            await MainActor.run {
                guard let self, self.items.indices.contains(index), self.items[index].url == url else {
                    return
                }
                self.items[index].isLoading = false
                self.items[index].image = image
                let indexPath = IndexPath(item: index, section: 0)
                if let cell = self.collectionView.cellForItem(at: indexPath) as? WebImageCell {
                    cell.configure(image: image, selected: self.items[index].selected, isLoading: false)
                }
            }
        }
    }
}

// MARK: - Cell

private final class WebImageCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let checkmarkView = UIImageView()
    private let failedLabel = UILabel()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .tertiarySystemGroupedBackground
        contentView.layer.cornerRadius = 6
        contentView.clipsToBounds = true
        
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .secondarySystemGroupedBackground
        contentView.addSubview(imageView)
        
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        contentView.addSubview(spinner)
        
        failedLabel.translatesAutoresizingMaskIntoConstraints = false
        failedLabel.text = NSLocalizedString("Unable to Load", comment: "")
        failedLabel.font = .systemFont(ofSize: 11)
        failedLabel.textColor = .secondaryLabel
        failedLabel.textAlignment = .center
        failedLabel.isHidden = true
        contentView.addSubview(failedLabel)
        
        checkmarkView.translatesAutoresizingMaskIntoConstraints = false
        checkmarkView.contentMode = .scaleAspectFit
        checkmarkView.tintColor = .white
        checkmarkView.layer.shadowColor = UIColor.black.cgColor
        checkmarkView.layer.shadowOpacity = 0.45
        checkmarkView.layer.shadowRadius = 2
        checkmarkView.layer.shadowOffset = CGSize(width: 0, height: 1)
        contentView.addSubview(checkmarkView)
        
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            
            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            
            failedLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            failedLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            
            checkmarkView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkmarkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkmarkView.widthAnchor.constraint(equalToConstant: 22),
            checkmarkView.heightAnchor.constraint(equalToConstant: 22),
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func configure(image: UIImage?, selected: Bool, isLoading: Bool) {
        imageView.image = image
        contentView.layer.borderWidth = selected ? 3 : 0
        contentView.layer.borderColor = selected ? UIColor.systemBlue.cgColor : nil
        if #available(iOS 13.0, *) {
            let symbol = selected ? "checkmark.circle.fill" : "circle"
            checkmarkView.image = UIImage(systemName: symbol)
            checkmarkView.tintColor = selected ? .systemBlue : .white
        }
        checkmarkView.isHidden = image == nil
        failedLabel.isHidden = image != nil || isLoading
        if isLoading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }
}