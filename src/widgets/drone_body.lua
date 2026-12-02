-- ---------------------------------------------------------------- DRONE page: pixel quad that follows the sticks
-- A small 3D quad (body, 4 arms, 4 rotors, spinning props) seen from behind and above, drawn on a dot grid.
-- Roll / pitch / yaw follow the aileron / elevator / rudder sticks (yaw returns to centre with the stick),
-- throttle lifts the quad over its shadow and spins the props faster. Angles are smoothed so the quad
-- reacts like a model, not like a needle. No images: every frame is a few dozen projected points.
local DR_ROLL, DR_PITCH, DR_YAW = 40, 35, 55     -- degrees at full stick
local DR_EASE = 0.35                              -- smoothing per frame (1 = no smoothing)
local DR_CAM = math.rad(28)                       -- camera elevation (seen from behind and above)

local options = {
  { "Accent", COLOR, ACCENT_DEFAULT },   -- accent colour (front props, nose)
  { "Alerts", BOOL, 1 },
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

-- dot on the grid (pitch g); a line of dots from a to b
local fr = lcd.drawFilledRectangle
local function dots(ax, ay, bx, by, col, g, d)
  local n = math.max(1, math.floor(math.max(math.abs(bx - ax), math.abs(by - ay)) / g + 0.5))
  local sx, sy = (bx - ax) / n, (by - ay) / n
  for i = 0, n do
    fr(math.floor((ax + sx * i) / g + 0.5) * g - 1, math.floor((ay + sy * i) / g + 0.5) * g - 1, d, d, col)
  end
end

local function drawDrone(widget, cx, cy, size, g)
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
  -- body and arms
  local bx0, by0 = proj(0, 0, 0)
  for _, t in ipairs(TIPS) do
    local tx, ty = proj(t[1], t[2], 0)
    dots(bx0, by0, tx, ty, HEAD, g, d)
  end
  local px, py = proj(BODY[4][1], BODY[4][2], 0.08)
  for i = 1, 4 do
    local x, y = proj(BODY[i][1], BODY[i][2], 0.08)
    dots(px, py, x, y, HEAD, g, d)
    px, py = x, y
  end
  local nx, ny = proj(0, 0.62, 0.08)              -- camera / nose
  fr(math.floor(nx / g + 0.5) * g - 1, math.floor(ny / g + 0.5) * g - 1, d, d, ORANGE)
  -- rotors: ring of dots + spinning prop (front pair in the accent colour). Each ring is projected from
  -- its centre and two axes (3 projections instead of 16)
  local spin = widget.spin
  for i, t in ipairs(TIPS) do
    local col = (i <= 2) and ORANGE or VALUE
    local ox, oy2 = proj(t[1], t[2], 0.1)
    local ux, uy = proj(t[1] + ROT, t[2], 0.1)
    local vx, vy = proj(t[1], t[2] + ROT, 0.1)
    ux, uy, vx, vy = ux - ox, uy - oy2, vx - ox, vy - oy2
    for k = 1, 16 do
      fr(math.floor((ox + ux * RC[k] + vx * RS[k]) / g + 0.5) * g - 1,
         math.floor((oy2 + uy * RC[k] + vy * RS[k]) / g + 0.5) * g - 1, d, d, col)
    end
    local a = spin * ((i % 2 == 0) and 1 or -1) + i
    local ca, sa = math.cos(a) * 0.6, math.sin(a) * 0.6
    local qx, qy = ux * ca + vx * sa, uy * ca + vy * sa
    fr(math.floor((ox + qx) / g + 0.5) * g - 1, math.floor((oy2 + qy) / g + 0.5) * g - 1, d, d, DIMVAL)
    fr(math.floor((ox - qx) / g + 0.5) * g - 1, math.floor((oy2 - qy) / g + 0.5) * g - 1, d, d, DIMVAL)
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
  widget.r = ease(widget.r, ail * DR_ROLL)
  widget.p = ease(widget.p, ele * DR_PITCH)
  widget.y = ease(widget.y, rud * DR_YAW)
  widget.t = ease(widget.t, thr)
  widget.spin = widget.spin + 0.35 + (thr + 1) * 0.6
  -- bottom: gimbals and angles
  local gs = math.floor(z.h * 0.17)
  local by = z.y + z.h - gs - 8
  gimbal(z.x + 12, by, gs, rud, thr)
  gimbal(z.x + z.w - 12 - gs, by, gs, ail, ele)
  local cols = { { "ROLL", widget.r }, { "PITCH", widget.p }, { "YAW", widget.y } }
  local cw = math.floor((z.w - 2 * gs - 60) / 4)
  local x = z.x + 24 + gs
  local cp = (z.w >= 400) and 3 or 2
  for _, c in ipairs(cols) do
    lcd.drawText(x, by, c[1], SMLSIZE + LABEL)
    lcd.drawText(x, by + lh + 4, string.format("%d", math.floor(c[2] + 0.5)), MIDSIZE + VALUE)
    x = x + cw
  end
  lcd.drawText(x, by, "THR", SMLSIZE + LABEL)
  dotText(string.format("%d", math.floor((thr + 1) * 50 + 0.5)), x, by + lh + 4, cp, cp - 1, HEAD)
  -- centre: the quad
  local top, bot = sepY + 6, by - 8
  local size = math.floor(math.min(z.w * 0.17, (bot - top) * 0.3))
  drawDrone(widget, z.x + math.floor(z.w / 2), top + math.floor((bot - top) * 0.52), size, math.max(3, g - 2))
end

return { name = "SQDrone", options = options, create = create, update = update, refresh = refresh }
