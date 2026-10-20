#!/bin/zsh
# Overlay a running UTC timestamp + GPS coordinates onto video files,
# normalize them to 1920x1080, and merge everything into one MP4.
#
# Run from the folder that contains the source videos.
set -e

# Make our globbing robust regardless of the user's zsh config:
#   bare_glob_qual -> the (N) "expand to nothing on no match" qualifier works
#                     (the user's profile sets nobareglobqual, which breaks it)
#   no_case_glob   -> IMG_*.MOV also matches IMG_*.mov / .Mov
setopt bare_glob_qual no_case_glob

# --- Configuration ----------------------------------------------------------
FONT="/System/Library/Fonts/Supplemental/Arial.ttf"
# Capture-time data source. Defaults to capture_times.csv in this folder;
# override with the CSV env var when the videos live in a subfolder, e.g.
#   CSV="../capture_times.csv" PATTERN="*.MTS" ./process_and_merge_movs.sh
# Rows are matched by file basename, so a "camera/00000.MTS" row still matches.
CSV="${CSV:-capture_times.csv}"
# Name of the merged output (written inside processed/). Override to avoid
# clobbering an existing merge, e.g. MERGE_OUT="merged_screenrecordings.mp4".
MERGE_OUT="${MERGE_OUT:-merged_overlayed.mp4}"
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
# Drop macOS AppleDouble sidecar files (._foo) created on non-APFS drives.
infiles=(${infiles:#._*})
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

  # Read embedded UTC creation time + GPS (used as a fallback).
  creation_time=$(ffprobe -v error \
    -show_entries format_tags=creation_time \
    -of default=noprint_wrappers=1:nokey=1 "$infile" || true)
  gps=$(ffprobe -v error \
    -show_entries format_tags=com.apple.quicktime.location.ISO6709 \
    -of default=noprint_wrappers=1:nokey=1 "$infile" || true)

  # Resolve Unix UTC time + decimal coordinates. capture_times.csv (if present
  # in this folder) is authoritative -- it carries corrected/imputed times for
  # sources whose embedded clock is wrong (e.g. AVCHD camcorder clips). Fall
  # back to the file's own embedded metadata when the CSV has no entry.
  metadata=$(python3 - "$infile" "$creation_time" "$gps" "$CSV" <<'PY'
import sys, os, csv, re
from datetime import datetime

infile, creation_time, gps, csv_path = sys.argv[1], sys.argv[2].strip(), sys.argv[3].strip(), sys.argv[4]
name = os.path.basename(infile)
unix_time = lat = lon = None

if os.path.exists(csv_path):
    with open(csv_path, newline="") as f:
        for row in csv.DictReader(f):
            if os.path.basename(row.get("filename", "")) != name:
                continue
            u, cu = row.get("unix_utc", "").strip(), row.get("capture_time_utc", "").strip()
            if u:
                unix_time = int(float(u))
            elif cu:
                unix_time = int(datetime.fromisoformat(cu.replace("Z", "+00:00")).timestamp())
            la, lo = row.get("latitude", "").strip(), row.get("longitude", "").strip()
            if la and lo:
                lat, lon = float(la), float(lo)
            break

if unix_time is None and creation_time:
    unix_time = int(datetime.fromisoformat(creation_time.replace("Z", "+00:00")).timestamp())
if lat is None:
    m = re.match(r'([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)', gps)
    if m:
        lat, lon = float(m.group(1)), float(m.group(2))

print(unix_time if unix_time is not None else "")
print(f"{lat:.6f}" if lat is not None else "NA")
print(f"{lon:.6f}" if lon is not None else "NA")
PY
)
  unix_time=$(echo "$metadata" | sed -n '1p')
  lat=$(echo "$metadata" | sed -n '2p')
  lon=$(echo "$metadata" | sed -n '3p')

  if [[ -z "$unix_time" ]]; then
    echo "WARNING: no capture time for $infile (not in capture_times.csv, no embedded time). Skipping."
    continue
  fi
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

  # Deinterlace interlaced (camcorder/AVCHD) sources before scaling.
  field_order=$(ffprobe -v error -select_streams v:0 \
    -show_entries stream=field_order -of default=noprint_wrappers=1:nokey=1 "$infile" 2>/dev/null | head -n1 || true)
  deint=""
  case "$field_order" in
    tt|bb|tb|bt) deint="yadif,"; echo "Deinterlace: yes ($field_order)" ;;
    *)           echo "Deinterlace: no" ;;
  esac

  # Normalize every video to 1920x1080 and a constant 30fps, then add overlays.
  # The fps=30 step gives all clips a uniform constant frame rate so the later
  # concat produces clean timestamps even when sources are mixed
  # (e.g. 29.97fps video + variable-frame-rate screen recordings).
  # -map keeps only the first video+audio (drops e.g. AVCHD PGS subtitles);
  # audio is re-encoded to AAC so non-MP4 codecs (AC3 from camcorders) work.
  ffmpeg -y -i "$infile" \
  -map 0:v:0 -map "0:a:0?" \
  -vf "${deint}${rotate_filter}scale='if(gt(a,16/9),1920,-2)':'if(gt(a,16/9),-2,1080)',pad=1920:1080:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=30,drawtext=fontfile=${FONT}:text='%{pts\:gmtime\:${unix_time}\:%Y-%m-%d %H\\\\\:%M\\\\\:%S}.%{eif\:mod(t*1000\,1000)\:d\:3} UTC':x=(w-text_w)/2:y=60:fontsize=36:fontcolor=white:box=1:boxcolor=black@0.6,drawtext=fontfile=${FONT}:text='Lat ${lat}, Lon ${lon}':x=(w-text_w)/2:y=110:fontsize=36:fontcolor=white:box=1:boxcolor=black@0.6" \
  -c:v libx265 \
  -tag:v hvc1 \
  -crf 21 \
  -preset medium \
  -c:a aac \
  -b:a 192k \
  "$outfile"
