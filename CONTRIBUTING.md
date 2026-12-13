# Contributing

Contributions are welcome. Please keep the project independent and open-source.

## Ground rules

- Do not submit proprietary Screen Studio code, extracted assets, binaries or project files.
- Prefer native Apple frameworks and open-source dependencies.
- Keep implementation code original and MIT-compatible.
- Do not commit secrets, signing keys, generated captures or large media files.
- Keep changes focused and document remaining limitations honestly.

## Development setup

```bash
git clone https://github.com/yakushevhk/Screen.git
cd Screen
./build.sh
python3 Scripts/smoke_test.py
```

Optional dependencies for full verification:

```bash
brew install ffmpeg whisper-cpp
```

## Before submitting

1. Run `./build.sh`.
2. Run `python3 Scripts/smoke_test.py` when FFmpeg is available.
3. Add/update documentation for user-facing behavior.
4. Add screenshots only when they contain no private/sensitive information.
5. Explain anything not runtime-tested, especially camera/microphone hardware paths.

## Style

- SwiftUI/AppKit/AVFoundation idioms, minimal focused edits
- no unnecessary comments; use clear names
- preserve backward-compatible project decoding when adding model fields
- deterministic rendering/export behavior is preferred over UI-only approximations
