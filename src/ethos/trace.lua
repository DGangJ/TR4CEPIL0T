-- ================================================================ page 3: TPTrace (GPS track + crash finder)
-- Port of the EdgeTX TPTrace widget (v1.2). While armed, the GPS position is recorded (every 1 s, when it moved
-- at least 10 m). After a disarm the page shows the flight track with a summary; after a telemetry loss while
-- armed it shows the crash finder (distance / bearing from home and a QR code that opens the last position in
-- Google Maps). The last 3 flights are saved in SCRIPTS:/tr4ce/track1..3.txt; tap the page for the older ones.
-- Recording runs in a background task (system.registerTask) so it goes on while another page is on screen;
-- without tasks it runs from the wakeup of every TR4CEPIL0T widget.
-- Heavy work (saving, loading, map projection, QR encoding) is split into small jobs, a few per wakeup.
-- Times are in seconds (os.clock).
local TR_MAX = 300          -- points kept; when full, every second point is dropped and the interval doubles
local TR_DRAW = 100         -- at most this many path segments drawn per frame
local TR_EVERY = 1          -- seconds between points
local TR_MIN_M = 10         -- minimum movement between points (metres)
local TR_RESUME = 30        -- telemetry back within 30 s while still armed: same flight
local TR_GRACE = 5          -- a telemetry dropout must last 5 s before the crash finder opens
local TR_RECENT = 12        -- the last ~12 s of the track are drawn brighter and thicker
local TR_BUDGET = 40        -- work units per update (1 unit ~ 100 Lua instructions)
local TR_ANIM = 2.5         -- the path draws itself from home to the last fix in 2.5 s
local TR_LIVE = 5           -- while armed, the live map is projected again every 5 s
local TR_SLOTS = 3
local MAPS_URL = "https://maps.google.com/?q="
local TRK_FILE = DIR .. "track"
local SIM_FILE = DIR .. "simtest.txt"

local function trGeo(lat1, lon1, lat2, lon2)
  local k = math.cos(math.rad((lat1 + lat2) / 2))
  local dx = (lon2 - lon1) * 111320 * k
  local dy = (lat2 - lat1) * 110540
  return math.sqrt(dx * dx + dy * dy), dx, dy
end

local DIRS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }
local function trBearing(dx, dy)
  local a = math.deg(math.atan(dx, dy)) % 360
  return a, DIRS[math.floor((a + 22.5) / 45) % 8 + 1]
end

local function trMetres(m)
  if m >= 1000 then return string.format("%.1fKM", m / 1000) end
  return string.format("%dM", math.floor(m + 0.5))
end

