# Katha Camera

Use an iPhone as a second camera in OBS Studio on Windows. The phone captures and encodes the feed locally, then sends H.264 in MPEG-TS over SRT to OBS. Audio is optional AAC. The app runs in the foreground on iOS 17 or later and uses the rear lenses in landscape.

Defaults are **1080p60**, **25 Mbps** target video bitrate, **200 ms** SRT latency, **UDP 9000**, main lens, and microphone off. The other capture modes are 1080p30, 4K30, and 4K60. The phone negotiates the selected format with the physical lens. If a lens cannot run that mode, the app shows an error and keeps the previous lens active. A successful switch keeps the same SRT session. Expect a brief pause as the new camera starts.

## Build the unsigned IPA

This code lives in the existing `Deep86909211/KathaCam` repository so its
already-working GitHub Actions workflow builds it — no new repository or
workflow file is needed. The XcodeGen target is named `KathaCam` to match
that workflow; the app itself is **Katha Camera**
(bundle ID `in.kathacamera.obs`, HaishinKit 2.3.3).

Every push to `main` starts the **Build KathaCam IPA** workflow. Open the
successful run in the **Actions** tab, download the
**KathaCam-unsigned-ipa** artifact, and extract it to get `KathaCam.ipa`.
Keep the IPA itself intact and move it to the iPhone's Files app.

No signing credentials are needed in GitHub. The workflow builds a Release
arm64 app for iPhone without signing and places it under
`Payload/KathaCam.app` in the IPA.

## Sign and install with FlareStore

1. Open FlareStore on the iPhone. If your certificate is already imported, skip to step 2. Otherwise open **Settings → Certificates → Add Certificate**. Import your matching `.p12` and `.mobileprovision` and enter the P12 password if required. Your iPhone must be covered by that profile.
2. From FlareStore Home, tap **+ Import** and select **KathaCam.ipa** from Files.
3. In **Library**, open the IPA and tap **Sign** with your certificate. The source bundle ID is `in.kathacamera.obs`. If your profile requires a different ID, use **Edit** before signing and enter the ID authorized by your profile. Reuse the same ID for updates.
4. Tap **Install** and confirm the iOS prompt. Launch **Katha Camera** and allow Camera access. On the first connection attempt, allow Local Network access. Microphone permission is requested only if you turn it on.

[FlareStore's iOS installation guide](https://flarestore.app/guide/ios/) · [Apple's profile requirements](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile/)

## Set up the OBS camera source

1. On a trusted local network, connect the iPhone and laptop to the same router, or use USB tethering below. On Windows, run `ipconfig` and find the laptop's **IPv4 Address** on the connected adapter. Enter that address in the app's gear menu. Keep port **9000** and latency **200 ms** for the first test.
2. In the intended OBS scene, select **Sources → + → Media Source** and name it **iPhone Katha Camera**. Disable **Local File**.
3. Paste this exact URL into **Input** for the default app settings.

   ```text
   srt://0.0.0.0:9000?mode=listener&latency=200000&timeout=5000000
   ```

4. Set **Input Format** to `mpegts`. Enable **Use hardware decoding when available** to try offloading the decode on the laptop. Leave **Close file when inactive** off so scene switches can reuse the connection. Reuse the same OBS source in other scenes with **Add Existing**. Create one listener per port.
5. Start with **Network Buffering** at **2 MB**. For lower delay on a clean cable or LAN, try **0 MB** and put it back if playback stutters. If you tune SRT latency, match the values across both ends. The app uses milliseconds and OBS uses microseconds, so **120 ms** corresponds to `latency=120000`. Leave other FFmpeg options empty for the first test.
6. Click **OK**, then tap **Start** on the phone. The app shows **Live** after SRT reports outgoing media. Check the picture in OBS before putting the scene on air. The rate shown is the observed SRT send rate. Your selected H.264 bitrate is a target, so the figures can differ.

Use the lens menu to change angle and the slider to zoom on that lens. Tap the preview to focus again. Hold a point briefly to lock focus and exposure where the lens supports it. Tap the moon to turn the display black and lower brightness while the camera keeps sending. Tap anywhere to restore the controls. Leave the app open for the duration of the Katha. Switching apps or locking the phone ends the stream.

[OBS SRT guide](https://obsproject.com/kb/srt-protocol-streaming-guide) · [OBS Media Source controls](https://obsproject.com/kb/media-sources)

## Use the USB cable instead of Wi-Fi

1. Install **Apple Devices** or **iTunes** on Windows so it has Apple's USB network driver.
2. Connect the unlocked iPhone with a USB-C **data** cable. If asked, tap **Trust** on the iPhone and enter its passcode. In iPhone **Settings → Personal Hotspot**, turn on **Allow Others to Join**. This feature must be available on your mobile plan.
3. On Windows, run `ipconfig` again. Identify the **Ethernet** adapter added by the phone. Run `Get-NetAdapter` in PowerShell to match its name to a description such as **Apple Mobile Device Ethernet**. Unplug and reconnect briefly if you need to identify which adapter appears.
4. Copy that adapter's **IPv4 Address** into Katha Camera. For example, if it shows `172.20.10.2`, enter `172.20.10.2`. The adapter's **Default Gateway** is normally the phone's address. Use the laptop's address from the **IPv4 Address** line.
5. Leave the OBS listener URL on `0.0.0.0`. It listens across the laptop's interfaces. Start the app using the USB adapter IP. In a test recording, unplug the cable briefly and confirm the feed stops, then reconnect and watch it recover. Skip this test during a live broadcast.

USB Personal Hotspot creates a network link over the cable. Windows may also choose it for internet traffic, including OBS's YouTube or Facebook upload. Check the laptop's uplink before going live. If the phone and laptop cannot reach each other through the USB adapter on your setup, use their shared router and its Windows adapter IP.

[Apple's USB Personal Hotspot instructions](https://support.apple.com/guide/iphone/share-your-internet-connection-iph45447ca6/ios)

## Troubleshooting

| Symptom | Check |
|---|---|
| Black screen in OBS | Confirm the phone has a preview and shows **Live**. Check `mpegts`, show the source in the scene, and try toggling hardware decoding. Close and reopen the OBS source if it did not reopen its listener. |
| High latency | Try the cable or a strong LAN, then reduce Network Buffering and test. Match SRT latency on both ends. If the laptop is decoding other video at the same time, test 1080p30 and check **View → Stats** while recording. For a mixer mic or another camera, measure the delay with a clap test and apply a sync offset to the earlier source. |
| Connection refused or repeated reconnects | Make sure OBS is listening on the same port the app uses. Check the laptop adapter IP, iPhone Local Network permission, and Windows Firewall. Run `Get-NetUDPEndpoint -LocalPort 9000` when the OBS source is active. Check that UDP 9000 is allowed on that adapter's Windows network profile. Switch away from a guest Wi-Fi network if it isolates devices. |
| Overheating | Move out of direct sun, remove a thick case, dim the display, and use 1080p30. If transport is struggling, try 10–15 Mbps instead of 25 Mbps. Stop and cool the phone if it shows a critical thermal warning. |

For a four-hour event, do a full-length OBS local recording with the actual lens, network, power setup, and mixer. Test all intended scene changes and one reconnect before relying on the setup live. Use 4K only when the extra cropping room makes a visible difference and the phone and laptop sustain it.

## Verification status

This project was authored on Windows. The first GitHub Actions run is the Xcode build check. A physical iPhone and Windows OBS session are required to verify lens combinations, FlareStore signing, USB routing, image quality, and four-hour stability.
