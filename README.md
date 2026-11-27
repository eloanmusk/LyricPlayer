<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Lyric Player icon">
</p>

<h1 align="center">Lyric Player</h1>

<p align="center">
  A native macOS music player with synced lyrics.<br>
  Written in Swift with AppKit and Core Animation.
</p>

## About

I built Lyric Player because I wanted a music player that shows synced lyrics for everything I listen to, whether it's a file on my Mac or a song on YouTube. It's written from scratch in Swift, with no Xcode project and no third-party Swift packages. A single build script compiles it with `swiftc`.

It runs well on older Intel Macs. Animations run on the GPU through Core Animation, nothing is redrawn every frame, and the only repeating work is one 10 Hz timer.

## Features

- Synced lyrics from [LRCLIB](https://lrclib.net), cached on disk. Click a line to jump to that part of the song.
- Plays local files and streams from YouTube, including full albums and pasted links.
- A home page with a resume card, mood stations and shelves picked from your listening history. Each pick says why it was chosen.
- Manual playlists, and smart playlists that update from rules. Import and export as `.m3u` / `.m3u8`.
- Several separate queues, each keeping its own order and playback position between launches.
- A taste profile that learns from plays, skips and likes. It is stored only on your Mac.
- A full-screen mode with large lyrics, album-colour edge lighting and a string-art visualizer.
- The next song is loaded in the background so it starts without buffering.

## Requirements

- macOS 11.0 or later, on Intel or Apple Silicon
- Xcode Command Line Tools
- [yt-dlp](https://github.com/yt-dlp/yt-dlp), only for YouTube playback

## Building

```bash
xcode-select --install     # once, if the Command Line Tools aren't installed
brew install yt-dlp        # once, only needed for YouTube
./build.sh
```

This produces `dist/Lyric Player.app`. Move it to `/Applications`, or open it directly:

```bash
open "dist/Lyric Player.app"
```

## Using it

### Search

Every page has a search bar (<kbd>⌘F</kbd> or <kbd>/</kbd>). Matches from your library show up as you type. After a short pause, albums and songs from YouTube are listed below them. Pasting a YouTube link plays it.

### Autoplay

When you double-click a song, similar songs play after it. For YouTube songs this uses YouTube's radio mix. For local files it matches on artist, genre, tempo and energy. You can turn this off in the Playback menu.

### Lyrics

The app looks for lyrics in this order:

1. A `.lrc` file with the same name next to the audio file
2. Lyrics embedded in the file's tags
3. An exact match on LRCLIB, then a fuzzy match

If the wrong version is picked, you can search LRCLIB yourself from the Lyrics tab. If the timing is off, for example because a video has an intro, <kbd>-</kbd> and <kbd>+</kbd> (or <kbd>[</kbd> and <kbd>]</kbd>) shift the lyrics by 0.25 seconds. The offset is saved for each song.

### Queues

Songs you add with Play Next or Add to Queue are kept apart from the rest of the album, artist or playlist you're playing. Starting something new doesn't remove the songs you added by hand.

### Keyboard shortcuts

| Key | Action |
| --- | --- |
| <kbd>Space</kbd> | Play or pause |
| <kbd>←</kbd> <kbd>→</kbd> | Seek 5 seconds |
| <kbd>N</kbd> <kbd>P</kbd> | Next or previous song |
| <kbd>L</kbd> | Like |
| <kbd>S</kbd> | Shuffle |
| <kbd>R</kbd> | Repeat |
| <kbd>F</kbd> | Full-screen player |
| <kbd>⌃⌘F</kbd> | Full-screen window |
| <kbd>⌘1</kbd> | Home |

Media keys and the macOS Now Playing widget also work. You can drag audio files or folders onto the window to add them.

## Supported formats

MP3, M4A, AAC, WAV, AIFF, FLAC, ALAC and CAF.

## Data

The library cache, lyrics cache and taste profile are stored in `~/Library/Application Support/LyricPlayer`. Nothing is sent anywhere except lyrics lookups to LRCLIB and YouTube requests.

## Project layout

```
Sources/      Swift source (app controller, playback engine, UI, services)
Resources/    Info.plist and app icon
build.sh      Build script
```

## Author

Made by [eloanmusk](https://github.com/eloanmusk).
