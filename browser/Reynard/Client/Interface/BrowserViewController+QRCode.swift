//
//  BrowserViewController+QRCode.swift
//  Reynard
//

import UIKit

extension BrowserViewController: QRScannerViewControllerDelegate {
    func presentQRScanner() {
        guard presentedViewController == nil else {
            return
        }
        let controller = QRScannerViewController()
        controller.delegate = self
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: true)
    }

    func qrScanner(_ controller: QRScannerViewController, didScan code: String) {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        controller.dismiss(animated: true) { [weak self] in
            guard let self, !value.isEmpty else {
                return
            }
            self.tabManager.browse(to: value)
        }
    }
}
