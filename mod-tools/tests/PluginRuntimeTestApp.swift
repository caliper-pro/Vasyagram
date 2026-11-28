import Foundation
import UIKit

@main final class PluginRuntimeTestApp: UIResponder, UIApplicationDelegate, SGSimulatorSceneHost {
    var window: UIWindow?
    private var runtime: SGPluginScriptRuntime?
    private var results: [[String: Any]] = []
    private var index = 0
    private let cases: [(String, String, String?, String?)] = [
        ("Unicode result", "function onText(t){return t.toUpperCase();}", "ПРИВЕТ", nil),
        ("Worker isolation", "function onText(t){return typeof window + '/' + typeof process;}", "undefined/undefined", nil),
        ("Loop timeout", "function onText(t){while(true){};}", nil, "Plugin exceeded 250 ms"),
        ("Recovery after infinite loop", "function onText(t){return t;}", "Привет", nil),
        ("Network guard installed", "function onText(t){return typeof fetch + ':' + String(fetch).includes('Network access is disabled');}", "function:true", nil),
        ("Network denied", "async function onText(t){await fetch('https://example.com');return 'bad';}", nil, "Network access is disabled"),
        ("WebSocket denied", "function onText(t){new WebSocket('wss://example.com');return 'bad';}", nil, "Network access is disabled"),
        ("Script import denied", "function onText(t){importScripts('https://example.com/plugin.js');return 'bad';}", nil, "Network access is disabled"),
        ("Oversized output", "function onText(t){return 'x'.repeat(40000);}", nil, "output too large"),
        ("Recovery after failed plugin", "function onText(t){return t;}", "Привет", nil)
    ]
    func connect(to scene: UIWindowScene) {
        guard window == nil else { return }
        window = UIWindow(windowScene: scene)
        let controller = UIViewController(); controller.view.backgroundColor = .systemBackground
        window?.rootViewController = controller; window?.makeKeyAndVisible()
        progress("Application launched")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.next() }
    }
    private func write(_ data: Data, name: String) {
        do {
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch { NSLog("Plugin test report write failed: %@", String(describing: error)) }
    }
    private func progress(_ stage: String) {
        NSLog("Plugin test: %@", stage)
        let state: [String: Any] = ["stage": stage, "index": index, "cases": results]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: .prettyPrinted) {
            write(data, name: "plugin-runtime-progress.json")
        }
    }
    private func next() {
        guard index < cases.count else {
            let report: [String: Any] = ["passed": results.allSatisfy { $0["passed"] as? Bool == true }, "cases": results]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted) {
                write(data, name: "plugin-runtime-result.json")
            }
            progress("Completed")
            return
        }
        let test = cases[index]; index += 1
        progress("Starting: " + test.0)
        guard let hostView = window?.rootViewController?.view else { progress("Missing host view"); return }
        let started = Date()
        runtime = SGPluginScriptRuntime(source: test.1, input: "Привет", hostView: hostView, onStage: { stage in
            self.progress(test.0 + ": " + stage)
        }) { result in
            self.runtime = nil
            let passed: Bool
            let detail: String
            switch result {
            case let .success(value): passed = value == test.2; detail = String(value.prefix(100))
            case let .failure(error):
                detail = error.localizedDescription
                passed = test.2 == nil && test.3.map { detail.contains($0) } == true
            }
            self.results.append(["name": test.0, "passed": passed, "detail": detail, "elapsed_seconds": Date().timeIntervalSince(started)])
            self.progress("Finished: " + test.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.next() }
        }
    }
}
