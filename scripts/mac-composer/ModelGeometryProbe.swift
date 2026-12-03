import AppKit
import SwiftUI

/// Renders the production composer into a native window for a pixel-level
/// typography regression, without opening a session or using the pointer.
@MainActor
struct ModelGeometryProbe {
    static func run() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let environment = ProcessInfo.processInfo.environment
        let interactive = environment["CORRAL_MODEL_MENU"] == "1"
        let scale = CGFloat(Double(environment["CORRAL_MODEL_SCALE"] ?? "1") ?? 1)
        let state = ComposerState()
        let catalog = interactive ? SessionModelsResponse(
            currentModel: "model-a", currentEffort: "medium",
            canSwitchModel: true, canSwitchEffort: true,
            models: [
                SessionModelOption(id: "model-a", label: "Gemini 4 Neon", efforts: ["medium", "high"]),
                SessionModelOption(id: "model-b", label: "Other")
            ]
        ) : nil
        let root = ModelGeometryScreen(state: state, catalog: catalog)
            .environment(\.interfaceScale, scale)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = environment["CORRAL_MODEL_WINDOW_TITLE"] ?? "Corral Model Geometry Probe"
        window.contentView = host
        window.orderBack(nil)
        ComposerProbe.pump(host)
        FileHandle.standardOutput.write(Data("MODEL_WINDOW_READY\n".utf8))
        NSApplication.shared.run()
        window.close()
    }
}

private struct ModelGeometryScreen: View {
    let state: ComposerState
    let catalog: SessionModelsResponse?

    var body: some View {
        @Bindable var state = state
        VStack {
            Spacer()
            ComposerBar(text: $state.text, attachments: $state.attachments,
                        fileAttachments: $state.fileAttachments,
                        modelParts: ComposerModelParts(model: "Gemini 4 Neon", effort: "Medium"),
                        modelCatalog: catalog,
                        onSelectModel: catalog == nil ? nil : { _ in },
                        onSelectEffort: catalog == nil ? nil : { _ in },
                        onSend: { _, _, _ in })
        }
        .background(Color.black)
    }
}
