import Foundation
import UIKit

@main final class PluginRuntimeTestApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var runtime: SGPluginScriptRuntime?
    private var results: [[String: Any]] = []
    private var index = 0
    private let cases: [(String, String, String?, String?)] = [
        ("Unicode result", "function onText(t){return t.toUpperCase();}", "ПРИВЕТ", nil),
        ("Worker isolation", "function onText(t){return typeof window + '/' + typeof process;}", "undefined/undefined", nil),
        ("Loop timeout", "function onText(t){while(true){};}", nil, "Plugin exceeded 250 ms"),
        ("Network denied", "async function onText(t){await fetch('https://example.com');return 'bad';}", nil, "TypeError"),
        ("Oversized output", "function onText(t){return 'x'.repeat(40000);}", nil, "output too large"),
        ("Recovery after failed plugin", "function onText(t){return t;}", "Привет", nil)
    ]
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController(); controller.view.backgroundColor = .systemBackground
        window?.rootViewController = controller; window?.makeKeyAndVisible()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.next() }
        return true
    }
    private func next() {
        guard index < cases.count else {
            let report: [String: Any] = ["passed": results.allSatisfy { $0["passed"] as? Bool == true }, "cases": results]
            let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("plugin-runtime-result.json")
            try! JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: file, options: .atomic)
            return
        }
        let test = cases[index]; index += 1
        runtime = SGPluginScriptRuntime(source: test.1, input: "Привет") { result in
            self.runtime = nil
            let passed: Bool
            let detail: String
            switch result {
            case let .success(value): passed = value == test.2; detail = String(value.prefix(100))
            case let .failure(error):
                detail = error.localizedDescription
                passed = test.2 == nil && test.3.map { detail.contains($0) } == true
            }
            self.results.append(["name": test.0, "passed": passed, "detail": detail])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.next() }
        }
    }
}
