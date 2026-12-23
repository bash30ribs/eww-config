#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/eww-cal-state"

read_ym() {
  vy=""
  vm=""
  if [[ -r "$STATE_FILE" ]]; then
    read -r vy vm < "$STATE_FILE" || true
  fi
  if [[ ! "$vy" =~ ^[0-9]{4}$ || ! "$vm" =~ ^([1-9]|1[0-2])$ ]]; then
    vy=$(date +%Y)
    vm=$(date +%-m)
  fi
}

write_ym() {
  local vy="$1" vm="$2" tmp
  tmp=$(mktemp "${STATE_FILE}.XXXXXX")
  printf '%s %s\n' "$vy" "$vm" > "$tmp"
  mv -f "$tmp" "$STATE_FILE"
}

render_json() {
  local vy="$1" vm="$2"
  python3 - "$vy" "$vm" <<'PY'
import calendar, datetime, json, sys
vy, vm = int(sys.argv[1]), int(sys.argv[2])
today = datetime.date.today()
cal = calendar.Calendar(firstweekday=6)  # Sunday first
weeks_raw = cal.monthdatescalendar(vy, vm)
while len(weeks_raw) < 6:
    last = weeks_raw[-1][-1]
    weeks_raw.append([last + datetime.timedelta(days=i + 1) for i in range(7)])
weeks = []
for row in weeks_raw[:6]:
    cells = []
    for d in row:
        cells.append({
            "day": d.day,
            "year": d.year,
            "month": d.month,
            "in_month": (d.year == vy and d.month == vm),
            "weekend": d.weekday() in (5, 6),
            "today": d == today,
        })
    weeks.append(cells)

doy = today.timetuple().tm_yday
days_in_year = 366 if calendar.isleap(today.year) else 365
days_left = max(0, days_in_year - doy)
year_pct = round(((doy - 1) / days_in_year) * 100)
month_label = datetime.date(vy, vm, 1).strftime("%B %Y")
print(json.dumps({
    "year": vy,
    "month": vm,
    "month_label": month_label,
    "today_weekday": today.strftime("%A").upper(),
    "today_day_num": str(today.day),
    "today_month": today.strftime("%B"),
    "today_year": str(today.year),
    "today_date": today.strftime("%B %-d"),
    "is_current": (vy == today.year and vm == today.month),
    "week_num": f"W{today.isocalendar()[1]:02d}",
    "day_of_year": doy,
    "days_left_label": "1 day left" if days_left == 1 else f"{days_left} days left",
    "year_pct": year_pct,
    "weeks": weeks,
}))
PY
}

cmd="${1:-get}"
case "$cmd" in
  get)
    read_ym
    render_json "$vy" "$vm"
    ;;
  today)
    vy=$(date +%Y)
    vm=$(date +%-m)
    write_ym "$vy" "$vm"
    eww_cmd update cal_data="$(render_json "$vy" "$vm")"
    ;;
  prev|next)
    read_ym
    if [[ "$cmd" == "prev" ]]; then
      vm=$(( vm - 1 ))
      if (( vm < 1 )); then vm=12; vy=$(( vy - 1 )); fi
    else
      vm=$(( vm + 1 ))
      if (( vm > 12 )); then vm=1; vy=$(( vy + 1 )); fi
    fi
    write_ym "$vy" "$vm"
    eww_cmd update cal_data="$(render_json "$vy" "$vm")"
    ;;
  jump)
    vy="${2:-$(date +%Y)}"
    vm="${3:-$(date +%-m)}"
    if [[ ! "$vy" =~ ^[0-9]{4}$ || ! "$vm" =~ ^([1-9]|1[0-2])$ ]]; then
      vy=$(date +%Y)
      vm=$(date +%-m)
    fi
    write_ym "$vy" "$vm"
    eww_cmd update cal_data="$(render_json "$vy" "$vm")"
    ;;
esac