-- ---------------------------------------------------------------- jobs (work split over several calls)
local function trJob(tr, fn, extra)
  tr.jobs = tr.jobs or {}
  local j = extra or {}
  j.fn = fn
  tr.jobs[#tr.jobs + 1] = j
end

local function trWork(tr, units)
  local jobs = tr.jobs
  while jobs and jobs[1] and units > 0 do
    local done, used = jobs[1].fn(tr, jobs[1], math.min(units, 8))
    units = units - math.max(1, used or 1)
    if done then table.remove(jobs, 1) end
  end
end

-- ---------------------------------------------------------------- QR code (version 3, ECC L, byte mode, mask 0)
local QR_N, QR_DATA, QR_EC = 29, 55, 15
local GF = nil                                          -- shared GF(256) tables

local function qrJob(tr, j, units)
  local used = 0
  if not j.phase then                                   -- data bytes (short text: one step)
    local text, bits = j.text, {}
    local function put(v, n) for i = n - 1, 0, -1 do bits[#bits + 1] = (v >> i) & 1 end end
    put(4, 4); put(#text, 8)
    for i = 1, #text do put(string.byte(text, i), 8) end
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
    j.data, j.phase = data, 2
    return false, units
  end
  if j.phase == 2 then                                  -- GF(256) tables and the generator polynomial
    if not GF then
      local exp, log, x = {}, {}, 1
      for i = 0, 254 do
        exp[i], log[x] = x, i
        x = x * 2
        if x >= 256 then x = x ~ 285 end
      end
      local function mul(a, b)
        if a == 0 or b == 0 then return 0 end
        return exp[(log[a] + log[b]) % 255]
      end
      local g, root = {}, 1
      for i = 1, QR_EC do g[i] = 0 end
      g[QR_EC] = 1
      for _ = 1, QR_EC do
        for k = 1, QR_EC do
          g[k] = mul(g[k], root)
          if k < QR_EC then g[k] = g[k] ~ g[k + 1] end
        end
        root = mul(root, 2)
      end
      GF = { mul = mul, div = g }
      used = 8
    end
    j.phase = 3
    return false, used
  end
  if j.phase == 3 then                                  -- Reed-Solomon remainder, a few data bytes per step
    if not j.ec then j.ec, j.di = {}, 1; for i = 1, QR_EC do j.ec[i] = 0 end end
    local ec, div, mul = j.ec, GF.div, GF.mul
    while j.di <= QR_DATA and used < units do
      local f = j.data[j.di] ~ ec[1]
      for i = 1, QR_EC - 1 do ec[i] = ec[i + 1] end
      ec[QR_EC] = 0
      for i = 1, QR_EC do ec[i] = ec[i] ~ mul(div[i], f) end
      j.di = j.di + 1
      used = used + 1
    end
    if j.di <= QR_DATA then return false, used end
    for i = 1, QR_EC do j.data[#j.data + 1] = ec[i] end
    j.phase = 4
    return false, used
  end
  local N = QR_N
  if j.phase == 4 then                                  -- fixed patterns: timing, finders, alignment, format
    local m, fm = {}, {}
    for y = 0, N - 1 do m[y], fm[y] = {}, {} end
    local function set(xx, yy, v) m[yy][xx] = v and 1 or 0; fm[yy][xx] = true end
    for i = 0, N - 1 do set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0) end
    for _, c in ipairs({ { 3, 3 }, { N - 4, 3 }, { 3, N - 4 } }) do
      for dy = -4, 4 do
        for dx = -4, 4 do
          local xx, yy = c[1] + dx, c[2] + dy
          if xx >= 0 and xx < N and yy >= 0 and yy < N then
            local d = math.max(math.abs(dx), math.abs(dy))
            set(xx, yy, d ~= 2 and d ~= 4)
          end
        end
      end
    end
    for dy = -2, 2 do
      for dx = -2, 2 do set(22 + dx, 22 + dy, math.max(math.abs(dx), math.abs(dy)) ~= 1) end
    end
    local fmt = 30660                                   -- format bits for ECC L, mask 0
    local function fb(i) return (fmt >> i) & 1 == 1 end
    for i = 0, 5 do set(8, i, fb(i)) end
    set(8, 7, fb(6)); set(8, 8, fb(7)); set(7, 8, fb(8))
    for i = 9, 14 do set(14 - i, 8, fb(i)) end
    for i = 0, 7 do set(N - 1 - i, 8, fb(i)) end
    for i = 8, 14 do set(8, N - 15 + i, fb(i)) end
    set(8, N - 8, true)
    j.m, j.fm, j.phase, j.right, j.bit = m, fm, 5, N - 1, 0
    return false, 8
  end
  if j.phase == 5 then                                  -- data modules in the zigzag order + mask 0
    local m, fn, data = j.m, j.fm, j.data
    local total = #data * 8
    while j.right >= 1 and used < units do
      if j.right == 6 then j.right = 5 end
      local right = j.right
      local up = ((right + 1) // 2) % 2 == 0
      for vert = 0, N - 1 do
        local yy = up and (N - 1 - vert) or vert
        for k = 0, 1 do
          local xx = right - k
          if not fn[yy][xx] then
            local v = 0
            local i = j.bit
            if i < total then
              v = (data[i // 8 + 1] >> (7 - i % 8)) & 1
              j.bit = i + 1
            end
            if (xx + yy) % 2 == 0 then v = 1 - v end
            m[yy][xx] = v
          end
        end
      end
      j.right = j.right - 2
      used = used + 4
    end
    if j.right >= 1 then return false, used end
    j.phase = 6
    return false, used
  end
  local m, runs = j.m, {}                               -- dark runs per row (x, y, length) for drawing
  for row = 0, N - 1 do
    local r, xx = m[row], 0
    while xx < N do
      if r[xx] == 1 then
        local s0 = xx
        while xx < N and r[xx] == 1 do xx = xx + 1 end
        runs[#runs + 1] = s0; runs[#runs + 1] = row; runs[#runs + 1] = xx - s0
      else xx = xx + 1 end
    end
  end
  tr.qrRuns = runs
  return true, 8
end

local function trUrl(lat, lon)
  local u = MAPS_URL .. string.format("%.6f,%.6f", lat, lon)
  if #u > QR_DATA - 2 then u = MAPS_URL .. string.format("%.5f,%.5f", lat, lon) end
  return u
end

-- ---------------------------------------------------------------- map projection (job)
local SCALES = { 10, 20, 50, 100, 200, 500, 1000, 2000, 5000 }
local TR_SHADE = nil
local function projectJob(tr, j, units)
  -- map area from the last frame; before the page was ever drawn, the 800x480 layout (projected again on paint)
  if not tr.box then tr.box = { 16, 96, 464, 422 }; tr.boxGuess = true end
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
  local x0, y0, x1, y1 = tr.box[1], tr.box[2], tr.box[3], tr.box[4]
  local span = math.max(j.maxx - j.minx, j.maxy - j.miny, 30) * 1.15
  local sc = math.min((x1 - x0 - 40) / span, (y1 - y0 - 44) / span)
  local cx, cy = (j.minx + j.maxx) / 2, (j.miny + j.maxy) / 2
  local mx, my = (x0 + x1) / 2, (y0 + y1) / 2
  local n = #j.ex
  local px, py = {}, {}
  for k = 1, n do
    px[k] = int(mx + (j.ex[k] - cx) * sc)
    py[k] = int(my - (j.ny[k] - cy) * sc)
  end
  if not TR_SHADE then
    TR_SHADE = {}
    for k = 1, 8 do
      local t = (k / 8) ^ 1.6
      TR_SHADE[k] = lcd.RGB(int(45 + 85 * t), int(60 + 140 * t), int(70 + 140 * t))
    end
  end
  -- drawing list: at most TR_DRAW points, colour fading from home to the last fix; the last fix always in
  local dots, rf = {}, nil
  local step = math.max(1, math.ceil((n - 1) / TR_DRAW))
  local recentFrom = tr.n - math.max(2, math.ceil(TR_RECENT * TR_EVERY / (tr.every or TR_EVERY)))
  local i = 2
  while i <= n do
    dots[#dots + 1] = px[i]; dots[#dots + 1] = py[i]
    local recent = i - 1 > recentFrom
    if recent and not rf then rf = #dots // 3 + 1 end
    dots[#dots + 1] = recent and C.HEAD or TR_SHADE[math.max(1, math.ceil((i - 1) / (n - 1) * 8))]
    i = (i < n and i + step > n) and n or (i + step)
  end
  local scale = SCALES[1]
  for _, s in ipairs(SCALES) do if s * sc <= (x1 - x0) * 0.3 then scale = s end end
  local d, dx, dy = trGeo(h[1], h[2], tr.lat[tr.n], tr.lon[tr.n])
  local deg, dir = trBearing(dx, dy)
  local secs = math.floor(tr.secs or 0)
  tr.view = { dots = dots, rf = rf or (#dots // 3 + 1), hx = px[1], hy = py[1], lx = px[n], ly = py[n],
              sw = int(scale * sc), slabel = trMetres(scale),
              d = trMetres(d), dir = dir, deg = deg, lat = tr.lat[tr.n], lon = tr.lon[tr.n],
              rows = { { "FLIGHT", string.format("%02d:%02d", secs // 60, secs % 60), C.HEAD },
                       { "DISTANCE", trMetres(tr.dist), C.VALUE },
                       { "MAX HOME", trMetres(tr.maxd), C.VALUE },
                       { "LANDED", trMetres(d) .. " " .. dir, C.VALUE } } }
  return true, used + n / 4 + 10
end

-- ---------------------------------------------------------------- saved flights (3 slots)
-- Header: T,<summary|lost>,secs,dist,maxd,home lat,home lon,seq,stamp ; then one "lat,lon" line per point.
-- The newest flight (highest seq) is shown after a radio start; a tap shows the older ones.
local SL = { seq = {}, stamp = {}, order = {}, scanned = false }
local function trFile(k) return TRK_FILE .. k .. ".txt" end
local function slOrder()
  local o = {}
  for k = 1, TR_SLOTS do if SL.seq[k] then o[#o + 1] = k end end
  table.sort(o, function(a, b) return SL.seq[a] > SL.seq[b] end)
  SL.order = o
end

local HDR = "^T,(%a+),(%d+),(%d+),(%d+),([%-%d%.]+),([%-%d%.]+),?(%d*),?([^\n]*)"
local function slScan()
  for k = 1, TR_SLOTS do
    local f = io.open(trFile(k), "r")
    if f then
      local s = f:read("l") or ""
      f:close()
      local show, _, _, _, _, _, seq, stamp = string.match(s, HDR)
      if show then SL.seq[k], SL.stamp[k] = tonumber(seq) or 0, stamp end
    end
  end
  SL.scanned = true
  slOrder()
end

local function trNew()
  return { lat = {}, lon = {}, n = 0, every = TR_EVERY, t = -TR_EVERY, dist = 0, maxd = 0 }
end

local function saveJob(tr, j, units)
  local first = not j.i
  local f = io.open(trFile(tr.slot), first and "w" or "a")
  if not f then return true, 1 end
  if first then
    f:write(string.format("T,%s,%d,%d,%d,%.6f,%.6f,%d,%s\n", tr.show or "summary", math.floor(tr.secs or 0),
      math.floor(tr.dist), math.floor(tr.maxd), tr.home[1], tr.home[2], tr.seq, tr.stamp or ""))
    j.i = 1
  end
  local parts = {}
  local last = math.min(tr.n, j.i + 4 * units - 1)
  for i = j.i, last do parts[#parts + 1] = string.format("%.6f,%.6f\n", tr.lat[i], tr.lon[i]) end
  if #parts > 0 then f:write(table.concat(parts)) end
  f:close()
  j.i = last + 1
  return j.i > tr.n, #parts / 4 + 2
end

local function loadJob(tr, j, units)
  if not j.lines then
    local f = io.open(trFile(j.slot), "r")
    if not f then return true, 1 end
    local s = f:read("a") or ""
    f:close()
    j.lines, j.k = {}, 1
    for line in string.gmatch(s, "([^\n]+)") do j.lines[#j.lines + 1] = line end
    local show, secs, dist, maxd, hlat, hlon, seq, stamp = string.match(j.lines[1] or "", HDR)
    if not show then tr.n = 0; return true, 4 end
    tr.show, tr.secs, tr.dist, tr.maxd = show, tonumber(secs), tonumber(dist), tonumber(maxd)
    tr.home, tr.slot, tr.seq, tr.stamp = { tonumber(hlat), tonumber(hlon) }, j.slot, tonumber(seq) or 0, stamp
    j.k = 2
    return false, 4
  end
  local used = 0
  while j.k <= #j.lines and used < units do
    local a, b = string.match(j.lines[j.k], "^([%-%d%.]+),([%-%d%.]+)")
    if a and tr.n < TR_MAX then tr.n = tr.n + 1; tr.lat[tr.n], tr.lon[tr.n] = tonumber(a), tonumber(b) end
    j.k = j.k + 1
    used = used + 0.25
  end
  if j.k <= #j.lines then return false, used end
  if tr.n >= 2 then
    tr.fromFile = true
    trJob(tr, projectJob)
    trJob(tr, qrJob, { text = trUrl(tr.lat[tr.n], tr.lon[tr.n]) })
  else
    tr.n, tr.show = 0, nil
  end
  return true, used + 1
end

local REC = { tr = nil, idx = 1, lastUpd = -1 }          -- shared recorder state (one per radio)
local function trShowSlot(idx)
  local tr = trNew()
  REC.tr, REC.idx = tr, idx
  tr.jobs = { { fn = loadJob, slot = SL.order[idx] } }
end

-- ---------------------------------------------------------------- recording
local function trAdd(tr, lat, lon, t)
  if tr.n > 0 then
    if t - tr.t < tr.every then return end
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
  tr.lat[tr.n], tr.lon[tr.n], tr.t = lat, lon, t
  if tr.home then
    local h = trGeo(tr.home[1], tr.home[2], lat, lon)
    if h > tr.maxd then tr.maxd = h end
  end
end

-- the flight ended: pick a slot (same slot for a resumed flight, else empty or oldest), queue save, map, QR
local function trFinish(tr)
  local slot, maxs = nil, 0
  if tr.keepSlot and tr.slot then slot, maxs = tr.slot, tr.seq - 1 end
  for k = 1, TR_SLOTS do
    if slot then break end
    if SL.seq[k] then
      if SL.seq[k] > maxs then maxs = SL.seq[k] end
    else slot = k end
  end
  if not slot then
    slot = 1
    for k = 2, TR_SLOTS do if SL.seq[k] < SL.seq[slot] then slot = k end end
  end
  tr.slot, tr.seq, tr.stamp = slot, maxs + 1, os.date("%Y-%m-%d %H:%M")
  SL.seq[slot], SL.stamp[slot] = tr.seq, tr.stamp
  slOrder()
  tr.view, tr.qrRuns, tr.jobs = nil, nil, {}
  trJob(tr, saveJob)
  trJob(tr, projectJob)
  trJob(tr, qrJob, { text = trUrl(tr.lat[tr.n], tr.lon[tr.n]) })
end

-- ---------------------------------------------------------------- test mode (no drone needed)
-- TPTrace setting "Test mode" or SCRIPTS:/tr4ce/simtest.txt with one word: "lost" (telemetry lost while armed =
-- crash finder), "disarm" (normal landing = summary) or "glitch" (landing, with a 3 s and a 10 s telemetry
-- dropout in flight); the file may add "lat,lon" for home. Every TR4CEPIL0T widget then sees fake telemetry:
-- 15 s disarmed on the ground, 60 s armed flight around home, then the chosen ending.
-- The file is rewritten to "done" so the next radio start shows the saved track.
local SIM_GROUND, SIM_FLY = 15, 60
local function fakeSource(get)
  return { name = function() return "TEST" end, value = function() return get() end,
           stringValue = function() local v = get(); return v ~= nil and tostring(v) or "" end }
end

local function simStart(mode, lat, lon, fromFile)
  if mode ~= "lost" and mode ~= "disarm" and mode ~= "glitch" then SIM = nil; return end
  if not (lat and lon) then
    local f = io.open(GPS_FILE, "r")
    if f then
      local t = f:read("l") or ""
      f:close()
      lat, lon = string.match(t, "([%-%d%.]+),([%-%d%.]+)")
      lat, lon = tonumber(lat), tonumber(lon)
    end
  end
  if not (lat and lon) or (lat == 0 and lon == 0) then lat, lon = 38.736946, -9.142685 end
  local mLat, mLon = 1 / 111320, 1 / (111320 * math.cos(math.rad(lat)))
  local sim = { mode = mode, t0 = now(), live = true, cur = {}, src = {} }
  function sim.step()
    local t = now() - sim.t0
    local fly = t >= SIM_GROUND and t < SIM_GROUND + SIM_FLY
    local ended = t >= SIM_GROUND + SIM_FLY
    if ended and not sim.done then
      sim.done = true
      if fromFile then
        local w = io.open(SIM_FILE, "w")
        if w then w:write("done\n"); w:close() end
      end
    end
    local ft = t - SIM_GROUND
    if (ended and mode == "lost") or
       (mode == "glitch" and fly and ((ft >= 20 and ft < 23) or (ft >= 40 and ft < 50))) then
      sim.live = false                                -- link gone: sensors keep their last values
      return
    end
    sim.live = true
    local s = fly and ft / SIM_FLY or (ended and 1 or 0)
    local a = 2 * math.pi * s
    local e, n                                        -- metres east / north of home
    if mode == "lost" then                            -- loop to the north-east, lost away from home
      e = 220 * math.sin(a) + 140 * s
      n = 130 * (1 - math.cos(a)) + 90 * s + 40 * math.sin(3 * a)
    else                                              -- figure eight to the west, lands near home
      e = -250 * math.sin(a) * (1 - 0.3 * s)
      n = -150 * math.sin(2 * a) + 30 * s
    end
    local c = sim.cur
    c.lat, c.lon = lat + n * mLat, lon + e * mLon
    c.fm = fly and "ACRO" or "ACRO*"
    c.lq = math.floor(100 - (mode == "lost" and 45 or 10) * s)
    c.rssi = math.floor(-55 - (mode == "lost" and 40 or 15) * s)
    c.batt = math.floor((16.6 - 1.8 * s) * 10) / 10
    c.sats = 14
  end
  for _, k in ipairs({ "lat", "lon", "fm", "lq", "rssi", "batt", "sats" }) do
    sim.src[k] = fakeSource(function() return sim.cur[k] end)
  end
  sim.step()
  SIM = sim
end

local function simFromFile()
  local f = io.open(SIM_FILE, "r")
  if not f then return end
  local txt = f:read("a") or ""
  f:close()
  local mode = string.match(string.lower(txt), "(%a+)")
  local lat, lon = string.match(txt, "([%-%d%.]+)%s*,%s*([%-%d%.]+)")
  simStart(mode, tonumber(lat), tonumber(lon), true)
end

-- ---------------------------------------------------------------- recorder update (task or widget wakeup)
local function trUpdate()
  local t = now()
  if t - REC.lastUpd < 0.1 then return end            -- task + widgets may all call it: once per 0.1 s
  REC.lastUpd = t
  if not SL.scanned then
    slScan()
    if SL.order[1] and not REC.tr then trShowSlot(1) end
  end
  if SIM then SIM.step() end
  local tr = REC.tr
  if tr == nil then tr = trNew(); REC.tr, REC.idx = tr, 1 end
  local _, disarmed, fromFm = flightMode()
  local live = telActive()
  local la, lo = val(gpsLat()), val(gpsLon())
  local fix = live and type(la) == "number" and type(lo) == "number" and (la ~= 0 or lo ~= 0)
  local armed = fromFm and live and not disarmed
  -- short dropout (link warning for a few seconds): the flight goes on, nothing is saved yet
  if live then tr.lossT = nil
  elseif tr.armed then
    tr.lossT = tr.lossT or t
    if t - tr.lossT < TR_GRACE then armed = true end
  end
  if armed and not tr.armed then
    if tr.show == "lost" and tr.endT and t - tr.endT < TR_RESUME and not tr.fromFile then
      tr.show, tr.jobs, tr.view, tr.qrRuns = nil, {}, nil, nil   -- link came back while still armed: same flight
      tr.keepSlot = true
    else
      tr = trNew(); REC.tr, REC.idx = tr, 1             -- new flight: the page starts again
      tr.t0 = t
    end
  end
  if armed and fix then
    if not tr.home then tr.home = { la, lo } end
    trAdd(tr, la, lo, t)
  end
  if tr.armed and not armed then                        -- flight ended: disarm, or telemetry lost while armed
    tr.secs = (tr.lossT or t) - (tr.t0 or t)            -- a lost flight ends when the link dropped
    tr.endT, tr.lossT = t, nil
    if tr.n >= 2 and tr.home then
      tr.show = live and "summary" or "lost"
      trFinish(tr)
    end
  end
  tr.armed = armed
  -- live map: projected again every few seconds while armed
  if armed and tr.n >= 2 and tr.home and not (tr.jobs and tr.jobs[1])
     and (not tr.view or t - (tr.projT or 0) >= TR_LIVE) then
    tr.projT = t
    trJob(tr, projectJob)
  end
  if tr.jobs and tr.jobs[1] then trWork(tr, TR_BUDGET) end
end

-- ---------------------------------------------------------------- drawing (precomputed data only)
local function dotted(x1, y1, x2, y2, col)
  lcd.color(col)
  if lcd.pen and K("PEN_DOTTED") then lcd.pen(PEN_DOTTED) end
  lcd.drawLine(x1, y1, x2, y2)
  if lcd.pen and K("PEN_SOLID") then lcd.pen(PEN_SOLID) end
end

local function pin(x, y, col, s)
  local r = math.max(5, int(8 * s))
  lcd.color(col)
  if lcd.drawFilledCircle then lcd.drawFilledCircle(x, y - 2 * r, r)
  else lcd.drawFilledRectangle(x - r, y - 3 * r, 2 * r + 1, 2 * r) end
  if lcd.drawFilledTriangle then lcd.drawFilledTriangle(x - r, y - int(1.6 * r), x + r, y - int(1.6 * r), x, y)
  else for k = 0, r - 1 do lcd.drawFilledRectangle(x - r + k, y - int(1.6 * r) + k * 2, 2 * (r - k) + 1, 2) end end
  lcd.color(C.BG)
  local h = math.max(2, r // 2)
  lcd.drawFilledRectangle(x - h // 2, y - 2 * r - h // 2, h + 1, h + 1)
end

local function arrow(x, y, deg, len, col)
  local a = math.rad(deg)
  local sx, sy = math.sin(a), -math.cos(a)
  local tx, ty = int(x + sx * len), int(y + sy * len)
  local fx, fy = int(x - sx * len), int(y - sy * len)
  lcd.color(col)
  lcd.drawLine(fx, fy, tx, ty)
  lcd.drawLine(fx + 1, fy, tx + 1, ty)
  for _, sg in ipairs({ -1, 1 }) do
    local b = a + math.pi + sg * 0.5
    lcd.drawLine(tx, ty, int(tx + math.sin(b) * len * 0.8), int(ty - math.cos(b) * len * 0.8))
  end
end

-- mini pixel drone (quad seen from above) centred on x, y; px = pixel size
local DRONE = { ".111.......111.", "1...1.....1...1", "1...1.....1...1", ".111.1...1.111.", ".....11111.....",
                ".....11111.....", ".....11111.....", ".111.1...1.111.", "1...1.....1...1", "1...1.....1...1",
                ".111.......111." }
local DRONE_R = nil
local function drone(x, y, col, px)
  if not DRONE_R then                                   -- runs of set pixels: { x, y, length }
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
  local ox, oy = x - 7 * px - px // 2, y - 5 * px - px // 2
  lcd.color(C.BG)
  lcd.drawFilledRectangle(ox - px, oy - px, 17 * px, 13 * px)   -- keep it readable over the path
  lcd.color(col)
  for _, q in ipairs(DRONE_R) do lcd.drawFilledRectangle(ox + q[1] * px, oy + q[2] * px, q[3] * px, px) end
end

local function stampText(st)
  local y, m, d, hm = string.match(st or "", "^(%d+)-(%d+)-(%d+) (%d+:%d+)")
  if not y then return "" end
  return m .. "." .. d .. "  " .. hm
end

-- map in the box x0..x1 / top..bot; the path draws itself from home to the last fix (TR_ANIM),
-- a mini drone flies the drawn end and the pin waits at the last fix
local function drawMap(tr, v, x0, top, x1, bot, t, lost, L, accent)
  local s = L.s
  local list = v.dots
  local nd = #list // 3
  local shown = nd
  if v.anim then shown = math.min(nd, math.floor(nd * (t - v.anim) / TR_ANIM)) end
  local done = shown >= nd
  if done then v.anim = nil end
  if lost and done then dotted(v.hx, v.hy, v.lx, v.ly, lcd.RGB(130, 55, 35)) end
  local ax, ay = v.hx, v.hy                             -- continuous line from home to the last fix
  local rk = (v.rf - 1) * 3 + 1                         -- the last seconds: brighter (HEAD) and thicker
  for k = 1, shown * 3, 3 do
    local bx, by = list[k], list[k + 1]
    lcd.color(list[k + 2])
    lcd.drawLine(ax, ay, bx, by)
    lcd.drawLine(ax + 1, ay, bx + 1, by)
    lcd.drawLine(ax, ay + 1, bx, by + 1)
    if k >= rk then lcd.drawLine(ax + 1, ay + 1, bx + 1, by + 1); lcd.drawLine(ax - 1, ay, bx - 1, by) end
    ax, ay = bx, by
  end
  local hs = math.max(5, int(7 * s))
  lcd.color(C.HEAD)
  lcd.drawRectangle(v.hx - hs, v.hy - hs, 2 * hs + 1, 2 * hs + 1)
  label(v.hx + hs + 5, v.hy - L.lh // 2, "H", C.HEAD)
  local dp = math.max(1, int(1.5 * s))
  if tr.armed then drone(v.lx, v.ly, C.HEAD, dp)
  else
    pin(v.lx, v.ly, accent, s)
    if not done and shown > 0 then drone(list[shown * 3 - 2], list[shown * 3 - 1], C.HEAD, dp) end
  end
  -- north arrow and scale bar
  local nx, ny, nw = x0 + 2, top + 2, math.max(10, int(14 * s))
  lcd.color(C.LABEL)
  if lcd.drawFilledTriangle then lcd.drawFilledTriangle(nx + nw // 2, ny, nx, ny + nw, nx + nw, ny + nw)
  else lcd.drawFilledRectangle(nx + nw // 3, ny, nw // 3, nw) end
  label(nx + 1, ny + nw + 2, "N", C.LABEL)
  local sx, sy = x0 + 2, bot - 4
  lcd.color(C.LABEL)
  lcd.drawFilledRectangle(sx, sy, v.sw, 2)
  lcd.drawFilledRectangle(sx, sy - 5, 2, 6)
  lcd.drawFilledRectangle(sx + v.sw - 2, sy - 5, 2, 6)
  label(sx + v.sw + 8, sy - L.lh + 4, v.slabel, C.LABEL)
  return done
end

local function field(lab, value, x, y, cp, col, lh)
  label(x, y, lab, C.LABEL)
  y = y + lh + 2
  dotText(value, x, y, cp, cp - 1, col)
  return y + 5 * cp + int(lh * 0.6)
end

local function tracePaint(wd)
  local W, H = lcd.getWindowSize()
  if not wd.L or wd.L.w ~= W then wd.L = layout(W) end
  local L = wd.L
  local s = L.s
  local accent = wd.cfg.accent
  lcd.color(C.BG)
  lcd.drawFilledRectangle(0, 0, W, H)
  local sep = drawTop(wd, L)
  lcd.font(L.font)
  local tr = REC.tr or trNew()
  local t = now()
  local lh = L.lh
  local top, bot = sep + int(10 * s), H - lh - int(14 * s)
  local compact = W < 600
  local rw = int(W * (compact and 0.46 or 0.40))
  local split = W - rw
  local x0, x1 = L.pad, split - int(12 * s)
  local px0, pw = split + int(14 * s), rw - int(14 * s) - L.pad
  local box = tr.box
  if not box or box[1] ~= x0 or box[2] ~= top or box[3] ~= x1 or box[4] ~= bot then
    tr.box, tr.boxGuess = { x0, top, x1, bot }, nil     -- map area changed: project again
    if box and tr.view then trJob(tr, projectJob) end -- the old view stays until the new one is ready
  end
  dotted(split, top, split, bot, C.SEP)
  -- bottom line
  local by = bot + int(6 * s)
  local nsl = #SL.order
  if tr.armed then
    if tr.lossT then label(L.pad, by, "NO TELEMETRY: STILL RECORDING", C.AMBER)
    else label(L.pad, by, "RECORDING", accent) end
  elseif tr.show then
    local idx = tr.fromFile and REC.idx or 1
    local txt = (idx == 1) and "LAST FLIGHT" or "OLDER FLIGHT"
    if nsl > 1 then txt = txt .. "  " .. idx .. "/" .. nsl end
    label(L.pad, by, txt, C.LABEL)
    label(L.pad + lcd.getTextSize(txt) + int(16 * s), by, stampText(tr.stamp), C.VALUE)
    if nsl > 1 then label(W - L.pad, by, "TAP: OLDER FLIGHT", C.DIM, true) end
  end
  if SIM then label(W - L.pad, by, SIM.done and "TEST MODE: DONE" or "TEST MODE", C.AMBER, true) end
  local v = tr.view
  local cp = math.max(3, int(5 * s))
  if not v or tr.n < 2 then
    local y = top + 4
    if tr.armed then
      label(px0, y, "RECORDING", accent)
      label(px0, y + lh + 4, tr.home and "MAP IN A FEW SECONDS" or "WAITING FOR GPS", C.LABEL)
    elseif SL.scanned and nsl == 0 and not (tr.jobs and tr.jobs[1]) then
      label(px0, y, "NO FLIGHT YET", C.LABEL)
      label(px0, y + lh + 4, "ARM TO RECORD A TRACE", C.DIM)
    else
      label(px0, y, "PREPARING...", C.LABEL)
    end
    return
  end
  if v.anim == nil and not v.played and not tr.armed then v.anim, v.played = t, true end
  local lost = tr.show == "lost" and not tr.armed
  drawMap(tr, v, x0, top, x1, bot, t, lost, L, accent)
  -- right panel
  local y = top
  if tr.armed then
    local secs = math.floor(t - (tr.t0 or t))
    label(px0, y, tr.lossT and "NO TELEMETRY" or "RECORDING", tr.lossT and C.AMBER or accent); y = y + lh + 8
    y = field("FLIGHT", string.format("%02d:%02d", secs // 60, secs % 60), px0, y, cp, C.HEAD, lh)
    y = field("FROM HOME", v.d .. " " .. v.dir, px0, y, cp, C.VALUE, lh)
    field("DISTANCE", trMetres(tr.dist), px0, y, cp, C.VALUE, lh)
    return
  end
  if lost then
    label(px0, y, "CRASH FINDER", C.RED); y = y + lh + 6
    label(px0, y, compact and "FROM HOME" or "LAST FIX FROM HOME", C.LABEL); y = y + lh + 4
    local txt = v.d .. " " .. v.dir
    local big = cp + 1
    while big > 3 and dotWidth(txt, big) + 40 * s > pw do big = big - 1 end
    dotText(txt, px0, y, big, big - 1, accent)
    arrow(px0 + dotWidth(txt, big) + int(22 * s), y + (5 * big) // 2, v.deg, int(13 * s), accent)
    y = y + 5 * big + int(10 * s)
    label(px0, y, string.format(compact and "%.5f %.5f" or "%.6f  %.6f", v.lat, v.lon), accent); y = y + lh + 8
  else
    local c2 = px0 + pw // 2 + 4
    local cs = math.max(3, cp - 1)
    local r = v.rows
    field(r[1][1], r[1][2], px0, y, cs, r[1][3], lh)
    y = field(r[2][1], r[2][2], c2, y, cs, r[2][3], lh)
    field(compact and "MAX" or r[3][1], r[3][2], px0, y, cs, r[3][3], lh)
    y = field(r[4][1], r[4][2], c2, y, cs, r[4][3], lh) + 2
  end
  -- QR code of the last position, as big as the space allows
  local px = math.min(bot - y, pw) // (QR_N + 4)
  if px >= 2 then
    if tr.qrRuns then
      local qx, qy = px0 + 2 * px, y + 2 * px
      lcd.color(lcd.RGB(230, 240, 242))                 -- quiet zone
      lcd.drawFilledRectangle(qx - 2 * px, qy - 2 * px, (QR_N + 4) * px, (QR_N + 4) * px)
      lcd.color(C.BG)
      local runs = tr.qrRuns
      for k = 1, #runs, 3 do lcd.drawFilledRectangle(qx + runs[k] * px, qy + runs[k + 1] * px, runs[k + 2] * px, px) end
    else label(px0, y + 4, "QR CODE...", C.LABEL) end
  end
end

local function traceWakeup(wd)
  refreshSensors()
  trUpdate()
  updateMem(wd)
  local tr = REC.tr
  local t = now()
  local v = tr and tr.view
  local key = table.concat({ tostring(v), tostring(tr and tr.qrRuns), tostring(tr and tr.n),
    tostring(tr and tr.armed), tostring(tr and tr.lossT), tostring(REC.idx), tostring(SIM and SIM.done),
    tostring(val(sensor("lq"))), tostring(val(sensor("rssi"))), tostring(val(sensor("batt"))),
    tostring(wd.live), tostring(radioPct()), tostring(#SL.order),
    (tr and tr.armed) and math.floor(t) or 0, wd.cfg.alerts and (math.floor(t * 2) % 2) or 0 }, "|")
  local anim = v and (v.anim ~= nil or (not v.played and not tr.armed))
  if (key ~= wd.key or anim) and t - wd.last >= FRAME_S then
    wd.key, wd.last = key, t
    lcd.invalidate()
  end
end

local function traceTap()
  local tr = REC.tr
  if not tr or tr.armed or (tr.jobs and tr.jobs[1]) or #SL.order < 2 then return false end
  trShowSlot((REC.idx or 1) % #SL.order + 1)
  lcd.invalidate()
  return true
end

local function traceEvent(wd, category, value, x, y)
  if (category == EVT_TOUCH and value == K("TOUCH_END")) or (category == EVT_KEY and value == K("KEY_ENTER_BREAK")) then
    return traceTap()
  end
  return false
end

local TEST_CHOICES = { { "Off", 0 }, { "Lost (crash finder)", 1 }, { "Disarm (landing)", 2 }, { "Glitch (dropouts)", 3 } }
local TEST_MODES = { "lost", "disarm", "glitch" }
local TRACE_KEYS = { "accent", "alerts", "src_lq", "src_rssi", "src_batt", "src_fm", "src_gps", "src_sats" }

local function traceCreate()
  local wd = newWidget()
  wd.test = 0
  refreshSensors()
  applyUser(wd)
  return wd
end

local function traceConfigure(wd)
  local line = form.addLine("Accent colour")
  form.addColorField(line, nil, function() return wd.cfg.accent end, function(v) wd.cfg.accent = v end)
  line = form.addLine("Alerts (blink critical values)")
  form.addBooleanField(line, nil, function() return wd.cfg.alerts end, function(v) wd.cfg.alerts = v end)
  line = form.addLine("Test mode (fake flight, no drone)")
  form.addChoiceField(line, nil, TEST_CHOICES, function() return wd.test or 0 end, function(v)
    wd.test = v
    if v and v > 0 then simStart(TEST_MODES[v]) else SIM = nil end
  end)
  addSensorLines(wd)
end

local function traceRead(wd) readCfg(wd, TRACE_KEYS); applyUser(wd) end
local function traceWrite(wd) writeCfg(wd, TRACE_KEYS); applyUser(wd) end

-- background task: keeps recording while another page is on screen
local TASK_OK = false
local function registerTrace()
  simFromFile()
  system.registerWidget({ key = "tptrace", name = "TPTrace", title = false,
    create = traceCreate, paint = tracePaint, wakeup = traceWakeup, event = traceEvent,
    configure = traceConfigure, read = traceRead, write = traceWrite })
  if system.registerTask then
    TASK_OK = pcall(system.registerTask, { key = "tptrrec", name = "TR4CE recorder",
      init = function() end, wakeup = function() refreshSensors(); trUpdate() end })
  end
end
