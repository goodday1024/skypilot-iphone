//
//  App.swift
//  iPhoneUse
//

import SwiftUI

@main
struct IPhoneUseApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false
    @AppStorage("appAppearance") private var appearance = "system"

    init() {
        UserDefaults.standard.register(defaults: ["keepAliveAudio": true, "keepAliveLocation": true])
    }

    var body: some Scene {
        WindowGroup {
            AgentView() // Settings opens from its toolbar
            .buttonStyle(.haptic(.automatic))
            .preferredColorScheme(preferredColorScheme)
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background:
                    wasInBackground = true
                case .active where wasInBackground:
                    // The tunnel often dies while suspended. Don't swap it under a running agent.
                    wasInBackground = false
                    if !PhoneAgent.shared.isRunning {
                        Task { await Connection.shared.connect(force: true) }
                    }
                default:
                    break
                }
            }
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
