// Launch arguments, so every screen can be reached and screenshotted headless:
//
//   -menu-hover lander|explore|rover   show the menu with that mode highlighted
//   -menu-settings                     open Settings over the menu
//   -menu-controls [mode]              open Controls over the menu (optionally on a mode)
//   -mode lander|explore|rover         start that mode in the immersive space
//   -immerse                           start straight away (lander unless -mode says otherwise)
//   -pause [seconds]                   open the pause menu that long after entering (default 8 s)
//   -autoplay                          autopilot, cruise or slalom instead of the controller
//   -tips / -no-tips                   always or never show the mode intro panel
//   -fresh-previews                    render the menu pictures again instead of using the cache
//   -fake-hands                        scripted hands play the pinch gestures (the simulator has no hand
//                                      tracking); read by the engine, see QuietMoonVision/VisionHandInput.swift
//   -no-audio                          keep the app silent (it has no sound yet; reserved for when it does)

import Foundation
import QuietMoonCore

struct LaunchOptions {
    var menuHover: GameMode?
    var menuSettings = false
    var menuControls = false
    var controlsMode: GameMode?
    var mode: GameMode?
    var immerse = false
    var pauseAfter: Double?
    var autoplay = false
    var tips: Bool?
    var freshPreviews = false
    var noAudio = false
    /// -script "pause@30,resume@40,change:rover@54,leave@84,play:lander@96,setting:sun=60@34": front-end
    /// actions at seconds after launch, through the same model calls the panel's buttons make.
    var script: [ScriptStep] = []

    static let current = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count,
                  !arguments[i + 1].hasPrefix("-") else { return nil }
            return arguments[i + 1]
        }
        let has = { (flag: String) in arguments.contains(flag) }
        menuHover = value(after: "-menu-hover").flatMap(GameMode.init(rawValue:))
        menuSettings = has("-menu-settings")
        menuControls = has("-menu-controls")
        controlsMode = value(after: "-menu-controls").flatMap(GameMode.init(rawValue:))
        mode = value(after: "-mode").flatMap(GameMode.init(rawValue:))
        immerse = has("-immerse") || mode != nil
        if has("-pause") { pauseAfter = value(after: "-pause").flatMap(Double.init) ?? 8 }
        autoplay = has("-autoplay")
        if has("-tips") { tips = true }
        if has("-no-tips") { tips = false }
        freshPreviews = has("-fresh-previews")
        noAudio = has("-no-audio")
        script = value(after: "-script").map(ScriptStep.parse) ?? []
    }
}

/// One -script step: "name[:argument]@seconds".
struct ScriptStep: Equatable {
    var action: String
    var argument: String?
    var at: Double

    /// Comma-separated steps, sorted by time; malformed ones are skipped.
    static func parse(_ text: String) -> [ScriptStep] {
        text.split(separator: ",").compactMap { item -> ScriptStep? in
            let parts = item.split(separator: "@")
            guard parts.count == 2, let at = Double(parts[1]) else { return nil }
            let name = parts[0].split(separator: ":", maxSplits: 1).map(String.init)
            guard let action = name.first else { return nil }
            return ScriptStep(action: action, argument: name.count > 1 ? name[1] : nil, at: at)
        }
        .sorted { $0.at < $1.at }
    }
}
