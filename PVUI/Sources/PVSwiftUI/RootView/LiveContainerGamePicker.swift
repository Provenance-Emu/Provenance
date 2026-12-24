import SwiftUI
import UniformTypeIdentifiers

#if !os(tvOS)
enum LibraryImportHost {
    // Host hint only. Never read or retain the container path.
    static var isLiveContainer: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        getenv("LC_HOME_PATH") != nil
        #else
        false
        #endif
    }
}

extension View {
    /// A guest can get stuck in Files before the open-in-place completion runs.
    /// Request copies up front. Keep native file-provider behavior everywhere else.
    @ViewBuilder
    func libraryGameImporter(
        isPresented: Binding<Bool>,
        types: [UTType],
        completion: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        if LibraryImportHost.isLiveContainer {
            #if os(iOS)
            sheet(isPresented: isPresented) {
                LiveContainerGamePicker(types: types) { urls in
                    isPresented.wrappedValue = false
                    if !urls.isEmpty { completion(.success(urls)) }
                }
            }
            #endif
        } else {
            fileImporter(isPresented: isPresented, allowedContentTypes: types, allowsMultipleSelection: true, onCompletion: completion)
        }
    }
}

#if os(iOS)
private struct LiveContainerGamePicker: UIViewControllerRepresentable {
    let types: [UTType]
    let finish: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let finish: ([URL]) -> Void

        init(finish: @escaping ([URL]) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish([])
        }
    }
}
#endif
#endif
