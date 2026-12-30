-- ---------------------------------------------------------------- TR4CE Locator (tool): find a lost quad by its ELRS signal
-- No GPS needed: the quad only has to stay powered and send telemetry. Reads 1RSS/2RSS (dBm), RQly and RSNR,
-- smooths them, and shows how strong the signal is (the quad moves closer to YOU on the fan), the trend over 3 s
-- (CLOSER / AWAY) and the peak of the search. Beeps get faster and higher as the signal gets stronger.
-- The radio has no compass: the fan is "where you are facing". Turn slowly and walk where the trend says CLOSER.
-- Works on 480x320, 480x272, 320x240 and 800x480 screens (see layout()).
-- Set ELRS to a low fixed power (10-25 mW, dynamic power off) while searching: high power saturates the reading.
-- Keys: ENTER = reset the peak, EXIT = leave.
local LO_DBM, HI_DBM = -110, -40            -- signal % scale (0 % .. 100 %)
local EMA = 0.2                             -- weight of a new sample
local SAMPLE_T = 10                         -- 10 ms ticks between samples (10 Hz)
local TREND_N = 30                          -- samples in the trend window (3 s)
local LOST_T = 150                          -- ticks without telemetry before NO SIGNAL
local RULE, SWEEP, TRAIL
-- colours used only here, for the black or the paper look (same rule as the widgets: they follow the EdgeTX theme)
local function toolColours()
  local c = lcd.RGB
  if LIGHT then
    RULE = c(95, 109, 115)
    SWEEP = { c(60, 110, 120), c(110, 150, 158), c(150, 180, 186), c(190, 208, 212) }
    TRAIL = { c(225, 190, 178), c(214, 140, 118), c(200, 90, 60) }
  else
    RULE = c(60, 72, 78)
    SWEEP = { c(110, 150, 160), c(80, 110, 118), c(55, 75, 80), c(36, 48, 52) }
    TRAIL = { c(70, 30, 18), c(120, 50, 28), c(178, 70, 34) }
  end
end

local st = nil

local function telValue(name)
  local v, cur = readTel(name)
  if type(v) ~= "number" or not cur then return nil end
  return v
end

local function readSignal()
  local r1, r2 = telValue("1RSS"), telValue("2RSS")
  local lq = telValue("RQly")
  local dbm = nil
  if r1 and r1 ~= 0 then dbm = r1 end
  if r2 and r2 ~= 0 and (dbm == nil or r2 > dbm) then dbm = r2 end
  if dbm == nil and (lq == nil or lq <= 0) then return nil end
  local pct
  if dbm then pct = clamp((dbm - LO_DBM) * 100 / (HI_DBM - LO_DBM), 0, 100)
  else pct = clamp(lq * 0.6, 0, 100) end           -- no RSSI sensor: LQ only says something near the edge
  return pct, dbm, lq, telValue("RSNR")
end

local function init()
  st = { s = nil, peak = 0, hist = {}, hn = 0, last = 0, seen = nil, lastPct = nil, beepAt = 0,
         dbm = nil, lq = nil, snr = nil, sweep = 0, trail = {} }
end

local function sample(now)
  local pct, dbm, lq, snr = readSignal()
  if pct == nil then return end
  st.seen, st.dbm, st.lq, st.snr = now, dbm, lq, snr
  st.s = st.s and (st.s * (1 - EMA) + pct * EMA) or pct
  st.hn = st.hn % TREND_N + 1
  st.hist[st.hn] = st.s
  if st.s > st.peak + 0.5 then
    if st.peak > 0 and playHaptic then playHaptic(15, 0) end
    st.peak = st.s
  end
  st.lastPct = st.s
end

local function trend()
  local n = #st.hist
  if n < TREND_N then return 0 end
  local old = st.hist[st.hn % TREND_N + 1]          -- oldest sample in the ring
  return math.floor(st.s - old + 0.5)
end

