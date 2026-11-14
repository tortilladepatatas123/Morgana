# Morgana (iOS)

A local, private music player for iOS, in the style of Apple Music: library by songs, albums and artists, cover art, background playback and lock screen controls. No accounts, no cloud, no ads.

## What it does

- You add one or more folders (from "On My iPhone", iCloud Drive or another Files provider) and the app scans the `.flac` files inside, subfolders included.
- Files are **not copied**: they are read from their folder. Persistent access to it is saved.
- Reads Vorbis tags (title, artist, album artist, album, year, track, disc), the embedded cover and the technical data (sample rate and bit depth).
- Tabs: Home (quick access to Songs, Favorites, Genres and Playlists), Search, Albums, Artists and Settings (folders and statistics).
- Favorites with a star (in Now Playing, by swiping a row or with a long press) and your own playlists: create, rename, reorder, remove songs and delete. Genres come from the GENRE tag of the FLACs.
- Mini player and playback screen with a dynamic background based on the cover, two-column landscape mode, true shuffle, repeat (off / all / one), cards with codec, sample rate, bit depth and bitrate.
- Lock screen controls.
- Scrolling text: texts that don't fit (titles, artists, albums, playlists…) scroll like a continuous ticker, always to the left, throughout the app. With “Reduce Motion” they are truncated with an ellipsis.
- Discs: albums with more than one disc show a “Disc N” section for each.
- Genres: on entering you can group by song or by album (as a grid, like the Albums tab), and the ⋯ menu adds the whole genre to favorites (one tap) or to a specific playlist.
- Multiple tags: ARTIST, ALBUMARTIST and GENRE can be repeated or be separated by “;”. An album with several artists appears under each one. No splitting on “/” or “,” so names like AC/DC don't break.
- Embedded lyrics (LYRICS or UNSYNCEDLYRICS): **Lyrics** button in Now Playing when the track has them. Timestamps in synced lyrics (LRC) are hidden. After updating, tap **Rescan** so they are detected.
- Scanning processes files in batches and frees memory between files, for large libraries (more than 1,500 tracks).

Not in this version: equalizer, guaranteed gapless, CarPlay and other formats.

## Building without a Mac (free)

1. Create a repository on GitHub (if it's **public**, macOS minutes are free) and upload the contents of this folder.
2. In the **Actions** tab the **Build IPA** workflow runs on every push to `main`. You can also start it manually with *Run workflow*.
3. When it finishes, download the **Morgana-ipa** artifact and unzip it to get `Morgana.ipa` (unsigned).

The Xcode project is generated in the workflow itself from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); that's why there is no `.xcodeproj` in the repository.

## Install on iPhone from Windows

1. Install [Sideloadly](https://sideloadly.io) (or AltStore). They need iTunes and iCloud downloaded from Apple's website, not from the Microsoft Store.
2. Connect the iPhone over USB, drag `Morgana.ipa` into Sideloadly, type your Apple ID and press *Start*.
3. On iOS 16 or later, turn on **Developer Mode**: Settings → Privacy & Security → Developer Mode.
4. Settings → General → VPN & Device Management → trust your Apple ID.

With a free Apple ID the signature **expires after 7 days** and there is a maximum of 3 apps installed this way. Sideloadly or AltStore can refresh it; if it expires, reinstall the `.ipa`.

## Usage

1. Open the app → **Settings** tab → **Add folder** and choose where you keep your FLACs.
2. Wait for the scan. The library appears in the other tabs.
3. If you add new music, use **Rescan**.

If the files are in iCloud Drive, mark them as downloaded (*Keep Downloaded*); files that are only in the cloud can't be read.

## Icon

The icon is `Morgana/Assets.xcassets/AppIcon.appiconset/icon.png`: a 1024 × 1024 PNG, square, with no rounded corners or transparency (iOS applies the mask). There is a light version (`icon.png`, the normal one), a dark one (`icon-dark.png`, white note on a transparent background) and a tinted one (`icon-tinted.png`, grayscale), which iOS 18 or later uses in dark mode; on earlier versions the light one is always shown. To change them, replace the files keeping those conditions.

## Structure

```
project.yml                      XcodeGen configuration (target, Info.plist, background audio)
.github/workflows/build.yml      Builds and generates the .ipa
Morgana/
  MorganaApp.swift           Entry point
  Models/Models.swift            Track, Album, Artist, utilities
  Services/FLACParser.swift      FLAC metadata reader (STREAMINFO, VORBIS_COMMENT, PICTURE)
  Services/LibraryScanner.swift  Walks folders and creates the tracks
  Services/LibraryStore.swift    Library, folders with persistent access, indexes, saving to JSON
  Services/ArtworkStore.swift    Covers on disk and thumbnails
  Services/PlayerManager.swift   AVPlayer, queue, Now Playing and remote controls
  Views/                         SwiftUI interface
```

## Status

This code was written without being able to build it locally, so **the first build on GitHub Actions may fail** because of some compiler detail. If that happens, copy the error from the log and it gets fixed.
