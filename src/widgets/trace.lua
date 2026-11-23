-- ---------------------------------------------------------------- TRACE view (v1.2): GPS track + crash finder
-- While armed, the GPS position is recorded (every 1 s, when it moved at least 10 m). On disarm the middle of
-- page 1 shows the flight track with a summary; on telemetry loss while armed it shows the crash finder
-- (distance / bearing from home and a QR code that opens the last position in Google Maps).
-- The track is saved to the SD card (<widget folder>/track.txt) so a crash track survives a radio restart.
-- Written for EdgeTX Lua 5.2: no bitwise operators, no integer division.
local TRACK_FILE = "/WIDGETS/SQTRAIL/track.txt"
local TR_MAX = 300          -- points kept; when full, every second point is dropped and the interval doubles
local TR_EVERY = 100        -- 10 ms ticks between points (1 s)
local TR_MIN_M = 10         -- minimum movement between points (metres)
local TR_RESUME = 3000      -- telemetry back within 30 s while still armed: same flight
local MAPS_URL = "https://maps.google.com/?q="

local function trGeo(lat1, lon1, lat2, lon2)
  local k = math.cos(math.rad((lat1 + lat2) / 2))
  local dx = (lon2 - lon1) * 111320 * k
  local dy = (lat2 - lat1) * 110540
  return math.sqrt(dx * dx + dy * dy), dx, dy
end

local DIRS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
local function trBearing(dx, dy)
  local at = math.atan2 or math.atan
  local a = math.deg(at(dx, dy)) % 360
  return a, DIRS[math.floor((a + 22.5) / 45) % 8 + 1]
end

local function trMetres(m)
  if m >= 1000 then return string.format("%.1fKM", m / 1000) end
  return string.format("%dM", math.floor(m + 0.5))
end

-- ---------------------------------------------------------------- QR code (version 3, ECC L, byte mode, mask 0)
local function bxor(a, b)
  local r, p = 0, 1
  while a > 0 or b > 0 do
    local x, y = a % 2, b % 2
    if x ~= y then r = r + p end
    a, b, p = (a - x) / 2, (b - y) / 2, p * 2
  end
  return r
end

