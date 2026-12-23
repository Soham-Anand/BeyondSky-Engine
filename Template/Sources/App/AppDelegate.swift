import AppKit
import BeyondSky
import SwiftUI

/// The macOS application delegate for __PROJECT_NAME__.
///
/// Creates the native game window, hosts the Metal viewport (`BSMetalView`) and HUD
/// overlay, and wires the menu bar commands to `GameRuntime`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    let runtime = GameRuntime()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        installApplicationIcon()

        let metalView = BSMetalView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        let rootView = GameContainerView(runtime: runtime, metalView: metalView)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "__PROJECT_NAME__"
        window.contentView = hostingView
        window.minSize = NSSize(width: 800, height: 500)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(metalView)
        self.window = window

        runtime.attach(to: metalView)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: - Menu bar

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "__PROJECT_NAME__")
        appMenu.addItem(
            withTitle: "About __PROJECT_NAME__",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide __PROJECT_NAME__",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit __PROJECT_NAME__",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Game menu
        let gameMenuItem = NSMenuItem()
        let gameMenu = NSMenu(title: "Game")
        gameMenu.addItem(
            withTitle: "Restart Scene",
            action: #selector(restartScene),
            keyEquivalent: "r"
        )
        gameMenu.addItem(
            withTitle: "Respawn Vehicle",
            action: #selector(respawnVehicle),
            keyEquivalent: "R"
        )
        gameMenu.addItem(
            withTitle: "Toggle Audio Mute",
            action: #selector(toggleMute),
            keyEquivalent: "m"
        )
        gameMenuItem.submenu = gameMenu
        mainMenu.addItem(gameMenuItem)

        // View menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(
            withTitle: "Toggle HUD",
            action: #selector(toggleHUD),
            keyEquivalent: "t"
        )
        viewMenu.addItem(
            withTitle: "Full Screen",
            action: #selector(toggleFullScreen),
            keyEquivalent: "f"
        )
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(
            withTitle: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: "Zoom",
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func installApplicationIcon() {
        let size = NSSize(width: 512, height: 512)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }

        let rect = NSRect(origin: .zero, size: size)
        NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.12, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 24, dy: 24), xRadius: 96, yRadius: 96).fill()

        NSColor(calibratedRed: 0.28, green: 0.76, blue: 0.96, alpha: 1).setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 108, dy: 108))
        ring.lineWidth = 28
        ring.stroke()

        NSApp.applicationIconImage = image
    }

    @objc private func restartScene() { runtime.reloadScene() }
    @objc private func respawnVehicle() { runtime.respawnPlayer() }
    @objc private func toggleMute() { runtime.isAudioMuted.toggle() }
    @objc private func toggleHUD() { runtime.isHUDVisible.toggle() }
    @objc private func toggleFullScreen() { window?.toggleFullScreen(nil) }
}

/// Wraps `BSMetalView` with the live SwiftUI HUD overlay.
struct GameContainerView: View {
    @ObservedObject var runtime: GameRuntime
    let metalView: BSMetalView

    var body: some View {
        ZStack(alignment: .topLeading) {
            MetalViewportRepresentable(metalView: metalView)
                .ignoresSafeArea()

            if runtime.isHUDVisible {
                GameHUDView(runtime: runtime)
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct MetalViewportRepresentable: NSViewRepresentable {
    let metalView: BSMetalView
    func makeNSView(context: Context) -> BSMetalView { metalView }
    func updateNSView(_ nsView: BSMetalView, context: Context) {}
}

struct GameHUDView: View {
    @ObservedObject var runtime: GameRuntime

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Int(runtime.speedKPH.rounded()))")
                        .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                    Text("km/h")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Gear \(runtime.gear < 0 ? "R" : "\(runtime.gear)")")
                            .font(.headline.monospacedDigit())
                        Text(runtime.isManualTransmission ? "MAN" : "AUTO")
                            .font(.caption2.bold())
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                        if runtime.isAudioMuted {
                            Image(systemName: "speaker.slash.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\(Int(runtime.rpm)) RPM")
                        .font(.caption.monospacedDigit())
                    ProgressView(value: Double(min(1, max(0, runtime.rpm / 7500))))
                        .frame(width: 120)
                }

                if runtime.totalCheckpoints > 0 {
                    Divider().frame(height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Lap \(runtime.currentLap)")
                            .font(.headline.monospacedDigit())
                        Text("Checkpoint \(runtime.nextCheckpoint)/\(runtime.totalCheckpoints)")
                            .font(.caption.monospacedDigit())
                        Text(String(format: "Time %.2fs", runtime.lapTime))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))

            if !runtime.bannerMessage.isEmpty {
                Text(runtime.bannerMessage)
                    .font(.callout.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
            }

            Spacer()

            HStack(spacing: 12) {
                Text("\(runtime.sceneName) · BeyondSky __ENGINE_VERSION__")
                Text("· WASD drive · Space handbrake · Q/E shift · X auto/manual · M mute · R respawn · C camera")
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.white.opacity(0.9))
        }
    }
}
