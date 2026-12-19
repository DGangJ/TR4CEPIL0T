-- ---------------------------------------------------------------- simulator page (for a "Sim Mode" model)
-- No telemetry or GPS needed. Top: model, RF state, session time, flights (arm count), radio battery.
-- Middle: pixel quad that follows the sticks, with small stick trails and axis values on each side.
-- Bottom: arm state, virtual pack timer, date and time.
-- 6 options: needs EdgeTX 2.11+ (2.10 and older only keep the first 5); colours come first.
local TRAIL_N = 24
local options = {
  { "Accent", COLOR, ACCENT_DEFAULT },                                   -- accent colour
  { "TrailCol", COLOR, TRAIL_DEFAULT },                                  -- stick trail colour
  { "StickMode", VALUE, 2, 1, 4 },                                       -- radio stick mode (1 to 4)
  SWITCH and { "ArmSw", SWITCH, 0 } or { "ArmSw", SOURCE, 0 },           -- arming switch position (default: SA > 0)
  { "PackTime", VALUE, 4, 1, 15 },                                       -- virtual pack length in minutes
  { "Acro", BOOL, 0 },                                                   -- quad: 0 = angle (78 deg roll at full stick), 1 = acro rates
}

local AXIS_LABEL = { rud = "YAW", thr = "THR", ail = "ROLL", ele = "PITCH" }
local GREEN = lcd.RGB(80, 220, 120)

local function setup(widget, options)
  widget.options = options
  widget.n = TRAIL_N
  local r, g, b = rgbOf(options.TrailCol or TRAIL_DEFAULT)
  widget.shades = makeShades(TRAIL_N, r, g, b)
  widget.headCol = HEAD                 -- the stick dot stays ice white; only the trail takes the colour
  widget.hx, widget.hy = {}, {}
  widget.head, widget.count, widget.last = 0, 0, 0
  widget.t0 = widget.t0 or getTime()          -- session start
  widget.flights = widget.flights or 0
  widget.pack = widget.pack or (options.PackTime or 4) * 6000   -- remaining pack time in 10 ms ticks
  widget.r, widget.p, widget.y = widget.r or 0, widget.p or 0, widget.y or 0   -- quad attitude (degrees)
  widget.t, widget.spin = widget.t or 0, widget.spin or 0
end

local function create(zone, options)
  local w = { zone = zone }
  setup(w, options)
  return w
end

local function update(widget, options)
  local oldLen = widget.options and widget.options.PackTime
  setup(widget, options)
  if oldLen ~= options.PackTime then widget.pack = (options.PackTime or 4) * 6000 end
end

-- ---------------------------------------------------------------- trails (same as page 1)
local SAMPLE = 3   -- 10 ms ticks between trail samples
local function sample(widget)
  local now = getTime()
  if now - widget.last < SAMPLE then return end
  widget.last = now
  local m = MODES[clamp(math.floor(widget.options.StickMode or 2), 1, 4)]
  local h = widget.head % widget.n + 1
  widget.head = h
  widget.hx[h] = { stick(m[1]), stick(m[3]) }
  widget.hy[h] = { stick(m[2]), stick(m[4]) }
  if widget.count < widget.n then widget.count = widget.count + 1 end
end

local function drawGrid(cx, cy, R, g)
  local step = 4
  local r = R - R % step
  local f, x0, sx = lcd.drawFilledRectangle, cx - r * g, step * g
  local nx = 2 * r / step
  for gy = -r, r, step do
    local py, px = cy + gy * g, x0
    for _ = 0, nx do f(px, py, 2, 2, GRID); px = px + sx end
  end
end

local CROSS = lcd.RGB(36, 44, 48)
local function drawCross(cx, cy, R, g)
  local L = R * g
  lcd.drawLine(cx - L, cy, cx + L, cy, DOTTED, CROSS)
  lcd.drawLine(cx, cy - L, cx, cy + L, DOTTED, CROSS)
  local m = math.floor(R / 2) * g
  for _, t in ipairs({ -L, -m, m, L }) do
    lcd.drawFilledRectangle(cx + t - 1, cy - 3, 2, 7, CROSS)
    lcd.drawFilledRectangle(cx - 3, cy + t - 1, 7, 2, CROSS)
  end
end