local function beep(now)
  if not st.s or not playTone then return end
  local k = st.s / 100
  local gap = math.floor(120 - 110 * k)               -- 1.2 s (weak) .. 0.1 s (strong)
  if now - st.beepAt >= gap then
    st.beepAt = now
    playTone(math.floor(600 + 600 * k), 40, 0, PLAY_NOW or 0)
  end
end

local function arcDots(cx, cy, r, half, step, col, d)
  local n = math.max(2, math.floor(r * math.rad(2 * half) / step))
  for i = 0, n do
    local a = math.rad(-half + 2 * half * i / n)
    lcd.drawFilledRectangle(math.floor(cx + r * math.sin(a)), math.floor(cy - r * math.cos(a)), d, d, col)
  end
end

local WEAK = 45                                     -- signal % under which the quad flashes side to side
local function miniQuad(cx, cy, spin, p)
  local fr = lcd.drawFilledRectangle
  local e, k2 = (p > 3) and 3 or 2, 2.2 * p / 3          -- dot size, prop radius
  fr(cx - p, cy - p, 2 * p, 2 * p, HEAD)                -- body
  for sx = -1, 1, 2 do
    for sy = -1, 1, 2 do
      for k = 1, 2 do fr(cx + sx * k * p - 1, cy + sy * k * p - 1, e, e, VALUE) end
      local mx, my = cx + sx * 3 * p, cy + sy * 3 * p
      local col = (sy < 0) and VIVID or VALUE           -- front props in the accent colour
      local a = spin * 0.9 * ((sx * sy > 0) and 1 or -1)  -- props counter-rotate
      local ca, sa = math.cos(a), math.sin(a)
      for t = -2, 2 do
        if t ~= 0 then fr(math.floor(mx + ca * t * k2 + 0.5), math.floor(my + sa * t * k2 + 0.5), e, e, col) end
      end
      fr(mx, my, 1, 1, HEAD)
    end
  end
end

-- Layout per screen size. 480x320 (TX15) is the tuned original; the others stack the right column from the real font
-- height, so nothing overlaps on the short 480x272, the small 320x240 and the large 800x480.
-- g* = dot pitch of each text, y* = offsets under the separator line.
local function layout(W, H, lh)
  if W == 480 and H == 320 then
    return { hg = 4, title = 4, lq = 0.42, rssi = 0.56, snr = 0.76, dbm = "RSSI DBM", step = 6, dot = 2, quad = 3,
             yTrend = 10, gWord = 6, yWord = 28, gDelta = 4, yDelta = 68, yPer = 72, ySig = 104, gSig = 5, ySigN = 122,
             xHint = 70, yHint = 128, gPow = 3, gNo = 7, yNo = 16, gLost = 5, ySignal = 56, yLast = 92, gLast = 4,
             yLastN = 108, xAgo = 64, yAgo = 112 }
  end
  local L
  if W >= 700 then
    L = { hg = 6, title = 6, lq = 0.40, rssi = 0.55, snr = 0.74, dbm = "RSSI DBM", step = 10, dot = 3, quad = 5,
          gWord = 10, gDelta = 6, gSig = 9, gPow = 5, gNo = 11, gLost = 8, gLast = 6 }
  elseif W < 400 then
    L = { hg = 3, title = 3, lq = 0.38, rssi = 0.54, snr = 0.71, dbm = "RSSI", step = 6, dot = 2, quad = 3,
          gWord = 4, gDelta = 3, gSig = 4, gPow = 2, gNo = 5, gLost = 4, gLast = 3 }
  else
    L = { hg = 4, title = 4, lq = 0.42, rssi = 0.56, snr = 0.76, dbm = "RSSI DBM", step = 6, dot = 2, quad = 3,
          gWord = 5, gDelta = 4, gSig = 5, gPow = 3, gNo = 6, gLost = 5, gLast = 4 }
  end
  local big = W >= 700
  local gap = big and 14 or 5
  L.yTrend = big and 12 or 4
  L.yWord = L.yTrend + lh + 2
  L.yDelta = L.yWord + 5 * L.gWord + gap
  L.yPer = L.yDelta + math.floor((5 * L.gDelta - lh) / 2)
  L.ySig = L.yDelta + 5 * L.gDelta + gap
  L.ySigN = L.ySig + lh + 2
  L.xHint = dotWidth("100", L.gSig) + 10
  L.yHint = L.ySigN + math.floor((5 * L.gSig - 2 * lh) / 2)
  L.yNo = big and 16 or 8
  L.ySignal = L.yNo + 5 * L.gNo + gap
  L.yLast = L.ySignal + 5 * L.gLost + gap + 2
  L.yLastN = L.yLast + lh + 2
  L.xAgo = dotWidth("100%", L.gLast) + 8
  L.yAgo = L.yLastN + math.floor((5 * L.gLast - lh) / 2)
  return L
