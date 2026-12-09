# KathaCam — iPhone Camera for OBS

KathaCam turns your iPhone 17 Pro into a high-quality secondary camera for OBS Studio on your Windows laptop. It sends the camera feed over **SRT** (a low-latency streaming protocol). OBS receives it with its built-in **Media Source** — no OBS plugin needed, so the old crashing iOS-camera plugin is gone.

- Default quality: **1080p60 at 25 Mbps** (H.264 hardware encoding)
- Lenses: Ultra Wide / Wide / Telephoto, zoom slider, tap-to-focus, long-press to lock focus
- Audio is **OFF by default** (your stream audio comes from the mixer). You can turn the iPhone mic on in Settings if ever needed.
- Dim-screen mode for long Katha streams (saves battery and heat)

You do not need a Mac. GitHub builds the app file (IPA) for free, and you sign/install it with FlareStore, same as your other sideloaded apps.

---

## Step 1 — Put this project on GitHub and build the IPA

1. On your Windows PC/laptop, open [github.com](https://github.com) and sign in (make a free account if you don't have one).
2. Click **New repository**. Name it `KathaCam`. Keep it **Private** if you like. Click **Create repository**.
3. Unzip `KathaCam-iPhone-OBS-Camera.zip` on your PC. You will see files like `project.yml`, `README.md`, a `KathaCam` folder, and a `.github` folder.
4. In the new GitHub repo, click **uploading an existing file** (or **Add file → Upload files**).
5. Drag **all** the unzipped files and folders into the upload box — including the `.github` folder. Wait for the upload to finish, then click **Commit changes**.
   - Important: `project.yml` and the `.github` folder must be at the **top level** of the repo, not inside another folder.
6. Click the **Actions** tab at the top of the repo.
7. Click **Build KathaCam IPA** on the left, then **Run workflow → Run workflow** (green button). If it already started automatically after upload, just wait for that run.
8. Wait a few minutes. When the run shows a green tick, click the run, scroll down to **Artifacts**, and download **KathaCam-unsigned-ipa**.
9. Unzip the downloaded artifact — inside is **KathaCam.ipa**. This IPA is *unsigned*; FlareStore will sign it in the next step.

> If the build fails with a red cross, open the failed run, copy the error text from the failed step, and send it to Tobito — it will be fixed and you just upload the changed file and run again.

## Step 2 — Install on iPhone with FlareStore

1. Send `KathaCam.ipa` to your iPhone (AirDrop is not available on Windows — use your usual method: cable file transfer, cloud drive, or send it to yourself and download on the phone).
2. Open **FlareStore**, import/sign the IPA the same way you did for your other apps, and install it.
3. Open **KathaCam** once and allow **Camera** permission. Also allow **Local Network** permission when asked — without it, the phone cannot reach OBS.
   - If you tapped "Don't Allow" by mistake: iPhone **Settings → KathaCam** → turn on Camera and Local Network.

## Step 3 — Connect iPhone to laptop by USB (recommended)

Wi-Fi works, but a cable is more stable and lower delay. Use USB tethering:

1. Connect the iPhone to the laptop with a good USB cable.
2. On iPhone: **Settings → Personal Hotspot → Allow Others to Join = ON**. (This also makes the USB network connection appear on Windows. Keep the cable connected the whole stream; the phone charges at the same time.)
3. On the laptop, press **Windows key + R**, type `cmd`, press Enter. In the black window type `ipconfig` and press Enter.
4. Look for the adapter named **Apple Mobile Device Ethernet**. Note its **IPv4 Address** — it usually looks like `172.20.10.2` or similar. This is the **laptop IP** for KathaCam.
   - Do not use the Wi-Fi adapter's IP if you are streaming over the cable.
5. In KathaCam, tap the gear icon and type this laptop IP into **Laptop IP address**. Keep Port **9000** and Latency **200 ms**. Tap **Done**.

> No cable? Same Wi-Fi also works: use the laptop's Wi-Fi IPv4 address from `ipconfig` instead. Keep the phone close to the router and lower the bitrate in KathaCam Settings (try 12–15 Mbps) if the picture breaks.

## Step 4 — Set up OBS (do this before pressing START in the app)

1. In OBS, in your scene, click **+** under Sources → **Media Source**. Name it `iPhone Cam`.
2. **Uncheck "Local File"**.
3. In **Input**, paste exactly this:

   ```
   srt://0.0.0.0:9000?mode=listener&latency=200000
   ```

   (Latency here is in **microseconds**: 200000 = 200 ms. If you change latency in KathaCam, change this number to match: ms × 1000.)
4. In **Input Format**, type: `mpegts`
5. Set **Network Buffering** to the lowest value available.
6. Tick **Restart playback when source becomes active** and **Use hardware decoding when available** if shown.
7. Click **OK**. The source will look empty/black — that is normal. OBS is now *listening* and waiting for the phone.
8. The first time, Windows Firewall may pop up asking about OBS — click **Allow access** (both Private and Public if asked). If you clicked Block earlier, see Troubleshooting.

## Step 5 — Start streaming

1. Make sure OBS is open with the `iPhone Cam` source active (listening first — this order matters).
2. In KathaCam, choose your lens (Wide is the main camera), frame the shot, tap the screen to focus. Long-press to lock focus/exposure so it doesn't hunt during the Katha.
3. Press the big green **START STREAM** button. Status should turn **LIVE** and the picture appears in OBS within a second or two.
4. Tap **Dim Screen** to black out the phone screen during the Katha — streaming continues, battery and heat are saved. Tap anywhere to wake.
5. Press **STOP** when done.

Tips for a 4-hour Katha:
- Keep the phone on cable power the whole time.
- Keep it out of direct sun; if KathaCam shows "Phone hot!", lower quality to 1080p30 in Settings.
- 1080p60 at 25 Mbps is already very high quality for a secondary view. 4K uses much more battery/heat and your OBS canvas is 1080p anyway.

---

## Troubleshooting

**Black screen in OBS / nothing appears**
- Start order: OBS Media Source active (listening) **first**, then START in KathaCam.
- Check the Input URL is exactly `srt://0.0.0.0:9000?mode=listener&latency=200000` and Input Format is `mpegts`.
- Hide and re-show the Media Source in OBS (eye icon), or right-click it → **Restart** if available. "Restart playback when source becomes active" helps here.
- Confirm the IP in KathaCam Settings is the laptop's current IP — it can change when you reconnect the cable or change networks. Re-check with `ipconfig`.

**App keeps saying "Connection failed / Retrying"**
- Windows Firewall is blocking OBS: Windows **Settings → Privacy & security → Windows Security → Firewall & network protection → Allow an app through firewall** → make sure **OBS Studio** is allowed on Private (and Public) networks.
- Phone and laptop must be on the same connection: USB tethering ON with cable connected, or same Wi-Fi network. Mobile data alone will not reach the laptop.
- iPhone **Settings → KathaCam → Local Network** must be ON.
- Port must match: 9000 in both KathaCam and the OBS URL. No other app should be using port 9000.

**Picture is delayed / lip-sync feels off**
- 200 ms SRT latency plus OBS buffering is normal for a secondary camera. Lower KathaCam latency to 100–150 ms and set OBS latency to match (100000 / 150000) if your cable connection is stable.
- Set OBS Media Source Network Buffering to minimum.
- Remember Cam 1 and the iPhone cam will never be frame-identical; use the iPhone as the wide/pandal view, not for tight lip-sync shots.

**Picture breaks up or freezes**
- On Wi-Fi: move closer to the router or switch to USB tethering. Lower bitrate to 12–15 Mbps.
- On cable: try a different/shorter cable and a different USB port, directly on the laptop (no hub).

**Phone gets hot / battery drops fast**
- Use Dim Screen mode, keep charging by cable, avoid 4K60 for long streams, keep the phone shaded and ventilated. 1080p60 is the sweet spot.

**App crashes or build fails**
- GitHub build error: send Tobito the red error text from the Actions run.
- App problem on phone: note what you pressed and what the status line said, and tell Tobito.

---

## Notes

- Bundle ID is `com.narayan.kathacam`. If FlareStore ever asks for a different ID, it can be changed in `project.yml` (`PRODUCT_BUNDLE_IDENTIFIER`) and rebuilt.
- Built with HaishinKit 2.3.2 (open-source streaming library) — SRT publish, H.264 hardware encoding.
- This app only *sends* video to OBS. It does not stream to YouTube/Facebook directly; OBS still does that, exactly as now.
