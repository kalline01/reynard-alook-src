//
//  BrowserViewController+BottomMenu.swift
//  Reynard
//

import GeckoView
import UIKit

extension BrowserViewController {
    // MARK: - Presentation
    
    func presentBottomMenu() {
        guard presentedViewController == nil else {
            return
        }
        let controller = BottomMenuViewController(state: makeBottomMenuState())
        present(controller, animated: true)
    }
    
    private func makeBottomMenuState() -> BottomMenuViewController.State {
        let tab = tabManager.selectedTab
        let urlString = tab?.url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = urlString.flatMap(URL.init(string:))
        let hasPage = url?.host != nil
        let isPrivate = tab?.isPrivate == true
        let title = tab.map { URLUtils.titleDisplayString(for: $0.title, url: $0.url) }
            ?? NSLocalizedString("Homepage", comment: "")
        let isBookmarked = url.map { BookmarkStore.shared.bookmark(savedFor: $0) != nil } ?? false
        let isInFavorites = url.map { BookmarkStore.shared.isSavedInFavorites($0) } ?? false
        let isDesktop = tab.flatMap { currentTab -> Bool? in
            guard let urlString = currentTab.url else { return nil }
            return sessionManager.isDesktopMode(for: urlString, tabID: currentTab.id)
        } ?? false
        let isReaderable = tab?.state.readerMode.isReaderable ?? false
        
        var items: [BottomMenuViewController.Item] = []
        
        items.append(
            BottomMenuViewController.Item(
                kind: .bookmarks,
                title: NSLocalizedString("Bookmarks", comment: ""),
                symbolName: "book",
                isEnabled: true,
                handler: { [weak self] in
                    self?.presentLibrary(initialSection: .bookmarks, presentsSingleSection: true)
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .history,
                title: NSLocalizedString("History", comment: ""),
                symbolName: "clock.arrow.circlepath",
                isEnabled: !isPrivate,
                handler: { [weak self] in
                    self?.presentLibrary(initialSection: .history, presentsSingleSection: true)
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .websiteMode,
                title: isDesktop
                    ? NSLocalizedString("Mobile Site", comment: "")
                    : NSLocalizedString("Desktop Site", comment: ""),
                symbolName: "desktopcomputer",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.toggleWebsiteModeFromBottomMenu()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .downloads,
                title: NSLocalizedString("Downloads", comment: ""),
                symbolName: "arrow.down.circle",
                isEnabled: true,
                handler: { [weak self] in
                    self?.presentLibrary(initialSection: .downloads, presentsSingleSection: true)
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .toggleBookmark,
                title: isBookmarked
                    ? NSLocalizedString("Remove Bookmark", comment: "")
                    : NSLocalizedString("Add Bookmark", comment: ""),
                symbolName: isBookmarked ? "star.slash" : "star",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.toggleBookmarkFromBottomMenu()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .reload,
                title: NSLocalizedString("Refresh", comment: ""),
                symbolName: "arrow.clockwise",
                isEnabled: hasPage,
                handler: { [weak self] in
                    guard let tab = self?.tabManager.selectedTab,
                          let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !urlString.isEmpty else {
                        return
                    }
                    tab.session.reload()
                }
            )
        )

        items.append(
            BottomMenuViewController.Item(
                kind: .share,
                title: NSLocalizedString("Share", comment: ""),
                symbolName: "square.and.arrow.up",
                isEnabled: tab?.shareableURL != nil,
                handler: { [weak self] in
                    self?.shareCurrentPageFromBottomMenu()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .translate,
                title: NSLocalizedString("Translate", comment: ""),
                symbolName: "character.bubble",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.presentTranslationLanguagePicker()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .webImages,
                title: NSLocalizedString("Web Images", comment: ""),
                symbolName: "photo.on.rectangle.angled",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.presentWebImagesPanel()
                }
            )
        )
        
        // Page 2
        
        items.append(
            BottomMenuViewController.Item(
                kind: .pageFind,
                title: NSLocalizedString("Find in Page", comment: ""),
                symbolName: "magnifyingglass",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.showFindInPage()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .pageZoom,
                title: NSLocalizedString("Page Zoom", comment: ""),
                symbolName: "plus.magnifyingglass",
                isEnabled: hasPage,
                handler: { [weak self] in
                    self?.showPageZoom()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .reader,
                title: NSLocalizedString("Show Reader", comment: ""),
                symbolName: "doc.text",
                isEnabled: isReaderable,
                handler: { [weak self] in
                    self?.showReader()
                }
            )
        )
        
        items.append(
            BottomMenuViewController.Item(
                kind: .settings,
                title: NSLocalizedString("Settings", comment: ""),
                symbolName: "gearshape",
                isEnabled: true,
                handler: { [weak self] in
                    self?.presentSettingsStandalone()
                }
            )
        )
        
        return BottomMenuViewController.State(
            title: title,
            favicon: tab?.favicon,
            items: items,
            moreActions: makeBottomMenuMoreActions(
                hasPage: hasPage,
                isInFavorites: isInFavorites,
                isPrivate: isPrivate
            )
        )
    }
    
    private func makeBottomMenuMoreActions(
        hasPage: Bool,
        isInFavorites: Bool,
        isPrivate: Bool
    ) -> [UIMenuElement] {
        var actions: [UIMenuElement] = []
        
        if hasPage {
            actions.append(
                UIAction(
                    title: NSLocalizedString("Website Settings", comment: ""),
                    image: UIImage(named: "reynard.gear")
                ) { [weak self] _ in
                    self?.performAfterDismissingBottomMenu { [weak self] in
                        self?.presentWebsiteSettings()
                    }
                }
            )
            actions.append(
                UIAction(
                    title: NSLocalizedString("Cookie", comment: ""),
                    image: UIImage(systemName: "cookie") ?? UIImage(systemName: "list.bullet.rectangle")
                ) { [weak self] _ in
                    self?.performAfterDismissingBottomMenu { [weak self] in
                        self?.presentCookieViewer()
                    }
                }
            )
        }
        
        if hasPage, !isInFavorites, !isPrivate {
            actions.append(
                UIAction(
                    title: NSLocalizedString("Add to Favorites", comment: ""),
                    image: UIImage(named: "reynard.star")
                ) { [weak self] _ in
                    self?.performAfterDismissingBottomMenu { [weak self] in
                        self?.presentBookmarkEditor(addToFavorites: true)
                    }
                }
            )
        }
        
        actions.append(
            UIAction(
                title: NSLocalizedString("Hide Toolbar", comment: ""),
                image: UIImage(named: "reynard.arrow.up.left.and.arrow.down.right")
            ) { [weak self] _ in
                self?.performAfterDismissingBottomMenu { [weak self] in
                    self?.toolbarController.collapseUntilReset()
                }
            }
        )
        
        let addonItems = addonCoordinator.currentSiteMenuItems()
        let addonChildren: [UIMenuElement]
        if addonItems.isEmpty {
            addonChildren = [
                UIAction(
                    title: NSLocalizedString("No Add-ons", comment: ""),
                    image: UIImage(named: "reynard.puzzlepiece.extension"),
                    attributes: .disabled
                ) { _ in }
            ]
        } else {
            addonChildren = addonItems.map { item in
                UIAction(
                    title: item.title,
                    image: addonCoordinator.menuIcon(for: item.addon)
                ) { [weak self] _ in
                    self?.performAfterDismissingBottomMenu { [weak self] in
                        self?.addonCoordinator.activateMenuItem(item)
                    }
                }
            }
        }
        actions.append(
            UIMenu(
                title: NSLocalizedString("Add-ons", comment: ""),
                image: UIImage(named: "reynard.puzzlepiece.extension"),
                identifier: UIMenu.Identifier("com.minh-ton.Reynard.BottomMenu.Addons"),
                children: addonChildren
            )
        )
        
        return actions
    }
    
    private func performAfterDismissingBottomMenu(_ action: @escaping () -> Void) {
        guard let menu = presentedViewController as? BottomMenuViewController else {
            action()
            return
        }
        menu.dismiss(animated: true, completion: action)
    }

    func presentCookieViewer() {
        guard let tab = tabManager.selectedTab,
              let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString),
              url.host != nil else {
            return
        }
        let controller = CookieViewerViewController(url: url, isPrivate: tab.isPrivate)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .pad ? .formSheet : .pageSheet
        present(navigation, animated: true)
    }
    
    // MARK: - Actions
    
    private func toggleWebsiteModeFromBottomMenu() {
        guard tabManager.changeWebsiteModeForSelectedTab() else {
            return
        }
        refreshAddressBar()
    }
    
    private func toggleBookmarkFromBottomMenu() {
        guard let tab = tabManager.selectedTab,
              let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString) else {
            return
        }
        
        if let bookmark = BookmarkStore.shared.bookmark(savedFor: url) {
            _ = BookmarkStore.shared.removeBookmark(guid: bookmark.guid)
            return
        }
        presentBookmarkEditor(addToFavorites: false)
    }
    
    private func shareCurrentPageFromBottomMenu() {
        guard let tab = tabManager.selectedTab,
              let url = tab.shareableURL else {
            return
        }
        let sourceView: UIView = view
        presentShareSheet(
            items: [url],
            sourceView: sourceView,
            sourceRect: CGRect(
                x: sourceView.bounds.midX,
                y: sourceView.bounds.maxY - 120,
                width: 1,
                height: 1
            ),
            applicationActivities: [
                BookmarkActivity(url: url),
                AddToFavoritesActivity(url: url),
                FindInPageActivity(url: url),
                PagePrintActivity(session: tab.session, jobName: tab.title)
            ],
            onActivityPerformed: { [weak self] activityType in
                guard let self else {
                    return
                }
                if activityType == BookmarkActivity.identifier {
                    self.presentBookmarkEditor(addToFavorites: false)
                } else if activityType == AddToFavoritesActivity.identifier {
                    self.presentBookmarkEditor(addToFavorites: true)
                } else if activityType == FindInPageActivity.identifier {
                    self.browserChrome.showActionBar(.findInPage(), animated: true)
                }
            }
        )
    }
    
    private func presentTranslationLanguagePicker() {
        guard let tab = tabManager.selectedTab,
              let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString),
              url.host != nil else {
            return
        }
        
        let targetCode = Prefs.TranslationSettings.targetLanguage
        let targetName = TranslationLanguageCatalog.name(for: targetCode)
        let isTranslating = tabManager.translation.isActive(for: tab)
        
        let controller = UIAlertController(
            title: NSLocalizedString("Translate", comment: ""),
            message: NSLocalizedString("Translate this page in place or open it in Baidu Translate", comment: ""),
            preferredStyle: .actionSheet
        )
        
        if isTranslating {
            controller.addAction(
                UIAlertAction(
                    title: NSLocalizedString("Show Original", comment: ""),
                    style: .default
                ) { [weak self] _ in
                    self?.tabManager.translation.restoreOriginal(for: tab)
                }
            )
        } else {
            controller.addAction(
                UIAlertAction(
                    title: String(format: NSLocalizedString("Translate in Place (%@)", comment: ""), targetName),
                    style: .default
                ) { [weak self] _ in
                    self?.tabManager.translation.startTranslation(for: tab, target: targetCode)
                }
            )
        }
        
        controller.addAction(
            UIAlertAction(
                title: NSLocalizedString("Open in Baidu Translate", comment: ""),
                style: .default
            ) { [weak self] _ in
                self?.openTranslationTab(for: tab, languageCode: targetCode)
            }
        )
        
        controller.addAction(
            UIAlertAction(
                title: String(format: NSLocalizedString("Target Language: %@", comment: ""), targetName),
                style: .default
            ) { [weak self] _ in
                self?.presentTranslationTargetLanguageChooser(for: tab)
            }
        )
        
        controller.addAction(
            UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        )
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(controller, animated: true)
    }
    
    private func presentTranslationTargetLanguageChooser(for tab: Tab) {
        let selectedCode = Prefs.TranslationSettings.targetLanguage
        let controller = UIAlertController(
            title: NSLocalizedString("Target Language", comment: ""),
            message: nil,
            preferredStyle: .actionSheet
        )
        for language in TranslationLanguageCatalog.all {
            let marker = language.code == selectedCode ? " ✓" : ""
            controller.addAction(
                UIAlertAction(
                    title: "\(language.name)\(marker)",
                    style: .default
                ) { [weak self] _ in
                    guard let self else {
                        return
                    }
                    Prefs.TranslationSettings.targetLanguage = language.code
                    if self.tabManager.translation.isActive(for: tab) {
                        self.tabManager.translation.startTranslation(
                            for: tab,
                            target: language.code
                        )
                    }
                }
            )
        }
        controller.addAction(
            UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        )
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(controller, animated: true)
    }
    
    private func openTranslationTab(for tab: Tab, languageCode: String) {
        guard let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: urlString),
              let host = url.host,
              !host.isEmpty else {
            return
        }
        // Open the same URL in a new tab, then request translation so the
        // in-place translator runs on the loaded document with its original
        // CSS, buttons, links and layout intact.
        let newTab = tabManager.createTab(selecting: true, target: .afterSelected)
        tabManager.browse(to: url.absoluteString, in: newTab)
        tabManager.translation.startTranslation(for: newTab, target: languageCode)
    }
    
    func presentWebImagesPanel() {
        guard let tab = tabManager.selectedTab,
              let urlString = tab.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              URL(string: urlString)?.host != nil else {
            return
        }
        let controller = WebImagesViewController(tab: tab, readerMode: tabManager.readerMode)
        presentContentModal(controller)
    }
    
    func presentSettingsStandalone() {
        if browserLayout.interfaceIdiom == .pad,
           browserLayout.chromeMode == .pad {
            sidebarCoordinator.showSection(.settings)
            return
        }
        let controller = SettingsViewController()
        controller.isStandalonePresentation = true
        presentContentModal(controller)
    }
}