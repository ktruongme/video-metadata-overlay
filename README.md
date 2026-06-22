# video-metadata-overlay

Tools to build a capture-time index for a folder of footage, then burn a
**UTC timestamp** and **GPS coordinates** onto the videos and photos and merge
the videos into a single MP4.

There are three scripts. The usual order is:

1. [`generate_capture_times.sh`](generate_capture_times.sh) — build `capture_times.csv`.
2. [`process_and_merge_movs.sh`](process_and_merge_movs.sh) — overlay + merge **videos**.
3. [`overlay_images.sh`](overlay_images.sh) — overlay **photos**.

`capture_times.csv` is the **single source of truth** for times and coordinates.
Both overlay scripts read it, so corrections you make there (e.g. fixing an
unset camcorder clock, or imputing a clip's start from a nearby photo) flow
straight into the burned-in overlays.

## Requirements

- `ffmpeg` / `ffprobe` (with `libx265`)
- `exiftool`
- `python3`
- `sips` (macOS, used to decode HEIC) — only needed by `overlay_images.sh`
- A TrueType font (defaults to macOS Arial).

---

## 1. `generate_capture_times.sh [FOLDER]`

Scans a folder (recursively) and writes `FOLDER/capture_times.csv`, one row per
media file. Columns:

| column | meaning |
| --- | --- |
| `filename` | path relative to the folder (e.g. `camera/00000.MTS`) |
| `type` | `video` / `photo` / `screenshot` / `screenrecording` / `unknown` |
| `capture_time_local` | ISO local time with offset, when known |
| `capture_time_utc` | ISO UTC (`…Z`) |
| `unix_utc` | integer epoch seconds (what the overlays actually use) |
| `latitude`,`longitude` | decimal degrees, blank if absent |
| `source_tag` | which metadata tag the time came from (or `manual` / `imputed`) |
| `notes` | why a field is blank, how a value was derived, etc. |

It picks the best available timestamp per type (iPhone `SubSecDateTimeOriginal` /
`CreationDate`, QuickTime container UTC, AVCHD `H264:DateTimeOriginal`) and
**leaves fields blank rather than guessing**. Timestamps that disagree with the
folder's `YYYYMMDD` date by more than 3 days (typically an unset camcorder clock)
are blanked with a note, for you to fix by hand.

```sh
./generate_capture_times.sh /path/to/20260510
```

---

## 2. `process_and_merge_movs.sh`  (videos)

For every file matching `PATTERN` in the current folder it:

- Resolves time + GPS from `capture_times.csv` (by file basename), falling back
  to the file's own embedded metadata; renders a **live UTC clock** (ms) plus a
  `Lat …, Lon …` line (`NA` when no GPS).
- **Deinterlaces** interlaced sources (AVCHD camcorders) with `yadif`.
- Normalizes every clip to **1920×1080** and a constant **30 fps** (so mixed
  sources — e.g. 29.97 fps video + variable-rate screen recordings — concat
  cleanly). Vertical clips are centered with black side bars.
- Re-encodes to HEVC (`libx265`, `hvc1`, CRF 21); audio to AAC. Drops extra
  streams (e.g. AVCHD PGS subtitles) and macOS `._` sidecars.
- Skips clips already processed (resume), then concatenates them **in capture
  order** (from the CSV) into `processed/$MERGE_OUT`. A single clip is left as-is.

### Env vars

| var | default | purpose |
| --- | --- | --- |
| `PATTERN` | `IMG_*.MOV` | which files to process (case-insensitive) |
| `CSV` | `capture_times.csv` | time/GPS source; use `../capture_times.csv` for a subfolder |
| `MERGE_OUT` | `merged_overlayed.mp4` | merged output name (avoid clobbering an existing merge) |
| `ROTATE_LEFT` | _(none)_ | space-separated filenames to rotate 90° left |

```sh
cd /path/to/20260108/camera
# AVCHD camcorder clips; times live in the parent folder's CSV:
CSV="../capture_times.csv" PATTERN="*.MTS" MERGE_OUT="20260108-camera.mp4" \
  /path/to/video-metadata-overlay/process_and_merge_movs.sh
```

Output: per-clip `processed/ts_*.mp4` (intermediate) and the merged
`processed/$MERGE_OUT`.

---

## 3. `overlay_images.sh`  (photos)

Burns a **fixed** capture timestamp + `Lat/Lon` (from `capture_times.csv`) onto
each image row. Unlike video, a photo shows a single static time. HEIC/HEIF are
decoded to full-resolution JPEG with `sips` first (ffmpeg can't read HEIC).
Orientation is auto-corrected and the font scales to the image height.

```sh
cd /path/to/20260511
/path/to/video-metadata-overlay/overlay_images.sh
```

Output: `processed/ts_<name>.jpg` per photo.

---

## Notes

- The merge copies the video stream but re-encodes audio to AAC, avoiding
  `Non-monotonic DTS` warnings from copying audio timestamps across clips.
- Globbing is made robust regardless of the user's zsh config (`bare_glob_qual`,
  `no_case_glob`).
- The scripts emit `ts_<name>` intermediates. In this archive those are renamed
  to `YYYYMMDD-<name>` and the per-clip videos are deleted once merged — see the
  top-level `README.md`.
