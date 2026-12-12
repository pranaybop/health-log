import SwiftUI
import Vision
import VisionKit
import LogCore

/// Full-screen camera that reads one food barcode (EAN-13/8, UPC-A/E) and hands back its
/// number. Uses VisionKit's live scanner, so it needs an iPhone with a camera (not the Simulator).
struct BarcodeScanSheet: View {
    var onCode: (FoodBarcode.Code) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            BarcodeScanner { code in
                onCode(code)
                dismiss()
            }
            .ignoresSafeArea()
            .navigationTitle("Scan a barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Point the camera at the barcode on the package.")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
            }
        }
    }
}

private struct BarcodeScanner: UIViewControllerRepresentable {
    var onCode: (FoodBarcode.Code) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.parent = self
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: BarcodeScanner
        private var done = false
        init(_ parent: BarcodeScanner) { self.parent = parent }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                // A code that fails its check digit is a misread: keep looking.
                guard case .barcode(let barcode) = item, let raw = barcode.payloadStringValue,
                      let code = FoodBarcode.normalize(raw, hint: Self.hint(barcode.observation.symbology)) else { continue }
                done = true
                dataScanner.stopScanning()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                parent.onCode(code)
                return
            }
        }

        static func hint(_ symbology: VNBarcodeSymbology) -> FoodBarcode.Format? {
            switch symbology {
            case .upce: return .upcE
            case .ean8: return .ean8
            case .ean13: return .ean13
            default: return nil
            }
        }
    }
}
