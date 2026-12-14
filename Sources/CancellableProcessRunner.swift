import Foundation

/// Cancellation-aware runner for long external encoders.
///
/// Foundation pipes have small kernel buffers. stderr is therefore drained on a
/// detached reader while the main task cooperatively polls process termination;
/// cancelling the surrounding export task terminates the encoder instead of
/// leaving a multi-minute FFmpeg/x264 pass running invisibly in the background.
enum CancellableProcessRunner {
    static func run(executable: String, arguments: [String], failure: String) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        let stderrTask = Task.detached(priority: .utility) {
            stderr.fileHandleForReading.readDataToEndOfFile()
        }

        while process.isRunning {
            if Task.isCancelled {
                process.terminate()
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let stderrData = await stderrTask.value
        if Task.isCancelled {
            throw CancellationError()
        }
        guard process.terminationStatus == 0 else {
            let message = String(data: stderrData, encoding: .utf8) ?? failure
            throw StudioError.exportFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
