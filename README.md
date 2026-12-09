# Katha Camera

<img src="KathaCamera/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Katha Camera icon" width="92">

| Camera | Settings | Browser remote |
|---|---|---|
| [![Camera UI preview](docs/screenshots/camera.png)](docs/screenshots/camera.png) | [![Settings UI preview](docs/screenshots/settings.png)](docs/screenshots/settings.png) | [![Browser remote screenshot](docs/screenshots/remote-control.png)](docs/screenshots/remote-control.png) |

The iPhone images are UI renders on Windows. The remote screenshot shows the bundled HTML running in Chromium with simulated camera data. Commit the icon and all screenshot PNGs to GitHub as binary files.

Use an iPhone as a second camera for OBS Studio on Windows. iOS 17 or later. The phone encodes H.264 and optionally AAC, and the OBS Media Source decodes MPEG-TS. 1080p60, 25 Mbps, 200 ms, port 9000, the main lens, stabilization Off, and microphone Off are the starting settings.

## Build and install

1. Clone or pull [Deep86909211/KathaCam](https://github.com/Deep86909211/KathaCam). Copy the source ZIP contents into the repository root. Keep `.github`, `KathaCamera`, `companion`, `docs`, and `project.yml` at their original paths. Run `git status` and confirm the PNG assets are included.
2. Push to `main`, or start **Actions → Build KathaCam IPA → Run workflow**. The existing workflow uses the `KathaCam` project, target and scheme. It builds with Swift 5 and minimal strict concurrency. HaishinKit and SRTHaishinKit resolve to 2.3.3. The direct USB loopback receiver shares the package’s libsrt 1.5.7.
3. Download **KathaCam-unsigned-ipa** from the successful run. Unzip the artifact to get `KathaCam.ipa`. The display name is **Katha Camera** and the bundle ID is `in.kathacamera.obs`.
4. On iPhone, open FlareStore and import `KathaCam.ipa`. Sign with your valid certificate and matching provisioning profile, then tap **Install**. Reuse the same signing bundle ID when updating so your saved settings carry over. Allow Camera and Local Network access when asked. Mic permission is only requested when the mic is enabled.

[FlareStore iOS guide](https://flarestore.app/guide/ios/) · [GitHub artifact downloads](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)

## Pick a connection

| In the app | Phone → Windows | In OBS |
|---|---|---|
| **Wi-Fi** | SRT to the laptop LAN IPv4 | SRT listener |
| **USB cable** | TCP over Apple’s usbmuxd cable tunnel | Localhost UDP with the Windows companion |
| **USB tethering** | SRT to the laptop’s Apple Mobile Device Ethernet IPv4 | SRT listener |

Wi-Fi and tethering each remember their own laptop address, recent addresses, port, and latency. Direct USB remembers the OBS UDP port. **Test connection** tries the SRT handshake or checks whether the USB companion reached the phone. It sends no video. If the SRT test consumes the waiting OBS connection, reopen the Media Source before tapping Start. The app reports the phone’s IPv4 addresses, active subnets, and the most specific matching subnet for the chosen laptop IP. Use Windows ipconfig to identify the laptop itself.

### Wi-Fi or USB tethering with SRT

1. **Wi-Fi:** Join a trusted router from both devices. A laptop connected to the router with Ethernet also works. In Windows PowerShell, run `ipconfig` and copy the laptop’s IPv4 address for that adapter.
2. **USB tethering:** Install Apple Devices or iTunes. Plug in a USB data cable, unlock the iPhone, and tap **Trust**. In iPhone Settings, turn on **Personal Hotspot → Allow Others to Join**. Run `ipconfig` on Windows and use the **IPv4 Address** from the Apple Mobile Device Ethernet adapter. `Get-NetAdapter` can help identify its name. Use the laptop IPv4 rather than the gateway. A mobile plan that supports Personal Hotspot is required.
3. In Katha Camera, select the corresponding profile, paste the laptop IP, and tap **Copy OBS URL**. In OBS, add one **Media Source**, uncheck **Local File**, paste the URL into **Input**, and set **Input Format** to `mpegts`. Keep **Close file when inactive** off to reuse the same source between scenes. Use **Add Existing** in a second scene.
4. Start the OBS source before starting the phone. Permit inbound UDP for the configured OBS port on the matching Windows firewall profile. Check the picture before switching the scene on air.

The Balanced URL at port 9000 is:

```text
srt://0.0.0.0:9000?mode=listener&latency=200000&timeout=5000000
```

### USB cable with the Windows companion

1. Install **Apple Devices** or **iTunes** and make sure Windows recognizes the unlocked iPhone. Use a USB data cable and tap **Trust This Computer**. You can leave Personal Hotspot off.
2. In the app, select **USB cable**. This opens a loopback-only TCP listener on iPhone port **8766** while the app is in the foreground.
3. Run `KathaCamUSB.exe` on the same Windows laptop as OBS. The executable is built by running `powershell -ExecutionPolicy Bypass -File .\companion\build.ps1` from the repo root. This uses the .NET Framework compiler built into typical Windows 10/11 installations. Leave the companion window open. Use `--list` and `--device USB-serial` if multiple USB Apple devices are attached.
4. In OBS add a **Media Source** with **Local File** off and **Input Format** set to `mpegts`. Paste this exact default URL. If you choose a different relay port in the app, pass the same port when starting the companion, for example `KathaCamUSB.exe --port 9010`, then copy the updated OBS URL.

   ```text
   udp://127.0.0.1:9000?fifo_size=2048&overrun_nonfatal=1
   ```

5. Tap **Test connection** to confirm the cable tunnel, then **Start** and check OBS. The companion prints when MPEG-TS starts arriving. Disconnecting or quitting the companion interrupts the picture. Reconnect the cable or reopen the companion, and the app will wait for it and resume.

A normal iOS app can serve TCP on its loopback address. Apple’s Windows Mobile Device Service on `127.0.0.1:27015` tunnels the companion’s connection to that phone port over USB. The app uses the same HaishinKit encoder and muxer through a short, iPhone-only SRT loopback hop with a 20 ms target. The companion copies complete MPEG-TS packets to localhost UDP. It runs as a separate process, loads no OBS plugin, and performs no encoding or decoding. UDP delivery provides no OBS acknowledgement. A successful USB connection only confirms the tunnel, so check the OBS preview. USB tethering remains the companion-free alternative.

[usbmuxd client and Apple Windows support](https://github.com/libimobiledevice/libusbmuxd) · [Apple Personal Hotspot instructions](https://support.apple.com/guide/iphone/share-your-internet-connection-iph45447ca6/27/ios/27)

## Lower latency and measure it

| Preset | App ms | OBS µs (`latency=`) | Initial OBS Network Buffering | Use when |
|---|---:|---:|---:|---|
| Ultra-low | 80 | 80000 | 0 MB | Clean cable or quiet LAN and a verified test recording |
| Low | 120 | 120000 | 0 MB | Strong Wi-Fi or tethering with room for brief jitter |
| Balanced | 200 | 200000 | 2 MB | Start here for a 4-hour Katha |
| Stable | 350 | 350000 | 2 MB | Busy network with intermittent packet loss |

For SRT, match both ends. A larger SRT window gives retransmissions more time and increases delay. If a low preset stutters, return to Balanced before changing other options. Direct USB does not use these SRT presets between the phone and OBS. Use the UDP URL above and start with 0 MB OBS Network Buffering if available. Try **Use hardware decoding when available**, and compare OBS statistics and the preview. At 4K, decoding and scaling may be the largest cost on an older laptop.

Video capture discards late frames. The app’s handoff and HaishinKit’s video input queue are each bounded to one frame for Ultra-low/Low and direct USB, and two for Balanced/Stable. VideoToolbox requests H.264 low-latency rate control, no frame reordering and one-second keyframes. Actual frame timing and codec support depend on the camera, encoder and OBS. The status bar shows transport send rate and target bitrate. RTT is the SRT round trip, separate from measured picture delay.

**Clap test:** Point Katha Camera at someone clapping. Frame the clapper and the OBS laptop preview together using a second phone at 120 fps or higher. Count frames from the real hand contact to the hand contact on the OBS monitor. Divide by the recording frame rate and multiply by 1,000 for milliseconds. Repeat five times and compare the middle and worst result. Record locally in OBS with the mixer as well. If the clap audio arrives ahead of the picture, delay the earlier source in OBS by the measured difference.

[OBS SRT guide](https://obsproject.com/kb/srt-protocol-streaming-guide) · [FFmpeg protocol options](https://ffmpeg.org/ffmpeg-protocols.html#srt)

## Camera controls

- Switch the physical lens while the stream is live. Unsupported lens/mode combinations leave the previous lens active. A supported switch can pause the picture briefly without closing SRT.
- Pinch or use the log-scale slider to ramp zoom. Hold +/− for continuous adjustment and tap the zoom readout to reset to 1×. Slow, Normal and Fast change the ramp. The mm equivalent is a field-of-view estimate for the active format and zoom. Digital crop and stabilization affect framing.
- Tap to refocus or hold to lock focus and exposure where the lens supports it. Off requests no connection-level video stabilization. Low requests Apple’s low-latency mode on iOS 26+ when the active format supports it. Standard and Cinematic use their named modes when available. Unsupported modes fall back to Off. The app reads the stream and preview connection’s active mode separately because those connections can differ. Cinematic adds crop and latency. The phone’s physical sensor-shift behavior and apparent framing also depend on the lens and capture format. AVFoundation does not expose an independent optical-stabilizer switch here.
- Rule-of-thirds, centre cross, safe margins and the CoreMotion level are preview-only and independently saved. The level turns green within ±1°. All guides and the preview are disabled during blackout.
- Landscape Left/Right locks the window and capture to the system-confirmed landscape side. **Flip 180°** swaps sides. The outgoing frame remains landscape. iOS may deny a geometry change while presenting certain system interfaces. The app shows the actual side in settings.
- Choose 5/10/15/20/25/35/50 Mbps or use the slider. Video mode, target bitrate and microphone apply on the next **Start**. For a weak laptop, test 1080p30 at 10–15 Mbps first. Prefer 4K only when you need the crop and both ends stay cool and stable.
- Tap the moon to dim the display and detach the preview while capture continues. Tap anywhere to wake it. The screen stays awake while streaming. Keep the app in front. Locking the phone or putting the app in the background stops capture, closes the remote, and restores display brightness.

## Browser remote

1. Open **Settings → Remote**, enable **Local remote** and pick the phone’s URL on the network your browser is using. Scan the QR code or copy the URL. For direct USB video, use Wi-Fi separately for the remote. USB tethering can carry the remote if the phone and browser can reach each other on that subnet.
2. Open the URL in a browser and enter the eight-digit PIN displayed on the phone. Remote uses local HTTP on a trusted private IPv4 subnet, with no account or cloud service. It keeps the PIN in browser memory for the session, rejects other origins and nonlocal peers, and rate-limits wrong PIN attempts. Turn it off on a shared or guest network.
3. The page can start/stop, change lens, ramp zoom, set a normalized focus point, lock focus/exposure, change the next stream’s mode and bitrate, set stabilization and landscape side, flip, toggle guides and dim/wake the screen. The focus pad shows normalized frame coordinates. Use OBS to see the picture. The browser fetches state while visible and automatically retries after a brief link drop. Re-enable Remote to get a fresh PIN after the phone backgrounds.

## Troubleshooting

| Symptom | Check |
|---|---|
| Waiting for OBS | Confirm the laptop adapter IPv4 and UDP port, open the listener in OBS, allow the app’s Local Network permission, and check inbound Windows Firewall. Guest Wi-Fi may isolate the devices. |
| Waiting for USB | Unlock and trust the laptop, verify the USB data cable and Apple Mobile Device Service, and leave the companion window open. Choose the attached device explicitly if more than one is listed. |
| USB has bytes but OBS shows black | Check the localhost UDP URL and the companion’s `--port`. Close any competing source on the same port and reopen the Media Source. Check the Input Format and try disabling hardware decode if the driver rejects it. |
| SRT black screen | Verify `mpegts`, one listener on the port and an active OBS source. A Test connection can leave OBS waiting on the old socket. Reopen that source and Start again. |
| Too much delay | Match SRT latency, try the lower profile and 0 MB on a clean link, and verify with the clap test. Use Off stabilization, hardware decoding, and 1080p if the laptop struggles. |
| Phone runs hot | Lower to 1080p30, dim the preview, keep the phone ventilated, and take a break if the warning becomes critical. Rehearse with the actual power and mount setup. |
| Browser won’t connect | Keep the app foregrounded. Check the current URL and PIN, enable Local Network access, and use the same LAN rather than an isolated guest network. |

See [changes and verification](docs/changes.md) for the checked components and device test checklist.
