import SwiftUI
import AppCore
import ChatEngine
import UIComponents

@main
struct NovaSeekApp: App {
    @StateObject private var orchestrator = ChatOrchestrator()

    var body: some Scene {
        WindowGroup {
            NovaSeekRootView(orchestrator: orchestrator)
        }
    }
}
