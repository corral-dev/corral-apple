import SwiftUI
import WebKit

private enum PlannerWebScheme {
    static let scheme = "corral-plan"
    static let entryURL = URL(string: "corral-plan://app/index.html")!
}

private final class PlannerBundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let rootURL: URL?
    private let diagramsURL: URL?

    override init() {
        self.rootURL = Bundle.main.resourceURL?.appendingPathComponent("PlanRunner", isDirectory: true)
        self.diagramsURL = Bundle.main.resourceURL?.appendingPathComponent("ChatDiagrams", isDirectory: true)
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let reqURL = urlSchemeTask.request.url, let rootURL else {
            urlSchemeTask.didFailWithError(NSError(domain: "PlannerWebView", code: 404))
            return
        }
        var relPath = reqURL.path
        if relPath.isEmpty || relPath == "/" {
            relPath = "index.html"
        } else if relPath.hasPrefix("/") {
            relPath.removeFirst()
        }
        let baseURL: URL
        let subPath: String
        if relPath.hasPrefix("_diagrams/"), let diagramsURL {
            baseURL = diagramsURL
            subPath = String(relPath.dropFirst("_diagrams/".count))
        } else {
            baseURL = rootURL
            subPath = relPath
        }
        let targetURL = baseURL.appendingPathComponent(subPath).standardizedFileURL
        guard targetURL.path.hasPrefix(baseURL.standardizedFileURL.path),
              let data = try? Data(contentsOf: targetURL)
        else {
            urlSchemeTask.didFailWithError(NSError(domain: "PlannerWebView", code: 404))
            return
        }
        let mime = Self.mimeType(for: targetURL.pathExtension)
        let response = URLResponse(
            url: reqURL,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: mime.hasPrefix("text/") || mime.contains("javascript") ? "utf-8" : nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": "text/html"
        case "js", "mjs": "application/javascript"
        case "css": "text/css"
        case "json": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "woff2": "font/woff2"
        default: "application/octet-stream"
        }
    }
}

enum PlannerWebAction: Sendable {
    case ready
    case run(planId: String)
    case abort(planId: String)
    case rerun(planId: String, nodeId: String, resetSession: Bool)
    case gateApprove(planId: String, nodeId: String, note: String?)
    case gateReject(planId: String, nodeId: String, note: String)
    case openSession(sessionRef: String)
}

@MainActor
final class PlannerWebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var onAction: ((PlannerWebAction) -> Void)?
    weak var webView: WKWebView?
    private var isPageReady = false
    private var pendingSnapshotJSON: String?

    func pushSnapshotJSON(_ json: String?) {
        guard let json else { return }
        pendingSnapshotJSON = json
        guard isPageReady, let webView else { return }
        evaluateReceive(json: json, in: webView)
    }

    private func evaluateReceive(json: String, in webView: WKWebView) {
        let js = "window.__corralPlannerReceive && window.__corralPlannerReceive(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "corralPlanner",
              let body = message.body as? [String: Any],
              let type = (body["action"] as? String) ?? (body["type"] as? String)
        else { return }

        switch type {
        case "ready":
            isPageReady = true
            if let pending = pendingSnapshotJSON, let webView {
                evaluateReceive(json: pending, in: webView)
            }
            onAction?(.ready)
        case "run":
            if let planId = body["plan_id"] as? String, !planId.isEmpty {
                onAction?(.run(planId: planId))
            }
        case "abort":
            if let planId = body["plan_id"] as? String, !planId.isEmpty {
                onAction?(.abort(planId: planId))
            }
        case "rerun":
            if let planId = body["plan_id"] as? String,
               let nodeId = body["node_id"] as? String,
               !planId.isEmpty, !nodeId.isEmpty
            {
                let resetSession = (body["reset_session"] as? Bool) ?? false
                onAction?(.rerun(planId: planId, nodeId: nodeId, resetSession: resetSession))
            }
        case "gate_approve":
            if let planId = body["plan_id"] as? String,
               let nodeId = body["node_id"] as? String,
               !planId.isEmpty, !nodeId.isEmpty
            {
                let note = body["note"] as? String
                onAction?(.gateApprove(planId: planId, nodeId: nodeId, note: note))
            }
        case "gate_reject":
            if let planId = body["plan_id"] as? String,
               let nodeId = body["node_id"] as? String,
               let note = body["note"] as? String,
               !planId.isEmpty, !nodeId.isEmpty, !note.isEmpty
            {
                onAction?(.gateReject(planId: planId, nodeId: nodeId, note: note))
            }
        case "open_session":
            if let ref = body["session_ref"] as? String, !ref.isEmpty {
                onAction?(.openSession(sessionRef: ref))
            }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isPageReady, let pending = pendingSnapshotJSON {
            isPageReady = true
            evaluateReceive(json: pending, in: webView)
        }
    }
}

