-- ---------------------------------------------------------------- TRACE view (v1.2): GPS track + crash finder
-- While armed, the GPS position is recorded (every 1 s, when it moved at least 10 m). On disarm the middle of
-- page 1 shows the flight track with a summary; on telemetry loss while armed it shows the crash finder
-- (distance / bearing from home and a QR code that opens the last position in Google Maps).
-- The track is saved to the SD card (<widget folder>/track.txt) so a crash track survives a radio restart.
-- Written for EdgeTX Lua 5.2: no bitwise operators, no integer division.
--
-- CPU budget: EdgeTX stops a widget ("CPU limit") when one refresh() runs too many Lua instructions.
-- Everything heavy (saving / loading the track, projecting it on the map, encoding the QR code) is split
-- into small jobs that run a few at a time on each refresh() / background() call (trWork), and drawing
-- only walks precomputed arrays.
local TR_MAX = 300          -- points kept; when full, every second point is dropped and the interval doubles
local TR_DRAW = 100         -- at most this many path segments drawn per frame
local TR_EVERY = 100        -- 10 ms ticks between points (1 s)
local TR_MIN_M = 10         -- minimum movement between points (metres)
local TR_RESUME = 3000      -- telemetry back within 30 s while still armed: same flight
local TR_GRACE = 500        -- a telemetry dropout must last 5 s before the crash finder opens
local TR_RECENT = 12        -- the last ~12 s of the track are drawn brighter and thicker
local TR_BUDGET = 5         -- work units per refresh() (1 unit ~ 100 Lua instructions); drawing comes on top
local TR_BUDGET_BG = 30     -- work units per background() call (widget not on screen: nothing to draw)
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

