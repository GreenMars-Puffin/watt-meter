# WattMeter

Lightweight native macOS menu bar power indicator built in Swift/AppKit/SwiftUI. Reads live `AppleSmartBattery`, USB-C port and per-process energy data directly from IOKit and libproc, with no helper process and no admin rights.

## What it shows

- **Menu bar (always visible):**
  - A battery graphic whose fill shows the level and whose colour shows the state: **green** charging, **orange** running on battery (red at 20% or below), **amber** plugged in but still draining, **teal** on AC and holding.
  - Two unlabelled wattages: power **in** from the adapter in green and power **out** (system load) in orange, stacked or inline, with optional battery percentage.
- **Click popover**, with a flow diagram (`Adapter → Mac ↔ Battery`) on top and four tabs:
  - **Live:** Watt In / Watt Out / Net Battery cards, a rolling sparkline, and totals since the charger was plugged in or unplugged (energy, peak, average).
  - **Charger:** whether Power Delivery was negotiated or the port fell back to 5 V, every voltage step the charger offers and the one in use, delivery against rating, port and plug orientation, voltage drop across the cable, what the app remembers about this charger (sessions, best and usual output, your own name for it), and the cable's rating read from its e-marker chip.
  - **Usage:** two lists with Now, 2-minute and 1-hour columns. *By hardware* splits whole-Mac power into Processor, Graphics, Memory, Screen backlight, Display engine, Storage and a remainder, and adds up to the whole-Mac figure. *By app* shows what is using the processor. Click any row for its 24-hour history window.
  - **Battery:** time to full or empty estimated from the measured rate, charge in mAh, health and temperature, plus a charge and drain history: one bar per session (charges rise from the level at plug-in to the highest level reached, drains fall from the level at unplug to the lowest), with full charges, partial charges, drains and the mAh the pack held each time it reported full as layers you can switch on and off. Click it for the Battery History window.
- **Battery History view:** every charge and drain on a time axis, over 24 hours, 3, 7, 30 or 90 days or the whole history. Scroll or drag the chart, or use the slider, to move back in time. Hover or click a session for its details (levels, duration, energy, drain rate, time to full, charger), a summary of the period (charges, time on battery, average drain rate, lowest level) and a sortable-by-time table with CSV export. The curve is the recorded battery level (a point at every 1% change), coloured by what was happening, not a line between plug events. Lid-closed periods are marked by a bar along the top, with the time the lid was shut and the drain rate while shut in the summary; they come from the live lid state plus the macOS power log for periods the Mac was asleep.
- **Detail window:** one window with a switcher at the top (or ⌘1 to ⌘4) between Live, Charger, Power Usage and Battery History (the same order as the popover tabs), opened from any tab of the popover.
- **Live view:** power in, power out and battery flow charted over 5 minutes to 24 hours, with the current session's totals and what the hardware is using right now.
- **Charger view:** the connected charger in full (what was negotiated, each profile it offers and what that profile could supply, cable rating), plus a library of every charger the app has seen: name it, see its best, usual and latest output and a health rating, review the charges made with it, and correct which charger a past charge used. macOS decides which profile is used; an app cannot change it.
- **Power Usage view:** every app seen in the last 24 hours, with a chart at 5-second resolution (5 min to 24 h ranges, scrub back in time, hover for exact values, CSV export).
- **Alerts** (banner in the popover plus a notification): charging stuck at 5 V, draining while plugged in, a charger delivering well below what it has done before, and a hot battery while charging.
- **Low battery warning:** on battery power, the whole screen (every screen) turns red when the level falls to 20%, again at 10% and again at 5%, with the level and the time left. It is meant to be impossible to miss or dismiss by reflex: it goes only when you press and hold anywhere on it (or hold the space bar) for 5 seconds, or when you plug in the charger. Plugging in arms it again. `Full-screen low battery warning` in the popover turns it off. To see it without running the battery down, launch with `WATTMETER_PREVIEW_LOW_BATTERY=15`.
- Style toggle (`Stacked` / `Inline`), `Show %`, `Start at Login`, `Alerts`, `Full-screen low battery warning`, and `Export CSV…` for the last 24 hours of readings.