end

-- first text of the list that fits in w pixels (the last one is used if none does)
local function fit(w, ...)
  local t = { ... }
  for i = 1, #t do if (lcd.sizeText(t[i], SMLSIZE) or 0) <= w then return t[i] end end
  return t[#t]
end

local function run(event, touchState)
  if st == nil then init() end
  if themeSync(st, {}) then toolColours() end
  if event == EVT_VIRTUAL_EXIT then return 1 end
  if event == EVT_VIRTUAL_ENTER then st.peak = st.s or 0 end
  local now = getTime()
  if now - st.last >= SAMPLE_T then st.last = now; sample(now) end
  local lost = (st.seen == nil) or (now - st.seen > LOST_T)
  if not lost then beep(now) end

  local W, H = LCD_W, LCD_H
  lcd.drawFilledRectangle(0, 0, W, H, BG)
  local _, lh = lcd.sizeText("0", SMLSIZE)
  lh = lh or 12
  local L = st.L
  if not L or st.lh ~= lh then L = layout(W, H, lh); st.L, st.lh = L, lh end
  local hg, hd = L.hg, (L.hg > 4) and 5 or (L.hg - 1)
  -- top bar
  local ty = 6
  item(12, ty, lh, "TOOL", "LOCATOR", hg, hd, HEAD)
  local function tv(v, fmt) if lost or v == nil then return "--", DIMVAL end return string.format(fmt, v), VALUE end
  local v, c = tv(st.lq, "%d"); item(math.floor(W * L.lq), ty, lh, "LQ %", v, hg, hd, c)
  v, c = tv(st.dbm, "%d"); item(math.floor(W * L.rssi), ty, lh, L.dbm, v, hg, hd, c)
  v, c = tv(st.snr, "%d"); item(math.floor(W * L.snr), ty, lh, "SNR", v, hg, hd, c)
  local pct = txBattPct()
  if pct then item(W - 12, ty, lh, "RADIO %", string.format("%d", pct), hg, hd, VALUE, true) end
  local sepY = ty + lh + 3 + 5 * hg + 6
  lcd.drawLine(12, sepY, W - 13, sepY, DOTTED, SEP)

  -- fan: apex = YOU at the bottom, centre axis = where you face
  local ax, ay = math.floor(W * 0.31), H - 28
  local HALF = 46
  -- radius: fits under the header and never cuts the fan on the left edge
  local R = math.min(ay - sepY - 18, math.floor(W * 0.47), math.floor((ax - 8) / math.sin(math.rad(HALF))))
  local fan = L.fan
  if not fan then                                        -- the fan never moves: work out its dots once
    fan = { {}, {}, {} }                                 -- 1 inner arcs + edges, 2 outer arc, 3 centre axis
    for k = 1, 4 do
      local r, out = R * k / 4, (k < 4) and fan[1] or fan[2]
      local n = math.max(2, math.floor(r * math.rad(2 * HALF) / L.step))
      for i = 0, n do
        local a = math.rad(-HALF + 2 * HALF * i / n)
        out[#out + 1] = math.floor(ax + r * math.sin(a)); out[#out + 1] = math.floor(ay - r * math.cos(a))
      end
    end
    for r = 12, R, L.step do
      for _, a in ipairs({ -HALF, HALF }) do
        fan[1][#fan[1] + 1] = math.floor(ax + r * math.sin(math.rad(a)))
        fan[1][#fan[1] + 1] = math.floor(ay - r * math.cos(math.rad(a)))
      end
      fan[3][#fan[3] + 1] = ax; fan[3][#fan[3] + 1] = ay - r
    end
    L.fan = fan
  end
  local fr, d = lcd.drawFilledRectangle, L.dot
  for _, k in ipairs({ 2, 1, 3 }) do
    local pts = fan[k]
    local col = lost and (k == 3 and SEP or GRID) or (k == 1 and CENTER or RULE)
    for i = 1, #pts, 2 do fr(pts[i], pts[i + 1], d, d, col) end
  end
  lcd.drawText(ax + 6, ay - R + 2, "FACING", SMLSIZE + LABEL)
  lcd.drawFilledRectangle(ax - 3, ay - 3, 6, 6, HEAD)
  lcd.drawText(ax + 8, ay - 6, "YOU", SMLSIZE + LABEL)
  if not lost then                                       -- sweep: a bright ring moving out, faster when stronger
    st.prevSweep = st.sweep
    st.sweep = (st.sweep + 6 + (st.s or 0) / 10) % R
    for i, col in ipairs(SWEEP) do
      local r = st.sweep - (i - 1) * 5
      if r > 12 then arcDots(ax, ay, r, HALF, L.step > 6 and 7 or 4, col, L.dot) end
    end
  end
  local function dist(s) return R * (1 - s / 100) * 0.9 + 16 end
  if st.peak > 0 then
    local pr = dist(st.peak)
    arcDots(ax, ay, pr, HALF - 4, L.step, lost and LABEL or HEAD, L.dot)
    local ptxt = string.format("PEAK %d", math.floor(st.peak + 0.5))
    local px = math.floor(ax + pr * math.sin(math.rad(HALF))) + 6
    local py = math.floor(ay - pr * math.cos(math.rad(HALF))) - 8
    local maxX = math.floor(W * 0.66) - 8 - (lcd.sizeText(ptxt, SMLSIZE) or 0)
    if px > maxX then px, py = maxX, py + 8 + lh end      -- weak peak: under the arc end, clear of the right column
    lcd.drawText(px, py, ptxt, SMLSIZE + LABEL)
  end
  if not lost and st.s then
    local qy = math.floor(ay - dist(st.s))
    if st.s >= WEAK then for i = 1, 3 do                 -- trail behind the quad (older readings, steady signal only)
      local h = st.hist[(st.hn - i * 4 - 1) % TREND_N + 1]
      if h then
        local y = math.floor(ay - dist(h))
        if math.abs(y - qy) > 14 then lcd.drawFilledRectangle(ax - 1, y - 1, 3, 3, TRAIL[4 - i]) end
      end
    end end
    local s = st.s
    if s < WEAK then
      -- weak signal, motion-tracker style: the quad only lights up when the sweep pulse reaches it, then fades,
      -- and each pulse shows it on the other side (never both), wider apart the weaker it is.
      -- It only shows how uncertain the reading is: RSSI has no direction, the side means nothing.
      local r = math.min(ay - qy, R - 10)               -- stays inside the fan even at 0 %
      if st.prevSweep and st.prevSweep < r and st.sweep >= r then st.hitAt = now; st.side = -(st.side or 1) end
      local age = st.hitAt and (now - st.hitAt) or 999
      if age < 90 then
        local u = 1 - s / WEAK                           -- 0 at the threshold .. 1 at no signal
        local a = math.rad(st.side * (5 + 30 * u))
        local bx, by = math.floor(ax + r * math.sin(a)), math.floor(ay - r * math.cos(a))
        if age < 45 then miniQuad(bx, by, now / 4, L.quad)
        else local c = (age < 70) and TRAIL[3] or TRAIL[2]; lcd.drawFilledRectangle(bx - 3, by - 3, 6, 6, c) end   -- afterglow
      end
    else
      miniQuad(ax, qy, now / 4, L.quad)
    end
  end

  -- right column
  local rx = math.floor(W * 0.66)
  local rw = W - 8 - rx                                  -- usable width of the column
  local function size(g) return (g > 6) and (g - 2) or (g > 2 and g - 1 or 1) end   -- dot size for a pitch
  if lost then
    if (now % 100) < 70 then
      dotText("NO", rx, sepY + L.yNo, L.gNo, size(L.gNo), RED)
      dotText("SIGNAL", rx, sepY + L.ySignal, L.gLost, size(L.gLost), RED)
    end
    if st.lastPct then
      lcd.drawText(rx, sepY + L.yLast, "LAST", SMLSIZE + LABEL)
      dotText(string.format("%d%%", math.floor(st.lastPct + 0.5)), rx, sepY + L.yLastN, L.gLast, size(L.gLast), VALUE)
      local ago = math.floor((now - st.seen) / 100)
      lcd.drawText(rx + L.xAgo, sepY + L.yAgo, fit(rw - L.xAgo, string.format("%d S AGO", ago), string.format("%d S", ago)), SMLSIZE + LABEL)
    end
    -- short help at the bottom (no ELRS box while lost), spaced with the real font height
    local help = { "Quad still powered?", "Walk back to the PEAK,", "turn slowly." }
    if (lcd.sizeText(help[2], SMLSIZE) or 0) > rw then help = { "Quad powered?", "Walk back to", "the PEAK,", "turn slowly." } end
    local hy = H - 10 - #help * (lh + 2)
    for i = 1, #help do lcd.drawText(rx, hy + (i - 1) * (lh + 2), help[i], SMLSIZE + HEAD) end
  else
    local t = trend()
    local word, tcol = "HOLD", LABEL
    if t > 0 then word, tcol = "CLOSER", GREEN elseif t < 0 then word, tcol = "AWAY", RED end
    lcd.drawText(rx, sepY + L.yTrend, "TREND (3 S)", SMLSIZE + LABEL)
    dotText(word, rx, sepY + L.yWord, L.gWord, size(L.gWord), tcol)
    local ts = (t > 0 and "+" or "") .. tostring(t)
    dotText(ts, rx, sepY + L.yDelta, L.gDelta, size(L.gDelta), tcol)
    lcd.drawText(rx + dotWidth(ts, L.gDelta) + 8, sepY + L.yPer, "per 3 s", SMLSIZE + LABEL)
    lcd.drawText(rx, sepY + L.ySig, "SIGNAL %", SMLSIZE + LABEL)
    dotText(string.format("%d", math.floor((st.s or 0) + 0.5)), rx, sepY + L.ySigN, L.gSig, size(L.gSig), ((st.s or 0) < 20) and RED or HEAD)
    lcd.drawText(rx + L.xHint, sepY + L.yHint, "ENTER", SMLSIZE + LABEL)
    lcd.drawText(rx + L.xHint, sepY + L.yHint + lh, fit(rw - L.xHint, "reset peak", "reset"), SMLSIZE + LABEL)
    -- ELRS power box, sized from the real font height
    local bh = 2 * lh + 17 + 5 * L.gPow
    local by = H - 10 - bh
    lcd.drawRectangle(rx - 6, by, W - 6 - rx, bh, SEP)
    lcd.drawText(rx, by + 4, "ELRS POWER", SMLSIZE + LABEL)
    dotText("10-25MW", rx, by + lh + 8, L.gPow, size(L.gPow), HEAD)
    local fx = dotWidth("10-25MW", L.gPow) + 8
    lcd.drawText(rx + fx, by + lh + 8, "fixed", SMLSIZE + LABEL)
    lcd.drawText(rx, by + bh - lh - 4, fit(rw - 6, "Restore before flying", "Restore after"), SMLSIZE + LABEL)
  end
  return 0
end

return { init = init, run = run }
