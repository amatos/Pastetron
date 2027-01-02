import SwiftUI

struct HistoryRow: View {
    let item: ClipboardItem
    /// How much of the item has been downloaded, from 0 to 1, or nil if no download is under way.
    var download: Double?
    let onCopy: () -> Void
    let onRecognizesTextChange: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onCopy) { content }
                .buttonStyle(.plain)
                .accessibilityHint("Copies this item")
            // Controls inside a button can't be used on their own.
            if item.imageType != nil { imageDetails }
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(.separator)) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if item.imageType != nil {
                ImagePreview(item: item)
            } else {
                HStack(spacing: 8) {
                    if let code = item.colorCode { ColorSwatch(code: code) }
                    Text(plainText)
                        .lineLimit(3)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            if item.needsUpload, !item.isContentInCloud {
                Label("Waiting to be sent", systemImage: "icloud.and.arrow.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            if let download {
                ProgressView(value: download)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .accessibilityLabel("Downloading")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var imageDetails: some View {
        HStack {
            if let width = item.imageWidth, let height = item.imageHeight {
                Text(verbatim: "\(width) × \(height)")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(width) by \(height) pixels")
            }
            Spacer()
            Toggle(
                "Searchable text",
                isOn: Binding(get: { item.recognizesText }, set: { onRecognizesTextChange($0) })
            )
            .toggleStyle(CheckboxStyle())
        }
        .font(.caption)
        .padding(.horizontal, 12)
    }

    private var header: some View {
        let background = item.sourceAppColor.map(RGBColor.init(hex:)) ?? .neutral
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            Text(item.typeName).fontWeight(.semibold)
            Text(item.copiedAt, format: .relative(presentation: .named))
            if let name = item.sourceAppName {
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                // A long name must not push the other parts out.
                Text(name)
                    .layoutPriority(-1)
                    .accessibilityLabel("From \(name)")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .foregroundStyle(background.textColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background.color)
    }

    /// A copy can be megabytes long, so only the visible start is laid out.
    private var plainText: String {
        item.text.prefix(FormattedPreview.maximumLength).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// iOS has no checkbox of its own, and a switch would stand out more than the image.
private struct CheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .imageScale(.large)
                    .foregroundStyle(.tint)
                configuration.label
            }
            // The smallest size that is easy to tap.
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private struct ImagePreview: View {
    let item: ClipboardItem

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 4))
            } else {
                Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        // The height is fixed so that rows don't jump when their preview appears.
        .frame(height: 120)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background { if image != nil { Checkerboard() } }
        .accessibilityHidden(true)
        .task {
            guard let preview = item.preview.flatMap(UIImage.init) else { return }
            image = await preview.byPreparingForDisplay()
        }
    }
}
