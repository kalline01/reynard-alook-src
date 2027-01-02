//
//  QRScannerViewController.swift
//  Reynard
//

import AVFoundation
import CoreImage
import UIKit

protocol QRScannerViewControllerDelegate: AnyObject {
    func qrScanner(_ controller: QRScannerViewController, didScan code: String)
}

final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate,
    UIImagePickerControllerDelegate, UINavigationControllerDelegate
{
    weak var delegate: QRScannerViewControllerDelegate?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.reynard.qr-scanner")
    private lazy var previewLayer = AVCaptureVideoPreviewLayer(session: session)
    private let metadataOutput = AVCaptureMetadataOutput()
    private let maskLayer = CAShapeLayer()
    private let scanFrameView = UIView()
    private let hintLabel = UILabel()
    private let torchButton = UIButton(type: .system)
    private let libraryButton = UIButton(type: .system)
    private var videoDevice: AVCaptureDevice?
    private var hasScanned = false
    private var isPickingImage = false
    private var isConfigured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configurePreview()
        configureOverlay()
        prepareCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
        updateScanMask()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    private func configurePreview() {
        previewLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer)
    }

    private func configureOverlay() {
        scanFrameView.translatesAutoresizingMaskIntoConstraints = false
        scanFrameView.layer.borderColor = UIColor.white.cgColor
        scanFrameView.layer.borderWidth = 2
        scanFrameView.layer.cornerRadius = 12
        scanFrameView.backgroundColor = .clear
        view.addSubview(scanFrameView)

        let side = min(UIScreen.main.bounds.width * 0.68, 280)
        NSLayoutConstraint.activate([
            scanFrameView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            scanFrameView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -30),
            scanFrameView.widthAnchor.constraint(equalToConstant: side),
            scanFrameView.heightAnchor.constraint(equalToConstant: side),
        ])

        let closeButton = UIButton(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        closeButton.layer.cornerRadius = 18
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        closeButton.accessibilityLabel = NSLocalizedString("Close", comment: "")
        view.addSubview(closeButton)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("Scan QR Code", comment: "")
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        view.addSubview(titleLabel)

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.text = NSLocalizedString("Place the QR code inside the frame", comment: "")
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.9)
        hintLabel.font = .systemFont(ofSize: 14)
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        view.addSubview(hintLabel)

        torchButton.translatesAutoresizingMaskIntoConstraints = false
        torchButton.setImage(UIImage(systemName: "bolt.slash.fill"), for: .normal)
        torchButton.tintColor = .white
        torchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        torchButton.layer.cornerRadius = 22
        torchButton.addTarget(self, action: #selector(toggleTorch), for: .touchUpInside)
        torchButton.accessibilityLabel = NSLocalizedString("Flashlight", comment: "")
        torchButton.isHidden = true

        libraryButton.translatesAutoresizingMaskIntoConstraints = false
        libraryButton.setImage(
            UIImage(
                systemName: "photo.on.rectangle",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
            for: .normal)
        libraryButton.setTitle(" " + NSLocalizedString("Album", comment: ""), for: .normal)
        libraryButton.tintColor = .white
        libraryButton.setTitleColor(.white, for: .normal)
        libraryButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        libraryButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        libraryButton.layer.cornerRadius = 22
        libraryButton.addTarget(self, action: #selector(chooseFromLibrary), for: .touchUpInside)
        libraryButton.accessibilityLabel = NSLocalizedString("Choose QR Code from Photos", comment: "")

        let bottomControls = UIStackView(arrangedSubviews: [libraryButton, torchButton])
        bottomControls.translatesAutoresizingMaskIntoConstraints = false
        bottomControls.axis = .horizontal
        bottomControls.alignment = .center
        bottomControls.spacing = 16
        view.addSubview(bottomControls)

        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),

            hintLabel.topAnchor.constraint(equalTo: scanFrameView.bottomAnchor, constant: 18),
            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            bottomControls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -26),
            libraryButton.widthAnchor.constraint(equalToConstant: 112),
            libraryButton.heightAnchor.constraint(equalToConstant: 44),
            torchButton.widthAnchor.constraint(equalToConstant: 44),
            torchButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func updateScanMask() {
        let path = UIBezierPath(rect: view.bounds)
        let cutout = UIBezierPath(roundedRect: scanFrameView.frame, cornerRadius: 12)
        path.append(cutout)
        maskLayer.path = path.cgPath
        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(0.45).cgColor
        if maskLayer.superlayer == nil {
            view.layer.insertSublayer(maskLayer, above: previewLayer)
        }
    }

    private func prepareCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.configureSession()
                    } else {
                        DispatchQueue.main.async { self.showPermissionAlert() }
                    }
                }
            }
        default:
            DispatchQueue.main.async { [weak self] in
                self?.showPermissionAlert()
            }
        }
    }

    private func configureSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showCameraUnavailable() }
                return
            }
            self.videoDevice = device
            self.session.addInput(input)
            guard self.session.canAddOutput(self.metadataOutput) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.showCameraUnavailable() }
                return
            }
            self.session.addOutput(self.metadataOutput)
            self.metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
            if self.metadataOutput.availableMetadataObjectTypes.contains(.qr) {
                self.metadataOutput.metadataObjectTypes = [.qr]
            }
            self.session.commitConfiguration()
            self.isConfigured = true
            self.session.startRunning()
            DispatchQueue.main.async {
                self.torchButton.isHidden = !device.hasTorch
            }
        }
    }

    private func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.isConfigured, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func showPermissionAlert() {
        let alert = UIAlertController(
            title: NSLocalizedString("Camera Access Needed", comment: ""),
            message: NSLocalizedString("Allow camera access in Settings to scan QR codes.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Open Settings", comment: ""), style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }

    private func showCameraUnavailable() {
        let alert = UIAlertController(
            title: NSLocalizedString("Camera Unavailable", comment: ""),
            message: NSLocalizedString("No usable camera was found on this device.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        present(alert, animated: true)
    }

    @objc private func chooseFromLibrary() {
        isPickingImage = true
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.mediaTypes = ["public.image"]
        picker.delegate = self
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in
            self?.isPickingImage = false
        }
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let image = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage)
        picker.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.isPickingImage = false
            if let image {
                self.scan(image: image)
            } else {
                self.showNoQRCodeFound()
            }
        }
    }

    private func scan(image: UIImage) {
        guard !hasScanned else {
            return
        }
        guard let ciImage = CIImage(image: image) else {
            showNoQRCodeFound()
            return
        }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) ?? []
        for feature in features {
            if let qrFeature = feature as? CIQRCodeFeature,
               let value = qrFeature.messageString,
               !value.isEmpty
            {
                finishScan(with: value)
                return
            }
        }
        showNoQRCodeFound()
    }

    private func showNoQRCodeFound() {
        let alert = UIAlertController(
            title: NSLocalizedString("No QR Code Found", comment: ""),
            message: NSLocalizedString("Try another image.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        present(alert, animated: true)
    }

    private func finishScan(with value: String) {
        guard !hasScanned else {
            return
        }
        hasScanned = true
        stopSession()
        delegate?.qrScanner(self, didScan: value)
    }

    @objc private func close() {
        stopSession()
        dismiss(animated: true)
    }

    @objc private func toggleTorch() {
        guard let device = videoDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = device.torchMode == .on ? .off : .on
            device.unlockForConfiguration()
            let name = device.torchMode == .on ? "bolt.fill" : "bolt.slash.fill"
            torchButton.setImage(UIImage(systemName: name), for: .normal)
        } catch {}
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasScanned, !isPickingImage,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue,
              !value.isEmpty else {
            return
        }
        finishScan(with: value)
    }
}
