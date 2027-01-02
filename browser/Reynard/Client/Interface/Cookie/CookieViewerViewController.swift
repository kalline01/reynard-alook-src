//
//  CookieViewerViewController.swift
//  Reynard
//

import GeckoView
import UIKit

final class CookieViewerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let url: URL
    private let isPrivate: Bool
    private var cookies: [GeckoCookieInfo] = []
    private var isLoading = true

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let statusLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)

    init(url: URL, isPrivate: Bool) {
        self.url = url
        self.isPrivate = isPrivate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("Cookie", comment: "")
        view.backgroundColor = .systemGroupedBackground

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(close)
        )
        configureNavigationMenu()
        configureViews()
        loadCookies()
    }

    private func configureNavigationMenu() {
        let menuButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            style: .plain,
            target: self,
            action: #selector(showCookieActions(_:))
        )
        menuButton.accessibilityLabel = NSLocalizedString("More", comment: "")
        navigationItem.leftBarButtonItem = menuButton
    }

    @objc private func showCookieActions(_ sender: UIBarButtonItem) {
        let controller = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        controller.addAction(
            UIAlertAction(
                title: NSLocalizedString("Copy Cookie Text", comment: ""),
                style: .default
            ) { [weak self] _ in
                self?.copyCookieText()
            }
        )
        controller.addAction(
            UIAlertAction(
                title: NSLocalizedString("Copy Cookie Header", comment: ""),
                style: .default
            ) { [weak self] _ in
                self?.copyCookieHeader()
            }
        )
        controller.addAction(
            UIAlertAction(
                title: NSLocalizedString("Copy JSON", comment: ""),
                style: .default
            ) { [weak self] _ in
                self?.copyJSON()
            }
        )
        controller.addAction(
            UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        )
        if let popover = controller.popoverPresentationController {
            popover.barButtonItem = sender
        }
        present(controller, animated: true)
    }

    private func configureViews() {
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 15)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        view.addSubview(statusLabel)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        activityIndicator.startAnimating()
    }

    private func headerText() -> String {
        let host = url.host ?? url.absoluteString
        let privacy = isPrivate ? " · " + NSLocalizedString("Private Tab", comment: "") : ""
        return host + privacy
    }

    private func loadCookies() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await GeckoStorageController.cookies(
                    for: self.url,
                    privateBrowsingId: self.isPrivate
                )
                self.cookies = result
                self.isLoading = false
                self.activityIndicator.stopAnimating()
                self.tableView.reloadData()
                if result.isEmpty {
                    self.statusLabel.text = NSLocalizedString("No cookies for this website", comment: "")
                    self.statusLabel.isHidden = false
                }
            } catch {
                self.isLoading = false
                self.activityIndicator.stopAnimating()
                self.statusLabel.text = NSLocalizedString("Failed to read cookies", comment: "") + "\n" + error.localizedDescription
                self.statusLabel.isHidden = false
            }
        }
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    private func copyCookieText() {
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "\n")
        copyToPasteboard(value, emptyMessage: NSLocalizedString("No cookies to copy", comment: ""))
    }

    private func copyCookieHeader() {
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        copyToPasteboard(value, emptyMessage: NSLocalizedString("No cookies to copy", comment: ""))
    }

    private func copyJSON() {
        let payload: [[String: Any]] = cookies.map { cookie in
            [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path,
                "expires": cookie.expiresMilliseconds,
                "secure": cookie.secure,
                "httpOnly": cookie.httpOnly,
                "session": cookie.session,
                "sameSite": cookie.sameSite,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return
        }
        copyToPasteboard(string, emptyMessage: NSLocalizedString("No cookies to copy", comment: ""))
    }

    private func copyToPasteboard(_ value: String, emptyMessage: String) {
        guard !cookies.isEmpty else {
            presentToast(emptyMessage)
            return
        }
        UIPasteboard.general.string = value
        presentToast(NSLocalizedString("Copied", comment: ""))
    }

    private func presentToast(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak alert] in
            alert?.dismiss(animated: true)
        }
    }

    // MARK: - UITableView

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return cookies.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return "\(headerText()) · \(cookies.count)"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "CookieCell")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "CookieCell")
        let cookie = cookies[indexPath.row]
        cell.textLabel?.text = cookie.name
        cell.textLabel?.numberOfLines = 1
        cell.textLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        var details = [cookie.domain + cookie.path]
        details.append(cookie.session ? NSLocalizedString("Session", comment: "") : expiryText(cookie.expiresMilliseconds))
        if cookie.secure { details.append("Secure") }
        if cookie.httpOnly { details.append("HttpOnly") }
        details.append("SameSite: " + sameSiteText(cookie.sameSite))
        cell.detailTextLabel?.text = cookie.value + "\n" + details.joined(separator: " · ")
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.selectionStyle = .default
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let cookie = cookies[indexPath.row]
        UIPasteboard.general.string = "\(cookie.name)=\(cookie.value)"
        presentToast(NSLocalizedString("Copied", comment: ""))
    }

    private func expiryText(_ milliseconds: Int64) -> String {
        guard milliseconds > 0 else {
            return NSLocalizedString("Session", comment: "")
        }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
        return DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
    }

    private func sameSiteText(_ value: Int) -> String {
        switch value {
        case 1: return "Lax"
        case 2: return "Strict"
        case 3: return "Unset"
        default: return "None"
        }
    }
}
