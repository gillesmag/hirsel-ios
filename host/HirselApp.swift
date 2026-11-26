import Foundation
import SwiftUI

private func hirselWakeCallback(_ ctx: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async {
        HirselStore.shared.drainCommands()
    }
}

private enum HirselRuntimeLauncher {
    private static var started = false

    static func startIfNeeded() {
        guard !started else { return }
        started = true

        // Bind XDG_DATA_HOME and XDG_CACHE_HOME to the iOS app sandbox so
        // Hirsel's `Dir` grants (`data:<app>`, `cache:<app>`) persist natively!
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            setenv("XDG_DATA_HOME", docs.path, 1)
        }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            setenv("XDG_CACHE_HOME", caches.path, 1)
        }

        hios_host_register_wake(hirselWakeCallback, nil)

        // Launch Hirsel's `hirsel_app_main` on its own dedicated pthread so Thread 0
        // stays 100% dedicated to UIKit / SwiftUI's CFRunLoop.
        var thread: pthread_t?
        var attr = pthread_attr_t()
        pthread_attr_init(&attr)
        pthread_attr_setstacksize(&attr, 4 * 1024 * 1024)
        pthread_create(&thread, &attr, { _ in
            let arg0 = strdup("hirsel-ios-app")
            var argv: [UnsafeMutablePointer<CChar>?] = [arg0, nil]
            _ = argv.withUnsafeMutableBufferPointer { buf in
                hirsel_app_main(1, buf.baseAddress)
            }
            free(arg0)
            return nil
        }, nil)
        pthread_attr_destroy(&attr)
        if let t = thread {
            pthread_detach(t)
        }

        HirselEvents.sendLifecycle(0) // Launched
        #if targetEnvironment(simulator)
        HirselSimulatorAutomation.start()
        #endif
    }
}

#if targetEnvironment(simulator)
private enum HirselSimulatorAutomation {
    private static var timer: DispatchSourceTimer?

    static func start() {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("hirsel_sim_events.txt")
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(150))
        t.setEventHandler {
            guard FileManager.default.fileExists(atPath: path),
                  let content = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            try? FileManager.default.removeItem(atPath: path)
            for raw in content.split(separator: "\n", omittingEmptySubsequences: true) {
                let parts = raw.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard let kind = parts.first else { continue }
                switch kind {
                case "tap" where parts.count >= 2:
                    HirselEvents.sendTap(parts[1])
                case "toggle" where parts.count >= 3:
                    HirselEvents.sendToggleChanged(toggleId: parts[1], isOn: parts[2] == "1" || parts[2] == "true")
                case "tab" where parts.count >= 3:
                    if let idx = UInt32(parts[2]) {
                        HirselEvents.sendTabSelected(tabId: parts[1], index: idx)
                    }
                case "text" where parts.count >= 3:
                    HirselEvents.sendTextChanged(fieldId: parts[1], text: parts[2])
                default:
                    break
                }
            }
        }
        t.resume()
        timer = t
    }
}
#endif

@main
struct HirselHostApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        HirselRuntimeLauncher.startIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            HirselRootView()
                .onAppear {
                    HirselStore.shared.drainCommands()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                HirselEvents.sendLifecycle(1)
            case .inactive:
                HirselEvents.sendLifecycle(2)
            case .background:
                HirselEvents.sendLifecycle(3)
            @unknown default:
                break
            }
        }
    }
}
