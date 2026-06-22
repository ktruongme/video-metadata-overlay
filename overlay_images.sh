#!/bin/zsh
# Overlay a fixed UTC capture time + GPS coordinates onto still images,
# mirroring the look of process_and_merge_movs.sh but for photos.
#
# Unlike the video (which shows a running clock), each image gets a single
# static timestamp. Times and coordinates are read from capture_times.csv,
# which is the source of truth (it includes any manually-entered times).
#
# Run from the folder that contains the images and capture_times.csv.
set -e

# Make globbing robust even if the user's zsh config disables these:
#   bare_glob_qual -> (N) "expand to nothing on no match" works
#   no_case_glob   -> extension matching is case-insensitive
setopt bare_glob_qual no_case_glob

# --- Configuration ----------------------------------------------------------
FONT="/System/Library/Fonts/Supplemental/Arial.ttf"
# CSV holding the capture times. Override with the CSV env var if needed.
CSV="${CSV:-capture_times.csv}"
# ---------------------------------------------------------------------------

if [[ ! -f "$CSV" ]]; then
  echo "No '$CSV' found here. Run from the folder that contains it."
  exit 1
fi

mkdir -p processed
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

echo "Overlaying images listed in '$CSV' in:"
pwd
echo ""

# Emit one line per image row:  filename<TAB>utc_display<TAB>latlon_display
# (Only rows whose file is an image and that have a UTC time are emitted.)
emit=$(python3 - "$CSV" <<'PY'
import csv, sys, os
img_ext = {'.jpg', '.jpeg', '.png', '.heic', '.tif', '.tiff'}
with open(sys.argv[1], newline='') as f:
    for row in csv.DictReader(f):
        name = row['filename']
        if os.path.splitext(name)[1].lower() not in img_ext:
            continue
        utc = row['capture_time_utc'].strip()
        if not utc:
            continue
        # 2025-03-27T23:45:15.666Z -> 2025-03-27 23:45:15.666 UTC
        disp = utc.replace('T', ' ')
        disp = (disp[:-1] + ' UTC') if disp.endswith('Z') else disp
        lat = row['latitude'].strip()
        lon = row['longitude'].strip()
        latlon = f"Lat {lat}, Lon {lon}" if lat and lon else "Lat NA, Lon NA"
        print(f"{name}\t{disp}\t{latlon}")
PY
)

if [[ -z "$emit" ]]; then
  echo "No image rows with a UTC time found in '$CSV'. Nothing to do."
  exit 0
fi

print -r -- "$emit" | while IFS=$'\t' read -r infile utc latlon; do
  [[ -z "$infile" ]] && continue
  if [[ ! -f "$infile" ]]; then
    echo "Skipping $infile (not found in this folder)"
    continue
  fi

  base="${infile%.*}"
  outfile="processed/ts_${base}.jpg"

  # Resume: skip images that are already processed.
  if [[ -f "$outfile" ]]; then
    echo "Skipping $infile because $outfile already exists"
    continue
  fi

  echo "----------------------------------------"
  echo "Input:  $infile"
  echo "Output: $outfile"
  echo "UTC:    $utc"
  echo "Coords: $latlon"

  # ffmpeg can't decode HEIC/HEIF properly (it grabs only a small tile), so
  # convert those to a full-resolution JPEG with macOS 'sips' first.
  src="$infile"
  case "${infile:l}" in
    *.heic|*.heif)
      src="$tmpdir/src.jpg"
      sips -s format jpeg "$infile" --out "$src" >/dev/null
      echo "Converted HEIC -> JPEG via sips"
      ;;
  esac

  # ffmpeg auto-rotates stills from EXIF orientation, so we only need the
  # resulting upright display dimensions to size the text (90/270 swap W<->H).
  orient=$(exiftool -s3 -Orientation "$src" 2>/dev/null || true)
  w=$(exiftool -s3 -ImageWidth "$src")
  h=$(exiftool -s3 -ImageHeight "$src")
  case "$orient" in
    *"Rotate 90"*|*"Rotate 270"*) dispW=$h; dispH=$w ;;
    *)                            dispW=$w; dispH=$h ;;
  esac
  echo "Orient: ${orient:-unknown} (display ${dispW}x${dispH})"

  # Scale font + positions to the image height so overlays look consistent
  # across photos of different resolutions (video used 36px on a 1080 frame).
  fs=$(( dispH / 30 )); (( fs < 24 )) && fs=24
  y1=$(( fs * 7 / 10 ))
  y2=$(( y1 + fs * 14 / 10 ))
  bb=$(( fs / 5 )); (( bb < 4 )) && bb=4

  # Use textfile= so colons in the timestamp need no escaping. -rn = no newline.
  print -rn -- "$utc"    > "$tmpdir/l1.txt"
  print -rn -- "$latlon" > "$tmpdir/l2.txt"

  ffmpeg -y -i "$src" \
    -vf "drawtext=fontfile=${FONT}:textfile=${tmpdir}/l1.txt:x=(w-text_w)/2:y=${y1}:fontsize=${fs}:fontcolor=white:box=1:boxcolor=black@0.6:boxborderw=${bb},drawtext=fontfile=${FONT}:textfile=${tmpdir}/l2.txt:x=(w-text_w)/2:y=${y2}:fontsize=${fs}:fontcolor=white:box=1:boxcolor=black@0.6:boxborderw=${bb}" \
    -q:v 2 \
    "$outfile"
done

echo ""
echo "----------------------------------------"
echo "Done. Overlayed images are in $(pwd)/processed/"
