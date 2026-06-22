#!/bin/zsh
# Generate capture_times.csv for a folder of media (videos + images),
# recursing into subfolders. For each file it records the best capture
# timestamp (local + UTC + Unix), GPS, and the metadata tag it came from.
# Fields are left BLANK when a value cannot be found or is clearly invalid
# (e.g. an unset camcorder clock), with the raw value noted for manual fixing.
#
# Usage: generate_capture_times.sh [FOLDER]   (default: current folder)
set -e
setopt bare_glob_qual no_case_glob

folder="${1:-.}"
[[ -d "$folder" ]] || { echo "Not a folder: $folder"; exit 1 }

out="$folder/capture_times.csv"
meta=$(mktemp)
trap 'rm -f "$meta"' EXIT

# Pull capture/GPS tags for every media file (case-insensitive extensions).
exiftool -j -G1 -c "%.6f" -r -q -q \
  -ext mov -ext mp4 -ext m4v -ext mts -ext m2ts -ext avi \
  -ext heic -ext heif -ext jpg -ext jpeg -ext png -ext tif -ext tiff -ext dng \
  -FileName -MIMEType -UserComment \
  -Composite:SubSecDateTimeOriginal -ExifIFD:DateTimeOriginal -ExifIFD:OffsetTimeOriginal \
  -Keys:CreationDate -QuickTime:CreateDate -H264:DateTimeOriginal \
  -Composite:GPSLatitude -Composite:GPSLongitude \
  "$folder" > "$meta" || true

python3 - "$folder" "$meta" "$out" <<'PY'
import json, csv, sys, os, re
from datetime import datetime, timezone, timedelta

folder, meta_path, out = sys.argv[1], sys.argv[2], sys.argv[3]
data = json.load(open(meta_path)) if os.path.getsize(meta_path) else []

# Folder date (from a YYYYMMDD folder name) used to sanity-check timestamps.
m = re.search(r'(\d{4})(\d{2})(\d{2})', os.path.basename(os.path.abspath(folder)))
folder_date = datetime(int(m[1]), int(m[2]), int(m[3])).date() if m else None

def parse_dt(s):
    """Parse 'YYYY:MM:DD HH:MM:SS[.sss][+HH:MM]' -> (datetime, has_tz)."""
    if not s:
        return None, False
    g = re.match(r'\s*(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})(\.\d+)?\s*([+-]\d{2}:?\d{2})?', s)
    if not g:
        return None, False
    y, mo, d, h, mi, se = (int(g.group(i)) for i in range(1, 7))
    micro = int(round(float(g.group(7)) * 1e6)) if g.group(7) else 0
    try:
        base = datetime(y, mo, d, h, mi, se, micro)
    except ValueError:
        return None, False
    off = g.group(8)
    if off:
        off = off.replace(':', '')
        sign = 1 if off[0] == '+' else -1
        return base.replace(tzinfo=timezone(sign * timedelta(hours=int(off[1:3]), minutes=int(off[3:5])))), True
    return base, False

def gps_dec(v):
    if not v:
        return ''
    val, hemi = str(v).split()
    f = float(val)
    return f'{-f:.6f}' if hemi in ('S', 'W') else f'{f:.6f}'

def fmt_utc(dt):
    u = dt.astimezone(timezone.utc)
    s = u.strftime('%Y-%m-%dT%H:%M:%S')
    if u.microsecond:
        s += f'.{u.microsecond // 1000:03d}'
    return s + 'Z'

