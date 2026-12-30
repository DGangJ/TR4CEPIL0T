# Changelog

## v1.4.0 — TR4CE Locator
- New radio tool **TR4CE Locator** (SYS > Tools): finds a lost quad by the strength of its ELRS signal, no GPS needed.
  Shows the signal on a fan in front of you, the trend over 3 s (`CLOSER` / `AWAY`), the peak of the search, LQ, RSSI
  and SNR, with beeps that get faster and higher as you get closer. ENTER resets the peak.
- With a weak signal (under 45 %) the quad only lights up when the sweep reaches it, on alternating sides: a reminder
  that the reading is uncertain. RSSI has no direction.
- The tool is in all five EdgeTX packs, with a layout for each screen size (480x320, 480x272, 320x240, 800x480).
- TPSim: the `USB CHG %` label no longer runs into `FLIGHTS` while the radio is charging (it now reads `CHG %`).
- Custom colours are decoded correctly whatever flags the EdgeTX version stores with them.

## v1.3.0 — TR4CE Sim
- **TPSim** reworked: a pixel 3D quad in the middle follows the sticks (angle style: 78 degrees of roll and 90 of yaw,
  60 degree dive at full forward stick; option `Acro` for rate mode with free flips and rolls), with small stick
  trails and the exact axis values on each side. Top and bottom bars unchanged (RF state, session, flights,
  radio battery, arm state, virtual pack timer, date and time). TPTrails stays as it is for real flights.
- TPSim now has 6 options (EdgeTX 2.11+).
- `SAFE` in TPSim drawn in a lighter grey, readable in sunlight.
- TPSim drawing loops tuned to stay well under the EdgeTX Lua instruction limit (no `CPU limit` with the sticks in a corner).

## v1.2.0 — TR4CE Finder
- New **TPTrace** widget (page 3): GPS track of the last 3 flights, live map while armed, flight summary after a
  landing, and a **crash finder** with distance/direction from home and a QR code to Google Maps after a
  telemetry loss. Tracks saved on the SD card; tap in full screen for the older flights.
- The crash finder waits for 5 s without telemetry: short dropouts keep recording (`NO TELEMETRY`), and a flight
  whose link comes back within 30 s goes on and is saved once.
- Track drawn as a line that animates from home to the landing spot (a small pixel quad flies the path);
  the last seconds of the flight are brighter.
- Heavy work (saving, map projection, QR encoding) split over many refreshes: no Lua CPU limit at the end of a flight.
- Test mode: `WIDGETS/TPTRACE/simtest.txt` (`lost`, `disarm` or `glitch`) fakes a flight for every widget, no drone needed.
- Design revisions from the 2026-11 design audit (all packs): alarm values in solid blocks, readable stale
  values after a telemetry loss, `ARMED` tag next to the flight mode, satellites as a normal value (amber below 6),
  visible tracks for inactive switch positions.
- `TrailCol` fixed on EdgeTX 2.11 (the colour picker value was read wrongly: an orange trail showed blue);
  the stick dot now stays ice white and only the trail takes the chosen colour.
- Faster dot-matrix text (cached glyphs and widths).

## Ethos 1.2.0 (beta)
- Ethos brought up to v1.2: new **TPTrace** widget (page 3) with GPS track of the last 3 flights, live map,
  flight summary and crash finder with QR code; tracks saved in `scripts/tr4ce/track1..3.txt`.
- Recording runs in a background task (`system.registerTask`), so it goes on while another page is shown.
- Test mode from the TPTrace settings (Lost / Disarm / Glitch) or `scripts/tr4ce/simtest.txt`.
- Design revisions from the 2026-11 audit: alarm blocks, readable stale values, `ARMED` tag, satellites as a
  normal value (amber below 6), visible tracks for inactive switch positions, amber step for the radio battery.
- The stick dot stays ice white; only the trail takes the chosen colour.
- Ethos PC mock: files, background tasks, circles/triangles and the test mode flight.

## v1.1.0 — Global EdgeTX packs
- New packs for every landscape EdgeTX colour screen: `TR4CEPIL0T_EdgeTX_480x320`, `_480x272`, `_320x240`, `_800x480`
  (same widgets, splash and theme for each size, sounds, no LED effects).
- `TR4CEPIL0T_TX15` stays the optimised pack with the gimbal LED effects.
- Page 2: switches and their number of positions read from the radio switch list; switches set to "None" hidden;
  more pot/slider names (P1-P3, 6POS, SL1/SL2).
- Layout: dot size capped for 800x480 screens; page 2 switch tiles scale with the screen; TPSim fits 320x240.
- Theme backgrounds generated for every resolution; splash sized for 800x480.
- EdgeTX API mock (`tools/edgetx_mock`) to run the real widgets on a PC at every resolution.

## Ethos 0.9.0 (beta)
- New FrSky Ethos pack for the X18RS (800x480, scales to other screens): TPTrails and TPInputs widgets.
- Sticks, pots, switches and function switches read from the radio with their own names.
- Automatic CRSF/ELRS sensor detection with optional manual choice; last GPS position saved.
- PC preview tool (Ethos API mock) and Lua 5.4 syntax check in the build.

## v1.0.0 — first public release
- Public TR4CEPIL0T pack for the RadioMaster TX15 / TX15 Max.
- GPL-3.0 licence, Ko-fi support link, version and credits in every widget header and in the pack README.txt.
- Public README with screenshots; development notes moved to docs/DEVELOPMENT.md.
- Theme screenshot updated to the current page 1 layout.

## 2026-11-19
- New TPSim widget for a "Sim Mode" model: RF state, session, flights, virtual pack timer, trails with axis values.
- Focus on the public TR4CEPIL0T_TX15 pack (DEFAULT_BUILD); other variants archived.
- Alternative splash images (iBass&FPV, Squadding Quads) in IMAGES/SPLASH/.
- Page 1 bottom: GPS block in the centre (sats / coordinates / GPS LAST / GPS SAVED / NO GPS), last fix saved to the SD card.
- Date moved next to the time (small, accent colour); automatic flight timer and tap cycle time -> T1 -> T2.
- Satellite count, date, T1/T2 tags and GPS LAST use the project accent orange (255,84,40).

## 2026-11-18 — project packaged
- Single source tree + `build_all.py` / `config.py` building the 4 variants (public, iBass&FPV, Squadding Quads TX15 and PA01).
- TR4CEPIL0T splash for every variant (word centred, trail on the left), brand line per variant.
- `TrailCol` widget option (trail colour); trail length fixed at 24 to stay within 5 options.
- LED colour variants: 9 effects x 10 colours on the TX15 packs.
- Theme EDIT colour set to 255,20,0 (orange variants).
- All comments and notes in English.

## 2026-11-17
- Widgets `Accent` option first; `StickMode` renamed from `Mode`; trails widget limited to 5 options.
- FlySky PA01 support: compact layout for 320x240, automatic 3-position switch detection.
- Squadding Quads red repack.
- LED effects confirmed on the TX15 Max: 10 LEDs per ring, mirrored geometry; iStick, iScan, iLevel, iArm added.
- TRON-style sound pack, EdgeTX theme, shutdown image.
- Page 2 (inputs): ROLL/PITCH/THR/YAW, 2-position switch display, extra telemetry instead of channels.
- USB charging indicator (voltage heuristic), bigger trail dots, faint crosshair.
- Page 1 redesign: telemetry top bar, flight mode, date and time; grid / alerts / lost extras.
- Fixed "CPU limit" errors and texture artefacts (plain shapes, no textures, caching).
