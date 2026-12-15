import AVFoundation
import LuniiKit
import SwiftUI

/// Plays a story like the device: screen, wheel, OK, home, pause.
struct SimulatorView: View {
    let source: SimulatorSource
    @Environment(\.dismiss) private var dismiss
    @State private var sim: StorySimulator
    @State private var player = Player()
    @State private var image: CGImage?
    @State private var error: String?

    init(source: SimulatorSource) {
        self.source = source
        _sim = State(initialValue: StorySimulator(graph: source.graph))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(source.title).font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.black)
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none).aspectRatio(4 / 3, contentMode: .fit)
                } else {
                    Image(systemName: player.isPlaying ? "waveform" : "speaker.slash")
                        .font(.system(size: 48)).foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 480, height: 360)

            HStack(spacing: 20) {
                Button { home() } label: { Image(systemName: "house.fill") }.help("Maison")
                    .disabled(!sim.node.homeEnabled && sim.node.home == nil)
                Button { wheel(-1) } label: { Image(systemName: "chevron.left") }.help("Molette ←").keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(!sim.canScroll)
                Button { ok() } label: { Text("OK").bold().frame(width: 40) }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(.borderedProminent)
                Button { wheel(1) } label: { Image(systemName: "chevron.right") }.help("Molette →").keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(!sim.canScroll)
                Button { player.togglePause() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                    .keyboardShortcut(.space, modifiers: [])
            }
            .controlSize(.large)

            HStack {
                Text("Nœud \(sim.current + 1)/\(source.graph.nodes.count)")
                if sim.canScroll { Text("· choix \(sim.position + 1)/\(sim.menu.count)") }
                if sim.node.autoplay { Text("· enchaîne automatiquement") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }

            HStack {
                Button("Recommencer") { sim.restart(); render() }
                Spacer()
                Button("Fermer") { player.stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .onAppear {
            player.onFinish = { finished() }
            render()
        }
        .onDisappear { player.stop() }
    }

    private func ok() { sim.ok(); render() }
    private func home() { sim.home(); render() }
    private func wheel(_ d: Int) { sim.wheel(d); render() }

    private func finished() {
        if sim.soundFinished() { render() }
    }

    private func render() {
        error = nil
        let node = sim.node
        image = node.image.flatMap { try? source.read($0) }.flatMap(ImageConverter.cgImage(fromLuniiBitmap:))
        if let s = node.sound {
            do { try player.play(try source.read(s)) } catch { self.error = "Son illisible : \(s)"; player.stop() }
        } else {
            player.stop()
        }
    }
}

@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var isPlaying = false
    var onFinish: (() -> Void)?

    func play(_ data: Data) throws {
        player?.stop()
        player = try AVAudioPlayer(data: data)
        player?.delegate = self
        player?.play()
        isPlaying = true
    }

    func togglePause() {
        guard let p = player else { return }
        if p.isPlaying { p.pause() } else { p.play() }
        isPlaying = p.isPlaying
    }

    func stop() {
        player?.stop()
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.onFinish?()
        }
    }
}
