<p align="center"><img src="docs/app-icon.png" width="88" alt="MComTool icon"></p>
<h1 align="center">MComTool</h1>
<p align="center">Debug device connections and inspect the data they send, in one native macOS workspace.</p>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>
<p align="center">
  <img alt="macOS 13 or later" src="https://img.shields.io/badge/macOS-13%2B-334155">
  <img alt="SwiftUI and AppKit" src="https://img.shields.io/badge/SwiftUI-AppKit-167589">
  <a href="LICENSE"><img alt="GPLv3 license" src="https://img.shields.io/badge/license-GPLv3-3465a4"></a>
</p>
<p align="center"><a href="https://github.com/justin-wg/MComTool/releases/latest">Download</a> · <a href="#features">Features</a> · <a href="#video-and-audio">Video and Audio</a> · <a href="#text-diff">Text Diff</a> · <a href="#build-and-run">Build and run</a></p>

![Workspace with five protocol launchers, favorite tools and the categorized tool catalog](docs/screenshots/en/workspace.png)

## Install and update

Download `MComTool-macOS-arm64.dmg` from [GitHub Releases](https://github.com/justin-wg/MComTool/releases/latest), open the disk image, and drag MComTool into Applications. The build runs on Apple Silicon with macOS 13 or later. It is signed locally and has not been notarized by Apple.

If you are running 1.4.0 or earlier, download the DMG manually once. Older versions only recognize ZIP packages.

Starting with 1.4.1, MComTool checks for a new stable release at launch, at most once a day. To check manually, choose **MComTool → Check for Updates…**. When a newer version is available, choose **Download Update**, quit the app, open the DMG and drag MComTool into Applications. Choose **Replace** and eject the disk image. You can turn off automatic checks in Settings.

## Features

- **Five protocols in one workspace.** Run a TCP client or multi-client server, send UDP datagrams, exchange serial bytes, poll Modbus RTU registers or publish and subscribe over MQTT 3.1.1. Open another tool while your sessions stay connected.
- **Inspect traffic as it arrives.** Read incoming and outgoing bytes in hex or text, save frequently used commands and export a session log.
- **38 developer tools.** Format JSON, XML and TOML, inspect HTTP responses, compare files by checksum, decode QR codes, calculate subnets and generate typed models. Search by name or pin a tool with the star in its header.
- **A catalog organized by task.** Use the category menu to narrow the workspace to networking, text processing, files or another tool family. The sidebar keeps your sessions within reach.

## Video and Audio

Drag a local file into **Video Tools**. Mark the start and end during playback or type precise times. Add a transparent logo, save a frame as PNG, or export MP4 or MOV with H.264 or HEVC. To shrink a recording, try **50%** of the source bitrate and check the estimated size. You can also limit resolution and frame rate.

![Video Tools with a logo preview, a 2.5-second selection and video compression settings](docs/screenshots/en/video.png)

Choose **Extract Audio** to save a single track. In **Video → Audio**, you can select a track to keep, remove audio or replace it. **Audio Tools** shows file details and a clickable waveform. Trim the selection and adjust volume, sample rate and channels before exporting.

![Audio Tools showing a WAV waveform and AAC export settings](docs/screenshots/en/audio.png)

MComTool reads formats supported by macOS. M4A (AAC or ALAC), WAV and AIFF use native encoders. MP3, FLAC and Opus export require a local FFmpeg installation. Files stay on your Mac.

## Text Diff

Open **Text Diff** and choose **Compare** to try the bundled example. The two panes align the old and new lines. Red marks removals, green marks additions, and the arrows jump between changes.

![Text Diff comparing two device configurations with aligned lines and inline changes](docs/screenshots/en/text-diff.png)

## Build and run

On a Mac with macOS 13 or later and an Xcode toolchain with Swift 5.9 or newer, run:

```sh
git clone https://github.com/justin-wg/MComTool.git
cd MComTool
./scripts/build-app.sh
open dist/MComTool.app
```

The script builds for the current Mac and signs the app locally. Run `./scripts/test.sh` for the core and local communication tests.

| Shortcut | Action |
| --- | --- |
| ⌘F | Search tools and sessions |
| ⌘0 | Return to the workspace |
| ⌘K | Connect or disconnect the selected session |
| ⌘Return | Run the current tool or send data |

The workspace, tool catalog and Text Diff support English and Simplified Chinese. Some specialized tool controls and diagnostics use Chinese. macOS uses your preferred app language when the packaged app launches.

### Publish a new version

Update the version and build number in `Resources/Info.plist` and push the source commit. Push a matching `vMAJOR.MINOR.PATCH` tag or a `release/vMAJOR.MINOR.PATCH` branch. GitHub Actions runs the tests on an Apple Silicon Mac, packages and verifies the app, and publishes the DMG to GitHub Releases. The in-app checker and download link follow the latest stable release. To build the same disk image locally, run `./scripts/package-release.sh`.

## License

MComTool is distributed under the GNU General Public License, version 3. [Read the license](LICENSE).
