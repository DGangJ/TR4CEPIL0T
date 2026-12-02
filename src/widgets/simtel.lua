-- ---------------------------------------------------------------- test mode (no drone needed)
-- Put /WIDGETS/<TRACE widget folder>/simtest.txt on the SD card with one word: "lost" (telemetry lost while armed =
-- crash finder), "disarm" (normal landing = summary) or "glitch" (landing, with a 3 s and a 10 s telemetry dropout
-- in flight), optionally followed by "lat,lon" for home.
-- The widget then fakes the telemetry: 15 s disarmed on the ground, 60 s armed flight around home,
-- then the chosen ending. Every widget of the pack sees the same fake telemetry. The file is rewritten to "done" so the next radio start shows the saved track.
local SIM_FILE = "/WIDGETS/SQTRACE/simtest.txt"
local SIM_GROUND, SIM_FLY = 1500, 6000          -- 10 ms ticks
local function simInit()
  local ok, f = pcall(io.open, SIM_FILE, "r")
  if not ok or not f then return end
  local txt = io.read(f, 120) or ""
  io.close(f)
  local mode = string.match(string.lower(txt), "(%a+)")
  if mode ~= "lost" and mode ~= "disarm" and mode ~= "glitch" then return end
  local lat, lon = string.match(txt, "([%-%d%.]+)%s*,%s*([%-%d%.]+)")
  lat, lon = tonumber(lat), tonumber(lon)
  if not (lat and lon) then
    local ok2, g = pcall(io.open, "/WIDGETS/SQTRAIL/lastgps.txt", "r")
    if ok2 and g then
      local t = io.read(g, 120) or ""
      io.close(g)
      lat, lon = string.match(t, "([%-%d%.]+),([%-%d%.]+)")
      lat, lon = tonumber(lat), tonumber(lon)
    end
  end
  if not (lat and lon) or (lat == 0 and lon == 0) then lat, lon = 38.736946, -9.142685 end
  local t0, done, last = nil, false, {}
  local mLat = 1 / 111320
  local mLon = 1 / (111320 * math.cos(math.rad(lat)))
  SIMTEL = function(name)
    local now = getTime()
    t0 = t0 or now
    local t = now - t0
    local fly = t >= SIM_GROUND and t < SIM_GROUND + SIM_FLY
    local ended = t >= SIM_GROUND + SIM_FLY
    if ended and not done then
      done = true
      local okw, w = pcall(io.open, SIM_FILE, "w")
      if okw and w then io.write(w, "done\n"); io.close(w) end
    end
    if ended and mode == "lost" then                -- link gone: last values, no longer current
      if last[name] == nil then return nil, false end
      return last[name], false
    end
    local s = fly and (t - SIM_GROUND) / SIM_FLY or (ended and 1 or 0)
    if mode == "glitch" and fly then                -- dropouts at 20-23 s and 40-50 s of the flight
      local ft = t - SIM_GROUND
      if (ft >= 2000 and ft < 2300) or (ft >= 4000 and ft < 5000) then
        if last[name] == nil then return nil, false end
        return last[name], false
      end
    end
    local v
    if name == "GPS" then
      local a = 2 * math.pi * s
      local e, n                                      -- metres east / north of home
      if mode == "lost" then                          -- loop to the north-east, lost away from home
        e = 220 * math.sin(a) + 140 * s
        n = 130 * (1 - math.cos(a)) + 90 * s + 40 * math.sin(3 * a)
      else                                            -- figure eight to the west, lands near home
        e = -250 * math.sin(a) * (1 - 0.3 * s)
        n = -150 * math.sin(2 * a) + 30 * s
      end
      v = { lat = lat + n * mLat, lon = lon + e * mLon }
    elseif name == "FM" then v = fly and "ACRO" or "ACRO*"
    elseif name == "RQly" then v = math.floor(100 - (mode == "lost" and 45 or 10) * s)
    elseif name == "1RSS" then v = math.floor(-55 - (mode == "lost" and 40 or 15) * s)
    elseif name == "RxBt" then v = math.floor((16.6 - 1.8 * s) * 10) / 10
    elseif name == "Sats" then v = 14
    else return nil, false end
    last[name] = v
    return v, true
  end
end
simInit()
