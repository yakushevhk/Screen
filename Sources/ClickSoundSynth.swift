import AVFoundation

enum ClickSoundSynth {
    static func write(events: [InteractionEvent], duration: Double, to url: URL, style: String = "soft") throws {
        let sampleRate = 48_000.0
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw StudioError.exportFailed("Could not create the click sound format.")
        }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let clicks = events.filter { ($0.type == .click || $0.type == .mouseDown) && $0.time >= 0 && $0.time < duration }.sorted { $0.time < $1.time }
        var writtenFrame = 0
        let totalFrames = max(1, Int(duration * sampleRate))

        func writeFrames(count: Int, generate: ((Int) -> Float)? = nil) throws {
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
            buffer.frameLength = AVAudioFrameCount(count)
            if let channel = buffer.floatChannelData?[0] {
                for index in 0..<count {
                    channel[index] = generate?(index) ?? 0
                }
            }
            try file.write(from: buffer)
        }

        for click in clicks {
            let clickFrame = min(totalFrames - 1, Int(click.time * sampleRate))
            if clickFrame > writtenFrame {
                try writeFrames(count: clickFrame - writtenFrame)
                writtenFrame = clickFrame
            }
            let nominalLength: Double
            switch style {
            case "tick": nominalLength = 0.028
            case "pop": nominalLength = 0.075
            case "wood": nominalLength = 0.07
            default: nominalLength = 0.055
            }
            let clickLength = min(Int(nominalLength * sampleRate), totalFrames - writtenFrame)
            try writeFrames(count: clickLength) { index in
                let t = Double(index) / sampleRate
                switch style {
                case "tick":
                    let envelope = exp(-t * 150)
                    let oscillator = sin(2 * .pi * 3900 * t) > 0 ? 0.75 : -0.75
                    return Float(oscillator * envelope * 0.18)
                case "pop":
                    let envelope = exp(-t * 48)
                    let frequency = 520 - min(280, 3600 * t)
                    let oscillator = sin(2 * .pi * frequency * t)
                    return Float(oscillator * envelope * 0.28)
                case "wood":
                    let envelope = exp(-t * 72)
                    let oscillator = sin(2 * .pi * 820 * t) * 0.72 + sin(2 * .pi * 1640 * t) * 0.28
                    return Float(oscillator * envelope * 0.25)
                default:
                    let envelope = exp(-t * 82)
                    let oscillator = sin(2 * .pi * 2350 * t) * 0.75 + sin(2 * .pi * 1175 * t) * 0.25
                    return Float(oscillator * envelope * 0.22)
                }
            }
            writtenFrame += clickLength
        }
        if totalFrames > writtenFrame {
            try writeFrames(count: totalFrames - writtenFrame)
        }
    }
}
