// Small rules shared by the modes, called from one-line hooks in
// GameController.swift and App.swift: pausing when the window loses focus,
// what the scroll wheel does, and where Explore and the rover start. The
// decisions themselves are in QuietMoonCore (PlayInput.swift, PlayerPlace.swift),
// where they are unit tested.

import Foundation
import QuietMoonCore
import simd

extension FrontEndModel.Screen {
    var core: PlayScreen {
        switch self {
        case .menu: return .menu
        case .playing: return .playing
        case .paused: return .paused
        case .settings: return .settings
        case .photo: return .photo
        }
    }
}

extension GameController {
    // MARK: Pause

    /// Esc while playing, or the window losing focus: the pause screen comes up, the
    /// simulation stops (`front.blocksGame`), the sound goes quiet and the mouse is free.
    func pauseGame() {
        setMouseCapture(false)
        front.screen = .paused
        audio.synth?.silence()
    }

    /// The game window stopped being the key window (Cmd-Tab, a click in another app).
    /// `scripted` is the `blur` event of a --keys script, which stands in for a real window.
    func windowLostFocus(scripted: Bool = false) {
        // No key-up arrives for keys held while another app is in front
        keys.releaseAll()
        let state = FocusLoss.State(
            // A campaign story card freezes the game like a start panel does
            screen: front.screen.core, intro: front.intro || front.storyCard,
            landerIdle: !exploring && !driving && !orbiting && onFoot == nil && !campaign.active
                && (game.phase == .briefing || game.phase == .debrief),
            unattended: options.autoplay || options.benchmarkSeconds > 0 || !options.poses.isEmpty
                || (options.offscreen && !scripted))
        let pauses = FocusLoss.pauses(state)
        if pauses { pauseGame() }
        if options.offscreen {
            print("FOCUS lost \(pauses ? "paused" : "no change") screen=\(front.screen)")
            fflush(stdout)
        }
    }

    // MARK: Scroll wheel

    func scroll(deltaY: Double) {
        let target = ScrollTarget.route(photo: photoActive, blocked: front.blocksGame, exploring: exploring, driving: driving,
                                        ownView: orbiting || lowRoad != nil || onFoot != nil)
        switch target {
        case .photoSpeed: photoScroll(deltaY)
        case .exploreSpeed: exploreSpeed = ExploreSpeed.scrolled(exploreSpeed, by: deltaY)
        case .chaseZoom: orbitDistance = min(max(orbitDistance * (1 - deltaY * 0.01), 6), 200)
        case .nothing: break
        }
        if options.offscreen {
            print(String(format: "SCROLL %+.0f target=%@ exploreSpeed=%.1f chaseDistance=%.2f",
                         deltaY, "\(target)", exploreSpeed, orbitDistance))
            fflush(stdout)
        }
    }

    // MARK: Where Explore and the rover start

    /// The lander stands (or lies) on the ground; in the air it is not drawn outside its own mode.
    var landerOnGround: Bool { game.body.altitudeAGL < 1.5 }

    private var padCentre: SIMD3<Double> { SIMD3(game.pad.x, game.pad.y, game.pad.z) }

    /// First Explore entry of the app run: beside the landing site, looking at it.
    func exploreStart() -> ExploreStart {
        var subject = padCentre
        // Beside the landed lander, unless the campaign left it somewhere far off
        let besideLander = playerTrail.playersLander(onGround: landerOnGround)
        if besideLander {
            let p = game.body.position
            subject = SIMD3(p.x, sampler.height(p.x, p.z), p.z)
        }
        let start = ExploreStart.pose(subject: subject) { [sampler] x, z in sampler.height(x, z) }
        if options.offscreen {
            let p = start.position
            print(String(format: "EXPLORE start pos=%.1f,%.1f,%.1f agl=%.1f looksAt=%@ %.1f,%.1f,%.1f",
                         p.x, p.y, p.z, p.y - sampler.height(p.x, p.z), besideLander ? "lander" : "pad",
                         subject.x, subject.y, subject.z))
            fflush(stdout)
        }
        return start
    }

    /// Where a new rover is parked: where the player last was.
    func roverStart() -> RoverStart {
        let start = RoverStart.choose(
            trail: playerTrail,
            explorer: explorePlaced ? RoverStart.Explorer(position: explorePosition, yaw: exploreYaw) : nil,
            lander: playerTrail.playersLander(onGround: landerOnGround)
                ? RoverStart.Lander(position: game.body.position, heading: game.body.heading) : nil,
            pad: padCentre)
        if options.offscreen {
            let a = start.anchor, e = explorePosition, l = game.body.position
            let since = playerTrail.sinceParking.map { "\($0)" }.joined(separator: ",")
            print(String(format: "ROVER start since=%@ anchor=%.1f,%.1f pad=%.1f,%.1f explore=%@ lander=%.1f,%.1f %@",
                         since.isEmpty ? "-" : since, a.x, a.z, game.pad.x, game.pad.z,
                         explorePlaced ? String(format: "%.1f,%.1f", e.x, e.z) : "-", l.x, l.z,
                         landerOnGround ? (playerTrail.landerIsTheCampaigns ? "landed by the campaign" : "landed") : "in the air"))
            fflush(stdout)
        }
        return start
    }
}
