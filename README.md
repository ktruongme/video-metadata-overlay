# video-metadata-overlay

Burn a running **UTC timestamp** and **GPS coordinates** read from iPhone `.MOV`
metadata onto each clip, normalize them all to a common frame size, and merge
them into a single MP4.

## What it does

For every `IMG_*.MOV` in the current folder, [`process_and_merge_movs.sh`](process_and_merge_movs.sh):

- Reads the recording start time (`creation_time`) and renders a live UTC clock
  with milliseconds across the video.
- Reads GPS from `com.apple.quicktime.location.ISO6709` and shows decimal
  `Lat`/`Lon` on a second line. Missing GPS becomes `Lat NA, Lon NA` instead of
  failing.
- Normalizes every clip to **1920×1080**: horizontal clips fill the frame,
  vertical clips are centered with black side bars.
- Rotates the files listed in `ROTATE_LEFT_FILES` 90° left before overlaying.
- Re-encodes to HEVC/H.265 (`libx265`, `hvc1`, CRF 21) to keep sizes reasonable.
- Skips clips already processed, so a re-run resumes where it left off.
- Concatenates all processed clips into `processed/merged_overlayed.mp4`.

Overlays use a fixed font size and position, so the timestamp and GPS look
identical across horizontal and vertical clips. `.HEIC` and other files are
ignored.

## Requirements

- `ffmpeg` / `ffprobe` (with `libx265`)
- `python3`
- A TrueType font. The script defaults to macOS Arial
  (`/System/Library/Fonts/Supplemental/Arial.ttf`).

## Configuration

Edit the two variables at the top of the script:

```sh
FONT="/System/Library/Fonts/Supplemental/Arial.ttf"
ROTATE_LEFT_FILES=("IMG_1687.MOV" "IMG_1700.MOV")
```

## Usage

```sh
cd /path/to/folder-with-MOVs   # contains IMG_*.MOV
chmod +x process_and_merge_movs.sh
./process_and_merge_movs.sh
```

Output:

- Per-clip overlays: `processed/ts_IMG_*.mp4`
- Final merged video: `processed/merged_overlayed.mp4`

## Re-running

- Re-running processes only missing clips. To redo a broken clip, delete it
  first, e.g. `rm -f processed/ts_IMG_1730.mp4`, then run again.
- To re-merge without reprocessing, rebuild `processed/list.txt` and run the
  final `ffmpeg -f concat` step from the script.

## Notes

The merge copies the video stream but re-encodes audio to AAC. This avoids the
`Non-monotonic DTS` warnings caused by copying audio timestamps across clips.

## Metadata reference

| Source | Example | Rendered |
| --- | --- | --- |
| `creation_time` | `2026-05-11T08:15:12.000000Z` | running UTC clock |
| `…location.ISO6709` | `+66.7636+015.4671+478.402/` | `Lat 66.763600, Lon 15.467100` |