def choose(d, mime, base):
    """Return (dt, has_tz, utc_only, source_tag, note)."""
    sub = d.get('Composite:SubSecDateTimeOriginal')
    dto = d.get('ExifIFD:DateTimeOriginal')
    off = d.get('ExifIFD:OffsetTimeOriginal')
    keys_cd = d.get('Keys:CreationDate')
    qt_cd = d.get('QuickTime:CreateDate')
    h264 = d.get('H264:DateTimeOriginal')

    if mime.startswith('image/'):
        if sub:
            dt, tz = parse_dt(sub)
            if dt:
                return dt, tz, False, 'SubSecDateTimeOriginal', ''
        if dto:
            dt, tz = parse_dt((dto + off) if off else dto)
            if dt:
                return dt, tz, False, 'DateTimeOriginal', ''
        return None, False, False, '', 'no capture timestamp found'

    if h264 is not None:  # AVCHD / MTS camcorder
        dt, tz = parse_dt(h264)
        return dt, tz, False, 'H264:DateTimeOriginal', ''

    if keys_cd:  # iPhone QuickTime (local + offset)
        dt, tz = parse_dt(keys_cd)
        if dt:
            return dt, tz, False, 'CreationDate', ''
    if qt_cd:  # QuickTime container time is UTC
        dt, tz = parse_dt(qt_cd)
        if dt:
            return dt.replace(tzinfo=timezone.utc), True, True, 'CreateDate (QuickTime UTC)', 'local offset unknown'
    return None, False, False, '', 'no capture timestamp found'

rows = []
for d in data:
    src = d.get('SourceFile', '')
    rel = os.path.relpath(src, folder)
    parts = rel.split(os.sep)
    base = parts[-1]
    if 'processed' in parts or base.startswith(('._', 'ts_')) or base == 'merged_overlayed.mp4':
        continue

    mime = d.get('File:MIMEType') or d.get('MIMEType') or ''
    uc = d.get('ExifIFD:UserComment') or d.get('File:UserComment') or d.get('UserComment') or ''
    if mime.startswith('image/'):
        ftype = 'screenshot' if str(uc).strip().lower() == 'screenshot' else 'photo'
    elif mime.startswith('video/'):
        ftype = 'screenrecording' if base.lower().startswith('screenrecording') else 'video'
    else:
        ftype = 'unknown'

    dt, has_tz, utc_only, source_tag, note = choose(d, mime, base)

    # Sanity-check against the folder date; blank clearly-wrong clocks.
    if dt is not None and folder_date is not None and abs((dt.date() - folder_date).days) > 3:
        note = f'embedded date {dt.date().isoformat()} differs from folder date; blank for manual fix (source {source_tag})'
        dt, source_tag = None, 'manual'

    local = utc = unix = ''
    if dt is not None:
        if utc_only:
            utc, unix = fmt_utc(dt), str(int(dt.timestamp()))
        elif has_tz:
            local, utc, unix = dt.isoformat(), fmt_utc(dt), str(int(dt.timestamp()))
        else:
            local = dt.isoformat()  # naive local; UTC unknown -> left blank
            if not note:
                note = 'local time only (no timezone in metadata); UTC left blank'
    if source_tag and source_tag != 'manual' and not local and not utc:
        source_tag = ''

    rows.append({
        'filename': rel,
        'type': ftype,
        'capture_time_local': local,
        'capture_time_utc': utc,
        'unix_utc': unix,
        'latitude': gps_dec(d.get('Composite:GPSLatitude', '')),
        'longitude': gps_dec(d.get('Composite:GPSLongitude', '')),
        'source_tag': source_tag,
        'notes': note,
    })

# Timed rows first (chronological), then blanks, all tie-broken by filename.
rows.sort(key=lambda r: (
    not (r['capture_time_utc'] or r['capture_time_local']),
    r['capture_time_utc'] or r['capture_time_local'],
    r['filename'],
))

cols = ['filename', 'type', 'capture_time_local', 'capture_time_utc', 'unix_utc',
        'latitude', 'longitude', 'source_tag', 'notes']
with open(out, 'w', newline='') as f:
    w = csv.DictWriter(f, fieldnames=cols)
    w.writeheader()
    w.writerows(rows)

timed = sum(1 for r in rows if r['capture_time_utc'] or r['capture_time_local'])
print(f"{out}: {len(rows)} files, {timed} with a timestamp, {len(rows) - timed} blank")
PY
