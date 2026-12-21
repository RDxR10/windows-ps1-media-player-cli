# Windows PS1 Media Player CLI

A lightweight command-line audio and video player for Windows. Just one script for playback. No installation required.

## Who is this for?

This is for you if you:

* Are a Windows user who enjoys the Linux-like, terminal-based experience.
* Prefer a simple "all-in-one" setup without having to install additional software. 
* Like having your personal media library available offline, with the flexibility to switch tracks and videos whenever needed.
* Are fed up with ads interrupting audio and video content, or simply frustrated with streaming services (even after paying for a subscription).

## OS Requirements

**Fully supported:** Windows 10/11.

## Setup

Drop the script in your media directory.

## Usage

```powershell

powershell -ep bypass -f .\play.ps1              
powershell -ep bypass -f .\play.ps1 'filename.ext'  
powershell -ep bypass -f .\play.ps1 'path to filename.ext'  
```
### Optional Opus Downmix Gains

The following parameters allow you to adjust individual channel gains when multichannel Opus audio is downmixed to stereo:

```powershell
powershell -ep bypass -f .\play.ps1 'filename.opus' -OpusCenterGain 1 -OpusSurroundGain 0.8 -OpusBackCenterGain 0.5 -OpusLfeGain 0.5 -OpusDownmixGain 0.45
```

All gain parameters are optional and use the following defaults:

| Parameter | Default | Range |
|---|---:|---:|
| `-OpusCenterGain` | 0.707 | 0–2 |
| `-OpusSurroundGain` | 0.707 | 0–2 |
| `-OpusBackCenterGain` | 0.5 | 0–2 |
| `-OpusLfeGain` | 0 | 0–2 |
| `-OpusDownmixGain` | 0.45 | 0–1 |

These settings apply to the stereo downmix fallback for multichannel Opus audio. They do not affect native multichannel playback or Ambisonics decoding.

## Features

### Audio 

- **Track Navigation:** Browse your library and select tracks using the arrow keys.
- **Pause/Resume:** Pause and resume playback.
- **Shuffle Queue:** Shuffle the playback queue.
- **Search:** Search for tracks by name.
- **Repeat/Replay:** Automatically replay the current track after it finishes or replay a previously searched track.
- **Notifications:** Playback notifications as and when tracks are played.
- **Loop Mode:** Enable continuous playback.
- **Auto Exit:** Automatically exit after a directly searched track finishes.
- **Queue Management:** Search for tracks and add them to the queue without interrupting current playback while in Navigator View.
- **Single Track Play/Lazy Play:** Pass a track name as an argument to play it directly. Partial name matching is supported.
- **Seeking:** Seek forward and backward by 5 seconds using the Left/Right arrow keys, whether playback is active or paused.

### Video 

- **Video Playback:** Play supported video formats.
- **Playback Controls:** Control video playback through the player interface.
- **Seeking:** Seek forward and backward within the current video using the arrow keys.

## Acknowledgments

ChatGPT & Claude

## New Features/Updates

* 05-04-2026 [FEAT]: Queue now opens in a separate view with arrow key navigation to select and play a song; current song continues playing during navigation and auto-advance to the next song is suspended until the queue is closed.

* 07-04-2026 [FEAT]: Search, pause and endless scrolling have been added to the navigator view. The last played song is now highlighted, and search mode combined with the navigator enables custom queue creation.

* 27-04-2026 [FEAT]: Songs can now be added to the queue via navigator view without interrupting playback.

* 31-05-2026 [FEAT]: The single song play/lazy play feature has been added. Song names can now be passed as arguments to directly play a specific song. Partial name matching is supported, so an exact name is not required. Also, the script now defaults to the directory it is placed in.

* 05-06-2026 [FIX]: The last played track now gets highlighted correctly for all shuffle cases.

* 04-11-2026 [FIX]: Single-song folder broke the queue (one-item result was unwrapped into a string). Queue is now forced to be an array with @().

* 05-11-2026 [FIX]: Audio files are now discovered correctly in directories containing wildcard characters. Directories with audio file extensions are now excluded.

* 06-11-2026 [FIX]: Playback now handles extraneous bytes before the actual audio data in both MP3 and WAV files without modifying the original files.

* 06-11-2026 [FIX]: The player now converts IEEE float WAV files to PCM format before playback, without modifying the original files.

* 07-11-2026 [FIX]: Volume control now uses Windows Core Audio, allowing volume adjustment to work correctly during WAV playback.

* 14-11-2026 [FEAT]: Left/Right arrow keys now seek ±5 seconds within the current track, whether it's playing or paused.

* 15-11-2026 [FEAT]: Major rewrite: The music player has been extended into a media player, while retaining all existing music playback functionality and controls. The menu has also been reorganized into separate music and video sections. Windows Core Audio volume control has been dropped.

* 18-11-2026 [FEAT]: Playback support has been added for OGG Vorbis and AIFF/AIF files. Playback compatibility may vary depending on the file's encoding and audio format. Supported audio is decoded into PCM in memory for direct playback, without creating converted audio files or modifying the original files. Temporary copies may be created only to remove extraneous data before the actual audio content.

* 20-11-2026 [FEAT]: Playback support has been added for AIFC files.

* 29-11-2026 [FEAT]: Playback support has been added for ALAC audio in M4A, M4B, and audio-only MOV/MP4 files, and for ALAC, PCM, IMA4, and AAC audio in CAF files. AAC in CAF is remuxed to ADTS without re-encoding.

* 06-12-2026 [FEAT]: Playback support has been added for Opus files, including mono, stereo, and multichannel surround audio (up to 7.1), with automatic stereo fallback when the audio device does not support multichannel output. Ambisonics mapping families 2 and 3 are also supported, with stereo downmixing. Additionally, OGG FLAC files can now be played.

* 12-12-2026 [FEAT]: Playback support has been added for OGA and OggPCM files, along with multichannel playback for OGG Vorbis and OggPCM, including surround sound and Ambisonics support.

* 13-12-2026 [FEAT]: Video playback now uses the Media Foundation Media Engine in place of MFPlay, and the bottom control panel is hidden in fullscreen mode. Also, WebM files are now recognized and played in the video window.

* 17-12-2026 [FIX]: Certain FLAC playback issues have been fixed: metadata and first-frame validation has been corrected to prevent valid files from being incorrectly rejected, and leading and trailing ID3v2, ID3v1 and APEv2 tags are skipped or stripped. Ogg FLAC files renamed with an .mp3 extension or carrying ID3 tags are now detected and played, and the legacy Ogg FLAC mapping is supported.

* 21-12-2026 [FEAT]: M4R AAC files are now routed through MFPlay for audio playback.