local function drawTrail(widget, gi, cx, cy, R, g, d, hd)
  local n, sh = widget.n, widget.shades
  drawCross(cx, cy, R, g)
  lcd.drawFilledRectangle(cx - 1, cy - 1, 3, 3, CENTER)
  local f, hx, hy, head = lcd.drawFilledRectangle, widget.hx, widget.hy, widget.head
  local h2 = d - d % 2; h2 = h2 / 2
  for age = widget.count, 2, -1 do
    local idx = (head - age) % n + 1
    local x, y = hx[idx][gi] * R + 0.5, hy[idx][gi] * R + 0.5
    f(cx + (x - x % 1) * g - h2, cy - (y - y % 1) * g - h2, d, d, sh[age])
  end
  if widget.count >= 1 then
    local idx = (head - 1) % n + 1
    local px = cx + math.floor(hx[idx][gi] * R + 0.5) * g
    local py = cy - math.floor(hy[idx][gi] * R + 0.5) * g
    lcd.drawFilledRectangle(px - math.floor(hd / 2), py - math.floor(hd / 2), hd, hd, widget.headCol or HEAD)
  end
end

-- ---------------------------------------------------------------- state helpers
-- RF is "off" when neither the internal nor the external module has a type set
local function rfOn()
  if not model.getModule then return nil end
  for i = 0, 1 do
    local m = model.getModule(i)
    if m and m.Type and m.Type ~= 0 then return true end
  end
  return false
end

local function isArmed(o)
  local sw = o.ArmSw
  if SWITCH and type(sw) == "number" and sw ~= 0 and getSwitchValue then return getSwitchValue(sw) == true end
  if not SWITCH and type(sw) == "number" and sw ~= 0 then
    local v = getValue(sw)
    return type(v) == "number" and v > 0
  end
  local v = getValue("sa")
  return type(v) == "number" and v > 0
end

local function mmss(sec)
  sec = math.max(0, math.floor(sec))
  local m = math.floor(sec / 60)
  if m > 99 then m = 99 end
  return string.format("%02d:%02d", m, sec % 60)
end

-- ---------------------------------------------------------------- refresh
-- ---------------------------------------------------------------- DRONE page: pixel quad that follows the sticks
-- A small 3D quad (plate, arms, battery, motors, spinning props) seen from behind and above, drawn on a dot grid.
-- Angle style: full roll = 78 degrees to each side;
-- stick forward: a 60 degree dive; stick back, nose up: top view; full yaw = 90 degrees.
-- Everything returns to level when the sticks centre (option Acro: rate mode instead). Throttle lifts the quad over its shadow and spins the
-- props faster. No images: every frame is a few dozen projected points.
local DR_ROLL, DR_YAW = 78, 90                    -- degrees at full stick (roll stops short of knife edge)
local DR_DIVE = 60                                -- nose down at full forward pitch (still reads as flying forward)
-- Acro option: the sticks set rotation rates instead (free flips, rolls and spins), level again when centred
local DR_RATE_RP, DR_RATE_Y = 420, 300           -- degrees per second at full stick (roll and pitch, yaw)
local DR_DEAD = 0.04                              -- stick dead band around the centre
local DR_HOLD = 60                                -- 10 ms ticks with centred sticks before levelling out
local DR_LEVEL = 0.12                             -- levelling speed per frame
local DR_EASE = 0.3                               -- smoothing per frame (1 = no smoothing)
local DR_CAM = math.rad(28)                       -- camera elevation (seen from behind and above)


-- model in metres-ish units: x right, y forward, z up
local ARM = 1.0
local ROT = 0.42
local RC, RS = {}, {}                              -- unit circle for the rotor rings (16 dots)
for k = 0, 15 do RC[k + 1], RS[k + 1] = math.cos(k * math.pi / 8), math.sin(k * math.pi / 8) end
local TIPS = { { ARM, ARM }, { -ARM, ARM }, { -ARM, -ARM }, { ARM, -ARM } }   -- front right, front left, rear left, rear right
local BODY = { { 0.28, 0.42 }, { -0.28, 0.42 }, { -0.28, -0.42 }, { 0.28, -0.42 } }

local function ease(cur, target) return cur + (target - cur) * DR_EASE end
local function wrap(a) a = a % 360; if a > 180 then a = a - 360 end; return a end

