import AppKit
import SwiftUI

// MARK: - Text recognition

/// A panel that shows the text recognized in an image. The text can be selected, copied and corrected
struct TextRecognitionView: View {
    let target: TextRecognitionTarget
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var finished = false
    /// Whether any text was found. Kept apart from the editable text, so deleting it all keeps the editor (rather than saying none was found)
    @State private var foundText = false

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
                } else if !foundText {
                    Text("No text was found in this image.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $text)
                        // While typing in the text, Esc would go to the text (word completion), so close the sheet here
                        .onKeyPress(.escape) {
                            dismiss()
                            return .handled
                        }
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
        .onExitCommand { dismiss() }   // Esc also closes it (in the text, Return starts a new line)
        .task {
            let url = target.url
            let quarterTurns = target.quarterTurns
            let lines = await Task.detached(priority: .userInitiated) {
                ViewerModel.recognizeText(in: url, quarterTurns: quarterTurns)
            }.value
            text = lines.joined(separator: "\n")
            foundText = !text.isEmpty
            finished = true
        }
    }
}
