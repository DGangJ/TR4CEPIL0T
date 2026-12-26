-- ---------------------------------------------------------------- TRACE page: GPS track + crash finder
-- Its own widget (page 3), so the trails page stays light. Records in background() while another page is
-- on screen. Map, flight values and the QR code of the last position on one page; the last 3 flights are
-- kept on the SD card (tap in widget full screen mode for the older ones).
local TRACE = nil
--@TRACE@
local options = {
  { "Accent", COLOR, ACCENT_DEFAULT },   -- accent colour (headings, pin, crash finder)
  { "Alerts", BOOL, 1 },                 -- blinking alerts + last telemetry values in the top bar
}

local function create(zone, options)
  return { zone = zone, options = options, mem = {} }
end

local function update(widget, options)
  widget.options = options
end

local function refresh(widget, event, touchState)
  local z = widget.zone
  local full = event ~= nil
  if full then z = { x = 0, y = 0, w = LCD_W, h = LCD_H } end
  TRACE.update(widget)
  local o = widget.options
  themeSync(widget, o)                              -- black or paper look, accent colour
  lcd.drawFilledRectangle(z.x, z.y, z.w, z.h, BG)
  local g, d, lh, blinkOff = frameSetup(z, o)
  local sepY = drawTop(widget, z, o, blinkOff, g, lh)
  if full and EVT_TOUCH_TAP and event == EVT_TOUCH_TAP then TRACE.tap(widget) end
  TRACE.page(widget, z, sepY + 8, z.y + z.h - lh - 14, lh, full)
  TRACE.work(widget)
end

local function background(widget)
  TRACE.update(widget, true)
end

return { name = "SQTrace", options = options, create = create, update = update,
         refresh = refresh, background = background }
