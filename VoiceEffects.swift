import AVFAudio
import AudioToolbox

enum VoicePreset: String, CaseIterable {
    case natural = "Natural"
    case deep = "Grave"
    case bright = "Aguda"
    case radio = "Rádio"
}

func presetPitch(_ preset: VoicePreset) -> Float {
    switch preset {
    case .deep:
        return -500
    case .bright:
        return 500
    case .radio, .natural:
        return 0
    }
}

func resolvedPitch(preset: VoicePreset, offset: Float) -> Float {
    presetPitch(preset) + min(max(offset, -800), 800)
}

final class VoiceEffects {
    let gain = AVAudioMixerNode()
    let pitch = AVAudioUnitTimePitch()
    let filter = AVAudioUnitEQ(numberOfBands: 4)
    let color = AVAudioUnitDistortion()
    private(set) var boost: Float = 1

    func connect(in engine: AVAudioEngine, source: AVAudioNode, format: AVAudioFormat, destination: AVAudioNode? = nil) {
        engine.attach(gain)
        engine.attach(pitch)
        engine.attach(filter)
        engine.attach(color)
        let output = destination ?? engine.mainMixerNode
        engine.connect(source, to: gain, format: format)
        engine.connect(gain, to: pitch, format: format)
        engine.connect(pitch, to: filter, format: format)
        engine.connect(filter, to: color, format: format)
        engine.connect(color, to: output, format: format)
    }

    func apply(_ preset: VoicePreset, pitchOffset: Float = 0) {
        let cents = resolvedPitch(preset: preset, offset: pitchOffset)
        pitch.pitch = cents
        pitch.bypass = abs(cents) < 1 && (preset == .natural || preset == .radio)
        switch preset {
        case .deep:
            boost = 1.05
        case .bright:
            boost = 1
        case .radio:
            boost = 1.15
        case .natural:
            boost = 1
        }
        gain.outputVolume = boost
        tune(preset)
        if preset == .radio {
            color.loadFactoryPreset(.speechRadioTower)
            color.wetDryMix = 10
        } else {
            color.wetDryMix = 0
        }
    }

    private func tune(_ preset: VoicePreset) {
        let bands = filter.bands
        for band in bands {
            band.bypass = true
            band.gain = 0
        }
        switch preset {
        case .natural:
            bands[0].filterType = .highPass
            bands[0].frequency = 75
            bands[0].bypass = false
        case .deep:
            bands[0].filterType = .lowShelf
            bands[0].frequency = 220
            bands[0].gain = 4
            bands[0].bypass = false
            bands[1].filterType = .highShelf
            bands[1].frequency = 3200
            bands[1].gain = -3
            bands[1].bypass = false
        case .bright:
            bands[0].filterType = .highPass
            bands[0].frequency = 90
            bands[0].bypass = false
            bands[1].filterType = .parametric
            bands[1].frequency = 2800
            bands[1].bandwidth = 1.2
            bands[1].gain = 4
            bands[1].bypass = false
        case .radio:
            bands[0].filterType = .bandPass
            bands[0].frequency = 1200
            bands[0].bandwidth = 1.8
            bands[0].bypass = false
        }
    }
}

enum LimitedMix {
    static func make() -> AVAudioUnit {
        let description = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0)
        let limiter = AVAudioUnitEffect(audioComponentDescription: description)
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0, 0)
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.001, 0)
        AudioUnitSetParameter(limiter.audioUnit, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.02, 0)
        return limiter
    }

    static func peak(voice: Float, sound: Float) throws -> Float {
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let bus = AVAudioMixerNode()
        let limiter = make()
        let voicePlayer = AVAudioPlayerNode()
        let soundPlayer = AVAudioPlayerNode()
        engine.attach(bus)
        engine.attach(limiter)
        engine.attach(voicePlayer)
        engine.attach(soundPlayer)
        engine.connect(voicePlayer, to: bus, format: format)
        engine.connect(soundPlayer, to: bus, format: format)
        engine.connect(bus, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        voicePlayer.scheduleBuffer(tone(voice, format: format))
        soundPlayer.scheduleBuffer(tone(sound, format: format))
        try engine.start()
        defer { engine.stop() }
        voicePlayer.play()
        soundPlayer.play()
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        var loudest: Float = 0
        for block in 0..<30 {
            guard (try? engine.renderOffline(1024, to: output)) == .success else {
                continue
            }
            if block < 6 {
                continue
            }
            let frames = Int(output.frameLength)
            for index in 0..<frames {
                loudest = max(loudest, abs(output.floatChannelData![0][index]))
            }
        }
        return loudest
    }

    private static func tone(_ amplitude: Float, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        let rate = format.sampleRate
        for index in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][index] = amplitude * sin(2 * .pi * 440 * Float(index) / Float(rate))
        }
        return buffer
    }
}
