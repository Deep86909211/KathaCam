# Katha Camera 1.1 changes and verification

The update started from the attached source archive. The AVFoundation capture session, HaishinKit video/audio encode and SRT publishing path, retry loop, foreground lifecycle, and SwiftUI entry point remain the foundation. The USB relay is separate because USB tunnel clients need a phone TCP listener. It reuses the existing encoder and TS muxer.

| File | Change |
|---|---|
| `.github/workflows/build-ipa.yml` | Restored the active GitHub workflow from KathaCam in place of the older copy in the ZIP. Project and scheme are both KathaCam. Artifact is KathaCam-unsigned-ipa containing KathaCam.ipa. |
| `.gitignore` | Updated generated project, packaging and relay executable paths. |
| `project.yml` | Matched the repo’s project identity, increased the build version, set Swift 5/minimal concurrency, and linked the same libsrt 1.5.7 package HaishinKit uses. |
| `KathaCamera/Info.plist` | Enabled both landscape sides and updated the Local Network permission description. |
| `KathaCamera/KathaCameraApp.swift` | Added the app-level landscape lock and UIKit geometry request. |
| `KathaCamera/CameraCapture.swift` | Retained camera selection and microphone behavior. Added guarded format-aware stabilization, device zoom limits, field of view, and rate-limited zoom ramps. |
| `KathaCamera/CameraModel.swift` | Added shared settings, diagnostics, status, staged changes, smaller queues, RTT, zoom/focus coordination, orientation sync and USB transport selection. |
| `KathaCamera/CameraPreview.swift` | Added pinch, 16:9 framing, preview stabilization readout, orientation, and remote focus geometry using the AVFoundation conversion API. |
| `KathaCamera/CameraScreen.swift` | Reworked the rails, telemetrics, lens controls, logarithmic zoom slider, and hold buttons, while retaining blackout behavior. |
| `KathaCamera/CameraSettings.swift` | Added preferences and migration from existing AppStorage keys, transport profiles, OBS URLs, and presets. |
| `KathaCamera/CameraSettingsScreen.swift` | Added grouped settings, USB instructions, test results, OBS URL copy, network diagnostics, and remote PIN/QR. |
| `KathaCamera/PreviewGuides.swift` | Added preview canvas and low-rate CoreMotion level, paused during blackout/background. |
| `KathaCamera/LocalNetwork.swift` | Enumerates IPv4 addresses and subnet masks and bounds remote connections to the LAN. |
| `KathaCamera/RemoteHTTP.swift` | Bounded local HTTP listener, PIN checks and rate limiting, and queue-isolated request handling. |
| `KathaCamera/RemoteControl.swift` | Manages remote lifetime and translates browser commands into shared camera operations. |
| `KathaCamera/Remote.html` | Bundled responsive remote with state polling, reconnect, and camera controls. |
| `KathaCamera/USBVideoRelay.swift` | Added the iPhone loopback TCP server and bounded TS forwarding through the existing SRT publisher. |
| `KathaCamera/Assets.xcassets/AppIcon.appiconset/AppIcon.png` | Replaced the icon with a full-bleed opaque 1024×1024 camera lens design. The existing valid asset manifests still point to it. |
| `companion/KathaCamUSB.cs` | Added the Windows Apple Mobile Device Service client and byte-only UDP relay. |
| `companion/build.ps1` | Builds the single companion executable with the Windows .NET Framework compiler. |
| `docs/screenshots/camera.png` | Render of the native camera view with illustrative framing. |
| `docs/screenshots/settings.png` | Render of the native connection settings. |
| `docs/screenshots/remote-control.png` | Real browser capture of the bundled remote using a local test fixture. |
| `README.md` | Updated setup, protocol details, latency table, remote use, USB alternatives, and troubleshooting. |
| `docs/changes.md` | This file list, verification record and physical-device checklist. |

## Checked on Windows

- Compiled `KathaCamUSB.exe` using the .NET Framework compiler. Tested `ListDevices`, filtering out Wi-Fi devices, and the `Connect` request and byte-swapped port against a local usbmux protocol fixture. Forwarded 101,520 bytes of H.264 MPEG-TS over UDP and verified that the received payload matched byte-for-byte and decoded in FFmpeg.
- Exercised the bundled browser remote against a local simulated endpoint in Chromium. Checked incorrect and correct PIN entry, command requests, reconnection, and layouts at 320, 768, 1024 and 1440 px.
- Checked the iOS deployment target, bundle ID, permissions, asset manifests and icon dimensions, source layout, and preserved GitHub Actions artifact names. Reviewed HaishinKit’s 2.3.3 VideoCodecSettings, stream and connection implementations, SRT statistics source, and tagged example for the buffer API. Checked Apple’s documentation for the new AVFoundation, UIKit, CoreMotion, and Network APIs. Xcode and an iOS SDK were unavailable on this host.

The updated iOS code needs its first GitHub Actions compile. Camera capture, control requests to the actual iPhone server, physical USB tunneling, and performance in OBS still require device testing. The prior successful IPA on GitHub predates these changes.

## Test on your iPhone and in OBS

- [ ] Build the update in GitHub Actions. Download the unsigned IPA, sign in FlareStore, and verify the phone keeps its previous saved address and stream settings.
- [ ] Record a clap test on Balanced and Low. If stable, repeat on Ultra-low. Compare measured picture delay and sync with the mixer.
- [ ] On the same lens and mode, compare Off and Cinematic on the tripod. Verify the reported active mode, framing crop, latency, and any difference between preview and OBS. Check Low or unsupported format fallback too.
- [ ] Start USB cable mode with Personal Hotspot off, verify Windows companion status and the UDP OBS picture, then unplug and reconnect during a rehearsal. Separately test USB tethering with the SRT OBS source.
- [ ] From the laptop browser, pair with the PIN and control lens, zoom, focus, stabilization, rotation, guides and dim. Check that both the phone and the browser reflect changes. Disable Remote and confirm it stops responding.
- [ ] Verify landscape flip, microphone off/on at next Start, and guides absent from OBS. Run a 30-minute recording with the mixer and intended lens/mode. Track thermal warning, OBS dropped frames, disconnects, and audio sync. Rehearse for the full event length before using it on a four-hour broadcast.

[HaishinKit 2.3.3 source](https://github.com/HaishinKit/HaishinKit.swift/tree/2.3.3) · [libsrt 1.5.7 API header](https://github.com/Haivision/srt/blob/v1.5.7/srtcore/srt.h) · [Apple stabilization property](https://developer.apple.com/documentation/avfoundation/avcaptureconnection/preferredvideostabilizationmode) · [Apple preview focus conversion](https://developer.apple.com/documentation/avfoundation/avcapturevideopreviewlayer/capturedevicepointconverted%28fromlayerpoint%3A%29)
