import CoreML
import Foundation
import SwiftData
import Vision

/// Reads the text that an image shows, on this Mac.
nonisolated enum TextRecognition {
    /// Returns an empty string if there is no text.
    @concurrent static func text(in image: Data) async throws -> String {
        var request = RecognizeTextRequest()
        // The fast level misreads accents.
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        // By default, text lower than 1/32 of the image is ignored, which is most text in a screenshot.
        request.minimumTextHeightFraction = 0
        do {
            return try await text(in: image, request)
        } catch  where !hasNeuralEngine {
            // The accurate level can't run in a virtual machine.
            request.recognitionLevel = .fast
            return try await text(in: image, request)
        }
    }

    private static var hasNeuralEngine: Bool {
        MLComputeDevice.allComputeDevices.contains { if case .neuralEngine = $0 { true } else { false } }
    }

    private static func text(in image: Data, _ request: RecognizeTextRequest) async throws -> String {
        // Spaces, so that search finds phrases that continue on the next line.
        try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }
}

/// Makes images searchable by the text they show.
extension HistoryStore {
    /// Recognizes the text of all images that don't have it yet, the newest first. If the user turned this off,
    /// it makes sure that no recognized text is left.
    func recognizeText(with recognize: (Data) async throws -> String = TextRecognition.text) async {
        // Images that can't be read now are tried again after the next change to history.
        var unreadable: Set<PersistentIdentifier> = []
        while settings.recognizesText, let id = nextImageToRecognize(except: unreadable) {
            guard let image = image(id), let text = try? await recognize(image) else {
                unreadable.insert(id)
                continue
            }
            // The item can have been removed, or its text turned off, in the meantime.
            guard settings.recognizesText, let item = try? item(id), item.recognizesText else { continue }
            item.recognizedText = text
            saveRecognition()
        }
        if !settings.recognizesText { forgetRecognizedText() }
    }

    /// For all images on this Mac. Turning this off doesn't change the choice made for each image.
    func setRecognizesText(_ isOn: Bool) {
        settings.recognizesText = isOn
        if !isOn { forgetRecognizedText() }
        // Images without text are noticed after a change.
        changeCount += 1
    }

    func setRecognizesText(_ isOn: Bool, of item: ClipboardItem) {
        // Later than the previous choice, even if that came from a Mac whose clock is ahead.
        let previous = item.recognizesTextChangedAt ?? .distantPast
        item.adopt(RecognitionChoice(isOn: isOn, changedAt: max(.now, previous.addingTimeInterval(0.001))))
        item.needsUpload = true
        save()
    }

    private func forgetRecognizedText() {
        let descriptor = FetchDescriptor<ClipboardItem>(predicate: #Predicate { $0.recognizedText != nil })
        guard let items = try? read(descriptor), !items.isEmpty else { return }
        for item in items { item.recognizedText = nil }
        saveRecognition()
    }

    private func nextImageToRecognize(except unreadable: Set<PersistentIdentifier>) -> PersistentIdentifier? {
        var descriptor = FetchDescriptor<ClipboardItem>(
            predicate: #Predicate { $0.imageType != nil && $0.recognizesText && $0.recognizedText == nil },
            sortBy: [SortDescriptor(\.copiedAt, order: .reverse)])
        descriptor.propertiesToFetch = [\.copiedAt]
        descriptor.fetchLimit = unreadable.count + 1
        return try? read(descriptor).map(\.persistentModelID).first { !unreadable.contains($0) }
    }

    private func image(_ id: PersistentIdentifier) -> Data? {
        // A separate context gives the memory for images back.
        try? item(id, in: ModelContext(container))?.imageData
    }

    private func item(_ id: PersistentIdentifier, in other: ModelContext? = nil) throws -> ClipboardItem? {
        try read(FetchDescriptor(predicate: #Predicate { $0.persistentModelID == id }), in: other).first
    }

    /// Recognized text stays on this Mac, so sync doesn't have to know.
    private func saveRecognition() {
        changeCount += 1
        saveQuietly()
    }
}
