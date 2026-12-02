-- ---------------------------------------------------------------- DRONE page: pixel quad that follows the sticks
-- A small 3D quad (plate, arms, battery, motors, spinning props) seen from behind and above, drawn on a dot grid.
-- Angle style: full roll = 90 degrees to each side;
-- stick forward: a 60 degree dive; stick back, nose up: top view; full yaw = 90 degrees.
-- Everything returns to level when the sticks centre (option Acro: rate mode instead). Throttle lifts the quad over its shadow and spins the
-- props faster. No images: every frame is a few dozen projected points.
local DR_ROLL, DR_YAW = 90, 90                    -- degrees at full stick
local DR_DIVE = 60                                -- nose down at full forward pitch (still reads as flying forward)
-- Acro option: the sticks set rotation rates instead (free flips, rolls and spins), level again when centred
local DR_RATE_RP, DR_RATE_Y = 420, 300           -- degrees per second at full stick (roll and pitch, yaw)
local DR_DEAD = 0.04                              -- stick dead band around the centre
local DR_HOLD = 60                                -- 10 ms ticks with centred sticks before levelling out
local DR_LEVEL = 0.12                             -- levelling speed per frame
local DR_EASE = 0.3                               -- smoothing per frame (1 = no smoothing)
local DR_CAM = math.rad(28)                       -- camera elevation (seen from behind and above)

local options = {
  { "Accent", COLOR, ACCENT_DEFAULT },   -- accent colour (front props, nose)
  { "Alerts", BOOL, 1 },
  { "Acro", BOOL, 0 },                   -- 0 = angle (90 degrees at full stick), 1 = acro rates
}

local function create(zone, options)
  return { zone = zone, options = options, mem = {}, r = 0, p = 0, y = 0, t = 0, spin = 0 }
end

local function update(widget, options)
  widget.options = options
end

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
local function dots(ax, ay, bx, by, col, g, d, gap)
  local ig = 1 / g                                  -- work in grid units: one floor per axis per dot
  ax, ay, bx, by = ax * ig + 0.5, ay * ig + 0.5, bx * ig + 0.5, by * ig + 0.5
  local dx, dy = bx - ax, by - ay
  local n = floor(math.max(math.abs(dx), math.abs(dy)) / (gap or 1) + 0.5)
  if n < 1 then n = 1 end
  local sx, sy = dx / n, dy / n
  for _ = 0, n do
    local y = floor(ay) * g - 1
    if y >= CT and y <= CB then fr0(floor(ax) * g - 1, y, d, d, col) end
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
  local exx, exy = proj(1, 0, 0)
  local eyx, eyy = proj(0, 1, 0)
  local ezx, ezy = proj(0, 0, 1)
  exx, exy, eyx, eyy, ezx, ezy = exx - c0x, exy - c0y, eyx - c0x, eyy - c0y, ezx - c0x, ezy - c0y
  local function at(x, y, z) return c0x + exx * x + eyx * y + ezx * z, c0y + exy * x + eyy * y + ezy * z end
  local function dot(x, y, col) fr(math.floor(x / g + 0.5) * g - 1, math.floor(y / g + 0.5) * g - 1, d, d, col) end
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
  for y = -0.36, 0.37, 0.18 do
    for x = -0.16, 0.17, 0.16 do local px, py = at(x, y, 0.06); dot(px, py, CENTER) end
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
    local ux, uy = proj(t[1] + ROT, t[2], 0.1)
    local vx, vy = proj(t[1], t[2] + ROT, 0.1)
    ux, uy, vx, vy = ux - ox, uy - oy2, vx - ox, vy - oy2
    local ry = math.abs(uy) + math.abs(vy) + g      -- ring fully inside the band: no per dot clip test
    local f = (oy2 - ry >= CT and oy2 + ry <= CB) and fr0 or fr
    for k = 1, 16 do
      f(floor((ox + ux * RC[k] + vx * RS[k]) / g + 0.5) * g - 1,
         floor((oy2 + uy * RC[k] + vy * RS[k]) / g + 0.5) * g - 1, d, d, col)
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
local function gimbal(x, y, s, vx, vy)
  lcd.drawRectangle(x, y, s, s, SEP)
  lcd.drawFilledRectangle(x + math.floor(s / 2), y + 2, 1, s - 4, GRID)
  lcd.drawFilledRectangle(x + 2, y + math.floor(s / 2), s - 4, 1, GRID)
  local px = x + math.floor((vx + 1) / 2 * (s - 6)) + 3
  local py = y + math.floor((1 - vy) / 2 * (s - 6)) + 3
  lcd.drawFilledRectangle(px - 2, py - 2, 5, 5, HEAD)
end

local function refresh(widget, event, touchState)
  local z = widget.zone
  if event ~= nil then z = { x = 0, y = 0, w = LCD_W, h = LCD_H } end
  local o = widget.options
  ORANGE = (type(o.Accent) == "number") and o.Accent or ACCENT_DEFAULT
  lcd.drawFilledRectangle(z.x, z.y, z.w, z.h, BG)
  local g, d, lh, blinkOff = frameSetup(z, o)
  local sepY = drawTop(widget, z, o, blinkOff, g, lh)
  local ail, ele, rud, thr = stick("ail"), stick("ele"), stick("rud"), stick("thr")
  -- pitch: nose down is negative. Face on to the camera (elevation DR_CAM): bottom view at 90 + cam degrees
  -- nose down, top view at 90 - cam degrees nose up
  if o.Acro == 1 then
    local now = getTime()
    local dt = math.min(0.1, math.max(0, (now - (widget.last or now)) / 100))
    widget.last = now
    local function rate(v) return (math.abs(v) < DR_DEAD) and 0 or v * (0.35 + 0.65 * v * v) end
    widget.r = wrap(widget.r + rate(ail) * DR_RATE_RP * dt)
    widget.p = wrap(widget.p - rate(ele) * DR_RATE_RP * dt)  -- stick forward: nose down
    widget.y = wrap(widget.y - rate(rud) * DR_RATE_Y * dt)   -- stick right: nose turns right
    if math.abs(ail) < DR_DEAD and math.abs(ele) < DR_DEAD and math.abs(rud) < DR_DEAD then
      widget.idle = (widget.idle or 0) + dt * 100
      if widget.idle > DR_HOLD then                          -- sticks centred: level out and face forward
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
  -- bottom: gimbals and angles
  local gs = math.floor(z.h * 0.17)
  local by = z.y + z.h - gs - 8
  gimbal(z.x + 12, by, gs, rud, thr)
  gimbal(z.x + z.w - 12 - gs, by, gs, ail, ele)
  -- exact stick positions (-100 .. 100, like the radio's own outputs), not the quad's angles
  local cols = { { "ROLL", ail }, { "PITCH", ele }, { "YAW", rud }, { "THR", thr } }
  local cw = math.floor((z.w - 2 * gs - 60) / 4)
  local x = z.x + 24 + gs
  for _, c in ipairs(cols) do
    lcd.drawText(x, by, c[1], SMLSIZE + LABEL)
    lcd.drawText(x, by + lh + 4, string.format("%d", math.floor(c[2] * 100 + 0.5)), MIDSIZE + ((c[1] == "THR") and HEAD or VALUE))
    x = x + cw
  end
  -- centre: the quad
  local top, bot = sepY + 6, by - 8
  local size = math.floor(math.min(z.w * 0.2, (bot - top) * 0.36))
  drawDrone(widget, z.x + math.floor(z.w / 2), top + math.floor((bot - top) * 0.52), size, math.max(3, g - 1), top, bot)
end

return { name = "SQDrone", options = options, create = create, update = update, refresh = refresh }