done

echo ""
echo "----------------------------------------"

# Collect every overlayed clip (this run plus any from earlier runs).
processed=(processed/ts_*.mp4(N))

if (( ${#processed[@]} == 0 )); then
  echo "No processed files to merge."
  exit 0
fi

if (( ${#processed[@]} == 1 )); then
  # A single clip has nothing to merge with; it is already the final video.
  echo "Only one processed clip; skipping merge."
  echo ""
  echo "Done. Final video: $(pwd)/${processed[1]}"
  exit 0
fi

echo "Creating merge list (chronological by $CSV)..."
# Order clips by their capture time from the CSV so a mixed set (e.g. phone
# videos + screen recordings) plays back in timeline order. Clips with no CSV
# time fall to the end in filename order.
python3 - "$CSV" processed > processed/list.txt <<'PY'
import sys, os, csv, glob
csv_path, pdir = sys.argv[1], sys.argv[2]
order = {}
if os.path.exists(csv_path):
    for row in csv.DictReader(open(csv_path)):
        stem = os.path.splitext(os.path.basename(row["filename"]))[0]
        u = row.get("unix_utc", "").strip()
        order[stem] = float(u) if u else None
def key(path):
    stem = os.path.splitext(os.path.basename(path)[3:])[0]  # strip 'ts_' prefix + ext
    u = order.get(stem)
    return (u is None, u if u is not None else 0.0, os.path.basename(path))
for f in sorted(glob.glob(os.path.join(pdir, "ts_*.mp4")), key=key):
    print(f"file '{os.path.basename(f)}'")
PY

echo "Merging videos -> processed/$MERGE_OUT ..."
cd processed
# Re-encode on merge instead of stream-copying. Copying HEVC clips into one
# MP4 is unreliable: with the hvc1 tag the parameter sets (VPS/SPS/PPS) live
# only in the container header, so the merged file keeps just the first clip's
# header and every other clip decodes into noise. A single re-encode produces
# one coherent stream with one valid header that plays everywhere.
ffmpeg -y \
-f concat \
-safe 0 \
-i list.txt \
-fps_mode cfr \
-r 30 \
-c:v libx265 \
-tag:v hvc1 \
-crf 21 \
-preset medium \
-video_track_timescale 30000 \
-c:a aac \
-b:a 192k \
-movflags +faststart \
"$MERGE_OUT"

echo ""
echo "Done. Final video: $(pwd)/$MERGE_OUT"
