#!/bin/zsh
# Overlay a running UTC timestamp + GPS coordinates onto video files,
# normalize them to 1920x1080, and merge everything into one MP4.
#
# Run from the folder that contains the source videos.
set -e

# --- Configuration ----------------------------------------------------------
FONT="/System/Library/Fonts/Supplemental/Arial.ttf"
# Which files to process. Override per run with the PATTERN env var, e.g.
#   PATTERN="ScreenRecording_*.mp4" ./process_and_merge_movs.sh
PATTERN="${PATTERN:-IMG_*.MOV}"
# Files to rotate 90 degrees left before overlaying (iPhone misorientation).
# Default: none. Set per run with the ROTATE_LEFT env var (space-separated), e.g.
#   ROTATE_LEFT="IMG_1687.MOV IMG_1700.MOV" ./process_and_merge_movs.sh
ROTATE_LEFT_FILES=(${=ROTATE_LEFT})
# ---------------------------------------------------------------------------

mkdir -p processed
echo "Processing '$PATTERN' in:"
pwd
echo ""

# (N) = expand to nothing instead of erroring when no file matches.
infiles=(${~PATTERN}(N))
if (( ${#infiles[@]} == 0 )); then
  echo "No files match '$PATTERN' here. Nothing to do."
  exit 0
fi

for infile in "${infiles[@]}"; do
  base="${infile%.*}"
  outfile="processed/ts_${base}.mp4"

  # Resume: skip files that are already processed.
  if [ -f "$outfile" ]; then
    echo "Skipping $infile because $outfile already exists"
    continue
  fi

  echo "----------------------------------------"
  echo "Input:  $infile"
  echo "Output: $outfile"

  # Read UTC creation time.
  creation_time=$(ffprobe -v error \
    -show_entries format_tags=creation_time \
    -of default=noprint_wrappers=1:nokey=1 "$infile")

  # Read GPS metadata (may be absent).
  gps=$(ffprobe -v error \
    -show_entries format_tags=com.apple.quicktime.location.ISO6709 \
    -of default=noprint_wrappers=1:nokey=1 "$infile" || true)

  # Convert metadata into Unix UTC time and decimal coordinates.
  metadata=$(python3 - "$creation_time" "$gps" <<'PY'
import sys
import re
from datetime import datetime
creation_time = sys.argv[1].strip()
gps = sys.argv[2].strip() if len(sys.argv) > 2 else ""
dt = datetime.fromisoformat(creation_time.replace("Z", "+00:00"))
unix_time = int(dt.timestamp())
m = re.match(
    r'([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)',
    gps
)
print(unix_time)
if not m:
    print("NA")
    print("NA")
else:
    lat = float(m.group(1))
    lon = float(m.group(2))
    print(f"{lat:.6f}")
    print(f"{lon:.6f}")
PY
)
  unix_time=$(echo "$metadata" | sed -n '1p')
  lat=$(echo "$metadata" | sed -n '2p')
  lon=$(echo "$metadata" | sed -n '3p')
  echo "UTC start: $creation_time"
  echo "Unix UTC:  $unix_time"
  echo "Lat/Lon:   $lat, $lon"

  # Rotate selected files.
  rotate_filter=""
  for rfile in "${ROTATE_LEFT_FILES[@]}"; do
    if [[ "$infile" == "$rfile" ]]; then
      rotate_filter="transpose=2,"
      echo "Rotation:  90 degrees left"
      break
    fi
  done
  if [[ -z "$rotate_filter" ]]; then
    echo "Rotation:  none"
  fi

  # Normalize every video to 1920x1080, then add overlays.
  ffmpeg -y -i "$infile" \
  -vf "${rotate_filter}scale='if(gt(a,16/9),1920,-2)':'if(gt(a,16/9),-2,1080)',pad=1920:1080:(ow-iw)/2:(oh-ih)/2:black,setsar=1,drawtext=fontfile=${FONT}:text='%{pts\:gmtime\:${unix_time}\:%Y-%m-%d %H\\\\\:%M\\\\\:%S}.%{eif\:mod(t*1000\,1000)\:d\:3} UTC':x=(w-text_w)/2:y=60:fontsize=36:fontcolor=white:box=1:boxcolor=black@0.6,drawtext=fontfile=${FONT}:text='Lat ${lat}, Lon ${lon}':x=(w-text_w)/2:y=110:fontsize=36:fontcolor=white:box=1:boxcolor=black@0.6" \
  -c:v libx265 \
  -tag:v hvc1 \
  -crf 21 \
  -preset medium \
  -c:a copy \
  "$outfile"
done

echo ""
echo "----------------------------------------"
echo "Creating merge list..."
rm -f processed/list.txt
for f in processed/ts_*.mp4(N); do
  echo "file '$(basename "$f")'" >> processed/list.txt
done

echo "Merging videos..."
cd processed
# Copy video, re-encode audio to avoid non-monotonic DTS warnings.
ffmpeg -y \
-f concat \
-safe 0 \
-i list.txt \
-c:v copy \
-c:a aac \
-b:a 192k \
merged_overlayed.mp4

echo ""
echo "Done. Final video: $(pwd)/merged_overlayed.mp4"
