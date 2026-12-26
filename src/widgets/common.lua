-- design generation: 1 = v1.1 look, 2 = audit revisions of 2026-11 (alarm blocks, readable stale values,
-- ARMED tag, switch tracks). Set by build_all.py from the variant ("design" key); DATE_DM = day.month date.
local DESIGN = 1
local DATE_DM = false

local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end

-- ---------------------------------------------------------------- colours
local BG       = lcd.RGB(0, 0, 0)
local ORANGE   = lcd.RGB(255, 28, 40)    -- main colour
local AMBER    = lcd.RGB(255, 210, 0)    -- warning colour
local RED      = lcd.RGB(255, 50, 50)
local ACCENT_DEFAULT = ORANGE   -- default accent colour (change it in Widget Settings > Accent)
local LABEL    = lcd.RGB(120, 140, 150)
local VALUE    = lcd.RGB(170, 200, 210)
local DIMVAL   = lcd.RGB(70, 80, 85)
local HEAD     = lcd.RGB(210, 240, 245)
local CENTER   = lcd.RGB(45, 55, 60)
local GRID     = lcd.RGB(24, 30, 33)
local SEP      = lcd.RGB(35, 42, 46)
local STALE    = lcd.RGB(100, 114, 120)  -- design 2: last known values after telemetry loss (4.2:1 on black)
local SWTRACK  = lcd.RGB(60, 72, 78)     -- design 2: inactive switch positions (2.2:1, visible track)

local ONALARM  = BG                      -- dots inside a red alarm block
local CROSS    = lcd.RGB(36, 44, 48)     -- crosshair of the stick views
local GREEN    = lcd.RGB(80, 220, 120)   -- RF off (TPSim)
local LOSTLINE = lcd.RGB(130, 55, 35)    -- home to crash line (TPTrace)
local WARNTXT  = AMBER                   -- warning colour for small text (AMBER itself only as a block on paper)
local VIVID    = ORANGE                  -- accent for big dots and shapes (on paper: brighter than the text accent)
local LIGHT    = false                   -- light palette in use (see themeSync)

-- default trail colour (cyan) and conversion of an EdgeTX colour to R, G, B
local TRAIL_DEFAULT = lcd.RGB(130, 200, 210)
-- EdgeTX stores colours as RGB565 in the upper half of the value (bits 17-32)
-- r, g, b of a COLOR widget option. EdgeTX versions pass it in different forms: RGB565 in the high 16 bits
-- (lcd.RGB style flags) or plain RGB888 (0xRRGGBB, EdgeTX 2.11 colour picker). Each reading is checked by
-- encoding it again with lcd.RGB; when neither matches, a value whose high half is small is read as RGB888.
local function rgbOf(c)
  if type(c) ~= "number" then return 130, 200, 210 end
  local r8, g8, b8 = math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256
  local v = math.floor(c / 65536) % 65536
  local r5 = math.floor(math.floor(v / 2048) % 32 * 255 / 31 + 0.5)
  local g6 = math.floor(math.floor(v / 32) % 64 * 255 / 63 + 0.5)
  local b5 = math.floor(v % 32 * 255 / 31 + 0.5)
  -- 24 bits or fewer = RGB888; anything above (or negative: 32-bit integers on the radio) carries RGB565 on top.
  -- No comparison with the full value: its low 16 bits hold flags that differ between EdgeTX versions.
  if c < 0 or c >= 16777216 then return r5, g6, b5 end
  if v ~= 0 and lcd.RGB(r5, g6, b5) == c then return r5, g6, b5 end
  if lcd.RGB(r8, g8, b8) == c then return r8, g8, b8 end
  if c < 16777216 or v < 256 then return r8, g8, b8 end
  return r5, g6, b5
end

-- trail shades, from newest (1) to oldest (n), based on colour r, g, b
local function makeShades(n, r, g, b)
  r, g, b = r or 130, g or 200, b or 210
  local t = {}
  if LIGHT then                          -- fades into the paper; linear, so the tail stays visible in sunlight
    for i = 1, n do
      local k = 1 - (i - 1) / math.max(1, n - 1)
      t[i] = lcd.RGB(math.floor(211 + (r - 211) * k), math.floor(222 + (g - 222) * k), math.floor(225 + (b - 225) * k))
    end
    return t
  end
  for i = 1, n do
    local k = 1 - (i - 1) / math.max(1, n - 1)
    k = k * k
    t[i] = lcd.RGB(math.floor(14 + (r - 14) * k), math.floor(16 + (g - 16) * k), math.floor(18 + (b - 18) * k))
  end
  return t