## How the numbers are derived

- **Watt In**, **Watt Out** and **Net Battery** come from the Mac's sensor controller (SMC keys `PDTR`, `PSTR`, and `B0AV` × `B0AC`), which updates every reading. If those are unavailable the app falls back to the battery driver, which only refreshes about once a minute: Watt In from its telemetry, Net Battery from fuel-gauge volts × amps, and Watt Out as the difference. The driver's `SystemLoad` and `BatteryPower` fields are never used: `BatteryPower` reads negative while charging above roughly 33 W.
- **Per-app power** is each process's processor energy counter (`proc_pid_rusage`, `ri_energy_nj`), sampled every 5 seconds and grouped by app bundle. Only your own processes are readable without admin rights.
- **Component rows** (System processes, Memory, Graphics, Display engine, Neural engine, Camera, Video) come from the chip's energy counters through Apple's undocumented IOReport interface. "System processes" is the chip's processor total minus your own apps. If the counters are unavailable the app shows one combined row instead.
- **Screen backlight** and **Storage (SSD)** are SMC keys `PBLR` and `PNan`. Apple does not document SMC keys; these were identified by experiment on a MacBook Pro (M5): `PBLR` went from 0.2 W to 7.9 W as brightness went from 15% to 100% and whole-Mac power moved by the same amount, and `PNan` sat near 0 W idle and rose to about 2 W during large disk writes. Other models may differ.
- **Wi-Fi, losses & other** is the remainder: whole-Mac power minus every row above. It covers power-conversion losses inside the Mac, Wi-Fi, Bluetooth, speakers, keyboard light and ports. No sensor for these has been identified.
- **Cable details** come from the cable's e-marker reply. Cables without the chip are 3 A / 60 W by definition.
- **Port location** ("left rear" and so on) assumes MacBook Pro 14"/16" port numbering.

## Data

History lives in `~/Library/Application Support/WattMeter/`: `samples/` (hourly files, pruned after 24 hours), `chargers.json`, `battery-history.json`, `level-history.json` and `health.json`. If the app ever uses more than 30% of a processor core for two minutes it saves a profile of itself in `diagnostics/` (at most one a day) to help track down the cause. On first run the charge and drain history is seeded from the macOS power log (`pmset -g log`), which has levels and times but not capacity. Set `WATTMETER_DATA_DIR` to use another folder.

## Install

Download the latest `WattMeter-x.y.z.zip` from the [Releases page](https://github.com/GreenMars-Puffin/watt-meter/releases/latest), unzip it, drag `WattMeter.app` to Applications and open it. It is signed and notarised, so it opens without a security warning. It needs an Apple silicon Mac on macOS 14 or later.

From version 1.0.1 the app keeps itself up to date: it checks the Releases page a few times a day, and when a newer version appears it downloads it, confirms it is signed by GreenMars and notarised by Apple, replaces itself and relaunches. It waits if the popover or a window is open. "Update automatically" in the popover turns this off; the version text next to it checks on demand. Your history is kept across updates. Copies built from source never replace themselves; they only say a newer release exists.

## Build from source

Needs Apple's command-line developer tools (`xcode-select --install`).

```bash
./build.sh
open ~/Applications/WattMeter.app
```

## Publishing a release

For maintainers with the Developer ID certificate. Bump `VERSION`, commit, then:

```bash
./release.sh
```

It builds, signs with the hardened runtime, notarises with Apple, staples, and creates a GitHub release with the zip attached. The one-time setup is described at the top of the script. `scripts/make-icon.swift` regenerates the app icon.

## License

MIT. See [LICENSE](LICENSE).