-- ---------------------------------------------------------------- jobs (work split over several calls)
local function trJob(tr, fn)
  tr.jobs = tr.jobs or {}
  tr.jobs[#tr.jobs + 1] = { fn = fn }
end

-- EdgeTX getUsage(): share (%) of this call's instruction limit already used. When it exists, jobs run
-- after the frame is drawn and only while the call stays well under the limit.
-- One step uses at most TR_STEP units (~1-2.5k instructions). The first step runs while usage < 80 %,
-- more steps while usage < 60 %.
local TR_USAGE, TR_USAGE1, TR_STEP = 60, 80, 8

local function trWork(tr, units)
  local jobs = tr.jobs
  local gu = getUsage
  local first = true
  while jobs and jobs[1] and units > 0 and not (gu and gu() >= (first and TR_USAGE1 or TR_USAGE)) do
    first = false
    local done, used = jobs[1].fn(tr, jobs[1], math.min(units, TR_STEP))
    units = units - math.max(1, used or 1)
    if done then table.remove(jobs, 1) end
  end
end

-- ---------------------------------------------------------------- QR code (version 3, ECC L, byte mode, mask 0)
local function slowXor(a, b)
  local r, p = 0, 1
  while a > 0 or b > 0 do
    local x, y = a % 2, b % 2
    if x ~= y then r = r + p end
    a, b, p = (a - x) / 2, (b - y) / 2, p * 2
  end
  return r
end
local bxor = (bit32 and bit32.bxor) or slowXor
local FASTX = (bit32 and bit32.bxor) and true or false

local QR_N, QR_DATA, QR_EC = 29, 55, 15
local GF = nil                                          -- shared GF(256) tables { exp, log, div }

-- one QR job, in phases: data bytes, GF tables, error correction, fixed patterns, data modules, draw runs
local function qrJob(tr, j, units)
  local used = 0
  if not j.phase or j.phase == 1 then                  -- data bits, a few characters per step
    local text = j.text
    if not j.phase then j.phase, j.bits, j.ci = 1, {}, 1 end
    local bits = j.bits
    local function put(v, n)
      for i = n - 1, 0, -1 do bits[#bits + 1] = math.floor(v / 2 ^ i) % 2 end
    end
    if j.ci == 1 then put(4, 4); put(#text, 8) end
    while j.ci <= #text and used < units do
      put(string.byte(text, j.ci), 8)
      j.ci = j.ci + 1
      used = used + 1
    end
    if j.ci <= #text then return false, used end
    if used > 0 then return false, units end            -- packing below gets a call of its own
    for _ = 1, math.min(4, QR_DATA * 8 - #bits) do bits[#bits + 1] = 0 end
    while #bits % 8 ~= 0 do bits[#bits + 1] = 0 end
    local data = {}
    for i = 1, #bits, 8 do
      local v = 0
      for k = 0, 7 do v = v * 2 + bits[i + k] end
      data[#data + 1] = v
    end
    local pad = 236
    while #data < QR_DATA do data[#data + 1] = pad; pad = (pad == 236) and 17 or 236 end
    j.data, j.phase, j.bits = data, (GF and GF.div) and 3 or 2, nil
    return false, units
  end
  if j.phase == 2 then                                  -- GF(256) exp/log tables, then the generator
    GF = GF or { exp = {}, log = {}, x = 1, i = 0 }
    while GF.i <= 254 and used < units do
      GF.exp[GF.i] = GF.x; GF.log[GF.x] = GF.i
      GF.x = GF.x * 2
      if GF.x >= 256 then GF.x = bxor(GF.x, 285) end
      GF.i = GF.i + 1
      used = used + (FASTX and 0.25 or 1)
    end
    if GF.i <= 254 then return false, used end
    local exp, log = GF.exp, GF.log
    if not GF.mul then
      GF.mul = function(a, b)
        if a == 0 or b == 0 then return 0 end
        return exp[(log[a] + log[b]) % 255]
      end
      GF.g = {}
      for i = 1, QR_EC do GF.g[i] = 0 end
      GF.g[QR_EC], GF.root, GF.gi = 1, 1, 1
    end
    local mul, g = GF.mul, GF.g
    while GF.gi <= QR_EC and used < units do             -- generator polynomial, one factor per step
      for k = 1, QR_EC do
        g[k] = mul(g[k], GF.root)
        if k < QR_EC then g[k] = bxor(g[k], g[k + 1]) end
      end
      GF.root = mul(GF.root, 2)
      GF.gi = GF.gi + 1
      used = used + (FASTX and 3 or 15)
    end
    if GF.gi <= QR_EC then return false, used end
    GF.div = g
    j.phase = 3
    return false, used
  end
  if j.phase == 3 then                                  -- Reed-Solomon remainder, a few data bytes per call
    if not j.ec then j.ec, j.di = {}, 1; for i = 1, QR_EC do j.ec[i] = 0 end end
    local ec, div, mul = j.ec, GF.div, GF.mul
    while j.di <= QR_DATA and used < units do
      local f = bxor(j.data[j.di], ec[1])
      for i = 1, QR_EC - 1 do ec[i] = ec[i + 1] end
      ec[QR_EC] = 0
      for i = 1, QR_EC do ec[i] = bxor(ec[i], mul(div[i], f)) end
      j.di = j.di + 1
      used = used + (FASTX and 4 or 18)
    end
    if j.di <= QR_DATA then return false, used end
    for i = 1, QR_EC do j.data[#j.data + 1] = ec[i] end
    j.phase = 4
    return false, used
  end
  local N = QR_N
  local function set(xx, yy, v) j.m[yy][xx] = v and 1 or 0; j.fm[yy][xx] = true end
  if j.phase == 4 then                                  -- fixed patterns, part 1: timing and finders
    j.m, j.fm = {}, {}
    for y = 0, N - 1 do j.m[y], j.fm[y] = {}, {} end
    for i = 0, N - 1 do set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) end
    j.phase, j.fi = 4.2, 1
    return false, units
  end
  if j.phase == 4.2 then                                -- one finder pattern per call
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
    local c = ({ { 3, 3 }, { N - 4, 3 }, { 3, N - 4 } })[j.fi]
    finder(c[1], c[2])
    j.fi = j.fi + 1
    if j.fi <= 3 then return false, units end
    j.phase = 4.5
    return false, units
  end
  if j.phase == 4.5 then                                -- part 2: alignment pattern and format bits
    for dy = -2, 2 do
      for dx = -2, 2 do set(22 + dx, 22 + dy, math.max(math.abs(dx), math.abs(dy)) ~= 1) end
    end
    local fmt = 30660                                   -- format bits for ECC L, mask 0
    local function fb(i) return math.floor(fmt / 2 ^ i) % 2 == 1 end
    for i = 0, 5 do set(8, i, fb(i)) end
    set(8, 7, fb(6)); set(8, 8, fb(7)); set(7, 8, fb(8))
    for i = 9, 14 do set(14 - i, 8, fb(i)) end
    for i = 0, 7 do set(N - 1 - i, 8, fb(i)) end
    for i = 8, 14 do set(8, N - 15 + i, fb(i)) end
    set(8, N - 8, true)
    j.phase, j.right, j.bit = 5, N - 1, 0
    return false, units
  end
  if j.phase == 5 then                                  -- data modules in the zigzag order + mask 0
    local m, fn, data = j.m, j.fm, j.data
    local total = #data * 8
    while j.right >= 1 and used < units do
      if j.right == 6 then j.right = 5 end
      local right = j.right
      local up = math.floor((right + 1) / 2) % 2 == 0
      local v0 = j.vert or 0
      local v1 = math.min(N - 1, v0 + 9)                -- 10 rows of this column pair per step
      for vert = v0, v1 do
        local yy = up and (N - 1 - vert) or vert
        for k = 0, 1 do
          local xx = right - k
          if not fn[yy][xx] then
            local v = 0
            local i = j.bit
            if i < total then
              v = math.floor(data[math.floor(i / 8) + 1] / 2 ^ (7 - i % 8)) % 2
              j.bit = i + 1
            end
            if (xx + yy) % 2 == 0 then v = 1 - v end
            m[yy][xx] = v
          end
        end
      end
      used = used + 8
      if v1 < N - 1 then j.vert = v1 + 1
      else j.vert = nil; j.right = j.right - 2 end
    end
    if j.right >= 1 then return false, used end
    j.phase, j.row, j.runs = 6, 0, {}
    return false, used
  end
  -- phase 6: dark runs per row (x, y, length), so drawing is a single loop
  local m, runs = j.m, j.runs
  while j.row < N and used < units do
    local row, xx = m[j.row], 0
    while xx < N do
      if row[xx] == 1 then
        local s = xx
        while xx < N and row[xx] == 1 do xx = xx + 1 end
        runs[#runs + 1] = s; runs[#runs + 1] = j.row; runs[#runs + 1] = xx - s
      else
        xx = xx + 1
      end
    end
    j.row = j.row + 1
    used = used + 3
  end
  if j.row < N then return false, used end
  tr.qrRuns = runs
  return true, used
end

local QR_LIGHT, QR_DARK = lcd.RGB(230, 240, 242), lcd.RGB(0, 0, 0)   -- never from the palette: phones need dark on light
local function drawQr(runs, x, y, px)
  lcd.drawFilledRectangle(x - 2 * px, y - 2 * px, (QR_N + 4) * px, (QR_N + 4) * px, LIGHT and ONALARM or QR_LIGHT)   -- quiet zone
  for k = 1, #runs, 3 do
    lcd.drawFilledRectangle(x + runs[k] * px, y + runs[k + 1] * px, runs[k + 2] * px, px, QR_DARK)
  end
end

local function trUrl(lat, lon)
  local u = MAPS_URL .. string.format("%.6f,%.6f", lat, lon)
  if #u > QR_DATA - 2 then u = MAPS_URL .. string.format("%.5f,%.5f", lat, lon) end
  return u
end

-- ---------------------------------------------------------------- map projection (job)
local SCALES = { 10, 20, 50, 100, 200, 500, 1000, 2000, 5000 }
local function projectJob(tr, j, units)
  if not tr.box then return false, units end           -- map area known after the first frame
  local used = 0
  local h = tr.home
  if not j.ex then
    j.ex, j.ny, j.i = { 0 }, { 0 }, 1
    j.minx, j.maxx, j.miny, j.maxy = 0, 0, 0, 0
  end
  while j.i <= tr.n and used < units do                 -- metres east / north of home
    local _, dx, dy = trGeo(h[1], h[2], tr.lat[j.i], tr.lon[j.i])
    j.ex[j.i + 1], j.ny[j.i + 1] = dx, dy
    if dx < j.minx then j.minx = dx elseif dx > j.maxx then j.maxx = dx end
    if dy < j.miny then j.miny = dy elseif dy > j.maxy then j.maxy = dy end
    j.i = j.i + 1
    used = used + 0.5
  end
  if j.i <= tr.n then return false, used end
  if not j.px then
    local x0, y0, x1, y1 = tr.box[1], tr.box[2], tr.box[3], tr.box[4]
    local span = math.max(j.maxx - j.minx, j.maxy - j.miny, 30) * 1.15
    j.sc = math.min((x1 - x0 - 30) / span, (y1 - y0 - 34) / span)
    j.cx, j.cy = (j.minx + j.maxx) / 2, (j.miny + j.maxy) / 2
    j.mx, j.my = (x0 + x1) / 2, (y0 + y1) / 2
    j.px, j.py, j.k = {}, {}, 1
  end
  local n = #j.ex
  while j.k <= n and used < units do                    -- screen positions
    j.px[j.k] = math.floor(j.mx + (j.ex[j.k] - j.cx) * j.sc + 0.5)
    j.py[j.k] = math.floor(j.my - (j.ny[j.k] - j.cy) * j.sc + 0.5)
    j.k = j.k + 1
    used = used + 0.25
  end
  if j.k <= n then return false, used end
  -- drawing list: at most TR_DRAW dots, colour fading from home to the last fix (a few dots per step)
  if not j.dots then
    j.dots, j.di, j.step = {}, 2, math.max(1, math.ceil((n - 1) / TR_DRAW))
    return false, used + 3
  end
  local dots = j.dots
  while j.di <= n and used < units do
    local i = j.di
    dots[#dots + 1] = j.px[i]; dots[#dots + 1] = j.py[i]
    local recent = i - 1 > tr.n - math.max(2, math.ceil(TR_RECENT * TR_EVERY / (tr.every or TR_EVERY)))
    if recent and not j.rf then j.rf = #dots / 3 + 1 end
    dots[#dots + 1] = recent and 9 or math.max(1, math.ceil((i - 1) / (n - 1) * 8))   -- index in PATHCOL
    j.di = (i < n and i + j.step > n) and n or (i + j.step)   -- the last fix is always in the list
    used = used + 0.25
  end
  if j.di <= n then return false, used end
  if used > 2 then return false, units end              -- summary values below get a call of their own
  local scale = SCALES[1]
  for _, s in ipairs(SCALES) do if s * j.sc <= (tr.box[3] - tr.box[1]) * 0.3 then scale = s end end
  -- summary values and the last fix relative to home (computed once)
  local d, dx, dy = trGeo(h[1], h[2], tr.lat[tr.n], tr.lon[tr.n])
  local deg, dir = trBearing(dx, dy)
  local secs = math.floor(tr.secs or 0)
  tr.view = { dots = dots, rf = j.rf or (#dots / 3 + 1), hx = j.px[1], hy = j.py[1], lx = j.px[n], ly = j.py[n],
              sw = math.floor(scale * j.sc + 0.5), slabel = trMetres(scale),
              d = trMetres(d), dir = dir, deg = deg, lat = tr.lat[tr.n], lon = tr.lon[tr.n],
              rows = { { "FLIGHT", string.format("%02d:%02d", math.floor(secs / 60), secs % 60) },
                       { "DISTANCE", trMetres(tr.dist) },
                       { "MAX FROM HOME", trMetres(tr.maxd) },
                       { "LANDED", trMetres(d) .. " " .. dir } } }
  return true, used + 20
end

-- ---------------------------------------------------------------- saved flights (3 slots on the SD card)
-- <widget folder>/track1.txt .. track3.txt. Header: T,<summary|lost>,secs,dist,maxd,home lat,home lon,seq,stamp
-- The newest flight (highest seq) is shown after a radio start; a tap in full screen shows the older ones.
local TR_SLOTS = 3
local SL = { seq = {}, stamp = {}, order = {}, k = 0, scanned = false }
local function trFile(k) return "/WIDGETS/SQTRACE/track" .. k .. ".txt" end
local function slOrder()
  local o = {}
  for k = 1, TR_SLOTS do if SL.seq[k] then o[#o + 1] = k end end
  table.sort(o, function(a, b) return SL.seq[a] > SL.seq[b] end)
  SL.order = o
end

local HDR = "^T,(%a+),(%d+),(%d+),(%d+),([%-%d%.]+),([%-%d%.]+),?(%d*),?([^\n]*)"
-- reads the header of one slot per call (radio start)
local function slScanStep()
  SL.k = SL.k + 1
  local k = SL.k
  local ok, f = pcall(io.open, trFile(k), "r")
  if ok and f then
    local s = io.read(f, 100) or ""
    io.close(f)
    local show, _, _, _, _, _, seq, stamp = string.match(s, HDR)
    if show then SL.seq[k], SL.stamp[k] = tonumber(seq) or 0, stamp end
  end
  if k >= TR_SLOTS then SL.scanned = true; slOrder() end
end

local function trNew()
  return { lat = {}, lon = {}, n = 0, every = TR_EVERY, t = -TR_EVERY, dist = 0, maxd = 0 }
end

local function trStamp()
  local dt = getDateTime and getDateTime()
  if not dt then return "" end
  return string.format("%04d-%02d-%02d %02d:%02d", dt.year, dt.mon, dt.day, dt.hour, dt.min)
end

local function saveJob(tr, j, units)
  local first = not j.i
  local ok, f = pcall(io.open, trFile(tr.slot), first and "w" or "a")
  if not ok or not f then return true, 1 end
  if first then
    io.write(f, string.format("T,%s,%d,%d,%d,%.6f,%.6f,%d,%s\n", tr.show or "summary", math.floor(tr.secs or 0),
      math.floor(tr.dist), math.floor(tr.maxd), tr.home[1], tr.home[2], tr.seq, tr.stamp or ""))
    j.i = 1
  end
  local parts = {}
  local last = math.min(tr.n, j.i + math.floor(units / 2) - 1)
  for i = j.i, last do parts[#parts + 1] = string.format("%.6f,%.6f\n", tr.lat[i], tr.lon[i]) end
  if #parts > 0 then io.write(f, table.concat(parts)) end
  io.close(f)
  j.i = last + 1
  return j.i > tr.n, 2 * #parts + 4
end

-- loads saved slot j.slot in 512 byte pieces, then queues the map and the QR code
local function loadJob(tr, j, units)
  if not j.started then
    j.started, j.pos, j.rest = true, 0, ""
  end
  local ok, f = pcall(io.open, trFile(j.slot), "r")
  if not ok or not f then return true, 1 end
  if j.pos > 0 and io.seek then io.seek(f, j.pos) end
  if j.pos > 0 and not io.seek then                     -- no seek: skip what was already read
    local skip = j.pos
    while skip > 0 do local s = io.read(f, math.min(skip, 512)); if not s or s == "" then break end; skip = skip - #s end
  end
  local s = io.read(f, 512)
  io.close(f)
  if not s or s == "" then
    if tr.n >= 2 and j.ok then
      tr.fromFile = true
      trJob(tr, projectJob)
      tr.jobs[#tr.jobs + 1] = { fn = qrJob, text = trUrl(tr.lat[tr.n], tr.lon[tr.n]) }
    else
      tr.n, tr.show = 0, nil
    end
    return true, 2
  end
  j.pos = j.pos + #s
  local txt = j.rest .. s
  local used = 2
  for line in string.gmatch(txt, "([^\n]*)\n") do
    if not j.ok then
      local show, secs, dist, maxd, hlat, hlon, seq, stamp = string.match(line, HDR)
      if not show then tr.n = 0; return true, used end
      j.ok = true
      tr.show, tr.secs, tr.dist, tr.maxd = show, tonumber(secs), tonumber(dist), tonumber(maxd)
      tr.home, tr.slot, tr.seq, tr.stamp = { tonumber(hlat), tonumber(hlon) }, j.slot, tonumber(seq) or 0, stamp
    else
      local a, b = string.match(line, "^([%-%d%.]+),([%-%d%.]+)")
      if a and tr.n < TR_MAX then tr.n = tr.n + 1; tr.lat[tr.n], tr.lon[tr.n] = tonumber(a), tonumber(b) end
    end
    used = used + 1
  end
  j.rest = string.match(txt, "([^\n]*)$") or ""
  return false, used
end

local function trShowSlot(widget, idx)
  local tr = trNew()
  widget.tr, widget.idx = tr, idx
  tr.jobs = { { fn = loadJob, slot = SL.order[idx] } }
end

-- ---------------------------------------------------------------- recording
local function trAdd(tr, lat, lon, now)
  if tr.n > 0 then
    if now - tr.t < tr.every then return end
    local d = trGeo(tr.lat[tr.n], tr.lon[tr.n], lat, lon)
    if d < TR_MIN_M then return end
    tr.dist = tr.dist + d
  end
  if tr.n >= TR_MAX then                                -- full: keep every second point, record half as often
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

-- the flight ended: pick a slot (empty or oldest), queue saving, map and QR (each split over several calls)
local function trFinish(tr)
  local slot, maxs = nil, 0
  if tr.keepSlot and tr.slot then slot, maxs = tr.slot, tr.seq - 1 end   -- resumed flight: same slot
  for k = 1, TR_SLOTS do
    if slot then break end
    if SL.seq[k] then
      if SL.seq[k] > maxs then maxs = SL.seq[k] end
    elseif not slot then slot = k end
  end
  if not slot then
    slot = 1
    for k = 2, TR_SLOTS do if SL.seq[k] < SL.seq[slot] then slot = k end end
  end
  tr.slot, tr.seq, tr.stamp = slot, maxs + 1, trStamp()
  SL.seq[slot], SL.stamp[slot] = tr.seq, tr.stamp
  slOrder()
  tr.view, tr.qrRuns = nil, nil
  tr.jobs = {}
  trJob(tr, saveJob)
  trJob(tr, projectJob)
  tr.jobs[#tr.jobs + 1] = { fn = qrJob, text = trUrl(tr.lat[tr.n], tr.lon[tr.n]) }
end

-- called from refresh and background: arm state from the Betaflight/INAV FM sensor ("*" = disarmed)
local function trUpdate(widget, bg)
  if not SL.scanned then
    slScanStep()
    local cur = widget.tr
    if SL.scanned and SL.order[1] and (not cur or (cur.n == 0 and not cur.armed)) then trShowSlot(widget, 1) end
  end
  local tr = widget.tr
  if tr == nil then tr = trNew(); widget.tr = tr; widget.idx = 1 end
  local _, disarmed, fromSensor = flightMode()
  local g, live = readTel("GPS")
  local fix = nil
  if live and type(g) == "table" and g.lat and g.lon and (g.lat ~= 0 or g.lon ~= 0) then fix = g end
  local armed = fromSensor and live and not disarmed
  local now = getTime()
  -- short dropout (link warning for a few seconds): the flight goes on, nothing is saved yet
  if live then tr.lossT = nil
  elseif tr.armed then
    tr.lossT = tr.lossT or now
    if now - tr.lossT < TR_GRACE then armed = true end
  end
  if armed and not tr.armed then
    if tr.show == "lost" and tr.endT and now - tr.endT < TR_RESUME and not tr.fromFile then
      tr.show, tr.jobs, tr.view, tr.qrRuns = nil, {}, nil, nil   -- link came back while still armed: same flight
      tr.keepSlot = true                                -- saved again later into the same slot
    else
      tr = trNew(); widget.tr, widget.idx = tr, 1       -- new flight: the page starts again
      tr.t0 = now
    end
  end
  if armed and fix then
    if not tr.home then tr.home = { fix.lat, fix.lon } end
    trAdd(tr, fix.lat, fix.lon, now)
  end
  if tr.armed and not armed then                        -- flight ended: disarm, or telemetry lost while armed
    tr.secs = ((tr.lossT or now) - (tr.t0 or now)) / 100   -- a lost flight ends when the link dropped
    tr.endT = now
    tr.lossT = nil
    if tr.n >= 2 and tr.home then
      tr.show = live and "summary" or "lost"
      trFinish(tr)
    end
  end
  tr.armed = armed
  if bg and tr.jobs and tr.jobs[1] then trWork(tr, TR_BUDGET_BG) end
end

-- end of refresh(), after drawing
local function trWorkFg(widget)
  local tr = widget.tr
  if tr and tr.jobs and tr.jobs[1] then trWork(tr, getUsage and 1000 or TR_BUDGET) end
end

-- tap in widget full screen mode: next older saved flight
local function trTap(widget)
  local tr = widget.tr
  if not tr or tr.armed or (tr.jobs and tr.jobs[1]) or #SL.order < 2 then return end
  trShowSlot(widget, (widget.idx or 1) % #SL.order + 1)
end

-- ---------------------------------------------------------------- drawing (precomputed data only)
local TR_ANIM = 250         -- the path draws itself from home to the last fix in 2.5 s
local TR_DOTS = false       -- path style: false = line, true = dotted (set by the build: trace_style)
local TR_LIVE = 500         -- while armed, the live map is projected again every 5 s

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
  local tx, ty = math.floor(x + sx * L), math.floor(y + sy * L)
  local fx, fy = math.floor(x - sx * L), math.floor(y - sy * L)
  lcd.drawLine(fx, fy, tx, ty, SOLID, col)
  lcd.drawLine(fx + 1, fy, tx + 1, ty, SOLID, col)
  for _, s in ipairs({ -1, 1 }) do
    local b = a + math.pi + s * 0.5
    lcd.drawLine(tx, ty, math.floor(tx + math.sin(b) * 9), math.floor(ty - math.cos(b) * 9), SOLID, col)
  end
end

local function stampText(st)
  local y, m, d, hm = string.match(st or "", "^(%d+)-(%d+)-(%d+) (%d+:%d+)")
  if not y then return "" end
  return (DATE_DM and (d .. "." .. m) or (m .. "." .. d)) .. "  " .. hm
end

-- map in the box x0..x1 / top..bot; during the animation the pin follows the drawn path
-- dotted path (TR_DOTS): 3 px dots every 5 px along the track, built a few segments per frame
local function buildPts(v)
  local dots, pts = v.dots, v.pts
  if not pts then pts = {}; v.pts, v.pk, v.ax, v.ay = pts, 1, v.hx, v.hy end
  local seg = 0
  while v.pk <= #dots and seg < 25 do
    local bx, by, c = dots[v.pk], dots[v.pk + 1], dots[v.pk + 2]
    local dx, dy = bx - v.ax, by - v.ay
    local steps = math.max(1, math.floor(math.max(math.abs(dx), math.abs(dy)) / 5))
    for i = 1, steps do
      pts[#pts + 1] = math.floor(v.ax + dx * i / steps + 0.5)
      pts[#pts + 1] = math.floor(v.ay + dy * i / steps + 0.5)
      pts[#pts + 1] = c
    end
    v.ax, v.ay, v.pk, seg = bx, by, v.pk + 3, seg + 1
  end
  return v.pk > #dots
end

-- mini pixel drone (quad seen from above: 4 rotors, arms, body) centred on x, y
local DRONE = { ".111.......111.", "1...1.....1...1", "1...1.....1...1", ".111.1...1.111.", ".....11111.....",
                ".....11111.....", ".....11111.....", ".111.1...1.111.", "1...1.....1...1", "1...1.....1...1",
                ".111.......111." }
local DRONE_R = nil
local function drone(x, y, col)
  if not DRONE_R then                                   -- runs of set pixels: { x, y, length } per run
    DRONE_R = {}
    for r = 1, #DRONE do
      local row, c = DRONE[r], 1
      while c <= #row do
        if string.sub(row, c, c) == "1" then
          local e = c
          while string.sub(row, e + 1, e + 1) == "1" do e = e + 1 end
          DRONE_R[#DRONE_R + 1] = { c - 1, r - 1, e - c + 1 }
          c = e + 1
        else c = c + 1 end
      end
    end
  end
  local ox, oy = x - 7, y - 5
  lcd.drawFilledRectangle(ox - 1, oy - 1, 17, 13, BG)   -- keep it readable over the path
  for _, q in ipairs(DRONE_R) do lcd.drawFilledRectangle(ox + q[1], oy + q[2], q[3], 1, col) end
end

-- map in the box x0..x1 / top..bot. The path draws itself from home to the last fix (TR_ANIM):
-- line style: the pin follows the drawn end; dotted style: a bigger dot leads and the pin waits at the end
-- path colours: 1..8 fade from home to the last fix, 9 = the last seconds. Rebuilt when the palette changes.
local PATHCOL = {}
local function pathColours()
  if PATHCOL.light == LIGHT then return end
  for k = 1, 8 do
    local t = (k / 8) ^ 1.6
    if LIGHT then PATHCOL[k] = lcd.RGB(math.floor(169 - 155 * t), math.floor(184 - 84 * t), math.floor(189 - 73 * t))
    else PATHCOL[k] = lcd.RGB(math.floor(45 + 85 * t), math.floor(60 + 140 * t), math.floor(70 + 140 * t)) end
  end
  PATHCOL[9], PATHCOL.light = HEAD, LIGHT
end

local function drawMap(tr, v, x0, top, x1, bot, now, lost)
  pathColours()
  local list, step = v.dots, 3
  if TR_DOTS then
    if not buildPts(v) then
      if v.anim then v.anim = now; list = {}               -- animation starts once the dots are ready
      else list = (tr.ptsV and tr.ptsV.pts) or {} end      -- live map: previous dots until the new ones are ready
    else list = v.pts; tr.ptsV = v end
  end
  local nd = #list / step
  local shown = nd
  if v.anim then shown = math.min(nd, math.floor(nd * (now - v.anim) / TR_ANIM)) end
  local done = shown >= nd
  if done and #list > 0 then v.anim = nil end
  if lost and done then lcd.drawLine(v.hx, v.hy, v.lx, v.ly, DOTTED, LOSTLINE) end
  if TR_DOTS then
    for k = 1, shown * 3, 3 do lcd.drawFilledRectangle(list[k] - 1, list[k + 1] - 1, 3, 3, PATHCOL[list[k + 2]]) end
  else
    local ax, ay = v.hx, v.hy                           -- continuous line from home to the last fix
    local rk = (v.rf - 1) * 3 + 1                       -- the last seconds: brighter (HEAD) and 3 px thick
    for k = 1, shown * 3, 3 do
      local bx, by, c = list[k], list[k + 1], PATHCOL[list[k + 2]]
      lcd.drawLine(ax, ay, bx, by, SOLID, c)
      lcd.drawLine(ax + 1, ay, bx + 1, by, SOLID, c)
      lcd.drawLine(ax, ay + 1, bx, by + 1, SOLID, c)
      if k >= rk then lcd.drawLine(ax + 1, ay + 1, bx + 1, by + 1, SOLID, c); lcd.drawLine(ax - 1, ay, bx - 1, by, SOLID, c) end
      ax, ay = bx, by
    end
  end
  lcd.drawRectangle(v.hx - 5, v.hy - 5, 11, 11, HEAD)
  lcd.drawText(v.hx + 9, v.hy - 7, "H", SMLSIZE + HEAD)
  -- the pin waits at the last fix; a mini drone flies the path while it draws (and sits on the live position)
  if tr.armed then drone(v.lx, v.ly, HEAD)
  else
    pin(v.lx, v.ly, ORANGE)
    if not done and shown > 0 then drone(list[shown * 3 - 2], list[shown * 3 - 1], HEAD) end
  end
  local nx, ny = x0 + 2, top + 2
  if lcd.drawFilledTriangle then lcd.drawFilledTriangle(nx + 5, ny, nx, ny + 10, nx + 10, ny + 10, LABEL)
  else lcd.drawFilledRectangle(nx + 3, ny, 5, 10, LABEL) end
  lcd.drawText(nx + 1, ny + 11, "N", SMLSIZE + LABEL)
  local sx, sy = x0 + 2, bot - 4
  lcd.drawFilledRectangle(sx, sy, v.sw, 1, LABEL)
  lcd.drawFilledRectangle(sx, sy - 3, 1, 4, LABEL)
  lcd.drawFilledRectangle(sx + v.sw - 1, sy - 3, 1, 4, LABEL)
  lcd.drawText(sx + v.sw + 6, sy - 7, v.slabel, SMLSIZE + LABEL)
  return done
end

-- label + dot value; returns the next y
local function field(label, value, x, y, cp, col, lh)
  lcd.drawText(x, y, label, SMLSIZE + LABEL)
  y = y + lh + 4
  dotText(value, x, y, cp, cp - 1, col)
  return y + 6 * cp + 6
end

-- the whole TRACE page below the telemetry bar: map on the left, values and QR code on the right,
-- flight number / date at the bottom
local function drawPage(widget, z, top, bot, lh, full)
  local tr = widget.tr
  local now = getTime()
  local compact = z.w < 400                           -- 320x240: wider right column, short labels
  local rw = math.floor(z.w * (compact and 0.46 or 0.40))
  local split = z.x + z.w - rw
  local x0, x1 = z.x + 12, split - 10
  local px0, pw = split + 12, rw - 20
  local box = tr.box
  if not box or box[1] ~= x0 or box[2] ~= top or box[3] ~= x1 or box[4] ~= bot then
    tr.box = { x0, top, x1, bot }                       -- map area changed: project again
    if box and tr.view then tr.view = nil; trJob(tr, projectJob) end
  end
  lcd.drawLine(split, top, split, bot, DOTTED, SEP)
  -- bottom line
  local by = bot + 6
  local nsl = #SL.order
  if tr.armed then
    if tr.lossT then lcd.drawText(z.x + 12, by, "NO TELEMETRY: STILL RECORDING", SMLSIZE + WARNTXT)
    else lcd.drawText(z.x + 12, by, "RECORDING", SMLSIZE + ORANGE) end
  elseif tr.show then
    local idx = tr.fromFile and (widget.idx or 1) or 1
    local t = (idx == 1) and "LAST FLIGHT" or "OLDER FLIGHT"
    if nsl > 1 then t = t .. "  " .. idx .. "/" .. nsl end
    lcd.drawText(z.x + 12, by, t, SMLSIZE + LABEL)
    lcd.drawText(z.x + 12 + (lcd.sizeText(t, SMLSIZE) or 80) + 14, by, stampText(tr.stamp), SMLSIZE + VALUE)
    if full and nsl > 1 then
      local h = "TAP: OLDER FLIGHT"
      lcd.drawText(z.x + z.w - 12 - (lcd.sizeText(h, SMLSIZE) or 100), by, h, SMLSIZE + DIMVAL)
    end
  end
  -- live map: projected again every few seconds while armed
  if tr.armed and tr.n >= 2 and tr.home and tr.box and not (tr.jobs and tr.jobs[1])
     and (not tr.view or now - (tr.projT or 0) >= TR_LIVE) then
    tr.projT = now
    trJob(tr, projectJob)
  end
  local v = tr.view
  local cp = (z.w >= 400) and 4 or 3
  if not v or tr.n < 2 then
    local y = top + 4
    if tr.armed then
      lcd.drawText(px0, y, "RECORDING", SMLSIZE + ORANGE)
      lcd.drawText(px0, y + lh + 4, tr.home and "MAP IN A FEW SECONDS" or "WAITING FOR GPS", SMLSIZE + LABEL)
    elseif SL.scanned and nsl == 0 and not (tr.jobs and tr.jobs[1]) then
      lcd.drawText(px0, y, "NO FLIGHT YET", SMLSIZE + LABEL)
      lcd.drawText(px0, y + lh + 4, "ARM TO RECORD A TRACE", SMLSIZE + DIMVAL)
    else
      lcd.drawText(px0, y, "PREPARING...", SMLSIZE + LABEL)
    end
    return
  end
  if v.anim == nil and not v.played and not tr.armed then v.anim, v.played = now, true end
  local lost = tr.show == "lost" and not tr.armed
  drawMap(tr, v, x0, top, x1, bot, now, lost)
  -- right panel
  local y = top
  if tr.armed then
    local secs = math.floor((now - (tr.t0 or now)) / 100)
    lcd.drawText(px0, y, tr.lossT and "NO TELEMETRY" or "RECORDING", SMLSIZE + (tr.lossT and WARNTXT or ORANGE)); y = y + lh + 8
    y = field("FLIGHT", string.format("%02d:%02d", math.floor(secs / 60), secs % 60), px0, y, cp, HEAD, lh)
    y = field("FROM HOME", v.d .. " " .. v.dir, px0, y, cp, VALUE, lh)
    field("DISTANCE", trMetres(tr.dist), px0, y, cp, VALUE, lh)
    return
  end
  if lost then
    lcd.drawText(px0, y, "CRASH FINDER", SMLSIZE + RED); y = y + lh + 6
    lcd.drawText(px0, y, compact and "FROM HOME" or "LAST FIX FROM HOME", SMLSIZE + LABEL); y = y + lh + 5
    local t = v.d .. " " .. v.dir
    local big = cp
    if dotWidth(t, big) + 34 > pw then big = big - 1 end
    dotText(t, px0, y, big, big - 1, ORANGE)
    arrow(px0 + dotWidth(t, big) + 18, y + math.floor(5 * big / 2), v.deg, 11, ORANGE)
    y = y + 6 * big + 7
    lcd.drawText(px0, y, string.format(compact and "%.5f %.5f" or "%.6f  %.6f", v.lat, v.lon), SMLSIZE + ORANGE); y = y + lh + 8
  else
    local c2 = px0 + math.floor(pw / 2) + 4
    local cs = cp - 1
    local r = v.rows
    field(r[1][1], r[1][2], px0, y, cs, HEAD, lh)
    y = field(r[2][1], r[2][2], c2, y, cs, VALUE, lh)
    field(compact and "MAX" or "MAX HOME", r[3][2], px0, y, cs, VALUE, lh)
    y = field(r[4][1], r[4][2], c2, y, cs, VALUE, lh) + 2
  end
  -- QR code of the last position, as big as the space allows
  local px = math.floor(math.min(bot - y, pw) / (QR_N + 4))
  if px >= 2 then
    if tr.qrRuns then drawQr(tr.qrRuns, px0 + 2 * px, y + 2 * px, px)
    else lcd.drawText(px0, y + 4, "QR CODE...", SMLSIZE + LABEL) end
  end
end

-- test helper (PC only): encode a text in one go
local function qrEncodeNow(text)
  local t = { jobs = {} }
  t.jobs[1] = { fn = qrJob, text = text }
  local j = t.jobs[1]
  while true do
    local done = qrJob(t, j, 100000)
    if done then break end
  end
  return j.m
end

TRACE = { update = trUpdate, work = trWorkFg, page = drawPage, tap = trTap, qrEncode = qrEncodeNow }