local QR_N, QR_DATA, QR_EC = 29, 55, 15
local function qrEncode(text)
  if #text > QR_DATA - 2 then return nil end
  -- data bits: mode 0100, 8-bit length, bytes, terminator, padding
  local bits = {}
  local function put(v, n)
    for i = n - 1, 0, -1 do bits[#bits + 1] = math.floor(v / 2 ^ i) % 2 end
  end
  put(4, 4); put(#text, 8)
  for i = 1, #text do put(string.byte(text, i), 8) end
  for _ = 1, math.min(4, QR_DATA * 8 - #bits) do bits[#bits + 1] = 0 end
  while #bits % 8 ~= 0 do bits[#bits + 1] = 0 end
  local data = {}
  for i = 1, #bits, 8 do
    local v = 0
    for j = 0, 7 do v = v * 2 + bits[i + j] end
    data[#data + 1] = v
  end
  local pad = 236
  while #data < QR_DATA do data[#data + 1] = pad; pad = (pad == 236) and 17 or 236 end
  -- Reed-Solomon error correction over GF(256), polynomial 0x11D
  local exp, log = {}, {}
  local x = 1
  for i = 0, 254 do
    exp[i] = x; log[x] = i
    x = x * 2
    if x >= 256 then x = bxor(x, 285) end
  end
  local function mul(a, b)
    if a == 0 or b == 0 then return 0 end
    return exp[(log[a] + log[b]) % 255]
  end
  local div = {}
  for i = 1, QR_EC do div[i] = 0 end
  div[QR_EC] = 1
  local root = 1
  for _ = 1, QR_EC do
    for j = 1, QR_EC do
      div[j] = mul(div[j], root)
      if j < QR_EC then div[j] = bxor(div[j], div[j + 1]) end
    end
    root = mul(root, 2)
  end
  local ec = {}
  for i = 1, QR_EC do ec[i] = 0 end
  for _, b in ipairs(data) do
    local f = bxor(b, ec[1])
    for i = 1, QR_EC - 1 do ec[i] = ec[i + 1] end
    ec[QR_EC] = 0
    for i = 1, QR_EC do ec[i] = bxor(ec[i], mul(div[i], f)) end
  end
  for i = 1, QR_EC do data[#data + 1] = ec[i] end
  -- matrix: m[y][x] = 1 dark / 0 light, fn[y][x] = function module
  local N = QR_N
  local m, fn = {}, {}
  for y = 0, N - 1 do m[y], fn[y] = {}, {} end
  local function set(xx, yy, v) m[yy][xx] = v and 1 or 0; fn[yy][xx] = true end
  for i = 0, N - 1 do set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) end
  local function finder(cx, cy)
    for dy = -4, 4 do
      for dx = -4, 4 do
        local xx, yy = cx + dx, cy + dy
        if xx >= 0 and xx < N and yy >= 0 and yy < N then
          local d = math.max(math.abs(dx), math.abs(dy))
          set(xx, yy, d ~= 2 and d ~= 4)
        end
      end
    end
  end
  finder(3, 3); finder(N - 4, 3); finder(3, N - 4)
  for dy = -2, 2 do
    for dx = -2, 2 do set(22 + dx, 22 + dy, math.max(math.abs(dx), math.abs(dy)) ~= 1) end
  end
  local fmt = 30660                                  -- format bits for ECC L, mask 0
  local function fb(i) return math.floor(fmt / 2 ^ i) % 2 == 1 end
  for i = 0, 5 do set(8, i, fb(i)) end
  set(8, 7, fb(6)); set(8, 8, fb(7)); set(7, 8, fb(8))
  for i = 9, 14 do set(14 - i, 8, fb(i)) end
  for i = 0, 7 do set(N - 1 - i, 8, fb(i)) end
  for i = 8, 14 do set(8, N - 15 + i, fb(i)) end
  set(8, N - 8, true)
  -- codewords in the zigzag order, then mask 0 ((x + y) even -> invert)
  local total, i = #data * 8, 0
  local right = N - 1
  while right >= 1 do
    if right == 6 then right = 5 end
    local up = math.floor((right + 1) / 2) % 2 == 0
    for vert = 0, N - 1 do
      for j = 0, 1 do
        local xx = right - j
        local yy = up and (N - 1 - vert) or vert
        if not fn[yy][xx] then
          local v = 0
          if i < total then
            local byte = data[math.floor(i / 8) + 1]
            v = math.floor(byte / 2 ^ (7 - i % 8)) % 2
            i = i + 1
          end
          if (xx + yy) % 2 == 0 then v = 1 - v end
          m[yy][xx] = v
        end
      end
    end
    right = right - 2
  end
  return m
end

local QR_LIGHT = lcd.RGB(230, 240, 242)
local function drawQr(q, x, y, px)
  local N = QR_N
  lcd.drawFilledRectangle(x - 2 * px, y - 2 * px, (N + 4) * px, (N + 4) * px, QR_LIGHT)   -- quiet zone
  for yy = 0, N - 1 do
    local row = q[yy]
    local xx = 0
    while xx < N do                                  -- horizontal runs: fewer draw calls
      if row[xx] == 1 then
        local s = xx
        while xx < N and row[xx] == 1 do xx = xx + 1 end
        lcd.drawFilledRectangle(x + s * px, y + yy * px, (xx - s) * px, px, BG)
      else
        xx = xx + 1
      end
    end
  end
end

-- ---------------------------------------------------------------- recording
local function trNew()
  return { lat = {}, lon = {}, n = 0, every = TR_EVERY, t = -TR_EVERY, dist = 0, maxd = 0 }
end

local function trSave(tr)
  local ok, f = pcall(io.open, TRACK_FILE, "w")
  if not ok or not f then return end
  io.write(f, string.format("T,%s,%d,%d,%d,%.6f,%.6f\n", tr.show or "summary", math.floor(tr.secs or 0),
    math.floor(tr.dist), math.floor(tr.maxd), tr.home and tr.home[1] or 0, tr.home and tr.home[2] or 0))
  for i = 1, tr.n do io.write(f, string.format("%.6f,%.6f\n", tr.lat[i], tr.lon[i])) end
  io.close(f)
end

-- after a restart: show the saved track only if the last flight ended with a telemetry loss
local function trLoad()
  local tr = trNew()
  local ok, f = pcall(io.open, TRACK_FILE, "r")
  if not ok or not f then return tr end
  local parts = {}
  while true do
    local s = io.read(f, 512)
    if not s or s == "" then break end
    parts[#parts + 1] = s
    if #parts > 40 then break end
  end
  io.close(f)
  local txt = table.concat(parts)
  local show, secs, dist, maxd, hlat, hlon = string.match(txt, "^T,(%a+),(%d+),(%d+),(%d+),([%-%d%.]+),([%-%d%.]+)")
  if show ~= "lost" then return tr end
  for a, b in string.gmatch(txt, "\n([%-%d%.]+),([%-%d%.]+)") do
    if tr.n < TR_MAX then tr.n = tr.n + 1; tr.lat[tr.n], tr.lon[tr.n] = tonumber(a), tonumber(b) end
  end
  if tr.n < 2 then return trNew() end
  tr.show, tr.secs, tr.dist, tr.maxd = "lost", tonumber(secs), tonumber(dist), tonumber(maxd)
  tr.home, tr.fromFile = { tonumber(hlat), tonumber(hlon) }, true
  return tr
end

local function trAdd(tr, lat, lon, now)
  if tr.n > 0 then
    local d = trGeo(tr.lat[tr.n], tr.lon[tr.n], lat, lon)
    if d < TR_MIN_M or now - tr.t < tr.every then return end
    tr.dist = tr.dist + d
  end
  if tr.n >= TR_MAX then                             -- full: keep every second point, record half as often
    local k = 0
    for i = 1, tr.n, 2 do k = k + 1; tr.lat[k], tr.lon[k] = tr.lat[i], tr.lon[i] end
    for i = k + 1, tr.n do tr.lat[i], tr.lon[i] = nil, nil end
    tr.n, tr.every = k, tr.every * 2
  end
  tr.n = tr.n + 1
  tr.lat[tr.n], tr.lon[tr.n], tr.t = lat, lon, now
  if tr.home then
    local h = trGeo(tr.home[1], tr.home[2], lat, lon)
    if h > tr.maxd then tr.maxd = h end
  end
end

-- called from refresh and background: arm state from the Betaflight/INAV FM sensor ("*" = disarmed)
local function trUpdate(widget)
  local tr = widget.tr
  if tr == nil then tr = trLoad(); widget.tr = tr end
  local _, disarmed, fromSensor = flightMode()
  local g, live = readTel("GPS")
  local fix = nil
  if live and type(g) == "table" and g.lat and g.lon and (g.lat ~= 0 or g.lon ~= 0) then fix = g end
  local armed = fromSensor and live and not disarmed
  local now = getTime()
  if armed and not tr.armed then
    if tr.show == "lost" and tr.endT and now - tr.endT < TR_RESUME and not tr.fromFile then
      tr.show, tr.qr = nil, false                    -- link came back while still armed: same flight
    else
      tr = trNew(); widget.tr = tr
      tr.t0 = now
    end
  end
  if armed and fix then
    if not tr.home then tr.home = { fix.lat, fix.lon } end
    trAdd(tr, fix.lat, fix.lon, now)
  end
  if tr.armed and not armed then                     -- flight ended: disarm, or telemetry lost while armed
    tr.secs = (now - (tr.t0 or now)) / 100
    tr.endT = now
    if tr.n >= 2 and tr.home then
      tr.show = live and "summary" or "lost"
      tr.cache = nil
      trSave(tr)
    end
  end
  tr.armed = armed
end

-- ---------------------------------------------------------------- drawing
local function trUrl(lat, lon)
  local u = MAPS_URL .. string.format("%.6f,%.6f", lat, lon)
  if #u > QR_DATA - 2 then u = MAPS_URL .. string.format("%.5f,%.5f", lat, lon) end
  return u
end

local function trQr(tr)
  local lat, lon = tr.lat[tr.n], tr.lon[tr.n]
  if not tr.qrm or tr.qrLat ~= lat or tr.qrLon ~= lon then
    tr.qrm, tr.qrLat, tr.qrLon = qrEncode(trUrl(lat, lon)), lat, lon
  end
  return tr.qrm
end

local SCALES = { 10, 20, 50, 100, 200, 500, 1000, 2000, 5000 }
local function trProject(tr, x0, y0, x1, y1)
  local c = tr.cache
  if c and c.x0 == x0 and c.y0 == y0 and c.x1 == x1 and c.y1 == y1 then return c end
  local h = tr.home
  local ex, ny = { 0 }, { 0 }
  for i = 1, tr.n do
    local _, dx, dy = trGeo(h[1], h[2], tr.lat[i], tr.lon[i])
    ex[i + 1], ny[i + 1] = dx, dy
  end
  local minx, maxx, miny, maxy = 0, 0, 0, 0
  for i = 1, #ex do
    minx, maxx = math.min(minx, ex[i]), math.max(maxx, ex[i])
    miny, maxy = math.min(miny, ny[i]), math.max(maxy, ny[i])
  end
  local span = math.max(maxx - minx, maxy - miny, 30) * 1.15
  local sc = math.min((x1 - x0 - 30) / span, (y1 - y0 - 34) / span)
  local cx, cy = (minx + maxx) / 2, (miny + maxy) / 2
  local mx, my = (x0 + x1) / 2, (y0 + y1) / 2
  c = { x0 = x0, y0 = y0, x1 = x1, y1 = y1, px = {}, py = {}, sc = sc }
  for i = 1, #ex do
    c.px[i] = math.floor(mx + (ex[i] - cx) * sc + 0.5)
    c.py[i] = math.floor(my - (ny[i] - cy) * sc + 0.5)
  end
  c.scale = SCALES[1]
  for _, s in ipairs(SCALES) do if s * sc <= (x1 - x0) * 0.3 then c.scale = s end end
  c.shade = {}
  for k = 1, 8 do
    local t = (k / 8) ^ 1.6
    c.shade[k] = lcd.RGB(math.floor(25 + 105 * t), math.floor(25 + 175 * t), math.floor(25 + 185 * t))
  end
  tr.cache = c
  return c
end

local function pin(x, y, col)
  if lcd.drawFilledCircle then lcd.drawFilledCircle(x, y - 13, 7, col)
  else lcd.drawFilledRectangle(x - 6, y - 19, 13, 12, col) end
  if lcd.drawFilledTriangle then lcd.drawFilledTriangle(x - 6, y - 10, x + 6, y - 10, x, y, col)
  else for k = 0, 5 do lcd.drawFilledRectangle(x - 5 + k, y - 10 + k * 2, 11 - 2 * k, 2, col) end end
  lcd.drawFilledRectangle(x - 2, y - 15, 5, 5, BG)
end

local function arrow(x, y, deg, L, col)
  local a = math.rad(deg)
  local sx, sy = math.sin(a), -math.cos(a)
  local tx, ty = x + sx * L, y + sy * L
  lcd.drawLine(math.floor(x - sx * L), math.floor(y - sy * L), math.floor(tx), math.floor(ty), SOLID, col)
  lcd.drawLine(math.floor(x - sx * L) + 1, math.floor(y - sy * L), math.floor(tx) + 1, math.floor(ty), SOLID, col)
  for _, s in ipairs({ -1, 1 }) do
    local b = a + math.pi + s * 0.5
    lcd.drawLine(math.floor(tx), math.floor(ty), math.floor(tx + math.sin(b) * 9), math.floor(ty - math.cos(b) * 9), SOLID, col)
  end
end

-- full screen QR (tap on the map in widget full screen mode)
local function drawTraceQr(widget, z, top)
  local tr = widget.tr
  local q = trQr(tr)
  local lat, lon = tr.lat[tr.n], tr.lon[tr.n]
  local avail = z.y + z.h - top - 16
  local px = math.max(2, math.floor(avail / (QR_N + 4)))
  local size = QR_N * px
  local qx, qy = z.x + 40, top + math.floor((z.y + z.h - top - size) / 2)
  if q then drawQr(q, qx, qy, px) end
  local x0, y = qx + size + 36, top + 18
  local cp = (z.w >= 400) and 4 or 3
  lcd.drawText(x0, y, (tr.show == "lost") and "CRASH FINDER" or "LAST POSITION", SMLSIZE + ((tr.show == "lost") and ORANGE or LABEL)); y = y + 20
  lcd.drawText(x0, y, "SCAN TO OPEN THE MAP", SMLSIZE + LABEL); y = y + 24
  lcd.drawText(x0, y, "LAST FIX", SMLSIZE + LABEL); y = y + 15
  dotText(string.format("%.6f", lat), x0, y, cp, cp - 1, ORANGE); y = y + 6 * cp + 4
  dotText(string.format("%.6f", lon), x0, y, cp, cp - 1, ORANGE); y = y + 6 * cp + 10
  local d, dx, dy = trGeo(tr.home[1], tr.home[2], lat, lon)
  local _, dir = trBearing(dx, dy)
  lcd.drawText(x0, y, "FROM HOME", SMLSIZE + LABEL); y = y + 15
  dotText(trMetres(d) .. " " .. dir, x0, y, cp + 1, cp, HEAD); y = y + 6 * (cp + 1) + 10
  lcd.drawText(x0, y, "TAP: BACK TO THE TRACK", SMLSIZE + DIMVAL)
end

-- middle band: track map on the left, summary or crash finder on the right
local function drawTrace(widget, z, top, bot, grid, blinkOff)
  local tr = widget.tr
  local lost = tr.show == "lost"
  local split = z.x + math.floor(z.w * 0.625)
  local x0, x1 = z.x + 14, split - 12
  if grid then
    for yy = top + 3, bot, 12 do
      for xx = x0 + 3, x1, 12 do lcd.drawFilledRectangle(xx, yy, 2, 2, GRID) end
    end
  end
  local c = trProject(tr, x0, top, x1, bot)
  local n = #c.px
  local hx, hy = c.px[1], c.py[1]
  local lx, ly = c.px[n], c.py[n]
  if lost then lcd.drawLine(hx, hy, lx, ly, DOTTED, lcd.RGB(130, 55, 35)) end
  local every = (n > 150) and 2 or 1
  for i = 2, n, every do                             -- dotted path, fading from home to the last fix
    local k = math.max(1, math.ceil((i - 1) / (n - 1) * 8))
    lcd.drawFilledRectangle(c.px[i] - 1, c.py[i] - 1, 3, 3, c.shade[k])
  end
  lcd.drawRectangle(hx - 5, hy - 5, 11, 11, HEAD)
  dotText("H", hx + 9, hy - 7, 2, 2, HEAD)
  pin(lx, ly, ORANGE)
  -- north marker, scale bar, title
  local nx, ny = x0 + 6, top + 4
  if lcd.drawFilledTriangle then lcd.drawFilledTriangle(nx + 5, ny, nx, ny + 10, nx + 10, ny + 10, LABEL)
  else lcd.drawFilledRectangle(nx + 3, ny, 5, 10, LABEL) end
  dotText("N", nx + 2, ny + 14, 2, 2, LABEL)
  local sw = math.floor(c.scale * c.sc + 0.5)
  local sx, sy = x0 + 6, bot - 6
  lcd.drawFilledRectangle(sx, sy, sw, 1, LABEL)
  lcd.drawFilledRectangle(sx, sy - 3, 1, 4, LABEL)
  lcd.drawFilledRectangle(sx + sw - 1, sy - 3, 1, 4, LABEL)
  dotText(trMetres(c.scale), sx + sw + 6, sy - 4, 2, 2, LABEL)
  local tt = tr.fromFile and "TRACE SAVED" or "TRACE"
  lcd.drawText(x1 - (lcd.sizeText(tt, SMLSIZE) or 40), top, tt, SMLSIZE + ORANGE)
  for yy = top, bot, 3 do lcd.drawFilledRectangle(split, yy, 1, 1, SEP) end
  -- right panel
  local px0 = split + 12
  local cp = (z.w >= 400) and 5 or 3
  local step = 6 * cp + 16
  local y = top
  local d, dx, dy = trGeo(tr.home[1], tr.home[2], tr.lat[tr.n], tr.lon[tr.n])
  local deg, dir = trBearing(dx, dy)
  if not lost then
    local secs = math.floor(tr.secs or 0)
    for _, r in ipairs({ { "FLIGHT", string.format("%02d:%02d", math.floor(secs / 60), secs % 60), HEAD },
                         { "DISTANCE", trMetres(tr.dist), VALUE },
                         { "MAX FROM HOME", trMetres(tr.maxd), VALUE },
                         { "LANDED", trMetres(d) .. " " .. dir, VALUE } }) do
      if y + step - 6 > bot then break end
      lcd.drawText(px0, y, r[1], SMLSIZE + LABEL)
      dotText(r[2], px0, y + 15, cp, cp - 1, r[3])
      y = y + step
    end
  else
    local big = cp + 1
    lcd.drawText(px0, y, "CRASH FINDER", SMLSIZE + RED); y = y + 16
    lcd.drawText(px0, y, "LAST FIX FROM HOME", SMLSIZE + LABEL); y = y + 14
    dotText(trMetres(d), px0, y, big, big - 1, ORANGE)
    y = y + 6 * big + 2
    dotText(dir, px0, y, big, big - 1, ORANGE)
    arrow(px0 + dotWidth(dir, big) + 26, y + math.floor(5 * big / 2), deg, 13, ORANGE)
    y = y + 6 * big + 8
    local q = trQr(tr)
    local qpx = (z.w >= 400) and 2 or 1
    if q and y + (QR_N + 2) * qpx <= bot + 4 then
      drawQr(q, px0 + 2 * qpx, y + 2 * qpx, qpx)
      lcd.drawText(px0 + (QR_N + 6) * qpx, y + 4, "TAP FOR", SMLSIZE + LABEL)
      lcd.drawText(px0 + (QR_N + 6) * qpx, y + 16, "BIG QR", SMLSIZE + LABEL)
    end
  end
end

TRACE = { update = trUpdate, draw = drawTrace, drawQr = drawTraceQr, qrEncode = qrEncode }