end

-- ---------------------------------------------------------------- light palette
-- The widgets follow the EdgeTX theme: when its page background (SECONDARY3) is exactly the paper colour of the
-- "TR4CEPIL0T Light" theme they switch to ink on paper; with any other theme they keep the black look.
local PAPER = lcd.RGB(238, 244, 245)
local DARKPAL = { BG, AMBER, RED, LABEL, VALUE, DIMVAL, HEAD, CENTER, GRID, SEP, STALE, SWTRACK, CROSS, GREEN, LOSTLINE, BG }
local LIGHTPAL = nil
local function setPalette(light)
  if light and not LIGHTPAL then
    local c = lcd.RGB
    LIGHTPAL = { PAPER, c(138, 82, 0), c(200, 16, 46), c(74, 87, 93), c(31, 35, 38), c(138, 151, 156), c(11, 12, 14),
                 c(138, 151, 156), c(195, 206, 209), c(147, 160, 165), c(95, 109, 115), c(159, 172, 177),
                 c(178, 190, 194), c(11, 107, 51), c(201, 138, 120), c(255, 255, 255) }
  end
  LIGHT = light
  local p = light and LIGHTPAL or DARKPAL
  BG, WARNTXT, RED, LABEL, VALUE, DIMVAL, HEAD, CENTER = p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8]
  GRID, SEP, STALE, SWTRACK, CROSS, GREEN, LOSTLINE, ONALARM = p[9], p[10], p[11], p[12], p[13], p[14], p[15], p[16]
end

-- true when the active theme is the light one (lcd.getColor returns RGB565 in the high 16 bits, like lcd.RGB)
local function themeLight()
  if not (lcd.getColor and COLOR_THEME_SECONDARY3) then return false end
  local c = lcd.getColor(COLOR_THEME_SECONDARY3)
  if type(c) ~= "number" then return false end
  return math.floor(c / 65536) % 65536 == math.floor(PAPER / 65536) % 65536 or c == 0xEEF4F5
end

-- r, g, b darkened (same hue) until its luminance is under maxL: 0.158 = 4.5:1 on the paper (text, default),
-- 0.263 = 3:1 (big dots and shapes). Dark colours come back unchanged.
local function inkRGB(r, g, b, maxL)
  maxL = maxL or 0.158
  local function lum(v) v = v / 255; return (v <= 0.03928) and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
  local k = 1
  while k > 0.1 and 0.2126 * lum(r * k) + 0.7152 * lum(g * k) + 0.0722 * lum(b * k) > maxL do k = k - 0.03 end
  return math.floor(r * k), math.floor(g * k), math.floor(b * k)
end

-- call at the start of refresh(): follows the theme and sets the accent (its ink version on paper).
-- Returns true when the palette differs from the one this widget last used (cached trail shades must be rebuilt).
local INK_SRC, INK, INK_BIG = nil, nil, nil
local function themeSync(widget, o)
  local light = themeLight()
  if light ~= LIGHT then setPalette(light) end
  local acc = (type(o.Accent) == "number") and o.Accent or ACCENT_DEFAULT
  if light then
    if INK_SRC ~= acc then
      local r, g, b = rgbOf(acc)
      INK_SRC, INK, INK_BIG = acc, lcd.RGB(inkRGB(r, g, b)), lcd.RGB(inkRGB(r, g, b, 0.263))
    end
    ORANGE, VIVID = INK, INK_BIG
  else
    ORANGE, VIVID = acc, acc
  end
  local changed = widget.light ~= light
  widget.light = light
  return changed
end

-- stick trail shades for the current palette
local function trailShades(widget, n)
  local r, g, b = rgbOf(widget.options.TrailCol or TRAIL_DEFAULT)
  if LIGHT then
    if r > 120 and r < 140 and g > 190 and g < 210 and b > 200 and b < 220 then r, g, b = 14, 100, 116   -- default cyan: its own ink
    else r, g, b = inkRGB(r, g, b) end
  end
  widget.shades = makeShades(n, r, g, b)
  widget.light = LIGHT
  widget.headCol = HEAD                 -- the stick dot never takes the trail colour
