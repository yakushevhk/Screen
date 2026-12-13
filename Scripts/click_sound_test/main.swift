import AVFoundation

let directory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory(), isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let styles = ["soft", "tick", "pop", "wood", "bubble", "mechanical", "deep", "snap"]
var fingerprints: Set<Int> = []
for style in styles {
    let output = directory.appendingPathComponent("click-\(style).wav")
    let events = [InteractionEvent(time: 0.2, type: .click, x: 0.5, y: 0.5)]
    try ClickSoundSynth.write(events: events, duration: 0.7, to: output, style: style)
    let file = try AVAudioFile(forReading: output)
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw StudioError.exportFailed("Could not allocate click validation buffer")
    }
    try file.read(into: buffer)
    guard let samples = buffer.floatChannelData?[0] else {
        throw StudioError.exportFailed("Click validation buffer has no float channel")
    }
    var energy = 0.0
    var peak = 0.0
    var zeroCrossings = 0
    var previous = 0.0
    for index in 0..<Int(buffer.frameLength) {
        let sample = Double(samples[index])
        energy += sample * sample
        peak = max(peak, abs(sample))
        if index > 0, (sample >= 0) != (previous >= 0) { zeroCrossings += 1 }
        previous = sample
    }
    guard peak > 0.02, energy > 0.0001 else {
        throw StudioError.exportFailed("Click style \(style) rendered silence")
    }
    let fingerprint = zeroCrossings * 1_000_000 + Int(peak * 10_000)
    fingerprints.insert(fingerprint)
}
guard fingerprints.count >= 6 else {
    throw StudioError.exportFailed("Click sound styles are not acoustically distinct enough")
}
print("click-sound-styles ok")
