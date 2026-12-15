import AppKit
import Foundation

enum SnapSoundEffect: CaseIterable {
    case screenshotCopy
    case copy
    case paste
    case saveOrOCR
    case pin

    fileprivate var candidatePaths: [String] {
        switch self {
        case .screenshotCopy:
            return [
                "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
                "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Grab.aif",
                "/System/Library/Sounds/Tink.aiff"
            ]
        case .copy:
            return [
                "/System/Library/Sounds/Pop.aiff",
                "/System/Library/Sounds/Tink.aiff"
            ]
        case .paste:
            return [
                "/System/Library/Sounds/Tink.aiff",
                "/System/Library/Sounds/Pop.aiff"
            ]
        case .saveOrOCR:
            return [
                "/System/Library/Sounds/Glass.aiff",
                "/System/Library/Sounds/Tink.aiff"
            ]
        case .pin:
            return [
                "/System/Library/Sounds/Pop.aiff",
                "/System/Library/Sounds/Tink.aiff"
            ]
        }
    }

    fileprivate var volume: Float {
        switch self {
        case .screenshotCopy: return 0.45
        case .copy: return 0.42
        case .paste: return 0.38
        case .saveOrOCR: return 0.30
        case .pin: return 0.36
        }
    }
}

/// 零延迟预加载原生 macOS 音效播放器：提供克制、清脆的截图 / 复制 / 粘贴触感反馈
final class SoundEffectPlayer {
    static let shared = SoundEffectPlayer()

    private let loadQueue = DispatchQueue(label: "local.adime.SnapClip.sound", qos: .utility)
    private var cachedSounds: [SnapSoundEffect: NSSound] = [:]

    private init() {
        preloadAll()
    }

    private func preloadAll() {
        loadQueue.async { [weak self] in
            var loaded: [SnapSoundEffect: NSSound] = [:]
            for effect in SnapSoundEffect.allCases {
                for path in effect.candidatePaths {
                    if FileManager.default.fileExists(atPath: path),
                       let sound = NSSound(contentsOfFile: path, byReference: false) {
                        sound.volume = effect.volume
                        loaded[effect] = sound
                        break
                    }
                }
            }
            DispatchQueue.main.async {
                self?.cachedSounds = loaded
            }
        }
    }

    func play(_ effect: SnapSoundEffect) {
        guard AppSettings.shared.soundEffectsEnabled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let template: NSSound?
            if let cached = self.cachedSounds[effect] {
                template = cached
            } else {
                var found: NSSound?
                for path in effect.candidatePaths {
                    if FileManager.default.fileExists(atPath: path),
                       let s = NSSound(contentsOfFile: path, byReference: false) {
                        s.volume = effect.volume
                        found = s
                        break
                    }
                }
                if let found {
                    self.cachedSounds[effect] = found
                }
                template = found
            }

            guard let sound = template else { return }
            if sound.isPlaying {
                sound.stop()
            }
            sound.currentTime = 0
            sound.volume = effect.volume
            sound.play()
        }
    }
}