#if os(macOS)
struct PlannerWebViewRepresentable: NSViewRepresentable {
    let snapshotJSON: String?
    let onAction: (PlannerWebAction) -> Void

    func makeCoordinator() -> PlannerWebCoordinator {
        let coordinator = PlannerWebCoordinator()
        coordinator.onAction = onAction
        return coordinator
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(PlannerBundleSchemeHandler(), forURLScheme: PlannerWebScheme.scheme)
        config.userContentController.add(context.coordinator, name: "corralPlanner")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        webView.load(URLRequest(url: PlannerWebScheme.entryURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        context.coordinator.pushSnapshotJSON(snapshotJSON)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: PlannerWebCoordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "corralPlanner")
    }
}
#elseif os(iOS)
struct PlannerWebViewRepresentable: UIViewRepresentable {
    let snapshotJSON: String?
    let onAction: (PlannerWebAction) -> Void

    func makeCoordinator() -> PlannerWebCoordinator {
        let coordinator = PlannerWebCoordinator()
        coordinator.onAction = onAction
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(PlannerBundleSchemeHandler(), forURLScheme: PlannerWebScheme.scheme)
        config.userContentController.add(context.coordinator, name: "corralPlanner")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        context.coordinator.webView = webView
        webView.load(URLRequest(url: PlannerWebScheme.entryURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        context.coordinator.pushSnapshotJSON(snapshotJSON)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: PlannerWebCoordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "corralPlanner")
    }
}
#endif

struct PlannerSheetView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let plans: [PlannerSummary]
    var onOpenSession: ((String) -> Void)? = nil
    @State private var selectedPlanId: String
    @State private var snapshotJSON: String?
    @State private var errorMessage: String?

    init(plans: [PlannerSummary], onOpenSession: ((String) -> Void)? = nil) {
        self.plans = plans
        self.onOpenSession = onOpenSession
        _selectedPlanId = State(initialValue: plans.first?.planId ?? "")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Palette.pageCanvas.ignoresSafeArea()
                if let errorMessage, snapshotJSON == nil {
                    ContentUnavailableView(
                        "planner.unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else {
                    PlannerWebViewRepresentable(snapshotJSON: snapshotJSON) { action in
                        handleWebAction(action)
                    }
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle(currentPlanTitle)
            .inlineNavigationTitle()
            .toolbar {
                if plans.count > 1 {
                    ToolbarItem(placement: .automatic) {
                        Picker("planner.title", selection: $selectedPlanId) {
                            ForEach(plans) { plan in
                                Text(plan.title).tag(plan.planId)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(.primary)
                    }
                }
                ToolbarItem(placement: .corralTrailing) {
                    if #available(iOS 26.0, macOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                            .tint(.primary)
                    } else {
                        Button("action.dismiss", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .tint(.primary)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 920, idealWidth: 1120, minHeight: 620, idealHeight: 740)
        #endif
        .task(id: selectedPlanId) {
            await pollSnapshotLoop()
        }
    }

    private var currentPlanTitle: String {
        plans.first(where: { $0.planId == selectedPlanId })?.title ?? String(localized: "planner.title")
    }

    private func pollSnapshotLoop() async {
        guard !selectedPlanId.isEmpty else { return }
        while !Task.isCancelled {
            await refreshSnapshot()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func refreshSnapshot() async {
        guard let client = appModel.client, !selectedPlanId.isEmpty else { return }
        do {
            let json = try await client.plannerGetSnapshotJSON(planId: selectedPlanId)
            snapshotJSON = json
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleWebAction(_ action: PlannerWebAction) {
        switch action {
        case .ready:
            Task { await refreshSnapshot() }
        case .run(let planId):
            Task {
                do {
                    _ = try await appModel.client?.plannerRun(planId: planId)
                    await refreshSnapshot()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .abort(let planId):
            Task {
                do {
                    _ = try await appModel.client?.plannerAbort(planId: planId)
                    await refreshSnapshot()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .rerun(let planId, let nodeId, let resetSession):
            Task {
                do {
                    _ = try await appModel.client?.plannerRerun(
                        planId: planId,
                        nodeId: nodeId,
                        resetSession: resetSession
                    )
                    await refreshSnapshot()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .gateApprove(let planId, let nodeId, let note):
            Task {
                do {
                    _ = try await appModel.client?.plannerGateApprove(
                        planId: planId,
                        nodeId: nodeId,
                        note: note
                    )
                    await refreshSnapshot()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .gateReject(let planId, let nodeId, let note):
            Task {
                do {
                    _ = try await appModel.client?.plannerGateReject(
                        planId: planId,
                        nodeId: nodeId,
                        note: note
                    )
                    await refreshSnapshot()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .openSession(let ref):
            dismiss()
            onOpenSession?(ref)
        }
    }
}
