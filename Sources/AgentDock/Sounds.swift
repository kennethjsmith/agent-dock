import AppKit
import AVFoundation
import CoreAudio

/// The sounds Agent Dock can play: macOS's alert sounds, plus any sound files you put in
/// ~/Library/Sounds (they show up in the menu by file name).
enum Sounds {
    static let systemFolder = URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true)
    static let userFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Sounds", isDirectory: true)
    static let fileTypes: Set<String> = ["aiff", "aif", "aifc", "wav", "caf", "mp3", "m4a"]

    /// Sound names (file names without the extension) in a folder, sorted.
    static func names(in folder: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let names = files.filter { fileTypes.contains($0.pathExtension.lowercased()) }
            .map { $0.deletingPathExtension().lastPathComponent }
        return Array(Set(names)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func file(named name: String, in folders: [URL] = [userFolder, systemFolder]) -> URL? {
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let f = files.first(where: {
                $0.deletingPathExtension().lastPathComponent == name && fileTypes.contains($0.pathExtension.lowercased())
            }) {
                return f
            }
        }
        return nil
    }

    /// Plays a sound by name at a volume slider position (0...1, relative to the Mac's own volume).
    /// "" (Off) or a name that's gone plays nothing.
    @MainActor static func play(_ name: String, volume: Double = 1) {
        guard !name.isEmpty else { return }
        if let url = file(named: name) {
            SoundPlayer.shared.play(url, gain: gain(volume))
        } else if let sound = NSSound(named: name) {   // somewhere else macOS knows, like /Library/Sounds
            sound.volume = gain(volume)
            sound.play()
        }
    }

    /// The output macOS is using right now (what Control Center's Sound menu shows).
    static func currentOutput() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// Something (any app) is playing through this output right now, so it's awake.
    static func isRunning(_ device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running) == noErr && running != 0
    }

    /// Slider position to playback gain. Squared, because loudness is heard on a log scale: a linear
    /// slider would do all its quietening in the bottom tenth (halfway is -12 dB this way, not -6 dB).
    static func gain(_ volume: Double) -> Float {
        let v = min(1, max(0, volume))
        return Float(v * v)
    }

    /// Opens ~/Library/Sounds in Finder (making it first if need be), for adding your own sounds.
    static func revealUserFolder() {
        try? FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(userFolder)
    }
}

/// Plays sound files through AVAudioEngine rather than NSSound, so the output can be woken up first.
/// Some speakers (USB ones especially) stay muted for about half a second after audio starts: a bonk
/// is over by then, and a longer sound loses its start. So when nothing is playing, the output is
/// opened and given a second of silence before the sound starts, and it stays open for a while after,
/// so the next sound (say, trying a few in the menu) starts at once. Main thread only.
@MainActor
final class SoundPlayer {
    static let shared = SoundPlayer()
    /// Silence before a sound when the output was idle.
    static let wake: TimeInterval = 1.0
    /// How long the output stays open after a sound.
    static let linger: TimeInterval = 10

    private var engine: AVAudioEngine?
    private var device: AudioDeviceID?
    private var node: AVAudioPlayerNode?
    private var closeTimer: Timer?
    private var observer: NSObjectProtocol?
    private var generation = 0

    /// Whether the output is open right now (for tests and --dump).
    var isOpen: Bool { engine?.isRunning == true }

    func play(_ url: URL, gain: Float) {
        guard let file = try? AVAudioFile(forReading: url) else { return }
        let target = Sounds.currentOutput()
        // Awake already: ours is open on the right output, or another app is playing through it.
        let warm = (isOpen && device == target) || target.map(Sounds.isRunning) == true
        guard let engine = open(on: target) else { return }

        if let old = node {
            old.stop()
            engine.detach(old)
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
        player.volume = gain
        player.scheduleFile(file, at: nil)
        node = player
        generation += 1
        let gen = generation
        let start = { [weak self] in
            // Not if a newer sound has taken over, or the output went away meanwhile.
            guard let self, self.generation == gen, player.engine?.isRunning == true else { return }
            player.play()
        }
        if warm {
            start()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wake) { MainActor.assumeIsolated { start() } }
        }

        let length = Double(file.length) / file.processingFormat.sampleRate
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: length + (warm ? 0 : Self.wake) + Self.linger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// The engine, running on `target` (macOS's current output).
    private func open(on target: AudioDeviceID?) -> AVAudioEngine? {
        if let engine, engine.isRunning, device == target { return engine }
        close()
        let e = AVAudioEngine()
        if let target { try? e.outputNode.auAudioUnit.setDeviceID(target) }
        _ = e.mainMixerNode   // connects the mixer to the output; there's nothing to start without it
        do { try e.start() } catch { return nil }
        // The output changed under us (unplugged, say): start afresh next time.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        engine = e
        device = target
        return e
    }

    func close() {
        closeTimer?.invalidate()
        closeTimer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        node?.stop()
        node = nil
        engine?.stop()
        engine = nil
        device = nil
    }
}
