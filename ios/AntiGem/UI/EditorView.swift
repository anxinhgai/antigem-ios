// Swift 5 · iOS 15.0+ · Code editor
// Android equivalent: ui/ide (Compose + a syntax-highlighting text engine).
// iOS 15 has no native code editor; this is a plain TextEditor over the bridge
// filesystem with a path bar. Deliberately small: highlight and tree views are
// additive, the file I/O contract is what has to be right first.

import SwiftUI

struct EditorView: View {
    @EnvironmentObject private var bridge: BridgeClient
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme

    @State private var path: String = ""
    @State private var text: String = ""
    @State private var dirty = false
    @State private var status: String = "no file"
    @State private var browsing = false
    @State private var entries: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            pathBar
            Divider()
            TextEditor(text: $text)
                .font(Theme.mono(CGFloat(settings.fontSize)))
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .background(Theme.surface(scheme))
                .onChange(of: text) { _ in dirty = true }
        }
        .navigationTitle("Editor")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    Task { await browse(settings.workspacePath) }
                } label: {
                    Image(systemName: "folder")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await save() }
                } label: {
                    Image(systemName: dirty ? "square.and.arrow.down.fill" : "square.and.arrow.down")
                }
                .disabled(path.isEmpty || !dirty)
            }
        }
        .sheet(isPresented: $browsing) {
            NavigationView { browserList }
                .navigationViewStyle(.stack)
        }
    }

    private var pathBar: some View {
        HStack(spacing: 6) {
            Text(status)
                .font(Theme.mono(11))
                .foregroundColor(Theme.dimText(scheme))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
            if dirty {
                Text("●")
                    .font(.system(size: 9))
                    .foregroundColor(.orange)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.elevated(scheme))
    }

    private var browserList: some View {
        List(entries, id: \.self) { entry in
            Button {
                let node = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
                let next = (settings.workspacePath as NSString).appendingPathComponent(node)
                Task {
                    if entry.hasSuffix("/") {
                        await browse(next)
                    } else {
                        await open(next)
                        browsing = false
                    }
                }
            } label: {
                HStack {
                    Image(systemName: entry.hasSuffix("/") ? "folder" : "doc.text")
                        .foregroundColor(entry.hasSuffix("/") ? Theme.accent : Theme.dimText(scheme))
                    Text(entry)
                        .font(Theme.mono(13))
                }
            }
        }
        .navigationTitle("Workspace")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Done") { browsing = false }
            }
        }
    }

    private func browse(_ directory: String) async {
        do {
            entries = try await bridge.listDirectory(directory)
            status = directory
            browsing = true
        } catch {
            status = "list failed: \(error.localizedDescription)"
        }
    }

    private func open(_ file: String) async {
        do {
            text = try await bridge.readFile(file)
            path = file
            dirty = false
            status = file
        } catch {
            status = "open failed: \(error.localizedDescription)"
        }
    }

    private func save() async {
        do {
            try await bridge.writeFile(path, content: text)
            dirty = false
            status = "saved \(path)"
        } catch {
            status = "save failed: \(error.localizedDescription)"
        }
    }
}
