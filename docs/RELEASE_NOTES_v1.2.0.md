# TR4CEPIL0T v1.2.0 — TR4CE Finder

Lost a quad in the bush? The new **TRACE page** shows where it went down.

## What's new
- **TPTrace widget (page 3):** GPS track of your last 3 flights, a live map while armed and a flight summary after
  each landing (flight time, distance flown, max distance from home, landing spot).
- **Crash finder:** when the link drops while armed, the page shows the distance and direction from home, the
  last coordinates and a **QR code**: scan it with your phone to open the spot in Google Maps.
  Short telemetry dropouts (under 5 s) do not trigger it: the flight keeps recording, and if the link comes back
  within 30 s the same flight simply goes on.
- The track draws itself from home to the last position, with a small pixel quad flying the path.
- Tracks survive a radio restart; tap in widget full screen mode to see the older flights.
- **Test it without flying:** put `WIDGETS/TPTRACE/simtest.txt` with the word `lost`, `disarm` or `glitch` on the SD card
  and restart: the widgets fake a full flight.
- Design revisions on every page (clearer alarms, readable values after a telemetry loss, `ARMED` tag).
- Fixed: the `TrailCol` option showed the wrong colour on EdgeTX 2.11. The stick dot now stays ice white.

## Which pack?
| Pack | Radios |
|---|---|
| `TR4CEPIL0T_TX15.zip` | RadioMaster TX15 / TX15 Max (optimised, with gimbal LED effects) |
| `TR4CEPIL0T_EdgeTX_480x320.zip` | RadioMaster GX15, Jumper T15 / T15 Pro / T15-H7 / T22, Flysky PL18 / PL18EV / PL18U / ST16 |
| `TR4CEPIL0T_EdgeTX_480x272.zip` | RadioMaster TX16S / MkII, HelloRadioSky V15 / V16, Jumper T16 / T18 / T18H7, FrSky X10 / X12S, iFlight Commando 14, Fatfish F16, Senduwing H17 |
| `TR4CEPIL0T_EdgeTX_320x240.zip` | Flysky PA01, HelloRadioSky V12 |
| `TR4CEPIL0T_EdgeTX_800x480.zip` | RadioMaster TX16S MK3 |

Set up: add a third screen (Full screen 1x1, top bar off) with the `TPTrace` widget. Needs a GPS on the drone
and Betaflight/INAV telemetry. Requires EdgeTX 2.11 or newer. The TRACE page was tested on a TX15 (with the
built-in test mode); other screen sizes were checked on a PC simulation, so reports are welcome in Issues.
The Ethos pack stays at 0.9.0 beta for now.

If you enjoy it, you can support the project on [Ko-fi](https://ko-fi.com/tr4cepil0t). ☕