end

-- ---------------------------------------------------------------- 3x5 dot-matrix font
local RAW = {
  ["0"] = { "111", "101", "101", "101", "111" }, ["1"] = { "010", "110", "010", "010", "111" },
  ["2"] = { "111", "001", "111", "100", "111" }, ["3"] = { "111", "001", "111", "001", "111" },
  ["4"] = { "101", "101", "111", "001", "001" }, ["5"] = { "111", "100", "111", "001", "111" },
  ["6"] = { "111", "100", "111", "101", "111" }, ["7"] = { "111", "001", "001", "001", "001" },
  ["8"] = { "111", "101", "111", "101", "111" }, ["9"] = { "111", "101", "111", "001", "111" },
  A = { "010", "101", "111", "101", "101" }, B = { "110", "101", "110", "101", "110" },
  C = { "011", "100", "100", "100", "011" }, D = { "110", "101", "101", "101", "110" },
  E = { "111", "100", "110", "100", "111" }, F = { "111", "100", "110", "100", "100" },
  G = { "011", "100", "101", "101", "011" }, H = { "101", "101", "111", "101", "101" },
  I = { "111", "010", "010", "010", "111" }, J = { "001", "001", "001", "101", "010" },
  K = { "101", "101", "110", "101", "101" }, L = { "100", "100", "100", "100", "111" },
  M = { "101", "111", "111", "101", "101" }, N = { "110", "101", "101", "101", "101" },
  O = { "010", "101", "101", "101", "010" }, P = { "110", "101", "110", "100", "100" },
  Q = { "010", "101", "101", "110", "011" }, R = { "110", "101", "110", "101", "101" },
  S = { "011", "100", "010", "001", "110" }, T = { "111", "010", "010", "010", "010" },
  U = { "101", "101", "101", "101", "111" }, V = { "101", "101", "101", "101", "010" },
  W = { "101", "101", "111", "111", "101" }, X = { "101", "101", "010", "101", "101" },
  Y = { "101", "101", "010", "010", "010" }, Z = { "111", "001", "010", "100", "111" },
  ["-"] = { "000", "000", "111", "000", "000" }, ["%"] = { "101", "001", "010", "100", "101" },
  ["*"] = { "000", "101", "010", "101", "000" }, ['"'] = { "101", "101", "000", "000", "000" },
  ["/"] = { "001", "001", "010", "100", "100" }, ["+"] = { "000", "010", "111", "010", "000" },
  [" "] = { "00", "00", "00", "00", "00" },
  [":"] = { "0", "1", "0", "1", "0" }, ["."] = { "0", "0", "0", "0", "1" },
  ["#"] = { "011", "110", "111", "011", "110" },   -- lightning bolt (charging)
  ["!"] = { "1", "1", "1", "0", "1" }, ["'"] = { "1", "1", "0", "0", "0" },
}
local GLYPH = {}
for ch, rows in pairs(RAW) do
  local pts = {}
  for y = 1, 5 do
    local r = rows[y]
    for x = 1, #r do
      if string.sub(r, x, x) == "1" then pts[#pts + 1] = x - 1; pts[#pts + 1] = y - 1 end
    end
  end
  GLYPH[ch] = { w = #rows[1], pts = pts }
end
local SPACE = GLYPH[" "]

-- width in pixels of a dot-matrix string (remembered per string and pitch; the cache is reset when it grows)
local WIDTHS, NWIDTHS = {}, 0
local function dotWidth(s, g)
  local key = s .. "|" .. g
  local w = WIDTHS[key]
  if w then return w end
  w = 0
  for i = 1, #s do w = w + ((GLYPH[string.sub(s, i, i)] or SPACE).w + 1) * g end
  w = math.max(0, w - g)
  if NWIDTHS > 200 then WIDTHS, NWIDTHS = {}, 0 end
  WIDTHS[key], NWIDTHS = w, NWIDTHS + 1
  return w
end

-- glyph dot offsets already multiplied by the pitch, cached per pitch: fewer Lua instructions per dot
-- (at most SCALE_NEW new glyphs per refresh, so the first frames do not cost more than the others)
local SCALED = {}
local SCALE_NEW = 6
local function dotText(s, x, y, g, d, col)
  local sc = SCALED[g]
  if not sc then sc = {}; SCALED[g] = sc end
  local fr = lcd.drawFilledRectangle
  local cx = x
  for i = 1, #s do
    local ch = string.sub(s, i, i)
    local c = GLYPH[ch] or SPACE
    local p = sc[ch]
    if not p and SCALE_NEW > 0 then
      SCALE_NEW = SCALE_NEW - 1
      p = {}
      for k = 1, #c.pts do p[k] = c.pts[k] * g end
      sc[ch] = p
    end
    if p then
      for k = 1, #p, 2 do fr(cx + p[k], y + p[k + 1], d, d, col) end
    else
      local q = c.pts
      for k = 1, #q, 2 do fr(cx + q[k] * g, y + q[k + 1] * g, d, d, col) end
    end
    cx = cx + (c.w + 1) * g
  end
end

-- ---------------------------------------------------------------- data reading
local MODES = {
  { "rud", "ele", "ail", "thr" },
  { "rud", "thr", "ail", "ele" },
  { "ail", "ele", "rud", "thr" },
  { "ail", "thr", "rud", "ele" },
}

local function stick(name)
  local v = getValue(name)
  if type(v) ~= "number" then return 0 end
  return clamp(v / 1024, -1, 1)
end

-- telemetry value + whether it is still arriving
local SIMTEL = nil   -- test mode hook: set by the TRACE module when simtest.txt is on the SD card
local function readTel(name)
  if SIMTEL then return SIMTEL(name) end
  if getSourceValue then
    local v, cur = getSourceValue(name)
    if v == nil then return nil, false end
    return v, cur ~= false
  end
  local v = getValue(name)
  if v == nil or v == 0 then return nil, false end
  return v, true
end
--@SIMTEL@

local battMin, battMax
local function txBattPct()
  if battMin == nil then
    local g = getGeneralSettings and getGeneralSettings()
    battMin = (g and g.battMin) or 6.6
    battMax = (g and g.battMax) or 8.4
    if battMax <= battMin then battMax = battMin + 1 end
  end
  local v = getValue("tx-voltage")
  if type(v) ~= "number" or v <= 0 then return nil end
  return clamp(math.floor((v - battMin) / (battMax - battMin) * 100 + 0.5), 0, 100), v
end

-- USB charging: EdgeTX does not expose this to Lua, so it is inferred from the battery voltage.
-- Samples every 5 s over 2 min: turns on when the voltage keeps rising,
-- turns off when it drops again (cable removed).
local CHG = { buf = {}, n = 0, last = -1000, on = false }
local CHG_N = 24
local function charging(v)
  local now = getTime()
  if now - CHG.last >= 500 then
    CHG.last = now
    CHG.n = CHG.n % CHG_N + 1
    CHG.buf[CHG.n] = v
    local mn, mx = v, v
    for i = 1, CHG_N do
      local b = CHG.buf[i]
      if b then
        if b < mn then mn = b end
        if b > mx then mx = b end
      end
    end
    local prev = CHG.buf[(CHG.n - 7) % CHG_N + 1]   -- ~30 s earlier
    if not CHG.on then
      if v - mn >= 0.06 and prev and v >= prev + 0.02 then CHG.on = true end
    elseif v < mx - 0.03 then
      CHG.on = false
      CHG.buf, CHG.n = { v }, 1
    end
  end
  return CHG.on
end

local function modelName()
  local info = model.getInfo and model.getInfo()
  local n = (info and info.name) or ""
  if n == "" then n = "MODEL" end
  return string.upper(n)
end

local function clockText()
  local dt = getDateTime and getDateTime()
  if not dt then return "--:--" end
  return string.format("%02d:%02d", dt.hour, dt.min)
end

local function dateText()
  local dt = getDateTime and getDateTime()
  if not dt then return "--.--" end
  if DATE_DM then return string.format("%02d.%02d", dt.day, dt.mon) end
  return string.format("%02d.%02d", dt.mon, dt.day)
end

-- flight mode: FM sensor (Betaflight/INAV via CRSF) or, without it, the radio flight mode
-- Betaflight appends "*" while disarmed
local function flightMode()
  local v = readTel("FM")
  if type(v) == "string" and v ~= "" then
    local disarmed = string.find(v, "*", 1, true) ~= nil
    return string.upper((string.gsub(v, "%*", ""))), disarmed, true
  end
  local n, name = getFlightMode()
  if name and name ~= "" then return string.upper(name), false, false end
  return "FM" .. tostring(n or 0), false, false
end

-- ---------------------------------------------------------------- alert colours
local function lqCol(v)
  if v < 50 then return RED elseif v < 70 then return AMBER end
  return VALUE
end

local function rssiCol(v)
  if v < 0 then
    if v < -105 then return RED elseif v < -95 then return AMBER end
  else
    if v < 45 then return RED elseif v < 55 then return AMBER end
  end
  return VALUE
end

local function battCol(cell)
  if cell < 3.3 then return RED elseif cell < 3.5 then return AMBER end
  return VALUE
end

-- radio battery colour (design 2 adds an amber step before red)
local function txCol(pct, chg)
  if chg then return VALUE end
  if pct < 30 then return RED end
  if DESIGN >= 2 and pct < 40 then return AMBER end
  return VALUE
end

-- critical value. Design 1: red dots, hidden while blinking. Design 2: always readable; a red block with
-- black dots that blinks off to plain red dots, so an alarm differs from the orange accent by shape, not hue.
local function alarmText(s, x, y, g, d, blinkOff)
  if DESIGN < 2 then
    if not blinkOff then dotText(s, x, y, g, d, RED) end
    return
  end
  if blinkOff then dotText(s, x, y, g, d, RED); return end
  local p = math.max(2, g - 1)
  lcd.drawFilledRectangle(x - p, y - p, dotWidth(s, g) + 2 * p, 5 * g + 2 * p, RED)
  dotText(s, x, y, g, g, ONALARM)     -- solid strokes: thin dots read badly on red at this size
end

-- warning value. Black: amber dots. Paper: amber dots are unreadable (1.6:1), so a solid amber block with ink digits.
local function warnText(s, x, y, g, d)
  if not LIGHT then dotText(s, x, y, g, d, AMBER); return end
  local p = math.max(2, g - 1)
  lcd.drawFilledRectangle(x - p, y - p, dotWidth(s, g) + 2 * p, 5 * g + 2 * p, AMBER)
  dotText(s, x, y, g, g, HEAD)
end

-- label + dot value; right = right-align at x. blinkOff = do not draw the value
local function item(x, y, lh, label, val, g, d, col, right, blinkOff)
  local w = dotWidth(val, g)
  local lw = lcd.sizeText(label, SMLSIZE) or 0
  local vx, lx = x, x
  if right then vx, lx = x - w, x - lw end
  lcd.drawText(lx, y, label, SMLSIZE + LABEL)
  if col == RED then alarmText(val, vx, y + lh + 3, g, d, blinkOff)
  elseif col == AMBER then warnText(val, vx, y + lh + 3, g, d)
  elseif not blinkOff then dotText(val, vx, y + lh + 3, g, d, col) end
end

-- ---------------------------------------------------------------- top bar (shared)
-- model, LQ, RSSI, drone battery, radio battery. Returns: separator y, telemetry alive,
-- and whether telemetry was ever received (for the LOST warning)
local function drawTop(widget, z, o, blinkOff, g, lh)
  local useLost = (o.Lost or o.Alerts) == 1
  local compact = z.w < 400   -- small screens (PA01: 320x240): short labels
  local tg = math.max(3, g - 2)
  local td = math.max(2, tg - 1)

  -- ---------- telemetry
  local lq, lqCur = readTel("RQly")
  local live = type(lq) == "number" and lqCur and lq > 0
  local rssi = readTel("1RSS")
  if type(rssi) ~= "number" or rssi == 0 then rssi = readTel("RSSI") end
  local bat = readTel("RxBt")
  if type(bat) ~= "number" then bat = nil end
  local mem = widget.mem
  if not live then
    -- 10 s without telemetry (battery swap): detect the cell count again
    mem.lostAt = mem.lostAt or getTime()
    if getTime() - mem.lostAt > 1000 then mem.cells = nil end
  else
    mem.lostAt = nil
    mem.lq, mem.rssi, mem.bat, mem.has = lq, rssi, bat, true
    if bat and bat > 0 then
      local guess = math.max(1, math.ceil(bat / 4.35))
      if mem.cells == nil or guess > mem.cells then mem.cells = guess end
    end
  end
  -- no telemetry: with "Lost" on, show the last values in grey; otherwise dashes
  local showMem = (not live) and useLost and mem.has

  -- ---------- top
  local ty = z.y + 6
  local x = z.x + 12
  -- model: shrink the dots if the name is long
  local name = modelName()
  local P = compact and { 0.34, 0.49, 0.64 } or { 0.36, 0.525, 0.68 }   -- LQ, RSSI and battery columns
  local maxW = math.floor(z.w * P[1]) - (compact and 22 or 24)
  local mg = tg
  while mg > 2 and dotWidth(name, mg) > maxW do mg = mg - 1 end
  while #name > 1 and dotWidth(name, mg) > maxW do name = string.sub(name, 1, #name - 1) end
  item(x, ty, lh, "MODEL", name, mg, math.max(1, mg - 1), HEAD)

  -- LQ
  local v, col, alert
  if live then v, col = string.format("%d", math.floor(lq)), lqCol(lq)
  elseif showMem then v, col = string.format("%d", math.floor(mem.lq or 0)), (DESIGN >= 2) and STALE or DIMVAL
  else v, col = "--", DIMVAL end
  alert = live and col == RED
  item(z.x + math.floor(z.w * P[1]), ty, lh, compact and "LQ" or "LQ %", v, tg, td, col, false, alert and blinkOff)

  -- RSSI
  local r = live and rssi or (showMem and mem.rssi) or nil
  if type(r) == "number" and r ~= 0 then
    v = string.format("%d", math.floor(r))
    col = live and rssiCol(r) or ((DESIGN >= 2) and STALE or DIMVAL)
  else v, col = "--", DIMVAL end
  alert = live and col == RED
  item(z.x + math.floor(z.w * P[2]), ty, lh, compact and "RSSI" or "RSSI DBM", v, tg, td, col, false, alert and blinkOff)

  -- drone battery (volts; colour from the per-cell voltage)
  local b = live and bat or (showMem and mem.bat) or nil
  if type(b) == "number" and b > 0 then
    v = string.format("%.1fV", b)
    col = (DESIGN >= 2 and not live) and STALE or DIMVAL
    if live and mem.cells then col = battCol(b / mem.cells) end
  else v, col = "--", DIMVAL end
  alert = live and col == RED
  local blbl = mem.cells and string.format(compact and "%dS" or "DRONE %dS", mem.cells) or (compact and "QUAD" or "DRONE")
  item(z.x + math.floor(z.w * P[3]), ty, lh, blbl, v, tg, td, col, false, alert and blinkOff)

  -- radio battery
  local pct, tv = txBattPct()
  if pct then
    local chg = charging(tv)
    col = txCol(pct, chg)
    local ptxt = string.format("%d", pct)
    item(z.x + z.w - 12, ty, lh, chg and (compact and "CHG" or "USB CHG %") or (compact and "TX" or "RADIO %"), ptxt, tg, td, col, true,
         pct < 30 and not chg and blinkOff)
    -- pulsing accent bolt to the left of the percentage
    if chg and (getTime() % 100) < 70 then
      dotText("#", z.x + z.w - 12 - dotWidth(ptxt, tg) - 5 * tg, ty + lh + 3, tg, td, VIVID)
    end
  end

  local sepY = ty + lh + 3 + 5 * tg + 8
  lcd.drawLine(z.x + 12, sepY, z.x + z.w - 13, sepY, DOTTED, SEP)


  return sepY, live, mem.has
end

-- per-frame values: grid, dot, small font height and alert blinking
local function frameSetup(z, o)
  SCALE_NEW = 6
  -- dot pitch from the screen size: 480x320 -> 6, 480x272 -> 5, 320x240 -> 5, 800x480 -> 8 (capped)
  local g = math.min(8, math.max(3, math.floor(math.min(z.w, z.h) / 48)))
  local d = math.max(2, g - 2)
  local _, lh = lcd.sizeText("0", SMLSIZE)
  lh = lh or 12
  local blinkOff = (o.Alerts == 1) and (getTime() % 100) >= 60
  return g, d, lh, blinkOff
end