-- dot on the grid (pitch g); a line of dots from a to b
local fr0 = lcd.drawFilledRectangle
local CT, CB = 0, 999                             -- vertical clip: the quad never covers the top bar or readouts
local function fr(x, y, w, h, c) if y >= CT and y <= CB then fr0(x, y, w, h, c) end end
local floor = math.floor
local PK, PK0 = 1, 1                              -- perspective factor of the last projection, and of the centre
local function dots(ax, ay, bx, by, col, g, d, gap)
  -- grid units, x - x % 1 instead of floor(): same dots, fewer VM instructions (EdgeTX widget limit)
  local ig = 1 / g
  ax, ay, bx, by = ax * ig + 0.5, ay * ig + 0.5, bx * ig + 0.5, by * ig + 0.5
  local dx, dy = bx - ax, by - ay
  local n = (dx < 0 and -dx or dx)
  local m = (dy < 0 and -dy or dy)
  if m > n then n = m end
  n = n / (gap or 1) + 0.5; n = n - n % 1
  if n < 1 then n = 1 end
  local sx, sy = dx / n, dy / n
  local y0, y1 = (ay - ay % 1) * g - 1, (by - by % 1) * g - 1
  if y0 >= CT and y0 <= CB and y1 >= CT and y1 <= CB then   -- whole line inside the band: no per dot clip
    for _ = 0, n do
      fr0((ax - ax % 1) * g - 1, (ay - ay % 1) * g - 1, d, d, col)
      ax, ay = ax + sx, ay + sy
    end
    return
  end
  for _ = 0, n do
    local y = (ay - ay % 1) * g - 1
    if y >= CT and y <= CB then fr0((ax - ax % 1) * g - 1, y, d, d, col) end
    ax, ay = ax + sx, ay + sy
  end
end

