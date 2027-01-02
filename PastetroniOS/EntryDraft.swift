import Observation

/// What the user is writing or has pasted, but not added yet. It is kept apart from its view, which
/// disappears while the app is locked, and only in memory.
@Observable
final class EntryDraft {
    /// Whether the user is adding an entry. Closing the pane discards the draft.
    var isOpen = false {
        didSet {
            guard !isOpen else { return }
            text = ""
            pasted = nil
            recognizesText = true
        }
    }
    var text = ""
    /// Formatted text or an image, which can't be edited here.
    var pasted: CapturedContent?
    /// Whether the Macs may recognize the text in a pasted image.
    var recognizesText = true

    var content: CapturedContent? { pasted ?? CapturedContent(writtenText: text) }

    /// Plain text stays editable.
    func paste(_ content: CapturedContent) {
        if CapturedContent(writtenText: content.text) == content {
            pasted = nil
            text = content.text
        } else {
            pasted = content
        }
    }
}
