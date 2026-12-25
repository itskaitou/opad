import XCTest

/// First run without an SSH host: the Dock Terminal arrow rules, the random dark theme, and the terminal-native
/// onboarding commands of the local demo shell.
final class TerminalOnboardingTests: XCTestCase {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
    }
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression) }

    // MARK: Arrow

    func testArrowShowsWhileTheDockIsOutAndNothingCoversIt() {
        let fresh = TerminalOnboarding.ArrowContext()
        XCTAssertTrue(TerminalOnboarding.arrowVisible(fresh))
        var c = fresh; c.dismissed = true; XCTAssertFalse(TerminalOnboarding.arrowVisible(c))
        c = fresh; c.compact = true; XCTAssertFalse(TerminalOnboarding.arrowVisible(c))
        c = fresh; c.fullscreen = true; XCTAssertFalse(TerminalOnboarding.arrowVisible(c))
        c = fresh; c.panelOpen = true; XCTAssertFalse(TerminalOnboarding.arrowVisible(c))
        c = fresh; c.dockShown = false; XCTAssertFalse(TerminalOnboarding.arrowVisible(c))
    }

    func testArrowDismissesOnlyWhenATerminalOpens() {
        XCTAssertFalse(TerminalOnboarding.dismissesArrow(openKinds: []))
        XCTAssertFalse(TerminalOnboarding.dismissesArrow(openKinds: [.web, .notes, .files, .viewer]), "other windows leave it pointing")
        XCTAssertTrue(TerminalOnboarding.dismissesArrow(openKinds: [.terminal]))
        XCTAssertTrue(TerminalOnboarding.dismissesArrow(openKinds: [.web, .terminal]))
    }

    func testArrowPointsAtTheTerminalSlotAfterApps() {
        let items = DockModel.items(pinned: DockModel.normalizedPins(nil), windows: []).map(\.id)
        let slot = TerminalOnboarding.arrowSlot(itemIDs: items, leadingSlots: DockModel.leadingSlots)
        XCTAssertEqual(slot, (items.firstIndex(of: "pin:terminal") ?? -99) + 1)
        XCTAssertEqual(TerminalOnboarding.arrowSlot(itemIDs: ["pin:web", "pin:terminal"], leadingSlots: 1), 2)
        XCTAssertNil(TerminalOnboarding.arrowSlot(itemIDs: ["pin:web"], leadingSlots: 1))
        XCTAssertEqual(TerminalOnboarding.arrowTitle, "Get Started")
        XCTAssertEqual(TerminalOnboarding.arrowHint(leader: "⌥"), "Click here or press ⌥ + Return")
    }

    func testFooterNoteOnlyForLiveSSH() {
        XCTAssertFalse(TerminalOnboarding.showsFooterNote("Waiting for sign-in", demo: true, hasHost: false))
        XCTAssertFalse(TerminalOnboarding.showsFooterNote("anything", demo: false, hasHost: false))
        XCTAssertFalse(TerminalOnboarding.showsFooterNote("", demo: false, hasHost: true))
        XCTAssertTrue(TerminalOnboarding.showsFooterNote("Waiting for sign-in", demo: false, hasHost: true))
    }

    // MARK: Random dark theme

    func testRandomThemeOnlyOnAGenuinelyFreshRun() {
        XCTAssertTrue(TerminalOnboarding.picksRandomTheme(savedThemeID: nil, testLaunch: false), "fresh, seeded host or not")
        XCTAssertTrue(TerminalOnboarding.picksRandomTheme(savedThemeID: "", testLaunch: false))
        XCTAssertFalse(TerminalOnboarding.picksRandomTheme(savedThemeID: "builtin:nord", testLaunch: false))
        XCTAssertFalse(TerminalOnboarding.picksRandomTheme(savedThemeID: nil, testLaunch: true), "test launches stay deterministic")
    }

    func testRandomThemeIsAlwaysDarkAndNeverTheCurrentOne() {
        let themes: [(id: String, isLight: Bool)] = [("builtin:tokyo-night", false), ("builtin:white", true),
                                                      ("builtin:nord", false), ("builtin:catppuccin-latte", true), ("builtin:gruvbox", false)]
        var rng = Seeded(state: 7)
        var seen = Set<String>()
        for _ in 0..<200 {
            let id = TerminalOnboarding.randomDarkTheme(themes, excluding: "builtin:nord", using: &rng)
            XCTAssertNotNil(id); XCTAssertNotEqual(id, "builtin:nord")
            XCTAssertFalse(["builtin:white", "builtin:catppuccin-latte"].contains(id!))
            seen.insert(id!)
        }
        XCTAssertEqual(seen, ["builtin:tokyo-night", "builtin:gruvbox"], "random, not one fixed pick")
        XCTAssertEqual(TerminalOnboarding.randomDarkTheme([("builtin:nord", false)], excluding: "builtin:nord", using: &rng), "builtin:nord")
        XCTAssertNil(TerminalOnboarding.randomDarkTheme([("builtin:white", true)], excluding: nil, using: &rng))
    }

    // MARK: Demo shell onboarding

    func testWelcomeBannerIsANumberedThreeStepStart() {
        let banner = DemoShell.banner(leader: "⌥")
        let text = plain(banner)
        for needle in ["⌥ Option is Super (iPadOS keeps ⌘ Command)",
                       "⌥ Space Menu · ⌥ Return Terminal · ⌥ 1-9 Workspaces · ⌥ W Close",
                       "Get started in 3 steps",
                       " 1  Connect your Mac or Linux machine: type connect (scans Wi-Fi", "ssh user@host directly",
                       "works over LAN or Tailscale",
                       " 2  Launch your AI agent over SSH: run claude, codex or opencode,",
                       "⌥ Space → 'Send OPad Setup to Agent'", "customize themes, web apps and keybindings",
                       " 3  Lock out iPadOS gestures (recommended): triple-click power for",
                       "Guided Access so the bottom Dock sits flush",
                       "Try right now: theme (roll dark theme) · esc (map ` → Esc)",
                       "tour (what OPad can do) · keys (⌥ K) · help"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
        let lines = text.components(separatedBy: "\r\n")
        let steps = ["1", "2", "3"].map { n in lines.firstIndex { $0.hasPrefix(" \(n)  ") } }
        XCTAssertEqual(steps.compactMap { $0 }, steps.compactMap { $0 }.sorted(), "steps print in order")
        XCTAssertEqual(steps.compactMap { $0 }.count, 3)
        XCTAssertTrue(banner.hasSuffix(DemoShell.prompt))
        XCTAssertFalse(banner.contains("38;2;"), "standard 16 ANSI colours only")
        XCTAssertTrue(plain(DemoShell.banner(leader: "⌘⌥")).contains("⌘⌥ is Super"))
        for line in text.components(separatedBy: "\r\n") { XCTAssertLessThanOrEqual(line.count, 72, line) }
    }

    func testCommandsOPadHandles() {
        XCTAssertEqual(DemoShell.command("connect"), .connect)
        XCTAssertEqual(DemoShell.command(" agent "), .agent)
        XCTAssertEqual(DemoShell.command("esc"), .esc)
        XCTAssertEqual(DemoShell.command("theme"), .theme)
        XCTAssertEqual(DemoShell.command("keys"), .keys)
        XCTAssertEqual(DemoShell.command("ssh me@box.local"), .ssh(.init(user: "me", host: "box.local", port: nil)))
        XCTAssertNil(DemoShell.command("ssh"))
        XCTAssertNil(DemoShell.command("guided"), "the shell answers guided itself")
        XCTAssertNil(DemoShell.command("tour"), "the shell answers tour itself")
        XCTAssertNil(DemoShell.command("help"))
    }

    func testSSHTargetParsing() {
        XCTAssertEqual(DemoShell.sshTarget(["-p", "2222", "me@10.0.0.4"]), .init(user: "me", host: "10.0.0.4", port: 2222))
        XCTAssertEqual(DemoShell.sshTarget(["-p2200", "me@box"]), .init(user: "me", host: "box", port: 2200))
        XCTAssertEqual(DemoShell.sshTarget(["me@box:2022"]), .init(user: "me", host: "box", port: 2022))
        XCTAssertEqual(DemoShell.sshTarget(["me@box:22"]), .init(user: "me", host: "box", port: nil))
        XCTAssertNil(DemoShell.sshTarget(["box"]))
        XCTAssertNil(DemoShell.sshTarget(["@box"]))
        XCTAssertNil(DemoShell.sshTarget(["me@"]))
        XCTAssertNil(DemoShell.sshTarget(["-p", "99999", "me@box"]))
        XCTAssertEqual(DemoShell.SSHTarget(user: "me", host: "box", port: 2022).label, "me@box:2022")
        XCTAssertEqual(DemoShell.sshPasswordPrompt(.init(user: "me", host: "box")), "\r\nme@box's password: ")
        XCTAssertTrue(DemoShell.sshCancelled().hasSuffix(DemoShell.prompt))
    }

    func testGuidedAndWelcomeAreAnsweredByTheShell() {
        let guided = plain(DemoShell.run("guided", leader: "⌥"))
        XCTAssertTrue(guided.contains("Guided Access"))
        XCTAssertEqual(DemoShell.guided.count, 3)
        XCTAssertTrue(guided.hasSuffix(plain(DemoShell.prompt)))
        XCTAssertEqual(DemoShell.run("welcome", leader: "⌥"), DemoShell.clear + DemoShell.banner(leader: "⌥"))
        XCTAssertTrue(DemoShell.run("help", leader: "⌥").contains("welcome"))
        XCTAssertTrue(DemoShell.run("help", leader: "⌥").contains("tour"))
    }

    func testTourListsTheSignatureTricks() {
        let tour = plain(DemoShell.run("tour", leader: "⌥"))
        for needle in ["Tiling → Floating → Scrolling", "active workspace glyph", "⌥ ⌃ T previews all 26 stock themes", "⌥ L cycles", "⌥ T floats one window",
                       "double-click", "Clear → Liquid Glass → Opaque", "Folio Files", "Camera Roll", "Web File Picker",
                       "Game Vibes", "Guided Access"] {
            XCTAssertTrue(tour.contains(needle), needle)
        }
        XCTAssertTrue(tour.hasSuffix(plain(DemoShell.prompt)))
        for line in tour.components(separatedBy: "\r\n") { XCTAssertLessThanOrEqual(line.count, 72, line) }
    }

    func testAgentCopiedIsOneLinePointingAtStepOneAndTheMenu() {
        let lines = DemoShell.agentCopied(leader: "⌥")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(plain(lines[0]),
                       "✓ Copied! Connect SSH first (Step 1), start claude/codex, and paste — or use ⌥ Space -> Send OPad Setup to Agent directly inside SSH.")
    }

    func testCommandRepliesEndAtThePrompt() {
        for lines in [DemoShell.connectOpened(leader: "⌥"), DemoShell.escToggled(true), DemoShell.escToggled(false),
                      DemoShell.themeSwitched("Nord", leader: "⌥"), DemoShell.keysOpened, DemoShell.agentCopied(leader: "⌥")] {
            let out = DemoShell.reply(lines)
            XCTAssertTrue(out.hasPrefix("\r\n")); XCTAssertTrue(out.hasSuffix(DemoShell.prompt))
        }
        XCTAssertTrue(plain(DemoShell.escToggled(true).joined()).contains("` is now Esc"))
        let swatch = DemoShell.themeSwitched("Nord", leader: "⌥").joined()
        for code in Array(40...47) + Array(100...107) { XCTAssertTrue(swatch.contains("\u{1b}[\(code)m"), "\(code)") }
        XCTAssertTrue(plain(swatch).contains("Theme: Nord"))
    }

    func testAgentPromptIsGenericAndUseful() {
        let prompt = DemoShell.agentPrompt
        for needle in ["OPad", "SSH", "authorized_keys", "AGENTS.md", "omarchy-pad.json", "keybindings"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
        XCTAssertNil(prompt.range(of: #"\b\d{1,3}(\.\d{1,3}){3}\b"#, options: .regularExpression), "no IP addresses")
        XCTAssertFalse(prompt.contains("@"), "no user@host")
        XCTAssertFalse(prompt.contains("/Users/"))
        XCTAssertTrue(prompt.contains("Tailscale"))
        let line = DemoShell.agentPromptLine
        XCTAssertFalse(line.contains("\n") || line.contains("\r"), "typed into a live agent, a newline would submit it")
        XCTAssertTrue(line.contains("1. Make sure") && line.contains("4. Read AGENTS.md"))
    }

    func testSendOPadSetupToAgentIsASetupMenuItem() {
        let ctx = OmarchyMenuContext(webApps: [], tuiApps: [], themes: [], activeThemeID: "builtin:tokyo-night", showsHeaders: true,
                                     animationsEnabled: true, barHidden: false, telemetryEnabled: false, waybarImportEnabled: false,
                                     scratchpadVisible: false, monocleActive: false, followFocus: false, fontFamily: .menlo,
                                     fontSizeDelta: 0, leader: .option, activeHostName: nil, customWidgets: [], extensions: nil)
        let setup = OmarchyMenuCatalog.buildRoot(context: ctx).children?.first { $0.label == "Setup" }
        let item = setup?.children?.first { $0.id == "setup.sendAgentPrompt" }
        XCTAssertEqual(item?.label, "Send OPad Setup to Agent")
        XCTAssertEqual(item?.action, .sendAgentSetupPrompt)
        for alias in ["agent", "claude", "codex", "opencode", "prompt", "onboarding", "setup"] {
            XCTAssertTrue(item?.aliases.contains(alias) == true, alias)
        }
    }

    // MARK: Splash dwell

    func testSplashDwellsLongerOnFirstBootAndNeverUnderTests() {
        XCTAssertEqual(SplashModel.minimumDwellMilliseconds(firstBoot: true, testLaunch: false), 2800)
        XCTAssertEqual(SplashModel.coldBootDwellMilliseconds, 0)
        XCTAssertEqual(SplashModel.minimumDwellMilliseconds(firstBoot: false, testLaunch: false), 0, "later launches are instant")
        XCTAssertEqual(SplashModel.minimumDwellMilliseconds(firstBoot: true, testLaunch: true), 0)
        XCTAssertEqual(SplashModel.minimumDwellMilliseconds(firstBoot: false, testLaunch: true), 0)
        XCTAssertGreaterThan(SplashModel.firstBootDwellMilliseconds, SplashModel.revealMilliseconds, "the bar is seen before the reveal")
    }

    func testSplashProgressSweepsInThreeLegsAcrossTheDwell() {
        XCTAssertEqual(SplashModel.progressStart, 0.15)
        let legs = SplashModel.sweep(dwellMilliseconds: 2800)
        XCTAssertEqual(legs.map(\.progress), [0.72, 0.94, 1.0])
        XCTAssertEqual(legs.map(\.startMilliseconds), [0, 1540, 2464])
        XCTAssertEqual(legs.map(\.durationMilliseconds), [1540, 924, 336], "55 %, 33 %, then the last 12 %")
        for i in 1..<legs.count {
            XCTAssertEqual(legs[i].startMilliseconds, legs[i - 1].startMilliseconds + legs[i - 1].durationMilliseconds,
                           "each leg picks up where the last ends")
        }
        let cold = SplashModel.sweep(dwellMilliseconds: 1800)
        XCTAssertEqual(cold.map(\.durationMilliseconds), [990, 594, 216])
        XCTAssertEqual(cold[2].startMilliseconds + cold[2].durationMilliseconds, 1800, "the bar is full exactly when the dwell ends")
        XCTAssertEqual(SplashModel.sweep(dwellMilliseconds: 0), [.init(progress: 1, startMilliseconds: 0, durationMilliseconds: 0)])
    }

    func testSplashRevealDissolvesTheCoverAndFocusesTheDesktop() {
        XCTAssertEqual(SplashModel.revealMilliseconds, 1100)
        XCTAssertEqual(SplashModel.splashExitBlur, 20)
        XCTAssertEqual(SplashModel.splashExitScale, 1.04)
        XCTAssertEqual(SplashModel.desktopDefocusBlur, 22)
        XCTAssertEqual(SplashModel.desktopDefocusScale, 0.98)
        XCTAssertEqual(SplashModel.snappyRevealMilliseconds, 220)
    }

    func testOnlyTheFirstBootIsCinematic() {
        XCTAssertTrue(SplashModel.usesCinematicReveal(firstBoot: true, motionEnabled: true, testLaunch: false))
        XCTAssertFalse(SplashModel.usesCinematicReveal(firstBoot: false, motionEnabled: true, testLaunch: false), "later launches are snappy")
        XCTAssertFalse(SplashModel.usesCinematicReveal(firstBoot: true, motionEnabled: false, testLaunch: false), "Reduce Motion")
        XCTAssertFalse(SplashModel.usesCinematicReveal(firstBoot: true, motionEnabled: true, testLaunch: true))
    }

    func testFirstRunCopySaysSuperLikeOmarchyNeverLeader() {
        let bodies = FirstRunToasts.all.map(\.body).joined(separator: "\n")
        XCTAssertTrue(bodies.contains("Super (⌥) + Ctrl + T"))
        XCTAssertTrue(bodies.contains("Super (⌥) + K for cheatsheet."))
        XCTAssertFalse(bodies.contains("Leader"))
    }

    func testFirstBootBreathesBeforeTheToastsAndTheArrowButNeverUnderTests() {
        XCTAssertEqual(SplashModel.firstRunCleanPauseMilliseconds, 1500)
        XCTAssertEqual(SplashModel.firstRunArrowDelayMilliseconds, 4100)
        XCTAssertEqual(SplashModel.firstRunToastDelayMilliseconds(choreographed: true), 1500)
        XCTAssertEqual(SplashModel.firstRunArrowDelayMilliseconds(choreographed: true), 4100)
        XCTAssertEqual(SplashModel.firstRunToastDelayMilliseconds(choreographed: false), 0, "tests and Reduce Motion: immediate")
        XCTAssertEqual(SplashModel.firstRunArrowDelayMilliseconds(choreographed: false), 0)
        // Full 2+ seconds calm pause after the 2nd staggered welcome toast settles (1500 + 140 + 250 = 1890 ms).
        let toastsSettled = SplashModel.firstRunCleanPauseMilliseconds
            + SplashModel.welcomeToastStaggerMilliseconds * (FirstRunToasts.all.count - 1)
            + NotificationDeckLayout.arriveMilliseconds
        XCTAssertGreaterThanOrEqual(SplashModel.firstRunArrowDelayMilliseconds - toastsSettled, 2200, "2.2s calm pause after toasts settle")
    }

    func testWelcomeToastsGlideInOneAfterTheOtherBeforeTheArrow() {
        XCTAssertEqual(SplashModel.welcomeToastStaggerMilliseconds(choreographed: true), 140)
        XCTAssertEqual(SplashModel.welcomeToastStaggerMilliseconds(choreographed: false), 0, "tests and Reduce Motion: together")
        let staggered = SplashModel.welcomeToastStaggerMilliseconds * (FirstRunToasts.all.count - 1)
        XCTAssertLessThan(SplashModel.firstRunCleanPauseMilliseconds + staggered, SplashModel.firstRunArrowDelayMilliseconds,
                          "the last toast lands before the arrow")
    }

    func testOmarchyNotificationAndArrowMotion() {
        // Omarchy 4.6 notifications/Service.qml:469-474: travel 24, arrive 250 ms, leave 200 ms.
        XCTAssertEqual(NotificationDeckLayout.arrivalTravel, 24)
        XCTAssertEqual(NotificationDeckLayout.arriveMilliseconds, 250)
        XCTAssertEqual(NotificationDeckLayout.leaveMilliseconds, 200)
        XCTAssertEqual(NotificationDeckLayout.travel(motion: true), 24)
        XCTAssertEqual(NotificationDeckLayout.travel(motion: false), 0, "Reduce Motion: no travel")
        XCTAssertEqual(TerminalOnboarding.arrowRise, 14)
        XCTAssertEqual(TerminalOnboarding.arrowInMilliseconds, 420)
        XCTAssertEqual(TerminalOnboarding.arrowRise(motion: true), 14)
        XCTAssertEqual(TerminalOnboarding.arrowRise(motion: false), 0)
    }

    func testTheArrowWaitsUntilItIsReady() {
        XCTAssertTrue(TerminalOnboarding.arrowVisible(.init()))
        XCTAssertFalse(TerminalOnboarding.arrowVisible(.init(ready: false)))
    }

    func testInlineTerminalErrorFormattingAndDisconnectedCommands() {
        let err = TerminalInlineMessage.error(hostLabel: "gpu-box", message: "Connection timed out · Reconnect")
        XCTAssertTrue(err.contains("\u{1b}[31mssh: gpu-box — Connection timed out\u{1b}[0m"))
        XCTAssertFalse(err.contains("· Reconnect"))
        XCTAssertTrue(err.contains("Press Enter to reconnect, or type /setup"))
        XCTAssertTrue(err.hasSuffix(TerminalInlineMessage.prompt))

        let disc = TerminalInlineMessage.disconnected(hostLabel: "gpu-box")
        XCTAssertTrue(disc.contains("\u{1b}[33mssh: disconnected from gpu-box\u{1b}[0m"))
        XCTAssertTrue(disc.contains("Press Enter to reconnect, or type /setup"))

        let conn = TerminalInlineMessage.connecting(hostLabel: "dev@100.64.0.42")
        XCTAssertTrue(conn.contains("ssh: connecting to dev@100.64.0.42"))

        XCTAssertEqual(TerminalInlineMessage.parseDisconnected(""), .reconnect)
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("   "), .reconnect)
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("/setup"), .setup)
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("setup"), .setup)
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("clear"), .clear)
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("ssh dev@100.64.0.42"), .ssh("dev@100.64.0.42"))
        XCTAssertEqual(TerminalInlineMessage.parseDisconnected("ls"), .unknown("ls"))
    }
}
