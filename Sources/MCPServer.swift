import Foundation
import AVFoundation
import CoreImage
import ScreenCaptureKit
import Darwin
import AppKit

enum MCPServer {
    private static var activeRecorder: ScreenRecorder?
    private static var activeInteractionRecorder = InteractionRecorder()
    private static var recordingInteractionCapture = false
    private static var recordingStartedAt: Date?
    private static var recordingPaused = false
    private static var undoStacks: [String: [ProjectDocument]] = [:]
    private static var redoStacks: [String: [ProjectDocument]] = [:]
    private static var lastRecordingArguments: [String: Any] = [:]
    private static var playbackPositions: [String: Double] = [:]
    private static var recordingPreferences: [String: Any] = [:]

    static func run() {
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.accessory)
        let thread = Thread {
            readStdinLoop()
            Darwin.exit(0)
        }
        thread.stackSize = 4 * 1024 * 1024
        thread.start()
        RunLoop.main.run()
    }

    private static func readStdinLoop() {
        var buffer = Data()
        let input = FileHandle.standardInput
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let message = extractMessage(from: &buffer) {
                if let response = handle(message: message) {
                    write(response)
                }
            }
        }
    }

    private static func extractMessage(from buffer: inout Data) -> [String: Any]? {
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) ?? buffer.range(of: Data("\n\n".utf8)) else { return nil }
        let header = String(data: buffer[..<headerRange.lowerBound], encoding: .utf8) ?? ""
        var length = 0
        for line in header.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        guard length > 0 else {
            buffer.removeSubrange(..<headerRange.upperBound)
            return nil
        }
        let messageEnd = headerRange.upperBound + length
        guard buffer.count >= messageEnd else { return nil }
        let body = buffer[headerRange.upperBound..<messageEnd]
        buffer.removeSubrange(..<messageEnd)
        return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    private static func write(_ object: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        FileHandle.standardOutput.write(Data("Content-Length: \(body.count)\r\n\r\n".utf8))
        FileHandle.standardOutput.write(body)
    }

    private static func handle(message: [String: Any]) -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil }
        let id = message["id"]
        if method == "notifications/initialized" || method.hasPrefix("notifications/") { return nil }
        guard id != nil else { return nil }

        do {
            let result: Any
            switch method {
            case "initialize":
                result = [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "openstudio-native", "version": "1.0"]
                ]
            case "tools/list":
                result = ["tools": toolDefinitions()]
            case "tools/call":
                let params = message["params"] as? [String: Any] ?? [:]
                result = try callTool(
                    name: params["name"] as? String ?? "",
                    arguments: params["arguments"] as? [String: Any] ?? [:]
                )
            case "ping":
                result = [:]
            default:
                throw MCPError.methodNotFound(method)
            }
            return ["jsonrpc": "2.0", "id": id as Any, "result": result]
        } catch {
            return ["jsonrpc": "2.0", "id": id as Any, "error": ["code": -32602, "message": error.localizedDescription]]
        }
    }

    private static func toolDefinitions() -> [[String: Any]] {
        func schema(_ properties: [String: Any] = [:], _ required: [String] = []) -> [String: Any] {
            ["type": "object", "properties": properties, "required": required]
        }
        let path = ["type": "string"]
        let number = ["type": "number"]
        let project = ["projectPath": path]
        return [
            ["name": "project_open", "description": "Open/validate a project and return its summary", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_create", "description": "Create a project package from a media file", "inputSchema": schema(["projectPath": path, "mediaPath": path], ["projectPath", "mediaPath"])],
            ["name": "project_archive", "description": "Archive a project package as a zip file", "inputSchema": schema(["projectPath": path, "outputPath": path], ["projectPath", "outputPath"])],
            ["name": "project_copy_and_zip", "description": "Alias for project_archive", "inputSchema": schema(["projectPath": path, "outputPath": path], ["projectPath", "outputPath"])],
            ["name": "project_create_from_video", "description": "Alias for project_create", "inputSchema": schema(["projectPath": path, "mediaPath": path], ["projectPath", "mediaPath"])],
            ["name": "project_save_as", "description": "Save an existing project to another package path", "inputSchema": schema(["projectPath": path, "outputPath": path], ["projectPath", "outputPath"])],
            ["name": "project_close", "description": "Close a project and discard server-side edit state", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_config_get", "description": "Return project settings", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_list_recent", "description": "List recently opened project packages", "inputSchema": schema()],
            ["name": "project_open_at_moment", "description": "Open a project and move the logical playback position", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_rename", "description": "Rename/move a project package", "inputSchema": schema(["projectPath": path, "name": path, "outputPath": path], ["projectPath"])],
            ["name": "project_set_asset", "description": "Replace the media asset used by a project", "inputSchema": schema(["projectPath": path, "mediaPath": path], ["projectPath", "mediaPath"])],
            ["name": "project_tasks_list", "description": "List active background media tasks", "inputSchema": schema()],
            ["name": "preset_create", "description": "Create a reusable project preset from a project", "inputSchema": schema(project, ["projectPath", "name"])],
            ["name": "preset_update", "description": "Update a reusable project preset from a project", "inputSchema": schema(project, ["projectPath", "name"])],
            ["name": "preset_apply", "description": "Apply a named preset to a project", "inputSchema": schema(project, ["projectPath", "name"])],
            ["name": "preset_list", "description": "List saved project presets", "inputSchema": schema()],
            ["name": "preset_remove", "description": "Remove a saved project preset", "inputSchema": schema(["name": path], ["name"])],
            ["name": "clip_distances", "description": "Return playback positions and distances for clip boundaries", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_hide", "description": "Hide generated captions in a project", "inputSchema": schema(project, ["projectPath"])],
            ["name": "playback_move", "description": "Move logical playback to a time and return source-time mapping", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_info", "description": "Inspect an .openstudio project package", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_get_contents", "description": "Return the full project document JSON", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_save", "description": "Normalize and save a project package", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_undo", "description": "Undo the previous MCP project mutation in this server session", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_redo", "description": "Redo an undone MCP project mutation", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_config_update", "description": "Update project settings such as padding, radius, colors, cursor, captions, export dimensions", "inputSchema": schema(project, ["projectPath"])],
            ["name": "project_search_text", "description": "OCR-search text inside the screen recording", "inputSchema": schema(["projectPath": path, "query": ["type": "string"]], ["projectPath", "query"])],
            ["name": "timeline_split", "description": "Split a project clip at playback time in seconds", "inputSchema": schema(["projectPath": path, "time": number], ["projectPath", "time"])],
            ["name": "clip_split", "description": "Alias for timeline_split", "inputSchema": schema(["projectPath": path, "time": number], ["projectPath", "time"])],
            ["name": "clip_update", "description": "Update clip source range, speed, volume, mute and fades", "inputSchema": schema(project, ["projectPath"])],
            ["name": "clip_remove", "description": "Remove a clip by id or index", "inputSchema": schema(project, ["projectPath"])],
            ["name": "clip_duplicate", "description": "Duplicate a clip immediately after itself by id or index", "inputSchema": schema(project, ["projectPath"])],
            ["name": "clip_merge", "description": "Merge a clip with the next compatible clip", "inputSchema": schema(project, ["projectPath"])],
            ["name": "zoom_add", "description": "Add a zoom segment to a project", "inputSchema": schema(project, ["projectPath"])],
            ["name": "zoom_update", "description": "Update a zoom segment by id or index", "inputSchema": schema(project, ["projectPath"])],
            ["name": "zoom_remove", "description": "Remove a zoom segment by id or index", "inputSchema": schema(project, ["projectPath"])],
            ["name": "zoom_generate_automatic", "description": "Generate deterministic automatic zoom shots from clicks, typing, dwells and scrolls", "inputSchema": schema(project, ["projectPath"])],
            ["name": "layout_add", "description": "Add a camera layout segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "layout_update", "description": "Update a camera layout segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "layout_remove", "description": "Remove a camera layout segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "mask_add", "description": "Add a privacy mask segment to a project", "inputSchema": schema(project, ["projectPath"])],
            ["name": "mask_update", "description": "Update a privacy mask segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "mask_remove", "description": "Remove a privacy mask segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_generate", "description": "Transcribe the first project media file and store transcript/captions", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_get", "description": "Return project transcript words", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_replace", "description": "Replace transcript words or text", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_cut", "description": "Cut a source-time range from all clips and transcript", "inputSchema": schema(["projectPath": path, "start": number, "end": number], ["projectPath", "start", "end"])],
            ["name": "transcript_remove_fillers", "description": "Remove common filler words from clips/transcript", "inputSchema": schema(project, ["projectPath"])],
            ["name": "transcript_tighten_pauses", "description": "Detect silence with FFmpeg and remove pauses", "inputSchema": schema(["projectPath": path, "thresholdDB": number, "minimumDuration": number, "padding": number], ["projectPath"])],
            ["name": "transcript_export_srt", "description": "Export project transcript as SRT", "inputSchema": schema(["projectPath": path, "outputPath": path], ["projectPath", "outputPath"])],
            ["name": "playback_capture_frame", "description": "Capture a PNG frame from project media or a media file", "inputSchema": schema(["outputPath": path, "time": number, "mediaPath": path, "projectPath": path], ["outputPath"])],
            ["name": "recording_start", "description": "Start screen recording", "inputSchema": schema()],
            ["name": "recording_pause", "description": "Pause active recording", "inputSchema": schema()],
            ["name": "recording_add_marker", "description": "Add a marker to the active recording interaction timeline", "inputSchema": schema()],
            ["name": "recording_resume", "description": "Resume active recording", "inputSchema": schema()],
            ["name": "recording_finish", "description": "Finish active recording and return output path", "inputSchema": schema()],
            ["name": "recording_cancel", "description": "Cancel active recording", "inputSchema": schema()],
            ["name": "recording_restart", "description": "Restart active recording with the same capture options", "inputSchema": schema()],
            ["name": "recording_get_state", "description": "Return active recording state", "inputSchema": schema()],
            ["name": "recording_open_capture", "description": "Validate/reveal the active or last capture output path", "inputSchema": schema()],
            ["name": "recording_recover_unfinished", "description": "Return recoverable interrupted recording metadata if present", "inputSchema": schema()],
            ["name": "recording_set_area_cover_shown", "description": "Set recording area-cover preference", "inputSchema": schema()],
            ["name": "recording_set_controls_shown", "description": "Set recording controls preference", "inputSchema": schema()],
            ["name": "recording_set_framing", "description": "Set recording framing preference", "inputSchema": schema()],
            ["name": "recording_set_speaker_notes", "description": "Set speaker notes used for the next recording", "inputSchema": schema()],
            ["name": "recording_set_speaker_notes_shown", "description": "Set teleprompter visibility preference", "inputSchema": schema()],
            ["name": "clip_move", "description": "Move/reorder a clip in the timeline", "inputSchema": schema(project, ["projectPath"])],
            ["name": "cursor_add", "description": "Add a cursor visibility/style segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "cursor_update", "description": "Update a cursor segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "cursor_remove", "description": "Remove a cursor segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "title_card_add", "description": "Add a branded intro, lower-third or outro title card", "inputSchema": schema(project, ["projectPath"])],
            ["name": "title_card_update", "description": "Update a branded title card", "inputSchema": schema(project, ["projectPath"])],
            ["name": "title_card_remove", "description": "Remove a branded title card", "inputSchema": schema(project, ["projectPath"])],
            ["name": "annotation_add", "description": "Add a text, arrow or spotlight annotation", "inputSchema": schema(project, ["projectPath"])],
            ["name": "annotation_update", "description": "Update an annotation segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "annotation_remove", "description": "Remove an annotation segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "caption_add", "description": "Add a caption segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "caption_update", "description": "Update a caption segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "caption_remove", "description": "Remove a caption segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "shortcut_add", "description": "Add a keyboard shortcut overlay", "inputSchema": schema(project, ["projectPath"])],
            ["name": "shortcut_update", "description": "Update a keyboard shortcut overlay", "inputSchema": schema(project, ["projectPath"])],
            ["name": "shortcut_remove", "description": "Remove a keyboard shortcut overlay", "inputSchema": schema(project, ["projectPath"])],
            ["name": "audio_add", "description": "Add a music/voiceover/audio segment to the project timeline", "inputSchema": schema(project, ["projectPath"])],
            ["name": "audio_update", "description": "Update an audio segment, including volume automation keyframes", "inputSchema": schema(project, ["projectPath"])],
            ["name": "audio_remove", "description": "Remove an audio segment", "inputSchema": schema(project, ["projectPath"])],
            ["name": "recording_list_inputs", "description": "List capture microphones, cameras and displays", "inputSchema": schema()],
            ["name": "recording_list_windows", "description": "List capturable windows", "inputSchema": schema()],
            ["name": "media_probe", "description": "Probe media duration, dimensions, frame rate and audio presence", "inputSchema": schema(["mediaPath": path], ["mediaPath"])],
            ["name": "cursor_detect_hover_changes", "description": "Detect localized UI hover/pixel changes in a screen recording", "inputSchema": schema(["mediaPath": path, "duration": number, "sampleInterval": number], ["mediaPath"])],
            ["name": "accessibility_probe", "description": "Probe the semantic macOS Accessibility element at normalized screen coordinates", "inputSchema": schema(["x": number, "y": number, "prompt": ["type": "boolean"]], [])],
            ["name": "camera_measure_delay", "description": "Measure camera/audio track-start offset in a recording", "inputSchema": schema(["mediaPath": path], ["mediaPath"])],
            ["name": "media_waveform", "description": "Return normalized audio waveform buckets", "inputSchema": schema(["mediaPath": path, "buckets": number], ["mediaPath"])],
            ["name": "audio_enhance", "description": "Enhance media audio in place using open-source FFmpeg filters", "inputSchema": schema(["mediaPath": path], ["mediaPath"])],
            ["name": "audio_detect_silence", "description": "Detect silence ranges in media using FFmpeg", "inputSchema": schema(["mediaPath": path, "thresholdDB": number, "minimumDuration": number], ["mediaPath"])],
            ["name": "qa_list_windows", "description": "QA alias for recording_list_windows", "inputSchema": schema()],
            ["name": "qa_get_export_configs", "description": "Return export-related project settings", "inputSchema": schema(project, ["projectPath"])],
            ["name": "qa_set_export_configs", "description": "Update export-related project settings", "inputSchema": schema(project, ["projectPath"])],
            ["name": "qa_run_export_workflow", "description": "Run an export workflow for a project", "inputSchema": schema(["projectPath": path, "outputPath": path, "format": ["type": "string"]], ["projectPath", "outputPath"])],
            ["name": "qa_test_record_and_export", "description": "Record a short screen capture, create a project and export it", "inputSchema": schema(["outputDirectory": path, "duration": number], ["outputDirectory"])],
            ["name": "qa_console", "description": "Return server console diagnostics", "inputSchema": schema()],
            ["name": "qa_eval_js", "description": "JavaScript evaluation is not applicable in the native implementation", "inputSchema": schema()],
            ["name": "qa_reload_window", "description": "Reload is not applicable in the native implementation", "inputSchema": schema()],
            ["name": "qa_install_and_restart", "description": "Install/restart is not applicable in the native implementation", "inputSchema": schema()],
            ["name": "qa_cancel_export_workflow", "description": "Cancel export workflow if active", "inputSchema": schema()],
            ["name": "qa_open_test_projects_folder", "description": "Validate/create a test projects folder", "inputSchema": schema()],
            ["name": "qa_sync_test_projects", "description": "Synchronize test projects metadata", "inputSchema": schema()],
            ["name": "qa_screenshot_window", "description": "Capture a full-screen PNG for QA", "inputSchema": schema(["outputPath": path], ["outputPath"])],
            ["name": "qa_screenshot_element", "description": "Element screenshots are not applicable in headless MCP mode", "inputSchema": schema(["outputPath": path], ["outputPath"])],
            ["name": "qa_screenshot_burst", "description": "Capture a burst of full-screen QA screenshots", "inputSchema": schema(["outputDirectory": path, "count": number, "interval": number], ["outputDirectory"])],
            ["name": "project_export_link", "description": "Export a project and create a remote-configured or local-network share link", "inputSchema": schema(["projectPath": path, "outputPath": path, "format": ["type": "string"], "serverURL": ["type": "string"], "token": ["type": "string"]], ["projectPath", "outputPath"])],
            ["name": "share_create_link", "description": "Create a remote-configured or local-network HTTP share link for an exported media file", "inputSchema": schema(["mediaPath": path, "serverURL": ["type": "string"], "token": ["type": "string"]], ["mediaPath"])],
            ["name": "share_destination_list", "description": "List user-configured webhook destinations and executable share plugins", "inputSchema": schema()],
            ["name": "share_destination_configure", "description": "Create or update a user-level webhook share destination; optional token is stored only in the keychain", "inputSchema": schema(["id": ["type": "string"], "name": ["type": "string"], "url": ["type": "string"], "fileField": ["type": "string"], "responseURLPath": ["type": "string"], "headers": ["type": "object"], "enabled": ["type": "boolean"], "token": ["type": "string"], "clearToken": ["type": "boolean"]], ["name", "url"])],
            ["name": "share_destination_remove", "description": "Remove a webhook share destination and its keychain token", "inputSchema": schema(["destination": ["type": "string"]], ["destination"])],
            ["name": "share_upload_destination", "description": "Upload exported media to a configured webhook destination or executable share plugin", "inputSchema": schema(["mediaPath": path, "destination": ["type": "string"]], ["mediaPath", "destination"])],
            ["name": "preset_sync", "description": "Synchronize custom presets with a self-hosted Open Studio share server", "inputSchema": schema(["direction": ["type": "string"], "serverURL": ["type": "string"], "token": ["type": "string"]])],
            ["name": "export", "description": "Export a project as mp4, hevc, proRes, or gif", "inputSchema": schema(["projectPath": path, "outputPath": path, "format": ["type": "string"]], ["projectPath", "outputPath"])],
            ["name": "export_estimate", "description": "Estimate export bitrate and file size for current project settings", "inputSchema": schema(project, ["projectPath"])],
            ["name": "export_batch", "description": "Export multiple formats from one shared composition", "inputSchema": schema(["projectPath": path, "outputDirectory": path, "baseName": ["type": "string"], "formats": ["type": "array"]], ["projectPath", "outputDirectory"])],
            ["name": "project_export", "description": "Alias for export", "inputSchema": schema(["projectPath": path, "outputPath": path, "format": ["type": "string"]], ["projectPath", "outputPath"])],
            ["name": "transcribe", "description": "Transcribe a media file using native Speech or the open-source Whisper fallback", "inputSchema": schema(["mediaPath": path], ["mediaPath"])],
            ["name": "scan_sensitive", "description": "Scan a media file for sensitive text and faces", "inputSchema": schema(["mediaPath": path, "duration": number], ["mediaPath"])]
        ]
    }

    private static func callTool(name: String, arguments: [String: Any]) throws -> [String: Any] {
        switch name {
        case "project_info":
            let document = try loadProject(arguments)
            return textResult(jsonString([
                "duration": TimelineMapper.duration(for: document.clips),
                "clips": document.clips.count,
                "zooms": document.zooms.count,
                "layouts": document.cameraLayouts.count,
                "masks": document.masks.count,
                "captions": document.captions.count,
                "titleCards": document.titleCards.count,
                "audioSegments": document.audioSegments.count,
                "transcriptWords": document.transcript.count,
                "interactionEvents": document.interactionEvents.count
            ]))
        case "project_open":
            let document = try loadProject(arguments)
            return textResult(jsonString([
                "opened": true,
                "duration": TimelineMapper.duration(for: document.clips),
                "clips": document.clips.count
            ]))
        case "project_create", "project_create_from_video":
            guard let projectPath = arguments["projectPath"] as? String,
                  let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("projectPath and mediaPath are required") }
            let asset = AVURLAsset(url: URL(fileURLWithPath: mediaPath))
            let seconds = (try? runAsync { try await asset.load(.duration).seconds }) ?? 0
            let interactionsURL = URL(fileURLWithPath: mediaPath).deletingPathExtension().appendingPathExtension("interactions.json")
            let recordedEvents = (try? JSONDecoder().decode([InteractionEvent].self, from: Data(contentsOf: interactionsURL))) ?? []
            var document = ProjectDocument(
                mediaPath: mediaPath,
                trimStart: 0,
                trimEnd: seconds,
                clips: [TimelineClip(mediaPath: mediaPath, sourceStart: 0, sourceEnd: max(0.05, seconds))],
                cursorSegments: [CursorSegment(start: 0, end: max(0.05, seconds))]
            )
            document.interactionEvents = recordedEvents
            try ProjectStore.save(document: document, to: URL(fileURLWithPath: projectPath))
            return textResult("Created \(projectPath)")
        case "project_archive", "project_copy_and_zip":
            guard let projectPath = arguments["projectPath"] as? String,
                  let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("projectPath and outputPath are required") }
            try? FileManager.default.removeItem(atPath: outputPath)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", projectPath, outputPath]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw MCPError.failed("Project archive failed") }
            return textResult("Archived \(outputPath)")
        case "project_save_as":
            let document = try loadProject(arguments)
            guard let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("outputPath is required") }
            try ProjectStore.save(document: document, to: URL(fileURLWithPath: outputPath))
            return textResult("Saved as \(outputPath)")
        case "project_close":
            guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
            undoStacks[path] = nil
            redoStacks[path] = nil
            playbackPositions[path] = nil
            return textResult("Project closed")
        case "project_config_get":
            return textResult(jsonString(try loadProject(arguments).settings))
        case "project_list_recent":
            let paths = (UserDefaults.standard.stringArray(forKey: "recentProjectPaths") ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            return textResult(jsonString(["projects": paths]))
        case "project_open_at_moment":
            let document = try loadProject(arguments)
            guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
            let time = max(0, numberValue(arguments["time"]) ?? 0)
            playbackPositions[path] = time
            let source = TimelineMapper.sourceTime(at: time, in: document.clips)
            return textResult(jsonString([
                "opened": true,
                "time": time,
                "sourceTime": source?.sourceTime ?? 0,
                "clipID": source?.clip.id.uuidString ?? ""
            ]))
        case "project_rename":
            guard let projectPath = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
            let source = URL(fileURLWithPath: projectPath)
            let destination: URL
            if let outputPath = arguments["outputPath"] as? String {
                destination = URL(fileURLWithPath: outputPath)
            } else if let name = arguments["name"] as? String, !name.isEmpty {
                var clean = name
                if !clean.hasSuffix(".openstudio") { clean += ".openstudio" }
                destination = source.deletingLastPathComponent().appendingPathComponent(clean)
            } else {
                throw MCPError.failed("name or outputPath is required")
            }
            guard source.standardizedFileURL != destination.standardizedFileURL else { return textResult("Project already has that name") }
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw MCPError.failed("Destination already exists") }
            try FileManager.default.moveItem(at: source, to: destination)
            undoStacks[destination.path] = undoStacks[projectPath]
            redoStacks[destination.path] = redoStacks[projectPath]
            undoStacks[projectPath] = nil
            redoStacks[projectPath] = nil
            playbackPositions[destination.path] = playbackPositions[projectPath]
            playbackPositions[projectPath] = nil
            return textResult("Renamed to \(destination.path)")
        case "project_set_asset":
            return try mutateProject(arguments) { document in
                guard let mediaPath = arguments["mediaPath"] as? String, FileManager.default.fileExists(atPath: mediaPath) else { throw MCPError.failed("Valid mediaPath is required") }
                document.mediaPath = mediaPath
                guard !document.clips.isEmpty else {
                    let seconds = (try? runAsync { try await AVURLAsset(url: URL(fileURLWithPath: mediaPath)).load(.duration).seconds }) ?? 0
                    document.clips = [TimelineClip(mediaPath: mediaPath, sourceStart: 0, sourceEnd: max(0.05, seconds))]
                    return "Project asset set"
                }
                let index = Int(numberValue(arguments["index"]) ?? 0)
                guard document.clips.indices.contains(index) else { throw MCPError.failed("Clip index out of range") }
                document.clips[index].mediaPath = mediaPath
                if boolValue(arguments["resetRange"]) ?? true {
                    document.clips[index].sourceStart = 0
                    document.clips[index].sourceEnd = max(0.05, (try? runAsync { try await AVURLAsset(url: URL(fileURLWithPath: mediaPath)).load(.duration).seconds }) ?? 0)
                }
                return "Project asset set"
            }
        case "project_tasks_list":
            return textResult(jsonString(["tasks": [] as [String], "note": "MCP exports run synchronously in this server session"]))
        case "preset_create", "preset_update":
            guard let name = arguments["name"] as? String, !name.isEmpty else { throw MCPError.failed("name is required") }
            let document = try loadProject(arguments)
            var presets = try loadPresets()
            let data = try JSONEncoder().encode(document.settings)
            presets[name] = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            try savePresets(presets)
            return textResult("Preset saved: \(name)")
        case "preset_apply":
            guard let name = arguments["name"] as? String else { throw MCPError.failed("name is required") }
            let presets = try loadPresets()
            guard let config = presets[name] else { throw MCPError.failed("Preset not found") }
            return try mutateProject(arguments) { document in
                let data = try JSONSerialization.data(withJSONObject: config)
                document.settings = try JSONDecoder().decode(ProjectSettings.self, from: data)
                if document.settings.clipTransitionStyle.lowercased() == "crossfade" || document.settings.clipTransitionStyle.lowercased() == "overlap" {
                    synchronizeCrossfadeOverlaps(&document)
                } else {
                    clearClipOverlaps(&document)
                }
                return "Preset applied: \(name)"
            }
        case "preset_list":
            let presets = try loadPresets()
            return textResult(jsonString(["presets": presets]))
        case "preset_remove":
            guard let name = arguments["name"] as? String else { throw MCPError.failed("name is required") }
            var presets = try loadPresets()
            guard presets.removeValue(forKey: name) != nil else { throw MCPError.failed("Preset not found") }
            try savePresets(presets)
            return textResult("Preset removed")
        case "clip_distances":
            let document = try loadProject(arguments)
            let ranges = TimelineMapper.ranges(for: document.clips)
            let items = ranges.enumerated().map { index, range in
                [
                    "index": index,
                    "clipID": range.clip.id.uuidString,
                    "playbackStart": range.start,
                    "playbackEnd": range.end,
                    "playbackDuration": range.end - range.start,
                    "sourceStart": range.clip.sourceStart,
                    "sourceEnd": range.clip.sourceEnd,
                    "speed": range.clip.speed,
                    "overlapAfter": range.clip.overlapAfter,
                    "transitionAfter": range.clip.transitionAfter ?? "inherit",
                    "effectiveTransitionAfter": TimelineMapper.transitionStyle(after: index, in: document.clips, settings: document.settings),
                    "transitionDurationAfter": TimelineMapper.transitionDuration(after: index, in: document.clips, settings: document.settings),
                    "distanceToNext": index + 1 < ranges.count ? ranges[index + 1].start - range.end : 0
                ] as [String: Any]
            }
            return textResult(jsonString(["clips": items, "duration": TimelineMapper.duration(for: document.clips)]))
        case "transcript_hide":
            return try mutateProject(arguments) { document in
                document.settings.captionsEnabled = false
                return "Captions hidden"
            }
        case "playback_move":
            let document = try loadProject(arguments)
            guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
            let time = max(0, numberValue(arguments["time"]) ?? 0)
            playbackPositions[path] = time
            let source = TimelineMapper.sourceTime(at: time, in: document.clips)
            return textResult(jsonString([
                "time": time,
                "sourceTime": source?.sourceTime ?? 0,
                "clipID": source?.clip.id.uuidString ?? "",
                "duration": TimelineMapper.duration(for: document.clips)
            ]))
        case "project_get_contents":
            return textResult(jsonString(try loadProject(arguments)))
        case "project_save":
            let document = try loadProject(arguments)
            try saveProject(document, arguments)
            return textResult("Project saved")
        case "project_undo":
            guard let path = arguments["projectPath"] as? String,
                  var stack = undoStacks[path], let document = stack.popLast() else { throw MCPError.failed("Nothing to undo.") }
            undoStacks[path] = stack
            var redo = redoStacks[path] ?? []
            redo.append(try loadProject(arguments))
            redoStacks[path] = redo
            try saveProject(document, arguments)
            return textResult("Undone")
        case "project_redo":
            guard let path = arguments["projectPath"] as? String,
                  var stack = redoStacks[path], let document = stack.popLast() else { throw MCPError.failed("Nothing to redo.") }
            redoStacks[path] = stack
            var undo = undoStacks[path] ?? []
            undo.append(try loadProject(arguments))
            undoStacks[path] = undo
            try saveProject(document, arguments)
            return textResult("Redone")
        case "project_config_update":
            return try mutateProject(arguments) { document in
                updateSettings(&document.settings, arguments: arguments)
                return "Project settings updated"
            }
        case "project_search_text":
            let document = try loadProject(arguments)
            guard let query = arguments["query"] as? String, !query.isEmpty else { throw MCPError.failed("query is required") }
            guard let mediaPath = document.clips.first?.mediaPath ?? document.mediaPath else { throw MCPError.failed("Project has no media") }
            let duration = document.clips.map(\.sourceEnd).max() ?? 10
            let matches = try runAsync {
                try await IntelligenceEngine.searchScreenText(url: URL(fileURLWithPath: mediaPath), duration: duration, query: query)
            }
            return textResult(jsonString(matches))
        case "timeline_split", "clip_split":
            return try mutateProject(arguments) { document in
                let time = numberValue(arguments["time"]) ?? 0
                guard let selected = TimelineMapper.sourceTime(at: time, in: document.clips),
                      let index = document.clips.firstIndex(where: { $0.id == selected.clip.id }) else {
                    throw MCPError.failed("No clip contains playback time \(time).")
                }
                let clip = document.clips[index]
                guard selected.sourceTime > clip.sourceStart + 0.05, selected.sourceTime < clip.sourceEnd - 0.05 else {
                    throw MCPError.failed("Split time is too close to the clip edge.")
                }
                var left = clip
                var right = clip
                left.id = UUID()
                right.id = UUID()
                left.sourceEnd = selected.sourceTime
                right.sourceStart = selected.sourceTime
                // A split creates a plain internal cut. The outgoing transition
                // remains owned by the right-hand remainder's original end.
                left.overlapAfter = 0
                left.transitionAfter = nil
                left.transitionDurationAfter = nil
                document.clips.replaceSubrange(index...index, with: [left, right])
                return "Split clip at \(time)"
            }
        case "clip_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.clips, arguments: arguments) else { throw MCPError.failed("Clip id or index is required") }
                if let value = numberValue(arguments["sourceStart"]) { document.clips[index].sourceStart = value }
                if let value = numberValue(arguments["sourceEnd"]) { document.clips[index].sourceEnd = value }
                if let value = numberValue(arguments["speed"]) { document.clips[index].speed = max(0.1, min(8, value)) }
                if let value = numberValue(arguments["volume"]) { document.clips[index].volume = max(0, min(2, value)) }
                if let value = boolValue(arguments["muted"]) { document.clips[index].muted = value }
                if let value = numberValue(arguments["fadeIn"]) { document.clips[index].fadeIn = max(0, value) }
                if let value = numberValue(arguments["fadeOut"]) { document.clips[index].fadeOut = max(0, value) }
                if let raw = arguments["transitionAfter"] as? String {
                    let normalized = raw.lowercased()
                    if ["inherit", "default", "reset", "project"].contains(normalized) {
                        document.clips[index].transitionAfter = nil
                        document.clips[index].transitionDurationAfter = nil
                        if document.settings.clipTransitionStyle.lowercased() == "crossfade" || document.settings.clipTransitionStyle.lowercased() == "overlap" {
                            document.clips[index].overlapAfter = index + 1 < document.clips.count ? max(0.12, min(1.5, document.settings.clipTransitionDuration)) : 0
                        } else {
                            document.clips[index].overlapAfter = 0
                        }
                    } else {
                        guard ["cut", "none", "off", "fade", "dip", "flash", "white", "blur", "crossfade", "overlap"].contains(normalized) else {
                            throw MCPError.failed("transitionAfter must be cut, fade, flash, blur, crossfade or inherit")
                        }
                        let inheritedDuration = document.clips[index].overlapAfter > 0.001 ? document.clips[index].overlapAfter : document.settings.clipTransitionDuration
                        let duration = max(0.12, min(1.5, numberValue(arguments["transitionDurationAfter"]) ?? document.clips[index].transitionDurationAfter ?? inheritedDuration))
                        document.clips[index].transitionAfter = normalized
                        document.clips[index].transitionDurationAfter = duration
                        document.clips[index].overlapAfter = ["crossfade", "overlap"].contains(normalized) ? duration : 0
                    }
                }
                if let value = numberValue(arguments["transitionDurationAfter"]) {
                    let duration = max(0.12, min(1.5, value))
                    document.clips[index].transitionDurationAfter = duration
                    let effective = TimelineMapper.transitionStyle(after: index, in: document.clips, settings: document.settings)
                    if effective == "crossfade" || effective == "overlap" {
                        document.clips[index].overlapAfter = duration
                    }
                }
                if let value = numberValue(arguments["overlapAfter"]) {
                    let overlap = max(0, min(10, value))
                    document.clips[index].overlapAfter = overlap
                    if overlap > 0.001 {
                        // Direct structural overlap is a per-edge crossfade override now;
                        // it must not silently rewrite the project-wide default style.
                        document.clips[index].transitionAfter = "crossfade"
                        document.clips[index].transitionDurationAfter = overlap
                    } else if document.clips[index].transitionAfter == nil || ["crossfade", "overlap"].contains(document.clips[index].transitionAfter?.lowercased() ?? "") {
                        document.clips[index].transitionAfter = "cut"
                    }
                }
                return "Clip updated"
            }
        case "clip_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.clips, arguments: arguments) else { throw MCPError.failed("Clip id or index is required") }
                guard document.removeClip(at: index) else { throw MCPError.failed("The last project clip cannot be removed.") }
                return "Clip removed"
            }
        case "clip_duplicate":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.clips, arguments: arguments) else { throw MCPError.failed("Clip id or index is required") }
                guard let duplicateID = document.duplicateClip(at: index) else { throw MCPError.failed("Clip could not be duplicated.") }
                return jsonString(["clipID": duplicateID.uuidString, "index": index + 1])
            }
        case "clip_merge":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.clips, arguments: arguments), index + 1 < document.clips.count else { throw MCPError.failed("Clip id or index is required") }
                let left = document.clips[index]
                let right = document.clips[index + 1]
                guard left.mediaPath == right.mediaPath, abs(left.speed - right.speed) < 0.01, abs(left.sourceEnd - right.sourceStart) < 0.08 else {
                    throw MCPError.failed("Adjacent clips are not directly mergeable.")
                }
                document.clips[index].sourceEnd = right.sourceEnd
                // Healing removes the internal edge; preserve the second clip's
                // outgoing transition rather than the transition into the cut.
                document.clips[index].overlapAfter = right.overlapAfter
                document.clips[index].transitionAfter = right.transitionAfter
                document.clips[index].transitionDurationAfter = right.transitionDurationAfter
                document.clips.remove(at: index + 1)
                return "Clips merged"
            }
        case "zoom_add":
            return try mutateProject(arguments) { document in
                document.zooms.append(ZoomSegment(
                    start: numberValue(arguments["start"]) ?? 0,
                    end: numberValue(arguments["end"]) ?? 1,
                    scale: numberValue(arguments["scale"]) ?? 1.7,
                    centerX: numberValue(arguments["centerX"]) ?? 0.5,
                    centerY: numberValue(arguments["centerY"]) ?? 0.5,
                    followCursor: boolValue(arguments["followCursor"]) ?? false,
                    followDeadZone: numberValue(arguments["followDeadZone"]) ?? 0.2,
                    transitionIn: numberValue(arguments["transitionIn"]) ?? 0,
                    transitionOut: numberValue(arguments["transitionOut"]) ?? 0,
                    origin: ZoomOrigin(rawValue: arguments["origin"] as? String ?? "manual") ?? .manual,
                    staysInRecording: boolValue(arguments["staysInRecording"]) ?? true
                ))
                document.zooms.sort { $0.start < $1.start }
                return "Zoom added"
            }
        case "zoom_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.zooms, arguments: arguments) else { throw MCPError.failed("Zoom id or index is required") }
                if let value = numberValue(arguments["start"]) { document.zooms[index].start = value }
                if let value = numberValue(arguments["end"]) { document.zooms[index].end = value }
                if let value = numberValue(arguments["scale"]) { document.zooms[index].scale = value }
                if let value = numberValue(arguments["centerX"]) { document.zooms[index].centerX = value }
                if let value = numberValue(arguments["centerY"]) { document.zooms[index].centerY = value }
                if let value = boolValue(arguments["followCursor"]) { document.zooms[index].followCursor = value }
                if let value = numberValue(arguments["followDeadZone"]) { document.zooms[index].followDeadZone = value }
                if let value = numberValue(arguments["transitionIn"]) { document.zooms[index].transitionIn = value }
                if let value = numberValue(arguments["transitionOut"]) { document.zooms[index].transitionOut = value }
                if let value = arguments["origin"] as? String, let origin = ZoomOrigin(rawValue: value) { document.zooms[index].origin = origin }
                if let value = boolValue(arguments["staysInRecording"]) { document.zooms[index].staysInRecording = value }
                return "Zoom updated"
            }
        case "zoom_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.zooms, arguments: arguments) else { throw MCPError.failed("Zoom id or index is required") }
                document.zooms.remove(at: index)
                return "Zoom removed"
            }
        case "zoom_generate_automatic":
            return try mutateProject(arguments) { document in
                let manual = document.zooms.filter { $0.origin == .manual }
                let generated = AutoZoomPlanner.generate(
                    events: document.interactionEvents,
                    clips: document.clips,
                    duration: TimelineMapper.duration(for: document.clips),
                    existingZooms: manual,
                    options: AutoZoomPlanOptions(
                        sensitivity: numberValue(arguments["sensitivity"]) ?? document.settings.autoZoomSensitivity,
                        preferredScale: numberValue(arguments["preferredScale"]) ?? document.settings.autoZoomPreferredScale
                    )
                )
                document.zooms.removeAll { $0.origin == .automatic }
                document.zooms.append(contentsOf: generated)
                document.zooms.sort { $0.start < $1.start }
                return "Generated \(generated.count) automatic zoom shots"
            }
        case "layout_add":
            return try mutateProject(arguments) { document in
                var layout = CameraLayout(start: numberValue(arguments["start"]) ?? 0, end: numberValue(arguments["end"]) ?? max(1, TimelineMapper.duration(for: document.clips)))
                if let raw = arguments["mode"] as? String, let value = CameraLayoutMode(rawValue: raw) { layout.mode = value }
                if let raw = arguments["anchor"] as? String, let value = CameraAnchor(rawValue: raw) { layout.anchor = value }
                layout.size = numberValue(arguments["size"]) ?? layout.size
                layout.opacity = numberValue(arguments["opacity"]) ?? layout.opacity
                layout.cornerRadius = numberValue(arguments["cornerRadius"]) ?? layout.cornerRadius
                layout.borderWidth = numberValue(arguments["borderWidth"]) ?? layout.borderWidth
                document.cameraLayouts.append(layout)
                document.cameraLayouts.sort { $0.start < $1.start }
                return "Layout added"
            }
        case "layout_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.cameraLayouts, arguments: arguments) else { throw MCPError.failed("Layout id or index is required") }
                if let value = numberValue(arguments["start"]) { document.cameraLayouts[index].start = value }
                if let value = numberValue(arguments["end"]) { document.cameraLayouts[index].end = value }
                if let raw = arguments["mode"] as? String, let value = CameraLayoutMode(rawValue: raw) { document.cameraLayouts[index].mode = value }
                if let raw = arguments["anchor"] as? String, let value = CameraAnchor(rawValue: raw) { document.cameraLayouts[index].anchor = value }
                if let value = numberValue(arguments["size"]) { document.cameraLayouts[index].size = value }
                if let value = numberValue(arguments["opacity"]) { document.cameraLayouts[index].opacity = value }
                if let value = numberValue(arguments["cornerRadius"]) { document.cameraLayouts[index].cornerRadius = value }
                if let value = numberValue(arguments["borderWidth"]) { document.cameraLayouts[index].borderWidth = value }
                return "Layout updated"
            }
        case "layout_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.cameraLayouts, arguments: arguments) else { throw MCPError.failed("Layout id or index is required") }
                document.cameraLayouts.remove(at: index)
                return "Layout removed"
            }
        case "mask_add":
            return try mutateProject(arguments) { document in
                var mask = MaskSegment(
                    start: numberValue(arguments["start"]) ?? 0,
                    end: numberValue(arguments["end"]) ?? 1,
                    x: numberValue(arguments["x"]) ?? 0.4,
                    y: numberValue(arguments["y"]) ?? 0.4,
                    width: numberValue(arguments["width"]) ?? 0.2,
                    height: numberValue(arguments["height"]) ?? 0.1,
                    kind: .blur,
                    strength: numberValue(arguments["strength"]) ?? 24
                )
                if let raw = arguments["kind"] as? String, let kind = MaskKind(rawValue: raw) { mask.kind = kind }
                document.masks.append(mask)
                document.masks.sort { $0.start < $1.start }
                return "Mask added"
            }
        case "mask_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.masks, arguments: arguments) else { throw MCPError.failed("Mask id or index is required") }
                if let value = numberValue(arguments["start"]) { document.masks[index].start = value }
                if let value = numberValue(arguments["end"]) { document.masks[index].end = value }
                if let value = numberValue(arguments["x"]) { document.masks[index].x = value }
                if let value = numberValue(arguments["y"]) { document.masks[index].y = value }
                if let value = numberValue(arguments["width"]) { document.masks[index].width = value }
                if let value = numberValue(arguments["height"]) { document.masks[index].height = value }
                if let value = numberValue(arguments["strength"]) { document.masks[index].strength = value }
                if let raw = arguments["kind"] as? String, let kind = MaskKind(rawValue: raw) { document.masks[index].kind = kind }
                return "Mask updated"
            }
        case "mask_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.masks, arguments: arguments) else { throw MCPError.failed("Mask id or index is required") }
                document.masks.remove(at: index)
                return "Mask removed"
            }
        case "transcript_generate":
            return try mutateProject(arguments) { document in
                guard let mediaPath = document.clips.first?.mediaPath ?? document.mediaPath else { throw MCPError.failed("Project has no media") }
                let words = try runAsync { try await TranscriptionEngine.transcribe(url: URL(fileURLWithPath: mediaPath)) }
                document.transcript = words
                document.captions = CaptionEngine.playbackCaptions(from: words, clips: document.clips)
                document.settings.captionsEnabled = !words.isEmpty
                return "Transcript generated with \(words.count) words"
            }
        case "transcript_get":
            return textResult(jsonString(try loadProject(arguments).transcript))
        case "transcript_replace":
            return try mutateProject(arguments) { document in
                if let words = arguments["words"] as? [[String: Any]] {
                    document.transcript = words.map { word in
                        TranscriptWord(
                            word: word["word"] as? String ?? "",
                            start: numberValue(word["start"]) ?? 0,
                            end: numberValue(word["end"]) ?? (numberValue(word["start"]) ?? 0) + 0.2,
                            confidence: numberValue(word["confidence"]) ?? 1
                        )
                    }
                } else if let text = arguments["text"] as? String {
                    let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
                    let step = max(0.18, TimelineMapper.duration(for: document.clips) / Double(max(1, parts.count)))
                    document.transcript = parts.enumerated().map { index, word in
                        let start = Double(index) * step
                        return TranscriptWord(word: word, start: start, end: start + step * 0.9, confidence: 1)
                    }
                } else {
                    throw MCPError.failed("words or text is required")
                }
                document.captions = CaptionEngine.playbackCaptions(from: document.transcript, clips: document.clips)
                return "Transcript replaced"
            }
        case "transcript_cut":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                let end = numberValue(arguments["end"]) ?? start
                guard end > start else { throw MCPError.failed("end must be greater than start") }
                document.clips = AudioAnalysisEngine.clipsByRemovingRanges(from: document.clips, ranges: [SilenceRange(start: start, end: end)], padding: 0, minimumRemoval: 0.03)
                document.transcript.removeAll { $0.end > start && $0.start < end }
                document.captions = CaptionEngine.playbackCaptions(from: document.transcript, clips: document.clips)
                return "Transcript range cut"
            }
        case "transcript_remove_fillers":
            return try mutateProject(arguments) { document in
                let fillers: Set<String> = ["um", "uh", "er", "erm", "hmm", "ah", "like", "basically", "actually", "ну", "эм", "ээ", "типа", "короче"]
                let ranges = document.transcript.compactMap { word -> SilenceRange? in
                    let normalized = word.word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                    guard fillers.contains(normalized) else { return nil }
                    return SilenceRange(start: word.start - 0.03, end: word.end + 0.03)
                }
                guard !ranges.isEmpty else { return "No filler words detected" }
                document.clips = AudioAnalysisEngine.clipsByRemovingRanges(from: document.clips, ranges: ranges, padding: 0, minimumRemoval: 0.03)
                document.transcript.removeAll { fillers.contains($0.word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)) }
                document.captions = CaptionEngine.playbackCaptions(from: document.transcript, clips: document.clips)
                return "Removed \(ranges.count) filler words"
            }
        case "transcript_tighten_pauses":
            return try mutateProject(arguments) { document in
                guard let mediaPath = document.clips.first?.mediaPath ?? document.mediaPath else { throw MCPError.failed("Project has no media") }
                let thresholdDB = numberValue(arguments["thresholdDB"]) ?? document.settings.pauseTighteningThresholdDB
                let minimumDuration = numberValue(arguments["minimumDuration"]) ?? document.settings.pauseTighteningMinimumDuration
                let padding = numberValue(arguments["padding"]) ?? document.settings.pauseTighteningPadding
                let silence = try runAsync { try await AudioAnalysisEngine.detectSilence(url: URL(fileURLWithPath: mediaPath), thresholdDB: thresholdDB, minimumDuration: minimumDuration) }
                let updated = AudioAnalysisEngine.clipsByRemovingSilence(from: document.clips, silence: silence, padding: padding)
                guard updated != document.clips else { return "No removable silent pauses detected" }
                let removedDuration = max(0, TimelineMapper.duration(for: document.clips) - TimelineMapper.duration(for: updated))
                document.clips = updated
                document.captions = CaptionEngine.playbackCaptions(from: document.transcript, clips: document.clips)
                return String(format: "Tightened %d silent pauses, removed %.2fs into %d clips", silence.count, removedDuration, updated.count)
            }
        case "transcript_export_srt":
            let document = try loadProject(arguments)
            guard let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("outputPath is required") }
            let sourceDuration = document.clips.map(\.sourceEnd).max() ?? TimelineMapper.duration(for: document.clips)
            let srt = SRTExporter.makeSRT(transcript: document.transcript, clips: document.clips, duration: sourceDuration)
            try srt.write(to: URL(fileURLWithPath: outputPath), atomically: true, encoding: .utf8)
            return textResult("SRT exported to \(outputPath)")
        case "playback_capture_frame":
            return try captureFrame(arguments)
        case "recording_start":
            return try startRecording(arguments)
        case "recording_pause":
            guard let recorder = activeRecorder else { throw MCPError.failed("No active recording") }
            recorder.setPaused(true)
            activeInteractionRecorder.setPaused(true)
            recordingPaused = true
            return textResult("Recording paused")
        case "recording_add_marker":
            guard activeRecorder != nil else { throw MCPError.failed("No active recording") }
            activeInteractionRecorder.recordMarker()
            return textResult("Marker added")
        case "recording_resume":
            guard let recorder = activeRecorder else { throw MCPError.failed("No active recording") }
            recorder.setPaused(false)
            activeInteractionRecorder.setPaused(false)
            recordingPaused = false
            return textResult("Recording resumed")
        case "recording_finish":
            return try finishRecording(arguments)
        case "recording_cancel":
            guard let recorder = activeRecorder else { throw MCPError.failed("No active recording") }
            try runAsync { await recorder.cancel() }
            _ = activeInteractionRecorder.stop()
            activeRecorder = nil
            recordingStartedAt = nil
            recordingPaused = false
            clearRecoveryMetadata()
            return textResult("Recording canceled")
        case "recording_restart":
            guard let recorder = activeRecorder else { throw MCPError.failed("No active recording") }
            try runAsync { await recorder.cancel() }
            _ = activeInteractionRecorder.stop()
            activeRecorder = nil
            recordingStartedAt = nil
            recordingPaused = false
            clearRecoveryMetadata()
            return try startRecording(lastRecordingArguments)
        case "recording_get_state":
            return textResult(jsonString([
                "recording": activeRecorder != nil,
                "paused": recordingPaused,
                "startedAt": recordingStartedAt?.timeIntervalSince1970 ?? 0,
                "outputPath": activeRecorder?.currentOutputURL?.path ?? "",
                "interactionCapture": recordingInteractionCapture
            ]))
        case "recording_open_capture":
            if let path = activeRecorder?.currentOutputURL?.path {
                return textResult(jsonString(["outputPath": path, "active": true, "exists": FileManager.default.fileExists(atPath: path)]))
            }
            let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/OpenStudio Native")
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            let latest = files.filter { ["mov", "mp4"].contains($0.pathExtension.lowercased()) }.max {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast).timeIntervalSince1970 <
                ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast).timeIntervalSince1970
            }
            guard let latest else { throw MCPError.failed("No capture is available") }
            return textResult(jsonString(["outputPath": latest.path, "active": false, "exists": true]))
        case "recording_recover_unfinished":
            guard let payload = interruptedRecordingPayload() else { throw MCPError.failed("No unfinished recording metadata is present") }
            return textResult(jsonString(payload))
        case "recording_set_area_cover_shown":
            recordingPreferences["areaCoverShown"] = boolValue(arguments["shown"]) ?? boolValue(arguments["value"]) ?? true
            return textResult(jsonString(recordingPreferences))
        case "recording_set_controls_shown":
            recordingPreferences["controlsShown"] = boolValue(arguments["shown"]) ?? boolValue(arguments["value"]) ?? true
            return textResult(jsonString(recordingPreferences))
        case "recording_set_framing":
            recordingPreferences["framing"] = arguments["framing"] as? String ?? arguments["value"] as? String ?? "auto"
            return textResult(jsonString(recordingPreferences))
        case "recording_set_speaker_notes":
            recordingPreferences["speakerNotes"] = arguments["notes"] as? String ?? arguments["text"] as? String ?? ""
            return textResult(jsonString(recordingPreferences))
        case "recording_set_speaker_notes_shown":
            recordingPreferences["speakerNotesShown"] = boolValue(arguments["shown"]) ?? boolValue(arguments["value"]) ?? true
            return textResult(jsonString(recordingPreferences))
        case "clip_move":
            return try mutateProject(arguments) { document in
                guard let from = itemIndex(in: document.clips, arguments: arguments) else { throw MCPError.failed("Clip not found") }
                let clip = document.clips.remove(at: from)
                let requested = Int(numberValue(arguments["toIndex"]) ?? numberValue(arguments["index"]) ?? 0)
                let destination = max(0, min(document.clips.count, requested))
                document.clips.insert(clip, at: destination)
                return "Moved clip to index \(destination)"
            }
        case "cursor_add":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                let end = numberValue(arguments["end"]) ?? start + 1
                let style = CursorVisualStyle(rawValue: arguments["style"] as? String ?? "arrow") ?? .arrow
                document.cursorSegments.append(CursorSegment(start: start, end: end, hidden: boolValue(arguments["hidden"]) ?? false, scale: numberValue(arguments["scale"]) ?? 1, rotation: numberValue(arguments["rotation"]) ?? 0, style: style))
                return "Cursor segment added"
            }
        case "cursor_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.cursorSegments, arguments: arguments) else { throw MCPError.failed("Cursor segment not found") }
                if let value = numberValue(arguments["start"]) { document.cursorSegments[index].start = value }
                if let value = numberValue(arguments["end"]) { document.cursorSegments[index].end = value }
                if let value = boolValue(arguments["hidden"]) { document.cursorSegments[index].hidden = value }
                if let value = numberValue(arguments["scale"]) { document.cursorSegments[index].scale = value }
                if let value = numberValue(arguments["rotation"]) { document.cursorSegments[index].rotation = value }
                if let value = arguments["style"] as? String, let style = CursorVisualStyle(rawValue: value) { document.cursorSegments[index].style = style }
                return "Cursor segment updated"
            }
        case "cursor_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.cursorSegments, arguments: arguments) else { throw MCPError.failed("Cursor segment not found") }
                document.cursorSegments.remove(at: index)
                return "Cursor segment removed"
            }
        case "title_card_add":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                var card = TitleCardSegment(
                    start: start,
                    end: numberValue(arguments["end"]) ?? start + 3,
                    title: arguments["title"] as? String ?? "Title",
                    subtitle: arguments["subtitle"] as? String ?? "",
                    template: TitleCardTemplate(rawValue: arguments["template"] as? String ?? "lowerThird") ?? .lowerThird,
                    x: numberValue(arguments["x"]) ?? 0.5,
                    y: numberValue(arguments["y"]) ?? 0.72,
                    size: numberValue(arguments["size"]) ?? 1,
                    accentHex: arguments["accentHex"] as? String ?? "#FFFFFF",
                    dim: numberValue(arguments["dim"]) ?? 0.42
                )
                if card.end <= card.start { card.end = card.start + 0.5 }
                document.titleCards.append(card)
                document.titleCards.sort { $0.start < $1.start }
                return "Title card added"
            }
        case "title_card_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.titleCards, arguments: arguments) else { throw MCPError.failed("Title card not found") }
                if let value = numberValue(arguments["start"]) { document.titleCards[index].start = value }
                if let value = numberValue(arguments["end"]) { document.titleCards[index].end = value }
                if let value = arguments["title"] as? String { document.titleCards[index].title = value }
                if let value = arguments["subtitle"] as? String { document.titleCards[index].subtitle = value }
                if let value = arguments["template"] as? String, let template = TitleCardTemplate(rawValue: value) { document.titleCards[index].template = template }
                if let value = numberValue(arguments["x"]) { document.titleCards[index].x = value }
                if let value = numberValue(arguments["y"]) { document.titleCards[index].y = value }
                if let value = numberValue(arguments["size"]) { document.titleCards[index].size = value }
                if let value = arguments["accentHex"] as? String { document.titleCards[index].accentHex = value }
                if let value = numberValue(arguments["dim"]) { document.titleCards[index].dim = value }
                document.titleCards.sort { $0.start < $1.start }
                return "Title card updated"
            }
        case "title_card_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.titleCards, arguments: arguments) else { throw MCPError.failed("Title card not found") }
                document.titleCards.remove(at: index)
                return "Title card removed"
            }
        case "annotation_add":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                var annotation = AnnotationSegment(
                    start: start,
                    end: numberValue(arguments["end"]) ?? start + 3,
                    kind: AnnotationKind(rawValue: arguments["kind"] as? String ?? "text") ?? .text,
                    x: numberValue(arguments["x"]) ?? 0.5,
                    y: numberValue(arguments["y"]) ?? 0.5,
                    endX: numberValue(arguments["endX"]) ?? 0.62,
                    endY: numberValue(arguments["endY"]) ?? 0.38,
                    width: numberValue(arguments["width"]) ?? 0.28,
                    height: numberValue(arguments["height"]) ?? 0.2,
                    text: arguments["text"] as? String ?? "",
                    style: AnnotationVisualStyle(rawValue: arguments["style"] as? String ?? "accent") ?? .accent,
                    size: numberValue(arguments["size"]) ?? 1,
                    dim: numberValue(arguments["dim"]) ?? 0.65
                )
                if annotation.kind == .text && annotation.text.isEmpty { annotation.text = "Callout" }
                document.annotations.append(annotation)
                document.annotations.sort { $0.start < $1.start }
                return "Annotation added"
            }
        case "annotation_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.annotations, arguments: arguments) else { throw MCPError.failed("Annotation not found") }
                if let value = numberValue(arguments["start"]) { document.annotations[index].start = value }
                if let value = numberValue(arguments["end"]) { document.annotations[index].end = value }
                if let value = arguments["kind"] as? String, let kind = AnnotationKind(rawValue: value) { document.annotations[index].kind = kind }
                if let value = numberValue(arguments["x"]) { document.annotations[index].x = value }
                if let value = numberValue(arguments["y"]) { document.annotations[index].y = value }
                if let value = numberValue(arguments["endX"]) { document.annotations[index].endX = value }
                if let value = numberValue(arguments["endY"]) { document.annotations[index].endY = value }
                if let value = numberValue(arguments["width"]) { document.annotations[index].width = value }
                if let value = numberValue(arguments["height"]) { document.annotations[index].height = value }
                if let value = arguments["text"] as? String { document.annotations[index].text = value }
                if let value = arguments["style"] as? String, let style = AnnotationVisualStyle(rawValue: value) { document.annotations[index].style = style }
                if let value = numberValue(arguments["size"]) { document.annotations[index].size = value }
                if let value = numberValue(arguments["dim"]) { document.annotations[index].dim = value }
                return "Annotation updated"
            }
        case "annotation_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.annotations, arguments: arguments) else { throw MCPError.failed("Annotation not found") }
                document.annotations.remove(at: index)
                return "Annotation removed"
            }
        case "caption_add":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                let end = numberValue(arguments["end"]) ?? start + 2
                let text = arguments["text"] as? String ?? ""
                document.captions.append(CaptionSegment(start: start, end: end, text: text, fontSize: numberValue(arguments["fontSize"]) ?? 44, positionY: numberValue(arguments["positionY"]) ?? 0.86))
                return "Caption added"
            }
        case "caption_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.captions, arguments: arguments) else { throw MCPError.failed("Caption not found") }
                if let value = numberValue(arguments["start"]) { document.captions[index].start = value }
                if let value = numberValue(arguments["end"]) { document.captions[index].end = value }
                if let value = arguments["text"] as? String { document.captions[index].text = value }
                if let value = numberValue(arguments["fontSize"]) { document.captions[index].fontSize = value }
                if let value = numberValue(arguments["positionY"]) { document.captions[index].positionY = value }
                return "Caption updated"
            }
        case "caption_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.captions, arguments: arguments) else { throw MCPError.failed("Caption not found") }
                document.captions.remove(at: index)
                return "Caption removed"
            }
        case "shortcut_add":
            return try mutateProject(arguments) { document in
                let start = numberValue(arguments["start"]) ?? 0
                let end = numberValue(arguments["end"]) ?? start + 1.2
                document.shortcuts.append(ShortcutOverlay(start: start, end: end, keys: arguments["keys"] as? String ?? ""))
                return "Shortcut overlay added"
            }
        case "shortcut_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.shortcuts, arguments: arguments) else { throw MCPError.failed("Shortcut overlay not found") }
                if let value = numberValue(arguments["start"]) { document.shortcuts[index].start = value }
                if let value = numberValue(arguments["end"]) { document.shortcuts[index].end = value }
                if let value = arguments["keys"] as? String { document.shortcuts[index].keys = value }
                return "Shortcut overlay updated"
            }
        case "shortcut_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.shortcuts, arguments: arguments) else { throw MCPError.failed("Shortcut overlay not found") }
                document.shortcuts.remove(at: index)
                return "Shortcut overlay removed"
            }
        case "audio_add":
            return try mutateProject(arguments) { document in
                guard let mediaPath = arguments["mediaPath"] as? String, !mediaPath.isEmpty else { throw MCPError.failed("mediaPath is required") }
                let sourceStart = numberValue(arguments["sourceStart"]) ?? 0
                let sourceEnd = numberValue(arguments["sourceEnd"]) ?? sourceStart + 10
                let kind = AudioSegmentKind(rawValue: arguments["kind"] as? String ?? "music") ?? .music
                document.audioSegments.append(AudioSegment(mediaPath: mediaPath, sourceStart: sourceStart, sourceEnd: sourceEnd, insertAt: numberValue(arguments["insertAt"]) ?? 0, speed: numberValue(arguments["speed"]) ?? 1, volume: numberValue(arguments["volume"]) ?? 1, kind: kind, volumeKeyframes: volumeKeyframesValue(arguments["volumeKeyframes"]) ?? []))
                return "Audio segment added"
            }
        case "audio_update":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.audioSegments, arguments: arguments) else { throw MCPError.failed("Audio segment not found") }
                if let value = arguments["mediaPath"] as? String { document.audioSegments[index].mediaPath = value }
                if let value = numberValue(arguments["sourceStart"]) { document.audioSegments[index].sourceStart = value }
                if let value = numberValue(arguments["sourceEnd"]) { document.audioSegments[index].sourceEnd = value }
                if let value = numberValue(arguments["insertAt"]) { document.audioSegments[index].insertAt = value }
                if let value = numberValue(arguments["speed"]) { document.audioSegments[index].speed = value }
                if let value = numberValue(arguments["volume"]) { document.audioSegments[index].volume = value }
                if let value = arguments["kind"] as? String, let kind = AudioSegmentKind(rawValue: value) { document.audioSegments[index].kind = kind }
                if let value = volumeKeyframesValue(arguments["volumeKeyframes"]) {
                    document.audioSegments[index].volumeKeyframes = value.sorted { $0.time < $1.time }
                }
                return "Audio segment updated"
            }
        case "audio_remove":
            return try mutateProject(arguments) { document in
                guard let index = itemIndex(in: document.audioSegments, arguments: arguments) else { throw MCPError.failed("Audio segment not found") }
                document.audioSegments.remove(at: index)
                return "Audio segment removed"
            }
        case "recording_list_inputs":
            let audioSession = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            let videoSession = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external], mediaType: .video, position: .unspecified)
            let content = try runAsync { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
            return textResult(jsonString([
                "microphones": audioSession.devices.map { ["id": $0.uniqueID, "name": $0.localizedName] },
                "cameras": videoSession.devices.map { ["id": $0.uniqueID, "name": $0.localizedName] },
                "displays": content.displays.map { ["id": Int($0.displayID), "width": $0.width, "height": $0.height] }
            ]))
        case "recording_list_windows", "qa_list_windows":
            let content = try runAsync { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
            return textResult(jsonString(["windows": content.windows.map { window in
                [
                    "id": Int(window.windowID),
                    "title": window.title ?? "",
                    "application": window.owningApplication?.applicationName ?? "",
                    "bundleIdentifier": window.owningApplication?.bundleIdentifier ?? "",
                    "x": Double(window.frame.minX), "y": Double(window.frame.minY),
                    "width": Double(window.frame.width), "height": Double(window.frame.height)
                ] as [String: Any]
            }]))
        case "media_probe":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let asset = AVURLAsset(url: URL(fileURLWithPath: mediaPath))
            let probe = try runAsync {
                let duration = try await asset.load(.duration).seconds
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let video = videoTracks.first
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                var size: CGSize?
                var frameRate: Float?
                if let video {
                    size = try await video.load(.naturalSize)
                    frameRate = try await video.load(.nominalFrameRate)
                }
                return [
                    "duration": duration,
                    "width": Double(size?.width ?? 0),
                    "height": Double(size?.height ?? 0),
                    "framesPerSecond": Double(frameRate ?? 0),
                    "hasAudio": !audioTracks.isEmpty
                ] as [String: Any]
            }
            return textResult(jsonString(probe))
        case "accessibility_probe":
            let trusted = AccessibilityElementInspector.isTrusted(prompt: boolValue(arguments["prompt"]) ?? false)
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let x = max(0, min(1, numberValue(arguments["x"]) ?? 0.5))
            let y = max(0, min(1, numberValue(arguments["y"]) ?? 0.5))
            let point = CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
            var result: [String: Any] = ["trusted": trusted, "x": x, "y": y]
            if let element = AccessibilityElementInspector.element(at: point, displayBounds: bounds) {
                result["element"] = [
                    "role": element.role,
                    "title": element.title,
                    "x": element.x,
                    "y": element.y,
                    "width": element.width,
                    "height": element.height,
                    "interactive": AccessibilityElementInspector.isInteractive(role: element.role),
                ]
            }
            return textResult(jsonString(result))
        case "cursor_detect_hover_changes":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let asset = AVURLAsset(url: URL(fileURLWithPath: mediaPath))
            let duration = numberValue(arguments["duration"]) ?? ((try? runAsync { try await asset.load(.duration).seconds }) ?? 0)
            let changes = try runAsync {
                try await CursorHoverAnalyzer.detectHoverChanges(
                    url: URL(fileURLWithPath: mediaPath),
                    duration: duration,
                    sampleInterval: numberValue(arguments["sampleInterval"])
                )
            }
            return textResult(jsonString(changes))
        case "camera_measure_delay":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let measurement = try runAsync { try await CameraSyncAnalyzer.measureTrackOffset(url: URL(fileURLWithPath: mediaPath)) }
            return textResult(jsonString(measurement))
        case "media_waveform":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let buckets = Int(numberValue(arguments["buckets"]) ?? 320)
            let waveform = try runAsync { try await WaveformAnalyzer.analyze(url: URL(fileURLWithPath: mediaPath), bucketCount: max(16, min(2048, buckets))) }
            return textResult(jsonString(waveform))
        case "audio_enhance":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            try MediaTools.enhanceAudioInPlace(url: URL(fileURLWithPath: mediaPath))
            return textResult("Enhanced \(mediaPath)")
        case "audio_detect_silence":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let ranges = try runAsync { try await AudioAnalysisEngine.detectSilence(url: URL(fileURLWithPath: mediaPath), thresholdDB: numberValue(arguments["thresholdDB"]) ?? -38, minimumDuration: numberValue(arguments["minimumDuration"]) ?? 0.65) }
            return textResult(jsonString(ranges.map { ["start": $0.start, "end": $0.end] }))
        case "qa_get_export_configs":
            let settings = try loadProject(arguments).settings
            return textResult(jsonString([
                "exportWidth": settings.exportWidth,
                "exportHeight": settings.exportHeight,
                "exportFrameRate": settings.exportFrameRate,
                "exportCodec": settings.exportCodec,
                "exportEncoder": settings.exportEncoder,
                "exportQuality": settings.exportQuality,
                "exportAspectRatio": settings.exportAspectRatio,
                "exportResolution": settings.exportResolution,
                "exportBitrateMbps": settings.exportBitrateMbps,
                "exportAudioBitrateKbps": settings.exportAudioBitrateKbps,
                "exportKeyframeSeconds": settings.exportKeyframeSeconds,
                "exportHardwareAcceleration": settings.exportHardwareAcceleration,
                "exportPreset": settings.exportPreset
            ]))
        case "qa_set_export_configs":
            return try mutateProject(arguments) { document in
                updateSettings(&document.settings, arguments: arguments)
                return "Export configs updated"
            }
        case "qa_test_record_and_export":
            guard let outputDirectory = arguments["outputDirectory"] as? String else { throw MCPError.failed("outputDirectory is required") }
            try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
            let duration = max(0.5, min(15, numberValue(arguments["duration"]) ?? 2))
            _ = try startRecording(["microphone": false, "camera": false, "systemAudio": true, "mode": "display"])
            Thread.sleep(forTimeInterval: duration)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let projectPath = (outputDirectory as NSString).appendingPathComponent("qa-\(stamp).openstudio")
            let finish = try finishRecording(["projectPath": projectPath])
            let outputPath = (outputDirectory as NSString).appendingPathComponent("qa-\(stamp).mp4")
            _ = try exportProject(["projectPath": projectPath, "outputPath": outputPath, "format": "mp4"])
            return textResult(jsonString(["projectPath": projectPath, "outputPath": outputPath, "recording": finish]))
        case "qa_console":
            return textResult(jsonString([
                "server": "openstudio-native",
                "recording": activeRecorder != nil,
                "toolCount": toolDefinitions().count,
                "recordingPreferences": recordingPreferences
            ]))
        case "qa_eval_js":
            throw MCPError.failed("JavaScript evaluation is not applicable in the native Swift implementation.")
        case "qa_reload_window", "qa_install_and_restart":
            throw MCPError.failed("Window reload/install workflows are not applicable in the native MCP implementation.")
        case "qa_cancel_export_workflow":
            return textResult("No asynchronous export workflow is active in this server session")
        case "qa_open_test_projects_folder":
            let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/OpenStudio Test Projects").path
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return textResult(jsonString(["path": path]))
        case "qa_sync_test_projects":
            let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/OpenStudio Test Projects").path
            let files = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            return textResult(jsonString(["projects": files.filter { $0.hasSuffix(".openstudio") }.sorted()]))
        case "qa_screenshot_window":
            guard let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("outputPath is required") }
            try captureScreen(outputPath: outputPath)
            return textResult("Screenshot captured to \(outputPath)")
        case "qa_screenshot_element":
            throw MCPError.failed("Element screenshots are not applicable in headless MCP mode.")
        case "qa_screenshot_burst":
            guard let outputDirectory = arguments["outputDirectory"] as? String else { throw MCPError.failed("outputDirectory is required") }
            try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
            let count = max(1, min(20, Int(numberValue(arguments["count"]) ?? 3)))
            let interval = max(0.1, min(2, numberValue(arguments["interval"]) ?? 0.4))
            var paths: [String] = []
            for index in 0..<count {
                let output = (outputDirectory as NSString).appendingPathComponent("burst-\(index).png")
                try captureScreen(outputPath: output)
                paths.append(output)
                if index + 1 < count { Thread.sleep(forTimeInterval: interval) }
            }
            return textResult(jsonString(["paths": paths]))
        case "project_export_link":
            let outputPath = try exportProject(arguments)
            let fileURL = URL(fileURLWithPath: outputPath)
            if let remote = try runAsync({
                try await RemoteShareClient.share(file: fileURL, serverOverride: arguments["serverURL"] as? String, tokenOverride: arguments["token"] as? String)
            }) {
                return textResult(jsonString(["outputPath": outputPath, "url": remote.absoluteString, "backend": "self-hosted"]))
            }
            let url = try LocalShareServer.shared.share(url: fileURL)
            return textResult(jsonString(["outputPath": outputPath, "url": url.absoluteString, "backend": "local-network", "expires": "when the app or MCP server process exits"]))
        case "share_create_link":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let fileURL = URL(fileURLWithPath: mediaPath)
            if let remote = try runAsync({
                try await RemoteShareClient.share(file: fileURL, serverOverride: arguments["serverURL"] as? String, tokenOverride: arguments["token"] as? String)
            }) {
                return textResult(jsonString(["url": remote.absoluteString, "backend": "self-hosted"]))
            }
            let url = try LocalShareServer.shared.share(url: fileURL)
            return textResult(jsonString(["url": url.absoluteString, "backend": "local-network", "expires": "when the app or MCP server process exits"]))
        case "share_destination_list":
            let destinations = ((try? ShareDestinationStore.load()) ?? []).map { destination in
                [
                    "id": destination.id.uuidString,
                    "name": destination.name,
                    "url": destination.url,
                    "fileField": destination.fileField,
                    "responseURLPath": destination.responseURLPath,
                    "enabled": destination.enabled,
                    "tokenConfigured": KeychainStore.secret(account: destination.keychainAccount)?.isEmpty == false,
                    "backend": "webhook",
                ] as [String: Any]
            }
            let plugins = ShareDestinationStore.executablePlugins().map { plugin in
                [
                    "id": plugin.lastPathComponent,
                    "name": plugin.deletingPathExtension().lastPathComponent,
                    "path": plugin.path,
                    "backend": "executable-plugin",
                ] as [String: Any]
            }
            return textResult(jsonString(["destinations": destinations, "plugins": plugins]))
        case "share_destination_configure":
            guard let name = arguments["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MCPError.failed("name is required") }
            guard let url = arguments["url"] as? String, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MCPError.failed("url is required") }
            let destinations = (try? ShareDestinationStore.load()) ?? []
            var destination: ShareDestination
            if let idString = arguments["id"] as? String, let id = UUID(uuidString: idString), let existing = destinations.first(where: { $0.id == id }) {
                destination = existing
            } else if let existing = destinations.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                destination = existing
            } else {
                destination = ShareDestination(name: name, url: url)
            }
            destination.name = name
            destination.url = url
            if let value = arguments["fileField"] as? String, !value.isEmpty { destination.fileField = value }
            if let value = arguments["responseURLPath"] as? String { destination.responseURLPath = value }
            if let headers = arguments["headers"] as? [String: String] { destination.headers = headers }
            if let value = boolValue(arguments["enabled"]) { destination.enabled = value }
            if let token = arguments["token"] as? String, !token.isEmpty {
                KeychainStore.setSecret(token, account: destination.keychainAccount)
            }
            if boolValue(arguments["clearToken"]) == true {
                KeychainStore.deleteSecret(account: destination.keychainAccount)
            }
            _ = try ShareDestinationStore.upsert(destination)
            return textResult(jsonString([
                "id": destination.id.uuidString,
                "name": destination.name,
                "url": destination.url,
                "enabled": destination.enabled,
                "tokenConfigured": KeychainStore.secret(account: destination.keychainAccount)?.isEmpty == false,
            ]))
        case "share_destination_remove":
            guard let destination = try resolveShareDestination(arguments["destination"] as? String) else { throw MCPError.failed("Share destination not found") }
            try ShareDestinationStore.remove(id: destination.id)
            return textResult(jsonString(["removed": destination.name]))
        case "share_upload_destination":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            guard let requested = arguments["destination"] as? String else { throw MCPError.failed("destination is required") }
            let fileURL = URL(fileURLWithPath: mediaPath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { throw MCPError.failed("media file does not exist") }
            if let destination = try resolveShareDestination(requested) {
                let result = try runAsync { try await DirectShareClient.upload(file: fileURL, destination: destination) }
                return textResult(jsonString(result))
            }
            guard let plugin = ShareDestinationStore.executablePlugins().first(where: { $0.lastPathComponent == requested || $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(requested) == .orderedSame }) else {
                throw MCPError.failed("Share destination or executable plugin not found")
            }
            return textResult(jsonString(try DirectShareClient.runPlugin(plugin, file: fileURL)))
        case "preset_sync":
            let direction = arguments["direction"] as? String ?? "pull"
            if direction == "push" {
                guard let count = try runAsync({
                    try await RemoteShareClient.uploadPresets(serverOverride: arguments["serverURL"] as? String, tokenOverride: arguments["token"] as? String)
                }) else { throw MCPError.failed("Set OPENSTUDIO_SHARE_SERVER or pass serverURL") }
                return textResult(jsonString(["direction": "push", "presets": count]))
            }
            guard let count = try runAsync({
                try await RemoteShareClient.downloadPresets(serverOverride: arguments["serverURL"] as? String, tokenOverride: arguments["token"] as? String)
            }) else { throw MCPError.failed("Set OPENSTUDIO_SHARE_SERVER or pass serverURL") }
            return textResult(jsonString(["direction": "pull", "presets": count]))
        case "export_estimate":
            let document = try loadProject(arguments)
            let composition = try runAsync { try await CompositionEngine.compose(document: document) }
            let rates = ExportEngine.estimatedBitrates(settings: document.settings, outputSize: composition.outputSize)
            let bytes = ExportEngine.estimatedFileSizeBytes(settings: document.settings, outputSize: composition.outputSize, duration: composition.duration)
            return textResult(jsonString([
                "width": Int(composition.outputSize.width),
                "height": Int(composition.outputSize.height),
                "duration": composition.duration,
                "videoBitrate": rates.video,
                "audioBitrate": rates.audio,
                "estimatedBytes": bytes
            ]))
        case "export_batch", "project_export_batch":
            return try exportBatchProject(arguments)
        case "export", "project_export", "qa_run_export_workflow":
            let outputPath = try exportProject(arguments)
            return textResult("Exported \(outputPath)")
        case "transcribe":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let words = try runAsync {
                try await TranscriptionEngine.transcribe(url: URL(fileURLWithPath: mediaPath))
            }
            return textResult(jsonString(words))
        case "scan_sensitive":
            guard let mediaPath = arguments["mediaPath"] as? String else { throw MCPError.failed("mediaPath is required") }
            let url = URL(fileURLWithPath: mediaPath)
            let duration = numberValue(arguments["duration"]) ?? 10
            let phrases = (arguments["customPhrases"] as? String ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let detections = try runAsync {
                try await IntelligenceEngine.scanSensitiveData(url: url, duration: duration, customPhrases: phrases, includeFaces: boolValue(arguments["includeFaces"]) ?? true)
            }
            return textResult(jsonString(detections))
        default:
            throw MCPError.methodNotFound(name)
        }
    }

    private static func parseExportFormat(_ value: String?) -> StudioExportFormat? {
        let normalized = (value ?? "mp4").lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        return StudioExportFormat(rawValue: normalized == "prores" ? "proRes" : normalized)
    }

    private static func exportBatchProject(_ arguments: [String: Any]) throws -> [String: Any] {
        let document = try loadProject(arguments)
        guard let outputDirectory = arguments["outputDirectory"] as? String else { throw MCPError.failed("outputDirectory is required") }
        var formatStrings: [String] = []
        if let array = arguments["formats"] as? [Any] {
            formatStrings = array.compactMap { $0 as? String }
        } else if let text = arguments["formats"] as? String {
            formatStrings = text.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        let formats = (formatStrings.isEmpty ? ["mp4", "hevc"] : formatStrings).compactMap(parseExportFormat)
        guard !formats.isEmpty else { throw MCPError.failed("No valid export formats requested") }
        let projectPath = arguments["projectPath"] as? String ?? "openstudio"
        let defaultBase = URL(fileURLWithPath: projectPath).deletingPathExtension().lastPathComponent
        let baseName = arguments["baseName"] as? String ?? defaultBase
        let outputs = try runAsync {
            try await ExportEngine.exportBatch(
                document: document,
                outputDirectory: URL(fileURLWithPath: outputDirectory),
                baseName: baseName,
                formats: formats
            )
        }
        return textResult(jsonString(["outputs": outputs.map(\.path), "count": outputs.count]))
    }

    private static func exportProject(_ arguments: [String: Any]) throws -> String {
        let document = try loadProject(arguments)
        guard let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("outputPath is required") }
        let format = parseExportFormat(arguments["format"] as? String) ?? .mp4
        try runAsync {
            try await ExportEngine.export(document: document, output: URL(fileURLWithPath: outputPath), format: format) { _ in }
        }
        return outputPath
    }

    private static func captureScreen(outputPath: String) throws {
        try FileManager.default.createDirectory(atPath: (outputPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", outputPath]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: outputPath) else {
            throw MCPError.failed("Screen capture failed")
        }
    }

    private static var recoveryMetadataURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("interrupted-recording.json")
    }

    private static func writeRecoveryMetadata(for recordingURL: URL) {
        guard let recoveryMetadataURL else { return }
        try? FileManager.default.createDirectory(at: recoveryMetadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = ["path": recordingURL.path, "date": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: recoveryMetadataURL)
        }
    }

    private static func clearRecoveryMetadata() {
        guard let recoveryMetadataURL else { return }
        try? FileManager.default.removeItem(at: recoveryMetadataURL)
    }

    private static func interruptedRecordingPayload() -> [String: Any]? {
        guard let recoveryMetadataURL,
              let data = try? Data(contentsOf: recoveryMetadataURL),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = payload["path"] as? String,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return payload
    }

    private static func captureFrame(_ arguments: [String: Any]) throws -> [String: Any] {
        guard let outputPath = arguments["outputPath"] as? String else { throw MCPError.failed("outputPath is required") }
        var mediaPath = arguments["mediaPath"] as? String
        var composition: StudioComposition?
        if mediaPath == nil, arguments["projectPath"] != nil {
            let document = try loadProject(arguments)
            composition = try runAsync { try await CompositionEngine.compose(document: document) }
            mediaPath = document.clips.first?.mediaPath ?? document.mediaPath
        }
        guard let path = mediaPath else { throw MCPError.failed("mediaPath or projectPath is required") }
        let time = numberValue(arguments["time"]) ?? 0
        let asset: AVAsset
        if let composition {
            asset = composition.asset
        } else {
            asset = AVURLAsset(url: URL(fileURLWithPath: path))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if let composition {
            generator.videoComposition = composition.videoComposition
        }
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        let image = try runAsync { try await generator.cgImage(at: CMTime(seconds: time, preferredTimescale: 600)) }
        let ciImage = CIImage(cgImage: image)
        let output = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CIContext()
        try context.writePNGRepresentation(of: ciImage, to: output, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return textResult("Frame captured to \(outputPath)")
    }

    private static func startRecording(_ arguments: [String: Any]) throws -> [String: Any] {
        guard activeRecorder == nil else { throw MCPError.failed("Recording is already active") }
        lastRecordingArguments = arguments
        let recorder = ScreenRecorder()
        let interaction = InteractionRecorder()
        recordingInteractionCapture = interaction.start()
        activeInteractionRecorder = interaction
        let mode = RecordingCaptureMode(rawValue: arguments["mode"] as? String ?? "display") ?? .display
        do {
            try runAsync {
                try await recorder.start(
                    recordMicrophone: boolValue(arguments["microphone"]) ?? true,
                    recordCamera: boolValue(arguments["camera"]) ?? false,
                    recordSystemAudio: boolValue(arguments["systemAudio"]) ?? true,
                    mode: mode,
                    displayID: UInt32(numberValue(arguments["displayID"]) ?? 0),
                    windowID: UInt32(numberValue(arguments["windowID"]) ?? 0),
                    area: CGRect(
                        x: numberValue(arguments["areaX"]) ?? 0,
                        y: numberValue(arguments["areaY"]) ?? 0,
                        width: numberValue(arguments["areaWidth"]) ?? 1,
                        height: numberValue(arguments["areaHeight"]) ?? 1
                    ),
                    showSystemCursor: !recordingInteractionCapture,
                    hideDesktopContent: boolValue(arguments["hideDesktopContent"]) ?? false,
                    includeOwnEditorWindow: !(boolValue(arguments["hideAppWhileRecording"]) ?? true),
                    microphoneDeviceID: arguments["microphoneDeviceID"] as? String,
                    cameraDeviceID: arguments["cameraDeviceID"] as? String,
                    frameRate: numberValue(arguments["frameRate"]) ?? 60,
                    resolutionScale: numberValue(arguments["resolutionScale"]) ?? 1,
                    codec: arguments["codec"] as? String ?? "h264",
                    quality: numberValue(arguments["quality"]) ?? 0.85,
                    pushToTalkEnabled: boolValue(arguments["pushToTalkEnabled"]) ?? false,
                    pushToTalkKeyCode: numberValue(arguments["pushToTalkKeyCode"]) ?? 61
                )
            }
        } catch {
            _ = interaction.stop()
            throw error
        }
        activeRecorder = recorder
        recordingStartedAt = Date()
        recordingPaused = false
        if let output = recorder.currentOutputURL {
            writeRecoveryMetadata(for: output)
        }
        return textResult(jsonString([
            "recording": true,
            "outputPath": recorder.currentOutputURL?.path ?? "",
            "interactionCapture": recordingInteractionCapture
        ]))
    }

    private static func finishRecording(_ arguments: [String: Any]) throws -> [String: Any] {
        guard let recorder = activeRecorder else { throw MCPError.failed("No active recording") }
        let start = recordingStartedAt
        let interactionStart = activeInteractionRecorder.startTimestamp
        let url = try runAsync { try await recorder.stop() }
        var events = activeInteractionRecorder.stop()
        if let captureStart = recorder.captureStartUptime, captureStart > interactionStart {
            let offset = captureStart - interactionStart
            events = events.map { event in
                var copy = event
                copy.time = max(0, event.time - offset)
                return copy
            }
        }
        activeRecorder = nil
        recordingStartedAt = nil
        recordingPaused = false
        clearRecoveryMetadata()
        let eventsURL = url.deletingPathExtension().appendingPathExtension("interactions.json")
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: eventsURL)
        }
        var result: [String: Any] = [
            "outputPath": url.path,
            "eventsPath": eventsURL.path,
            "eventCount": events.count,
            "duration": start.map { Date().timeIntervalSince($0) } ?? 0
        ]
        if let projectPath = arguments["projectPath"] as? String, !projectPath.isEmpty {
            let asset = AVURLAsset(url: url)
            let seconds = (try? runAsync { try await asset.load(.duration).seconds }) ?? 0
            let shortcuts = events.compactMap { event -> ShortcutOverlay? in
                guard event.type == .keyDown, let keys = event.keys, !keys.isEmpty else { return nil }
                return ShortcutOverlay(start: max(0, event.time - 0.08), end: min(seconds, event.time + 1.15), keys: keys)
            }
            let document = ProjectDocument(
                mediaPath: url.path,
                trimStart: 0,
                trimEnd: seconds,
                clips: [TimelineClip(mediaPath: url.path, sourceStart: 0, sourceEnd: max(0.05, seconds))],
                shortcuts: shortcuts,
                cursorSegments: [CursorSegment(start: 0, end: max(0.05, seconds))],
                interactionEvents: events
            )
            try ProjectStore.save(document: document, to: URL(fileURLWithPath: projectPath))
            result["projectPath"] = projectPath
        }
        return textResult(jsonString(result))
    }


    private static func synchronizeCrossfadeOverlaps(_ document: inout ProjectDocument) {
        let duration = max(0.12, min(1.5, document.settings.clipTransitionDuration))
        for index in document.clips.indices {
            document.clips[index].overlapAfter = index + 1 < document.clips.count ? duration : 0
            // Project-level transition operations intentionally normalize every
            // edge; unrelated clip/settings edits never touch these overrides.
            document.clips[index].transitionAfter = nil
            document.clips[index].transitionDurationAfter = nil
        }
    }

    private static func clearClipOverlaps(_ document: inout ProjectDocument) {
        for index in document.clips.indices {
            document.clips[index].overlapAfter = 0
            document.clips[index].transitionAfter = nil
            document.clips[index].transitionDurationAfter = nil
        }
    }

    private static func nameContainsTransitionStyleReset(_ arguments: [String: Any]) -> Bool {
        if arguments["visualPreset"] is String { return true }
        guard let style = arguments["clipTransitionStyle"] as? String else { return false }
        return style.lowercased() != "crossfade" && style.lowercased() != "overlap"
    }

    private static func mutateProject(_ arguments: [String: Any], _ mutation: (inout ProjectDocument) throws -> String) throws -> [String: Any] {
        guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
        var document = try loadProject(arguments)
        var undo = undoStacks[path] ?? []
        undo.append(document)
        if undo.count > 80 { undo.removeFirst() }
        undoStacks[path] = undo
        redoStacks[path] = []
        let oldClips = document.clips
        let message = try mutation(&document)
        let managesTransitionBatch = arguments["clipTransitionStyle"] != nil || arguments["clipTransitionDuration"] != nil || arguments["visualPreset"] != nil
        if managesTransitionBatch, document.settings.clipTransitionStyle.lowercased() == "crossfade" || document.settings.clipTransitionStyle.lowercased() == "overlap" {
            synchronizeCrossfadeOverlaps(&document)
        } else if managesTransitionBatch, nameContainsTransitionStyleReset(arguments) {
            clearClipOverlaps(&document)
        }
        if oldClips != document.clips {
            document.remapPlaybackTimedElements(from: oldClips)
        }
        try saveProject(document, arguments)
        return textResult(message)
    }

    private static var presetsStoreURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("mcp-presets.json")
    }

    private static func loadPresets() throws -> [String: [String: Any]] {
        guard let url = presetsStoreURL,
              let data = try? Data(contentsOf: url),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return object
    }

    private static func savePresets(_ presets: [String: [String: Any]]) throws {
        guard let url = presetsStoreURL else { throw MCPError.failed("Preset storage is unavailable") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: presets, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }

    private static func updateSettings(_ settings: inout ProjectSettings, arguments: [String: Any]) {
        if let value = numberValue(arguments["padding"]) { settings.padding = value }
        if let value = numberValue(arguments["cornerRadius"]) { settings.cornerRadius = value }
        if let value = numberValue(arguments["shadow"]) { settings.shadow = value }
        if let value = arguments["backgroundHex"] as? String { settings.backgroundHex = value }
        if let value = arguments["backgroundGradientHex"] as? String { settings.backgroundGradientHex = value }
        if let value = arguments["backgroundStyle"] as? String, let style = BackgroundRenderStyle(rawValue: value) { settings.backgroundStyle = style }
        if let value = arguments["deviceFrame"] as? String, let frame = DeviceFrameStyle(rawValue: value) { settings.deviceFrame = frame }
        if let value = numberValue(arguments["deviceFrameRotation"]) { settings.deviceFrameRotation = value }
        if let value = numberValue(arguments["deviceFrameYaw"]) { settings.deviceFrameYaw = value }
        if let value = numberValue(arguments["deviceFramePitch"]) { settings.deviceFramePitch = value }
        if let value = arguments["deviceFrameMotion"] as? String { settings.deviceFrameMotion = value }
        if let value = numberValue(arguments["deviceFrameMotionAmount"]) { settings.deviceFrameMotionAmount = value }
        if let value = numberValue(arguments["deviceFrameMotionSpeed"]) { settings.deviceFrameMotionSpeed = value }
        if let value = boolValue(arguments["cursorEnabled"]) { settings.cursorEnabled = value }
        if let value = boolValue(arguments["cursorSmoothing"]) { settings.cursorSmoothing = value }
        if let value = numberValue(arguments["cursorScale"]) { settings.cursorScale = value }
        if let value = numberValue(arguments["cursorSmoothingAmount"]) { settings.cursorSmoothingAmount = value }
        if let value = boolValue(arguments["cursorHideWhenIdle"]) { settings.cursorHideWhenIdle = value }
        if let value = numberValue(arguments["cursorIdleDelay"]) { settings.cursorIdleDelay = value }
        if let value = boolValue(arguments["cursorTiltWithMotion"]) { settings.cursorTiltWithMotion = value }
        if let value = arguments["cursorCustomImagePath"] as? String { settings.cursorCustomImagePath = value }
        if let value = numberValue(arguments["cursorHotspotX"]) { settings.cursorHotspotX = value }
        if let value = numberValue(arguments["cursorHotspotY"]) { settings.cursorHotspotY = value }
        if let value = arguments["cursorEmphasis"] as? String { settings.cursorEmphasis = value }
        if let value = numberValue(arguments["cursorEmphasisRadius"]) { settings.cursorEmphasisRadius = value }
        if let value = numberValue(arguments["cursorEmphasisDim"]) { settings.cursorEmphasisDim = value }
        if let value = arguments["cursorEmphasisColorHex"] as? String { settings.cursorEmphasisColorHex = value }
        if let value = boolValue(arguments["clickEffects"]) { settings.clickEffects = value }
        if let value = arguments["clickEffectStyle"] as? String { settings.clickEffectStyle = value }
        if let value = arguments["clickEffectColorHex"] as? String { settings.clickEffectColorHex = value }
        if let value = boolValue(arguments["clickSoundsEnabled"]) { settings.clickSoundsEnabled = value }
        if let value = arguments["clickSoundStyle"] as? String { settings.clickSoundStyle = value }
        if let value = arguments["clickSoundCustomPath"] as? String { settings.clickSoundCustomPath = value }
        if let value = numberValue(arguments["clickSoundVolume"]) { settings.clickSoundVolume = value }
        if let value = boolValue(arguments["keyboardOverlayEnabled"]) { settings.keyboardOverlayEnabled = value }
        if let value = boolValue(arguments["captionsEnabled"]) { settings.captionsEnabled = value }
        if let value = boolValue(arguments["enhanceAudio"]) { settings.enhanceAudio = value }
        if let value = boolValue(arguments["audioLoudnessNormalizationEnabled"]) { settings.audioLoudnessNormalizationEnabled = value }
        if let value = numberValue(arguments["audioLoudnessTargetLUFS"]) { settings.audioLoudnessTargetLUFS = value }
        if let value = numberValue(arguments["audioNoiseReductionStrength"]) { settings.audioNoiseReductionStrength = value }
        if let value = boolValue(arguments["audioDuckingEnabled"]) { settings.audioDuckingEnabled = value }
        if let value = numberValue(arguments["audioDuckingLevel"]) { settings.audioDuckingLevel = max(0, min(1, value)) }
        if let value = numberValue(arguments["audioDuckingAttack"]) { settings.audioDuckingAttack = max(0, min(1.5, value)) }
        if let value = numberValue(arguments["audioDuckingRelease"]) { settings.audioDuckingRelease = max(0, min(2.5, value)) }
        if let value = numberValue(arguments["audioDuckingHold"]) { settings.audioDuckingHold = max(0, min(1.5, value)) }
        if let value = numberValue(arguments["pauseTighteningThresholdDB"]) { settings.pauseTighteningThresholdDB = max(-80, min(-10, value)) }
        if let value = numberValue(arguments["pauseTighteningMinimumDuration"]) { settings.pauseTighteningMinimumDuration = max(0.1, min(5, value)) }
        if let value = numberValue(arguments["pauseTighteningPadding"]) { settings.pauseTighteningPadding = max(0, min(1, value)) }
        if let value = boolValue(arguments["motionBlur"]) { settings.motionBlur = value }
        if let value = arguments["clipTransitionStyle"] as? String { settings.clipTransitionStyle = value }
        if let value = numberValue(arguments["clipTransitionDuration"]) { settings.clipTransitionDuration = value }
        if let value = numberValue(arguments["exportWidth"]) { settings.exportWidth = value }
        if let value = numberValue(arguments["exportHeight"]) { settings.exportHeight = value }
        if let value = numberValue(arguments["exportFrameRate"]) { settings.exportFrameRate = value }
        if let value = arguments["exportQuality"] as? String { settings.exportQuality = value }
        if let value = arguments["exportCodec"] as? String { settings.exportCodec = value }
        if let value = arguments["exportEncoder"] as? String { settings.exportEncoder = value }
        if let value = arguments["exportAspectRatio"] as? String { settings.exportAspectRatio = value }
        if let value = boolValue(arguments["exportSmartVerticalReframe"]) { settings.exportSmartVerticalReframe = value }
        if let value = arguments["exportResolution"] as? String { settings.exportResolution = value }
        if let value = numberValue(arguments["exportBitrateMbps"]) { settings.exportBitrateMbps = value }
        if let value = numberValue(arguments["exportAudioBitrateKbps"]) { settings.exportAudioBitrateKbps = value }
        if let value = numberValue(arguments["exportKeyframeSeconds"]) { settings.exportKeyframeSeconds = value }
        if let value = boolValue(arguments["exportHardwareAcceleration"]) { settings.exportHardwareAcceleration = value }
        if let value = boolValue(arguments["exportGIFLoop"]) { settings.exportGIFLoop = value }
        if let value = boolValue(arguments["exportChaptersEnabled"]) { settings.exportChaptersEnabled = value }
        if let value = arguments["exportPreset"] as? String { settings.exportPreset = value }
        if let value = arguments["visualPreset"] as? String {
            // Apply coordinated looks, not only the preset identifier. Keeping this
            // logic in ProjectSettings makes automation and the SwiftUI canvas picker
            // produce identical one-click results.
            settings.applyVisualPresetLook(value)
        }
        if let value = numberValue(arguments["cameraDelay"]) { settings.cameraDelay = max(-0.75, min(0.75, value)) }
        if let value = arguments["colorLUTPath"] as? String { settings.colorLUTPath = value.isEmpty ? nil : value }
        if let value = boolValue(arguments["microphoneEnabled"]) { settings.microphoneEnabled = value }
        if let value = boolValue(arguments["cameraEnabled"]) { settings.cameraEnabled = value }
        if let value = boolValue(arguments["systemAudioEnabled"]) { settings.systemAudioEnabled = value }
        if let value = arguments["microphoneDeviceID"] as? String { settings.microphoneDeviceID = value }
        if let value = arguments["cameraDeviceID"] as? String { settings.cameraDeviceID = value }
        if let value = arguments["recordingMode"] as? String, let mode = RecordingCaptureMode(rawValue: value) { settings.recordingMode = mode }
        if let value = numberValue(arguments["recordingDisplayID"]) { settings.recordingDisplayID = UInt32(max(0, value)) }
        if let value = numberValue(arguments["recordingWindowID"]) { settings.recordingWindowID = UInt32(max(0, value)) }
        if let value = numberValue(arguments["recordingAreaX"]) { settings.recordingAreaX = value }
        if let value = numberValue(arguments["recordingAreaY"]) { settings.recordingAreaY = value }
        if let value = numberValue(arguments["recordingAreaWidth"]) { settings.recordingAreaWidth = value }
        if let value = numberValue(arguments["recordingAreaHeight"]) { settings.recordingAreaHeight = value }
        if let value = arguments["speakerNotes"] as? String { settings.speakerNotes = value }
        if let value = boolValue(arguments["speakerNotesShown"]) { settings.speakerNotesShown = value }
        if let value = boolValue(arguments["recordingControlsShown"]) { settings.recordingControlsShown = value }
        if let value = boolValue(arguments["recordingAreaCoverShown"]) { settings.recordingAreaCoverShown = value }
        if let value = numberValue(arguments["recordingCountdownSeconds"]) { settings.recordingCountdownSeconds = max(0, min(20, Int(value))) }
        if let value = numberValue(arguments["recordingFrameRate"]) { settings.recordingFrameRate = value }
        if let value = numberValue(arguments["recordingResolutionScale"]) { settings.recordingResolutionScale = value }
        if let value = arguments["recordingCodec"] as? String { settings.recordingCodec = value }
        if let value = numberValue(arguments["recordingQuality"]) { settings.recordingQuality = value }
        if let value = numberValue(arguments["recordingDurationLimit"]) { settings.recordingDurationLimit = value }
        if let value = boolValue(arguments["pushToTalkEnabled"]) { settings.pushToTalkEnabled = value }
        if let value = numberValue(arguments["pushToTalkKeyCode"]) { settings.pushToTalkKeyCode = value }
        if let value = boolValue(arguments["semanticUIElementCaptureEnabled"]) { settings.semanticUIElementCaptureEnabled = value }
        if let value = numberValue(arguments["autoZoomSensitivity"]) { settings.autoZoomSensitivity = value }
        if let value = numberValue(arguments["autoZoomPreferredScale"]) { settings.autoZoomPreferredScale = value }
        if let value = boolValue(arguments["hideDesktopContent"]) { settings.hideDesktopContent = value }
        if let value = boolValue(arguments["hideAppWhileRecording"]) { settings.hideAppWhileRecording = value }
    }

    private static func resolveShareDestination(_ requested: String?) throws -> ShareDestination? {
        guard let requested, !requested.isEmpty else { return nil }
        let destinations = try ShareDestinationStore.load()
        if let id = UUID(uuidString: requested) {
            return destinations.first(where: { $0.id == id })
        }
        return destinations.first(where: { $0.name.caseInsensitiveCompare(requested) == .orderedSame })
    }

    private static func itemIndex<T: Identifiable>(in items: [T], arguments: [String: Any]) -> Int? where T.ID == UUID {
        if let indexNumber = numberValue(arguments["index"]) {
            let index = Int(indexNumber)
            return items.indices.contains(index) ? index : nil
        }
        if let idString = arguments["id"] as? String, let id = UUID(uuidString: idString) {
            return items.firstIndex(where: { $0.id == id })
        }
        return items.indices.contains(0) ? 0 : nil
    }

    private static func loadProject(_ arguments: [String: Any]) throws -> ProjectDocument {
        guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
        return try ProjectStore.load(from: URL(fileURLWithPath: path))
    }

    private static func saveProject(_ document: ProjectDocument, _ arguments: [String: Any]) throws {
        guard let path = arguments["projectPath"] as? String else { throw MCPError.failed("projectPath is required") }
        try ProjectStore.save(document: document, to: URL(fileURLWithPath: path))
    }

    private static func textResult(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": false]
    }

    private static func volumeKeyframesValue(_ value: Any?) -> [VolumeKeyframe]? {
        guard let rows = value as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let time = numberValue(row["time"]) else { return nil }
            return VolumeKeyframe(
                time: max(0, time),
                volume: max(0, min(2, numberValue(row["volume"]) ?? 1))
            )
        }
    }

    private static func numberValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String { return ["true", "1", "yes"].contains(string.lowercased()) }
        return nil
    }

    private static func jsonString<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private static func jsonString(_ value: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private static func runAsync<T>(_ operation: @escaping () async throws -> T) throws -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<T, Error>!
        Task {
            do {
                outcome = .success(try await operation())
            } catch {
                outcome = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return try outcome.get()
    }
}

private enum MCPError: LocalizedError {
    case methodNotFound(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .methodNotFound(let method): return "Unknown MCP method or tool: \(method)"
        case .failed(let message): return message
        }
    }
}
