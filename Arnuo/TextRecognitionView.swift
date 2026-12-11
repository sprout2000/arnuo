import AppKit
import SwiftUI

// MARK: - Text recognition

/// A panel that shows the text recognized in an image. The text can be selected, copied and corrected
struct TextRecognitionView: View {
    let target: TextRecognitionTarget
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recognized Text").font(.title2.bold())

            Group {
                if !finished {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Recognizing Text…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if text.isEmpty {
                    Text("No text was found in this image.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                }
            }
            .frame(height: 300)

            HStack {
                Spacer()
                Button("Copy All") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                }
                .disabled(text.isEmpty)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            let url = target.url
            let quarterTurns = target.quarterTurns
            let lines = await Task.detached(priority: .userInitiated) {
                ViewerModel.recognizeText(in: url, quarterTurns: quarterTurns)
            }.value
            text = lines.joined(separator: "\n")
            finished = true
        }
    }
}
