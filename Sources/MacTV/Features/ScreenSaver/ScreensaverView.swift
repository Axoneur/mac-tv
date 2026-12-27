import AVFoundation
import SwiftUI

/// Apple-style screensaver: Apple's own aerial films when the Mac has downloaded them
/// (System Settings › Wallpaper or Screen Saver), otherwise slow-drifting colour, under a large
/// lock-screen clock at the top centre.
struct Screensaver: View {
    @Environment(\.canvasSize) private var canvas

    var body: some View {
        ZStack(alignment: .top) {
            ScreenSaverBackdrop(wallpaper: ScreenSaverSettings.wallpaper, pictures: ScreenSaverSettings.playing)
            if ScreenSaverSettings.showClock {
                // Keeps the clock legible over bright skies.
                LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .center)

                TimelineView(.everyMinute) { context in
                    VStack(spacing: 0) {
                        Text(context.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .font(.tv(.callout))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(context.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                            .font(.system(size: 230, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.92))
                            .tracking(-4)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 6)
                    .padding(.top, 70)
                }
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
    }
}

struct OnlineImageScreenSaver: View {
    let themes: [OnlineImageTheme]
    @Environment(\.canvasSize) private var canvas
    @State private var current: OnlineScreenSaverImage?
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            if let current, let image = ScreenImages.image(current.localURL) {
                DriftingPicture(image: image, since: current.displayedAt, zoom: 0.08, duration: 600)
            } else {
                DriftingColor()
            }
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                if let current {
                    Text(current.title)
                        .font(.tv(.callout, emphasized: true))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text("Image by \(current.artist)")
                        Text("·")
                        if let licenseURL = current.licenseURL {
                            Link(current.license, destination: licenseURL)
                        } else {
                            Text(current.license)
                        }
                    }
                    .font(.tv(.caption1))
                    .lineLimit(1)
                    Link("Wikimedia Commons", destination: current.sourceURL)
                        .font(.tv(.caption2))
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.tv(.caption2))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.45), radius: 12, y: 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, 90)
            .padding(.bottom, 68)
        }
        .frame(width: canvas.width, height: canvas.height)
        .task(id: themes) { await rotateImages() }
    }

    @MainActor
    private func rotateImages() async {
        await loadNextImage()
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: CommonsImageLibrary.rotationInterval)
            } catch {
                return
            }
            await loadNextImage()
        }
    }

    @MainActor
    private func loadNextImage() async {
        do {
            current = try await CommonsImageLibrary.shared.nextImage(themes: themes)
            errorMessage = nil
        } catch {
            Log.app.error("Couldn't load an online screensaver image: \(error.localizedDescription, privacy: .public)")
            errorMessage = String(localized: "Couldn't load online images. Check your internet connection.")
        }
    }
}

/// Plays aerial films one after another, muted and filling the screen.
struct AerialPlayer: NSViewRepresentable {
    let films: [URL]

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let player = AVQueuePlayer(items: (films + films).map { AVPlayerItem(url: $0) })
        player.isMuted = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = layer
        player.play()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView.layer as? AVPlayerLayer)?.player?.pause()
    }
}
