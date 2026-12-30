# RawSlim

<img src="docs/icon.png" width="128" alt="App icon: a photo of a rainforest with a tape measure around its waist">

Turns the RAW photos on your iPhone into JPEG or HEIC copies that look the same and usually take up a fifth to a tenth of the space. Date, time zone, place, favorite, hidden, caption, keywords, rating and albums all stay, down to the position in each album.

Free and open source. Everything happens on the iPhone. [中文说明](README.zh-CN.md)

<img src="docs/screenshots/en-1.png" width="32%" alt="The app lists 60 RAW photos with 1.75 GB">
<img src="docs/screenshots/en-2.png" width="32%" alt="The app is converting, 30 of 60 done">
<img src="docs/screenshots/en-3.png" width="32%" alt="All 60 are converted and checked, and the originals can be deleted">

## How it works

1. **Convert.** RawSlim puts a finished copy right after each original and compares the two: the picture, the size and all of these labels. Start with 20 photos and look at them in Photos.
2. **Free the space.** You decide when the originals go. Only those whose copy passed every check can be deleted, iOS asks once more for every 1,000 photos, and then they stay in Recently Deleted for 30 days unless you empty it. **If your iCloud storage is full, iOS deletes them at once.**

**Back up the RAW files first if you may ever want them.** A JPEG or HEIC is a finished picture: it leaves far less room for editing.

## Where the copy comes from

| Photo | Copy | Compared with the original |
|---|---|---|
| Edited, or cropped by the camera (16:9 and so on) | the finished picture the iPhone has already made | the same pixels |
| Not edited, with a full-size JPEG inside the DNG | that JPEG, which the camera made when you took the photo | practically lossless |
| Not edited, with a smaller JPEG inside | the RAW data developed in the camera's colours, as HEIC | looks the same and keeps the detail |
| Not edited, with no JPEG inside | the RAW data developed by iOS, as HEIC | the colours can be a little duller |

HDR stays in all of these cases.

## What it leaves alone

- RAW+JPEG pairs, which have a finished picture already
- the RAW formats of cameras (ARW, CR3, NEF …); RawSlim reads DNG, which includes Apple ProRAW
- DNGs with only a small picture inside, as many drones, other phones and other camera apps write them
- originals that are in iCloud and not on the iPhone

## Good to know

- Titles given in Photos on a Mac are lost, because iOS does not let an app read them. So are Lightroom's colour labels and keyword hierarchies inside a DNG that was not edited on the iPhone. The keywords themselves stay.
- Edited photos cannot be reverted to the unedited version afterwards.
- Photos has to recognise the people in the copies again. Names you corrected by hand are not carried over.
- Copies count as newly added, so they show up at the end of Recents. In the library they sort by the date they were taken.
- While you have both, Photos may list original and copy as duplicates. Don't merge them there: Photos may keep the RAW file.
- With iCloud Photos, deleting an original deletes it on all your devices. Let the copies upload before you empty Recently Deleted, because until then they are only on this iPhone.
- In an iCloud Shared Library everyone else loses the photo, because an app can only add the copy to your own library.
- Keep the app on the same iPhone until you have deleted the originals. It remembers which copy belongs to which original.
- If the app quits twice while it works on the same photo, RawSlim leaves that photo alone and tells you which one it is. You can let it try again.

## Requirements

iOS 27.3 or later. Older versions don't let an app read captions, keywords and time zones, so copies would lose them without anyone noticing.

With Optimize iPhone Storage, many originals may be only in iCloud, and RawSlim leaves those alone. To include them, choose Download and Keep Originals in Settings → Apps → Photos first. The iPhone needs room for all of them.

So far it has only been used on an iPhone 15 Pro Max with iCloud Photos turned off. If you use iCloud Photos, start with a few photos and look at the result before you go on. The JPEG XL ProRAW files of the iPhone 16 Pro and later are not tested yet. RawSlim leaves a photo alone if it cannot read the picture inside, or if the copy does not pass the check. If that happens to you, please [tell us](https://github.com/tREeFrOGcoder/RawSlim/issues) which iPhone it was.

## Install

RawSlim is not in the App Store. You need a Mac with Xcode 27.3 or later. A free Apple Account is enough, and there are no dependencies.

1. Download the code and open `RawSlim.xcodeproj`.
2. Select the RawSlim target. Under Signing & Capabilities, choose your team and change the bundle identifier to one of your own, for example `com.yourname.rawslim`.
3. Connect the iPhone and turn on Developer Mode in Settings → Privacy & Security.
4. Choose the iPhone at the top of the Xcode window and press Run. The first time, trust your own account in Settings → General → VPN & Device Management.

With a free account the app opens for 7 days. To keep it working, run `./install.sh` once in the project folder. It installs the app over Wi-Fi or by cable, and from then on your Mac renews it by itself; `./install.sh off` stops that. RawSlim remembers what it has done as long as you don't delete it or change the bundle identifier.

## Work on it

```bash
./tools/get_samples.sh    # public-domain DNGs for the tests, 85 MB
cd Core && swift test     # conversion, on the Mac
```

The tests for the photo library run in the simulator (scheme RawSlim) and need at least three ProRAW files in the folder that `TEST_RUNNER_RAWSLIM_SAMPLES` points to. Give the app access to all photos first: `xcrun simctl privacy booted grant photos io.github.treefrogcoder.rawslim`.

How the code is organised, and the traps along the way: [docs/DESIGN.md](docs/DESIGN.md) (in Chinese).

## Help

Questions and problems: [open an issue](https://github.com/tREeFrOGcoder/RawSlim/issues). [Privacy policy](PRIVACY.md) · [MIT License](LICENSE)