local function drawDrone(widget, cx, cy, size, g, top, bot)
  CT, CB = top, bot - g
  local r, p, yw = math.rad(widget.r), math.rad(widget.p), math.rad(widget.y)
  local cr, sr, cp, sp, cyw, syw = math.cos(r), math.sin(r), math.cos(p), math.sin(p), math.cos(yw), math.sin(yw)
  local ce, se = math.cos(DR_CAM), math.sin(DR_CAM)
  local lift = (widget.t + 1) / 2                 -- 0 .. 1
  local oy = cy - lift * size * 0.5 + size * 0.2  -- throttle lifts the quad
  local d = g - 1
  -- world -> screen: roll (around y), pitch (around x, nose down = forward stick), yaw (around z), then camera
  local function proj(x, y, z)
    local x1, z1 = x * cr + z * sr, -x * sr + z * cr
    local y2, z2 = y * cp - z1 * sp, y * sp + z1 * cp
    local x3, y3 = x1 * cyw - y2 * syw, x1 * syw + y2 * cyw
    local k = size / (1 + (y3 * ce - z2 * se) * 0.18)   -- forward = further from the camera (behind and above)
    PK = k
    return cx + x3 * k, oy - (z2 * ce + y3 * se) * k     -- and higher on the screen
  end
  -- shadow on the ground: an ellipse of dotted lines, smaller as the quad climbs
  local sw = size * (1.5 - lift * 0.6)
  local sy = math.floor(cy + size * 0.95)
  for j = -2, 2 do
    local w = math.floor(sw * math.sqrt(1 - (j / 3) ^ 2))
    lcd.drawLine(cx - w, sy + j * 3, cx + w, sy + j * 3, DOTTED, GRID)
  end
  -- local axes at the centre (linear: enough for the small body parts)
  local c0x, c0y = proj(0, 0, 0)
  PK0 = PK
  local exx, exy = proj(1, 0, 0)
  local eyx, eyy = proj(0, 1, 0)
  local ezx, ezy = proj(0, 0, 1)
  exx, exy, eyx, eyy, ezx, ezy = exx - c0x, exy - c0y, eyx - c0x, eyy - c0y, ezx - c0x, ezy - c0y
  local function at(x, y, z) return c0x + exx * x + eyx * y + ezx * z, c0y + exy * x + eyy * y + ezy * z end
  local ig = 1 / g
  local function dot(x, y, col) x, y = x * ig + 0.5, y * ig + 0.5; fr((x - x % 1) * g - 1, (y - y % 1) * g - 1, d, d, col) end
  -- arms: 3 rows of dots (centre bright and solid, sides dimmer and spaced), tips projected with perspective
  for _, t in ipairs(TIPS) do
    local tx, ty = proj(t[1], t[2], 0)
    local ox, oy3 = at(-t[2] * 0.07, t[1] * 0.07, 0)       -- perpendicular half width
    ox, oy3 = ox - c0x, oy3 - c0y
    dots(c0x + ox, c0y + oy3, tx + ox, ty + oy3, VALUE, g, d, 2)
    dots(c0x - ox, c0y - oy3, tx - ox, ty - oy3, VALUE, g, d, 2)
    dots(c0x, c0y, tx, ty, HEAD, g, d)
  end
  -- body: filled plate with a bright outline
  do                                               -- same 5 x 3 grid of points, stepped instead of projected one by one
    local rx, ry = at(-0.16, -0.36, 0.06)
    local sxx, sxy, syx, syy = exx * 0.16, exy * 0.16, eyx * 0.18, eyy * 0.18
    for _ = 1, 5 do
      local px, py = rx, ry
      for _ = 1, 3 do dot(px, py, CENTER); px, py = px + sxx, py + sxy end
      rx, ry = rx + syx, ry + syy
    end
  end
  local px, py = at(BODY[4][1], BODY[4][2], 0.06)
  for i = 1, 4 do
    local x, y = at(BODY[i][1], BODY[i][2], 0.06)
    dots(px, py, x, y, HEAD, g, d)
    px, py = x, y
  end
  -- battery strapped on top: a raised box (top outline + vertical edges)
  local bat = { { 0.2, 0.3 }, { -0.2, 0.3 }, { -0.2, -0.46 }, { 0.2, -0.46 } }
  px, py = at(bat[4][1], bat[4][2], 0.34)
  for i = 1, 4 do
    local x, y = at(bat[i][1], bat[i][2], 0.34)
    local lx, ly = at(bat[i][1], bat[i][2], 0.1)
    dots(lx, ly, x, y, DIMVAL, g, d)
    dots(px, py, x, y, VALUE, g, d)
    px, py = x, y
  end
  -- rotors: ring of dots + spinning prop (front pair in the accent colour). Each ring is projected from
  -- its centre and two axes (3 projections instead of 16)
  local spin = widget.spin
  for i, t in ipairs(TIPS) do
    local col = (i <= 2) and ORANGE or VALUE
    local ox, oy2 = proj(t[1], t[2], 0.1)
    -- ring axes: the centre axes scaled by this rotor's perspective (same look, 2 projections fewer per rotor)
    local q = PK / PK0 * ROT
    local ux, uy, vx, vy = exx * q, exy * q, eyx * q, eyy * q
    local ry = math.abs(uy) + math.abs(vy) + g      -- ring fully inside the band: no per dot clip test
    local f = (oy2 - ry >= CT and oy2 + ry <= CB) and fr0 or fr
    local gx, gy, gux, guy, gvx, gvy = ox * ig + 0.5, oy2 * ig + 0.5, ux * ig, uy * ig, vx * ig, vy * ig
    local rc, rs = RC, RS
    for k = 1, 16 do
      local c, sn = rc[k], rs[k]
      local x, y = gx + gux * c + gvx * sn, gy + guy * c + gvy * sn
      f((x - x % 1) * g - 1, (y - y % 1) * g - 1, d, d, col)
    end
    local mx, my = floor(ox / g + 0.5) * g - 1, floor(oy2 / g + 0.5) * g - 1   -- motor bell: 2 x 2 dots
    f(mx, my, d, d, HEAD); f(mx + g, my, d, d, HEAD); f(mx, my + g, d, d, HEAD); f(mx + g, my + g, d, d, HEAD)
    local a = spin * ((i % 2 == 0) and 1 or -1) + i
    local ca, sa = math.cos(a) * 0.6, math.sin(a) * 0.6
    local qx, qy = ux * ca + vx * sa, uy * ca + vy * sa
    f(floor((ox + qx) / g + 0.5) * g - 1, floor((oy2 + qy) / g + 0.5) * g - 1, d, d, DIMVAL)
    f(floor((ox - qx) / g + 0.5) * g - 1, floor((oy2 - qy) / g + 0.5) * g - 1, d, d, DIMVAL)
  end
end

