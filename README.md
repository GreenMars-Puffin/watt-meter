# WattMeter

Lightweight native macOS menu bar power indicator built in Swift/AppKit/SwiftUI. Reads live `AppleSmartBattery`, USB-C port and per-process energy data directly from IOKit and libproc, with no helper process and no admin rights.

## What it shows

- **Menu bar (always visible):**
  - Adaptive battery graphic with live level fill and directional flow arrow:
    - **Green + up arrow:** charging (net power flowing into battery)
    - **Orange/red + down arrow:** draining on battery
    - **Red + bolt + down arrow:** plugged in, but system load exceeds adapter power so battery is still draining
    - **Teal + steady bar:** on AC and holding (net battery flow ~0 W)
  - Live **IN** (adapter power) and **OUT** (system load) wattages in compact stacked or inline format, with optional battery percentage.
- **Click popover**, with a flow diagram (`Adapter → Mac ↔ Battery`) on top and four tabs:
  - **Live:** Watt In / Watt Out / Net Battery cards, a rolling sparkline, and totals since the charger was plugged in or unplugged (energy, peak, average).
  - **Charger:** whether Power Delivery was negotiated or the port fell back to 5 V, every voltage step the charger offers and the one in use, delivery against rating, port and plug orientation, voltage drop across the cable, what the app remembers about this charger (sessions, best and usual output, your own name for it), and the cable's rating read from its e-marker chip.
  - **Apps:** power by app right now and averaged over the last hour. Click an app for its 24-hour history window.
  - **Battery:** time to full or empty estimated from the measured rate, charge in mAh, health, temperature, and full-charge capacity recorded once a day.
- **App Power window:** every app seen in the last 24 hours, with a chart at 5-second resolution (5 min to 24 h ranges, scrub back in time, hover for exact values, CSV export).
- **Alerts** (banner in the popover plus a notification): charging stuck at 5 V, draining while plugged in, a charger delivering well below what it has done before, and a hot battery while charging.
- Style toggle (`Stacked` / `Inline`), `Show %`, `Start at Login`, `Alerts`, and `Export CSV…` for the last 24 hours of readings.

## How the numbers are derived

- **Watt In** is the adapter power the Mac measures at its input.
- **Net Battery** is battery volts × amps from the fuel gauge.
- **Watt Out** is Watt In minus Net Battery, so it includes charging losses. The `SystemLoad` and `BatteryPower` telemetry fields are not used: `BatteryPower` reads negative while charging on some Macs.
- **Per-app power** is each process's processor energy counter (`proc_pid_rusage`, `ri_energy_nj`), sampled every 5 seconds and grouped by app bundle. Only your own processes are readable without admin rights.
- **Component rows** (System processes, Memory, Graphics, Display engine, Neural engine, Camera, Video) come from the chip's energy counters through Apple's undocumented IOReport interface. "System processes" is the chip's processor total minus your own apps. What nothing measures (screen backlight, Wi-Fi, storage, speakers, charging losses) is the remainder, "Backlight, radios & other". If the counters are unavailable the app shows one combined row instead.
- **Cable details** come from the cable's e-marker reply. Cables without the chip are 3 A / 60 W by definition.
- **Port location** ("left rear" and so on) assumes MacBook Pro 14"/16" port numbering.

## Data

History lives in `~/Library/Application Support/WattMeter/`: `samples/` (hourly files, pruned after 24 hours), `chargers.json` and `health.json`. Set `WATTMETER_DATA_DIR` to use another folder.

## Build & Install

```bash
./build.sh
open ~/Applications/WattMeter.app
```

## License

MIT. See [LICENSE](LICENSE).
