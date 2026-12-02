import SwiftUI
import UniformTypeIdentifiers

/// Takes files dropped on the window. Left out of offscreen renders, which can't draw a drop target.
struct FileDrop: ViewModifier {
    @Binding var isTargeted: Bool
    var perform: ([URL]) -> Void
    @Environment(\.spotlightMockBackdrop) private var mock

    func body(content: Content) -> some View {
        if mock != nil {
            content
        } else {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                Task { @MainActor in
                    var urls: [URL] = []
                    for provider in providers {
                        if let data = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                           let url = URL(dataRepresentation: data, relativeTo: nil) {
                            urls.append(url)
                        }
                    }
                    if !urls.isEmpty { perform(urls) }
                }
                return true
            }
        }
    }
}

extension View {
    func fileDrop(isTargeted: Binding<Bool>, perform: @escaping ([URL]) -> Void) -> some View {
        modifier(FileDrop(isTargeted: isTargeted, perform: perform))
    }
}
