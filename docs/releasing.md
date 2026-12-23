# Release process

Open Studio Native uses automated tag releases. The release workflow rebuilds the application from the tagged commit instead of trusting a local artifact.

## Prepare a release

1. Update `Resources/Info.plist`:
   - `CFBundleShortVersionString` = semantic version, for example `0.7.0`
   - `CFBundleVersion` = the next integer build number
2. Move the completed entries in `CHANGELOG.md` under a matching `## X.Y.Z — title` section.
3. Confirm the required verification is green on the exact commit:
   - `build` workflow, including `Scripts/smoke_test.py`
   - `native-ui-probe` workflow for physical clicking/dragging/menu/hotkey coverage
4. Commit the metadata/changelog update to `main`.

## Publish

```bash
git tag -a vX.Y.Z -m "OpenStudio Native X.Y.Z"
git push origin vX.Y.Z
```

The `release` workflow then:

1. validates that the tag, `Info.plist` version and changelog section agree
2. validates SF Symbols on the macOS runtime
3. builds a universal Apple Silicon + Intel `OpenStudioNative.app` targeting macOS 14.0
4. validates the executable architectures and deployment target inside the Mach-O metadata
5. runs the full reproducible smoke test
6. runs the physical-input native UI probe against the exact release candidate
7. packages the app with `ditto` so macOS metadata and the code signature are preserved
8. verifies that the archive contains the executable, `AppIcon.icns` and `_CodeSignature/CodeResources`
9. publishes `OpenStudioNative-X.Y.Z-macos.zip` plus a `.sha256` checksum file to the GitHub release
10. uses the matching changelog section as the release notes

The workflow is idempotent for a tag: rerunning it edits the existing release and replaces uploaded assets instead of creating duplicates.

Before tagging, the same workflow can be dry-run manually from the Actions tab with the version number. A dry-run performs every build/test/package validation and uploads the package as a workflow artifact, but never publishes or edits a GitHub release.

## User-side verification

After downloading, users can verify the archive beside its checksum file:

```bash
shasum -a 256 -c OpenStudioNative-X.Y.Z-macos.zip.sha256
unzip OpenStudioNative-X.Y.Z-macos.zip
```

Builds are locally/ad-hoc signed rather than notarized. Users may need right-click → Open on first launch. Building from source remains the recommended path for users who do not want to run an unsigned downloaded binary.