-- mini gimbal: stick position as a dot in a dotted square
local function refresh(widget, event, touchState)
  local z = widget.zone
  if event ~= nil then z = { x = 0, y = 0, w = LCD_W, h = LCD_H } end
  sample(widget)
  local o = widget.options
  ORANGE = (type(o.Accent) == "number") and o.Accent or ACCENT_DEFAULT
  lcd.drawFilledRectangle(z.x, z.y, z.w, z.h, BG)
  local g, d, lh, blinkOff = frameSetup(z, { Alerts = 1 })
  local compact = z.w < 400
  local tg = math.max(3, g - 2)
  local td = math.max(2, tg - 1)
  local now = getTime()

  -- arming, flights and the virtual pack
  local armed = isArmed(o)
  local packLen = (o.PackTime or 4) * 6000
  if armed and not widget.wasArmed then
    widget.flights = widget.flights + 1
    if widget.packDone or widget.pack < packLen then widget.pack = packLen end   -- new arm = fresh pack
    widget.packDone, widget.warned = false, false
  end
  local dt = now - (widget.lastT or now)
  widget.lastT = now
  if armed and dt > 0 and dt < 100 then
    widget.pack = math.max(0, widget.pack - dt)
    if not widget.warned and widget.pack <= 3000 then widget.warned = true; if playTone then playTone(1500, 150, 0) end end
    if not widget.packDone and widget.pack == 0 then
      widget.packDone = true
      if playTone then playTone(2200, 200, 100); playTone(2200, 200, 0) end
    end
  end
  widget.wasArmed = armed

  -- ---------- top
  local ty = z.y + 6
  local name = modelName()
  local P = compact and { 0.36, 0.50, 0.70 } or { 0.40, 0.55, 0.75 }
  local maxW = math.floor(z.w * P[1]) - 24
  local mg = tg
  while mg > 2 and dotWidth(name, mg) > maxW do mg = mg - 1 end
  while #name > 1 and dotWidth(name, mg) > maxW do name = string.sub(name, 1, #name - 1) end
  item(z.x + 12, ty, lh, "MODEL", name, mg, math.max(1, mg - 1), HEAD)

  local rf = rfOn()
  if rf == nil then
    item(z.x + math.floor(z.w * P[1]), ty, lh, "RF", "--", tg, td, DIMVAL)
  elseif rf then
    item(z.x + math.floor(z.w * P[1]), ty, lh, "RF", "ON", tg, td, RED, false, blinkOff)   -- transmitting in sim mode
  else
    item(z.x + math.floor(z.w * P[1]), ty, lh, "RF", "OFF", tg, td, GREEN)
  end
  item(z.x + math.floor(z.w * P[2]), ty, lh, compact and "SESS" or "SESSION", mmss((now - widget.t0) / 100), tg, td, VALUE)
  item(z.x + math.floor(z.w * P[3]), ty, lh, compact and "FLT" or "FLIGHTS", string.format("%d", widget.flights), tg, td, (DESIGN >= 2) and VALUE or ORANGE)

  local pct, tv = txBattPct()
  if pct then
    local chg = charging(tv)
    local col = txCol(pct, chg)
    local ptxt = string.format("%d", pct)
    item(z.x + z.w - 12, ty, lh, chg and (compact and "CHG" or "USB CHG %") or (compact and "TX" or "RADIO %"), ptxt, tg, td, col, true,
         pct < 30 and not chg and blinkOff)
    if chg and (now % 100) < 70 then
      dotText("#", z.x + z.w - 12 - dotWidth(ptxt, tg) - 5 * tg, ty + lh + 3, tg, td, ORANGE)
    end
  end
  local sepY = ty + lh + 3 + 5 * tg + 8
  lcd.drawLine(z.x + 12, sepY, z.x + z.w - 13, sepY, DOTTED, SEP)

  -- ---------- bottom: arm state, virtual pack, date and time
  local bg = (z.w < 400) and math.max(3, g - 1) or g   -- compact screens: smaller digits so the 3 blocks fit
  local bd = math.max(2, bg - 1)
  local vy = z.y + z.h - 5 * bg - 10
  local ly = vy - lh - 3

  local armTxt = armed and "ARMED" or "SAFE"
  lcd.drawText(z.x + 18, ly, "ARM", SMLSIZE + LABEL)
  dotText(armTxt, z.x + 18, vy, bg, bd, armed and ORANGE or LABEL)   -- SAFE stays readable in sunlight (6.9:1)

  local pk = mmss(widget.pack / 100)
  local px = z.x + math.floor((z.w - dotWidth(pk, bg)) / 2)
  lcd.drawText(px, ly, string.format("PACK  %d:00", o.PackTime or 4), SMLSIZE + LABEL)
  local pcol = HEAD
  if widget.pack <= 3000 then pcol = AMBER end
  if widget.pack == 0 then pcol = RED end
  if widget.pack == 0 then alarmText(pk, px, vy, bg, bd, blinkOff)
  else dotText(pk, px, vy, bg, bd, pcol) end

  local right = z.x + z.w - 18
  local clk = clockText()
  local kx = right - dotWidth(clk, bg)
  if z.w >= 400 then lcd.drawText(kx, ly, "TIME", SMLSIZE + LABEL) end   -- compact: the date alone
  local dte = dateText()
  dotText(dte, right - dotWidth(dte, 3), ly + 1, 3, 2, ORANGE)
  dotText(clk, kx, vy, bg, bd, VALUE)


  -- ---------- quad attitude from the sticks (same as the TPDrone beta)
  local ail, ele, rud, thr = stick("ail"), stick("ele"), stick("rud"), stick("thr")
  if o.Acro == 1 then
    local dts = math.min(0.1, math.max(0, (now - (widget.lastQ or now)) / 100))
    widget.lastQ = now
    local function rate(v) return (math.abs(v) < DR_DEAD) and 0 or v * (0.35 + 0.65 * v * v) end
    widget.r = wrap(widget.r + rate(ail) * DR_RATE_RP * dts)
    widget.p = wrap(widget.p - rate(ele) * DR_RATE_RP * dts)
    widget.y = wrap(widget.y - rate(rud) * DR_RATE_Y * dts)
    if math.abs(ail) < DR_DEAD and math.abs(ele) < DR_DEAD and math.abs(rud) < DR_DEAD then
      widget.idle = (widget.idle or 0) + dts * 100
      if widget.idle > DR_HOLD then
        widget.r, widget.p, widget.y = widget.r * (1 - DR_LEVEL), widget.p * (1 - DR_LEVEL), widget.y * (1 - DR_LEVEL)
      end
    else
      widget.idle = 0
    end
  else
    local pt = (ele > 0) and (-ele * DR_DIVE) or (-ele * (90 - math.deg(DR_CAM)))
    widget.r = ease(wrap(widget.r), ail * DR_ROLL)
    widget.p = ease(wrap(widget.p), pt)
    widget.y = ease(wrap(widget.y), -rud * DR_YAW)
  end
  widget.t = ease(widget.t, thr)
  widget.spin = widget.spin + 0.35 + (thr + 1) * 0.6

  -- ---------- middle: the quad in the centre, small stick trails on each side
  local bandTop = sepY + g
  local bandBot = ly - g - 2
  local sg = math.max(2, g - 2)                        -- smaller dot pitch for the mini trails
  local R = math.max(3, math.min(10, math.floor((z.w * 0.085) / sg), math.floor((bandBot - bandTop - 2 * lh - 12) / (2 * sg))))
  local L = R * sg
  local cy = bandTop + math.floor((bandBot - bandTop - 2 * lh - 6) / 2)
  local c1, c2 = z.x + 14 + L, z.x + z.w - 14 - L
  drawGrid(c1, cy, R, sg)
  drawGrid(c2, cy, R, sg)
  drawTrail(widget, 1, c1, cy, R, sg, math.max(1, sg - 1), sg + 3)
  drawTrail(widget, 2, c2, cy, R, sg, math.max(1, sg - 1), sg + 3)
  local m = MODES[clamp(math.floor(o.StickMode or 2), 1, 4)]
  local vyy = cy + L + 5
  for gi, cx in ipairs({ c1, c2 }) do
    for k = 1, 2 do                                     -- full axis names, one per line
      local nm = m[gi * 2 - 2 + k]
      local y = vyy + (k - 1) * (lh + 1)
      lcd.drawText(cx - L, y, AXIS_LABEL[nm] or string.upper(nm), SMLSIZE + LABEL)
      lcd.drawText(cx + L, y, string.format("%d", math.floor(stick(nm) * 100 + 0.5)), SMLSIZE + VALUE + RIGHT)
    end
  end
  local qx0, qx1 = c1 + L + 2 * g, c2 - L - 2 * g
  local size = math.floor(math.min((qx1 - qx0) * 0.28, (bandBot - bandTop) * 0.30))   -- leaves room for full rolls under the top bar
  drawDrone(widget, z.x + math.floor(z.w / 2), bandTop + math.floor((bandBot - bandTop) * 0.56), size, math.max(3, g - 1), bandTop + g, bandBot)
end

local function background(widget)
  sample(widget)
end

return { name = "TPSim", options = options, create = create, update = update,
         refresh = refresh, background = background }
