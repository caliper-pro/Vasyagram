import Foundation
import WebKit

/// Plugin code runs in a disposable Web Worker, without an Objective-C bridge or network access.
/// The page owns the timeout, so an infinite loop in a plugin cannot block its termination.
final class SGPluginScriptRuntime: NSObject, WKNavigationDelegate {
    // Reuse only the empty, ephemeral plugin data store, never the account's web data.
    // A new data store for every operation needlessly cold-starts WebKit processes.
    private static let pluginDataStore = WKWebsiteDataStore.nonPersistent()
    private static var idleWebView: WKWebView?
    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var owner: SGPluginScriptRuntime?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.receive(message.body)
        }
    }
    private let relay = Relay()
    private let webView: WKWebView
    private var completion: ((Result<String, Error>) -> Void)?
    private var timeout: DispatchWorkItem?
    private let operationId = UUID().uuidString
    private var phase = "loading WebKit page"
    private let onStage: ((String) -> Void)?
    init(source: String, input: String, hostView: UIView, onStage: ((String) -> Void)? = nil, completion: @escaping (Result<String, Error>) -> Void) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.pluginDataStore
        if let idle = Self.idleWebView {
            self.webView = idle
            Self.idleWebView = nil
        } else {
            self.webView = WKWebView(frame: .zero, configuration: configuration)
        }
        self.completion = completion
        self.onStage = onStage
        super.init()
        relay.owner = self
        webView.configuration.userContentController.add(relay, name: "pluginResult")
        webView.navigationDelegate = self
        // Keep WebKit attached to the active screen throughout the operation.
        // Detached views can be suspended independently of the visible workbench.
        webView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.isAccessibilityElement = false
        hostView.addSubview(webView)
        // A cold WebKit process can take several seconds on a newly booted simulator.
        // This is the page-start deadline, not the plugin execution allowance.
        armTimeout(seconds: 30)
        guard source.utf8.count <= 65536, input.utf8.count <= 65536,
              let payload = try? JSONSerialization.data(withJSONObject: ["source": source, "input": input, "id": operationId]) else {
            finish(.failure(SGPluginRuntimeError.textTooLarge)); return
        }
        let encoded = payload.base64EncodedString()
        let html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' blob:; worker-src blob:; connect-src 'none'; img-src 'none'; style-src 'none'; frame-src 'none'">
        <script>
        'use strict';
        const payload = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(encoded)'), c => c.charCodeAt(0))));
        const emit = result => window.webkit.messageHandlers.pluginResult.postMessage({...result, id:payload.id});
        emit({stage:'starting worker'});
        const denyNetwork = 'const denyNetwork = function() { throw new TypeError("Network access is disabled"); }; for (const key of ["fetch", "XMLHttpRequest", "WebSocket", "EventSource", "importScripts", "Worker", "SharedWorker"]) { Object.defineProperty(self, key, {value:denyNetwork, writable:false, configurable:false}); }\\n';
        const code = '"use strict";\\n' + denyNetwork + payload.source + '\\nself.onmessage = async (event) => { try { const value = await onText(event.data); if (typeof value !== "string" || value.length > 32768) throw Error("Invalid output or output too large"); self.postMessage({ok:true,value}); } catch(e) { self.postMessage({ok:false,error:String(e).slice(0,512)}); } }; self.postMessage({ready:true});';
        const url = URL.createObjectURL(new Blob([code], {type:'application/javascript'}));
        const worker = new Worker(url);
        let done = false;
        const finish = result => { if(done) return; done=true; worker.terminate(); URL.revokeObjectURL(url); emit(result); };
        let started = false;
        worker.onmessage = event => {
            const d = event.data;
            if(d && d.ready === true && !started) {
                started = true;
                emit({stage:'executing plugin'});
                setTimeout(() => finish({ok:false,error:'Plugin exceeded 250 ms'}), 250);
                worker.postMessage(payload.input);
            } else if(started && d && d.ok === true && typeof d.value === 'string' && d.value.length <= 32768) finish(d);
            else finish({ok:false,error:String(d && d.error || 'Invalid plugin result').slice(0,512)});
        };
        worker.onerror = () => finish({ok:false,error:'Plugin script error'});
        </script>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://plugins.niggagram.invalid/"))
    }
    private func armTimeout(seconds: Double) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(.failure(SGPluginRuntimeError.timeout(self.phase)))
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Page loading and worker readiness have separate deadlines.
        // Do not overwrite an execution deadline if JS already started.
        if completion != nil && phase == "loading WebKit page" {
            phase = "waiting for page script"
            onStage?(phase)
            armTimeout(seconds: 10)
        }
    }
    private func receive(_ body: Any) {
        guard let result = body as? [String: Any], result["id"] as? String == operationId else { return }
        if let stage = result["stage"] as? String {
            phase = stage
            onStage?(stage)
            armTimeout(seconds: stage == "executing plugin" ? 4 : 10)
            return
        }
        if result["ok"] as? Bool == true, let value = result["value"] as? String, value.utf8.count <= 65536 {
            finish(.success(value), recycle: true)
        } else {
            finish(.failure(SGPluginRuntimeError.script(String((result["error"] as? String ?? "Plugin failed").prefix(512)))) , recycle: true)
        }
    }
    func cancel() {
        guard completion != nil else { return }
        webView.evaluateJavaScript("if (typeof worker !== 'undefined') { worker.terminate(); }", completionHandler: nil)
        finish(.failure(SGPluginRuntimeError.cancelled))
        // Drop the worker's document even when a caller retains this cancelled runtime.
        webView.loadHTMLString("", baseURL: nil)
    }
    private func finish(_ result: Result<String, Error>, recycle: Bool = false) {
        guard let callback = completion else { return }
        completion = nil; timeout?.cancel(); timeout = nil
        webView.stopLoading(); webView.configuration.userContentController.removeScriptMessageHandler(forName: "pluginResult")
        webView.removeFromSuperview()
        webView.navigationDelegate = nil
        // Only recycle after the page explicitly terminated its worker.
        // Timeouts, failed navigations and dead WebKit processes are discarded.
        if recycle && Self.idleWebView == nil { Self.idleWebView = webView }
        callback(result)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(SGPluginRuntimeError.invalidResult)) }
    deinit {
        timeout?.cancel()
        // A completed runtime may share its recycled view with a newer request.
        if completion != nil {
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "pluginResult")
            webView.removeFromSuperview()
            webView.navigationDelegate = nil
        }
    }
}
private enum SGPluginRuntimeError: Error, LocalizedError {
    case timeout(String), invalidResult, script(String), textTooLarge, cancelled
    var errorDescription: String? {
        switch self {
        case let .timeout(stage): return "Plugin timed out while " + stage + "."
        case .invalidResult: return "Plugin stopped or returned an invalid result."
        case .textTooLarge: return "Plugin source or input exceeds 64 KiB."
        case .cancelled: return "Plugin execution was cancelled."
        case let .script(error): return error
        }
    }
}
