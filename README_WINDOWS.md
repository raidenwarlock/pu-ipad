# probably useless – iPad version (build + install from Windows)

You don't need a Mac. GitHub rents you one in the cloud for free to build the app, and a Windows program
called Sideloadly puts it on your iPad.

## Part 1 – Build the app (once, about 10 minutes)
1. Make a free account at https://github.com (skip if you have one).
2. Click **+** (top right) → **New repository**. Name it `pu-ipad`, choose **Public** (public repos get free build minutes), click **Create repository**.
3. On the new empty repository page click **uploading an existing file**. Unzip this project on your PC, open the unzipped folder,
   select **everything inside it** (including the hidden `.github` folder – if you can't see it, in File Explorer choose View → Show → Hidden items) and drag it into the browser. Click **Commit changes**.
4. Open the **Actions** tab. A build called "Build iPad app" starts by itself (yellow dot = running). Wait for the green tick (5–10 min).
5. Click the finished run, scroll to **Artifacts**, download **ProbablyUseless-ipa**, and unzip it. You now have `ProbablyUseless.ipa`.

If the run turns red, open it, copy the red error lines and send them to me; I'll fix the code.

## Part 2 – Install on the iPad
1. Install **iTunes** and **iCloud** from apple.com (the *website* versions, not the Microsoft Store ones) – Sideloadly needs their drivers.
2. Install **Sideloadly** from https://sideloadly.io
3. Plug the iPad into the PC with a cable, tap **Trust** on the iPad.
4. Open Sideloadly, drag `ProbablyUseless.ipa` into it, type your Apple ID email, click **Start**, enter the password.
   (A free Apple ID works. Using a throw-away one is wise.)
5. On the iPad: **Settings → Privacy & Security → Developer Mode → On** (it restarts the iPad).
   Then **Settings → General → VPN & Device Management** → tap your Apple ID → **Trust**.
6. Open "probably useless".

**Free Apple ID limits:** the app stops opening after **7 days**; just repeat Part 2 step 4 (your data stays). Max 3 sideloaded apps at once.
A paid Apple Developer account ($99/yr) removes the 7-day limit.

## Music and video
Open the iPad's **Files** app → On My iPad → probably useless → drop files in **Music** / **Videos**, or use the + button in the app.

## What's different from the Android app
Included: home 3D carousel, battery (level, charging pattern, history, 7-day chart), network + speed test, music, video, pets (cat, dragon), settings.
Not possible on iPadOS: torrent client, media downloader, file manager with full storage access, antivirus, voice control over other screens,
Wheel/earbud-dial accessibility service, home-screen widgets with live pets, battery current/voltage/temperature/cycle count.
