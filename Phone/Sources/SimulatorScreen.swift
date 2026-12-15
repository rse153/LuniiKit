import AVFoundation
import LuniiKit
import SwiftUI

/// Plays a story like the device: screen, wheel, OK, home, pause.
struct SimulatorScreen: View {
    let source: SimulatorSource
    @Environment(\.dismiss) private var dismiss
    @State private var sim: StorySimulator
    @State private var player = StoryPlayer()
    @State private var image: CGImage?
    @State private var error: String?

    init(source: SimulatorSource) {
        self.source = source
        _sim = State(initialValue: StorySimulator(graph: source.graph))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(.black)
                    if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.none).aspectRatio(4 / 3, contentMode: .fit)
                            .padding(8)
                    } else {
                        Image(systemName: player.isPlaying ? "waveform" : "speaker.slash")
                            .font(.system(size: 48)).foregroundStyle(.white.opacity(0.6))
                            .symbolEffect(.variableColor, isActive: player.isPlaying)
                    }
                }
                .aspectRatio(4 / 3, contentMode: .fit)
                .padding(.horizontal)

                HStack(spacing: 28) {
                    RoundButton(system: "chevron.left", label: "Molette vers la gauche") { wheel(-1) }
                        .disabled(!sim.canScroll)
                    Button { ok() } label: {
                        Text("OK").font(.title2.bold()).frame(width: 84, height: 84)
                    }
                    .buttonStyle(.borderedProminent)
                    .clipShape(Circle())
                    RoundButton(system: "chevron.right", label: "Molette vers la droite") { wheel(1) }
                        .disabled(!sim.canScroll)
                }

                HStack(spacing: 40) {
                    RoundButton(system: "house.fill", label: "Maison") { home() }
                        .disabled(!sim.node.homeEnabled && sim.node.home == nil)
                    RoundButton(system: player.isPlaying ? "pause.fill" : "play.fill", label: "Pause") { player.togglePause() }
                    RoundButton(system: "arrow.counterclockwise", label: "Recommencer") { sim.restart(); render() }
                }

                VStack(spacing: 4) {
                    HStack {
                        if sim.canScroll { Text("Choix \(sim.position + 1) sur \(sim.menu.count)") }
                        if sim.node.autoplay { Text("· enchaîne tout seul") }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top)
            .navigationTitle(source.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } }
            }
        }
        .onAppear {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.onFinish = { finished() }
            render()
        }
        .onDisappear {
            player.stop()
            source.onClose()
        }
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
            do { try player.play(try source.read(s)) } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Son illisible : \(s)"
                player.stop()
            }
        } else {
            player.stop()
        }
    }
}

private struct RoundButton: View {
    let system: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.title2).frame(width: 60, height: 60)
        }
        .buttonStyle(.bordered)
        .clipShape(Circle())
        .accessibilityLabel(label)
    }
}

@MainActor @Observable
final class StoryPlayer: NSObject, AVAudioPlayerDelegate {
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
