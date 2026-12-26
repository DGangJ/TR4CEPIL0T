#!/usr/bin/env python3
"""
Builds every pack defined in config.py into dist/<variant>/ and dist/<variant>.zip.

    python3 build_all.py            # DEFAULT_BUILD (the public TR4CEPIL0T_TX15 pack)
    python3 build_all.py ethos

Each pack is copied to the root of the radio SD card as is:
    WIDGETS/<trails>/main.lua, WIDGETS/<inputs>/main.lua
    IMAGES/splash.png, IMAGES/shutdown.png
    SCRIPTS/RGBLED/*.lua
    THEMES/<theme>/theme.yml + images
    SOUNDS/pt/*.wav   (move to SOUNDS/en if the radio voice language is English)
Requires: Python 3, Pillow (art). Sounds are copied from src/sounds/wav (regenerate with src/sounds/make_sfx.py).
"""
import os, sys, shutil, subprocess, zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "src", "leds"))
sys.path.insert(0, os.path.join(ROOT, "src", "art"))
from config import VARIANTS, DEFAULT_BUILD, GLOBAL_BUILD, VERSION, ETHOS_VERSION, KOFI_URL, REPO_URL, LICENSE
import leds
from PIL import Image

SRC = os.path.join(ROOT, "src")
DIST = os.path.join(ROOT, "dist")


def credits(prefix):
    """Version / licence / support lines added to Lua headers and the pack README."""
    lines = ["TR4CEPIL0T v%s - licence %s" % (VERSION, LICENSE)]
    if REPO_URL:
        lines.append("Source: " + REPO_URL)
    lines.append("Support the project: " + KOFI_URL)
    return "".join(prefix + l + "\n" for l in lines)


def build_readme(out, v):
    w = v["widgets"]
    txt = """TR4CEPIL0T v{ver} - EdgeTX dot-matrix layout for FPV radios
{brand} {kind} for {sw}x{sh} colour radios (EdgeTX 2.11 or newer)
Radios: {radios}

INSTALL
1. Back up your SD card.
2. Copy every folder of this pack ({folders}) to the
   root of the radio SD card, merging with the existing folders.
3. Restart the radio.

SET UP
- Theme: SYS > Themes > {theme}.
- Screens: Model > Screens > add a screen, layout "Full screen (1x1)", top bar and
  sliders off, widget {trails} (page 1). Add a second screen with {inputs} (page 2).
{trace}- Simulator model: a screen with {sim}.
- Widget options (colours, stick mode, alerts): long press the widget > Widget settings.
{tools}{leds}- Sounds: Special Functions > Play Track (SOUNDS/pt; move them to SOUNDS/en for an
  English voice pack).
- Alternative splash screens: IMAGES/SPLASH (copy one over IMAGES/splash.png).

Use at your own risk. Always check the radio before flying.
Not affiliated with RadioMaster or EdgeTX.

""".format(kind="Global EdgeTX pack" if v.get("global_pack") else "dedicated pack",
           folders=", ".join(f for f in ("WIDGETS", "IMAGES", "SCRIPTS", "THEMES", "SOUNDS") if f != "SCRIPTS" or v.get("leds") or v.get("tools")),
           tools=("- TR4CE Locator (find a lost drone by its ELRS signal): SYS > Tools > TR4CE Locator.\n"
                  "  Set ELRS to a low fixed power (10-25 mW) while searching, and restore it before flying.\n")
                 if any(k == "locator" for k, _ in v.get("tools", ())) else "",
           leds="- LED effects: Special Functions > RGB leds > choose a script (e.g. iOrbit, iStick).\n" if v.get("leds") else "",
           radios=v.get("radios", ""), sw=v["screen"][0], sh=v["screen"][1], ver=VERSION, brand=v["brand"], theme=v["theme"]["name"], trails=w["trails"],
           inputs=w["inputs"], sim=w.get("sim") or "-",
           trace=("- TRACE page (GPS track + crash finder with QR code): a third screen with %s.\n"
                  "  Test it without a drone: put WIDGETS/%s/simtest.txt with the word lost, disarm or glitch,\n"
                  "  restart, and the widgets fake a 75 s flight (the file is then rewritten to done).\n"
                  % (w["trace"], w["trace_dir"])) if v.get("trace") and w.get("trace") else "")
    open(os.path.join(out, "README.txt"), "w").write(txt + credits(""))


def build_widgets(out, v):
    w = v["widgets"]
    c = open(os.path.join(SRC, "widgets", "common.lua")).read()
    tb = open(os.path.join(SRC, "widgets", "trails_body.lua")).read()
    ib = open(os.path.join(SRC, "widgets", "inputs_body.lua")).read()
    sb = open(os.path.join(SRC, "widgets", "sim_body.lua")).read()
    # TRACE page (GPS track + crash finder): its own widget, only in variants with trace=True.
    # Those packs also get the test mode (simtest.txt fakes a flight for every widget).
    xb = None
    if v.get("trace") and w.get("trace"):
        xb = open(os.path.join(SRC, "widgets", "trace_body.lua")).read()
        assert "--@TRACE@\n" in xb, "TRACE placeholder not found in trace_body.lua"
        xb = xb.replace("--@TRACE@\n", open(os.path.join(SRC, "widgets", "trace.lua")).read())
        if v.get("trace_style") == "dots":
            assert "local TR_DOTS = false" in xb
            xb = xb.replace("local TR_DOTS = false", "local TR_DOTS = true ")
    db = open(os.path.join(SRC, "widgets", "drone_body.lua")).read() if w.get("drone") else None
    a, b = "local ORANGE   = lcd.RGB(255, 28, 40)    -- main colour", "local AMBER    = lcd.RGB(255, 210, 0)    -- warning colour"
    assert a in c and b in c, "colour placeholders not found in common.lua"
    c = c.replace(a, "local ORANGE   = lcd.RGB(%d, %d, %d)    -- main colour (change it in Widget Settings > Accent)" % v["accent"])
    c = c.replace(b, "local AMBER    = lcd.RGB(%d, %d, %d)    -- warning colour" % v["warn"])
    # design generation (2 = audit revisions, tested on the personal TX15 first) and day.month date
    assert "local DESIGN = 1\n" in c and "local DATE_DM = false\n" in c, "design placeholders not found in common.lua"
    c = c.replace("local DESIGN = 1\n", "local DESIGN = %d\n" % v.get("design", 1))
    c = c.replace("local DATE_DM = false\n", "local DATE_DM = %s\n" % ("true" if v.get("date_dm") else "false"))
    assert "--@SIMTEL@\n" in c, "SIMTEL placeholder not found in common.lua"
    c = c.replace("--@SIMTEL@\n", open(os.path.join(SRC, "widgets", "simtel.lua")).read() if xb else "")
    for body, name, folder, desc in (
            (tb, w["trails"], w["trails_dir"], "page 1: gimbal trails, telemetry top bar, flight mode, date and time"),
            (ib, w["inputs"], w["inputs_dir"], "page 2: sticks, pots, gyro, switches and extra telemetry"),
            (sb, w.get("sim"), w.get("sim_dir"), "simulator page: RF state, session, flights, virtual pack, pixel quad + mini trails"),
            (xb, w.get("trace") if xb else None, w.get("trace_dir"), "page 3: TRACE, GPS track of the last flights + crash finder with QR code"),
            (db, w.get("drone") if db else None, w.get("drone_dir"), "DRONE page: pixel quad that follows the sticks (roll, pitch, yaw, throttle)")):
        if not name:
            continue
        body = c + body
        body = body.replace("/WIDGETS/SQTRAIL/", "/WIDGETS/%s/" % w["trails_dir"])
        body = body.replace('"TPSim"', '"%s"' % (w.get("sim") or "TPSim"))
        body = body.replace('"SQTrails"', '"%s"' % w["trails"]).replace('"SQInputs"', '"%s"' % w["inputs"]).replace("SQTrails", w["trails"])
        if w.get("trace_dir"):
            body = body.replace("/WIDGETS/SQTRACE/", "/WIDGETS/%s/" % w["trace_dir"]).replace('"SQTrace"', '"%s"' % w["trace"])
        if w.get("drone"):
            body = body.replace('"SQDrone"', '"%s"' % w["drone"])
        hdr = ("-- %s  (/WIDGETS/%s/main.lua)  -  %s\n-- %s\n" % (name, folder, v["brand"], desc)) + credits("-- ") + (
               "-- Adapts to 480x320, 480x272, 320x240 and 800x480 colour screens (EdgeTX 2.11+).\n"
               "-- Use on a screen with a Full screen (1x1) layout, top bar and sliders turned off.\n\n")
        d = os.path.join(out, "WIDGETS", folder)
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "main.lua"), "w").write(hdr + body)
    # radio tools (SYS > Tools, full screen): only in variants that list them as (key, title);
    # sources in src/tools/<key>_body.lua or local/tools/<key>_body.lua
    for key, title in v.get("tools", ()):
        src = [p for p in (os.path.join(SRC, "tools", key + "_body.lua"), os.path.join(ROOT, "local", "tools", key + "_body.lua")) if os.path.exists(p)]
        assert src, "tool source not found: " + key
        tb2 = open(src[0]).read()
        hdr = ('local toolName = "TNS|%s|TNE"\n-- %s  (/SCRIPTS/TOOLS/%s.lua)  -  %s\n' % (title, title, title, v["brand"])) + credits("-- ") + (
               "-- Full-screen radio tool for EdgeTX 2.11+ colour radios (480x320, 480x272, 320x240, 800x480).\n\n")
        d = os.path.join(out, "SCRIPTS", "TOOLS")
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, title + ".lua"), "w").write(hdr + c + tb2)


def build_images(out, v):
    from splash import splash
    W, H = v["screen"]
    im = splash(W, H, v["splash_accent"], v["splash_brand"])
    d = os.path.join(out, "IMAGES")
    os.makedirs(d, exist_ok=True)
    # a variant may supply its own boot / shutdown images: callables (W, H, variant) -> PIL image
    (v["boot_image"](W, H, v) if v.get("boot_image") else im).save(os.path.join(d, "splash.png"))
    (v["shutdown_image"](W, H, v) if v.get("shutdown_image") else im).save(os.path.join(d, "shutdown.png"))
    alts = v.get("alt_splashes", [])
    if alts:
        ad = os.path.join(d, "SPLASH")
        os.makedirs(ad, exist_ok=True)
        notes = ["Alternative splash / shutdown images for TR4CEPIL0T.",
                 "To use one: copy it to /IMAGES/ and rename it to splash.png (boot) and/or shutdown.png (power off).",
                 "The original TR4CEPIL0T image is also here as tr4ce.png.", ""]
        im.save(os.path.join(ad, "tr4ce.png"))
        for fname, acc, brand in alts:
            splash(W, H, acc, brand).save(os.path.join(ad, fname))
            notes.append("%-12s TR4CEPIL0T + %s" % (fname, " ".join(t for t, _ in brand)))
        open(os.path.join(ad, "README.txt"), "w").write("\n".join(notes) + "\n")
    return im


def build_theme(out, v, splash_im, t):
    W, H = v["screen"]
    d = os.path.join(out, "THEMES", t["dir"])
    os.makedirs(d, exist_ok=True)
    w = v["widgets"]
    lines = ["---", "summary:", "  name: %s" % t["name"], "  author: %s" % t["name"], "  info: %s" % t["info"],
             "  description: Theme matching the %s and %s widgets and the %s splash." % (w["trails"], w["inputs"], v["brand"]),
             "colors:"]
    for k, val in t["colors"].items():
        lines.append("  %-11s 0x%06X" % (k + ":", val))
    open(os.path.join(d, "theme.yml"), "w").write("\n".join(lines) + "\n")
    art = os.path.join(SRC, "art", "theme")
    # light themes: paper background; the widgets recognise SECONDARY3 and switch to ink on paper
    light = t.get("light", False)
    background(W, H, *(((238, 244, 245), (205, 215, 218)) if light else ())).save(os.path.join(d, "background_%dx%d.png" % (W, H)))
    shutil.copy(os.path.join(art, t["logo"]), os.path.join(d, "logo.png"))
    if t["shots"] == "mock":
        # screenshots rendered by running the built widgets in the EdgeTX mock (tools/edgetx_mock)
        sys.path.insert(0, os.path.join(ROOT, "tools", "edgetx_mock"))
        import render as emock
        radio = {(480, 320): "tx15", (480, 272): "tx16s", (320, 240): "pa01", (800, 480): "tx16smk3"}[(W, H)]
        for i, wdir in ((1, v["widgets"]["trails_dir"]), (2, v["widgets"]["inputs_dir"])):
            emock.run(out, wdir, radio, {"live": True, "gps": True, "fm": "ACRO", "light": light}, os.path.join(d, "screenshot%d.png" % i))
    else:
        for i in (1, 2):
            shutil.copy(os.path.join(art, "shot%d_%s.png" % (i, t["shots"])), os.path.join(d, "screenshot%d.png" % i))
    splash_im.save(os.path.join(d, "screenshot3.png"))


def background(W, H, bg=(0, 0, 0), dot=(20, 25, 28)):
    """Theme background: black (or paper) with a faint dot grid (2x2 dots every 12 px)."""
    im = Image.new("RGB", (W, H), bg)
    px = im.load()
    for y in range(6, H, 12):
        for x in range(6, W, 12):
            for dx in (0, 1):
                for dy in (0, 1):
                    if x + dx < W and y + dy < H:
                        px[x + dx, y + dy] = dot
    return im


def build_leds(out, v):
    l = v["leds"]
    if not l:
        return
    leds.generate(os.path.join(out, "SCRIPTS", "RGBLED"), v["brand"], l["colour"], l["name"], pa01=l["pa01"], variants=l["variants"])


def build_sounds(out, v):
    src = os.path.join(SRC, "sounds", "wav")
    d = os.path.join(out, "SOUNDS", "pt")
    os.makedirs(d, exist_ok=True)
    for f in os.listdir(src):
        if not f.endswith(".wav") or f.startswith("_"):
            continue
        name = f.replace("ibfon", v["sound_prefix"] + "on").replace("ibfoff", v["sound_prefix"] + "off")
        shutil.copy(os.path.join(src, f), os.path.join(d, name))


def check_lua(out):
    files = []
    for dp, _, fs in os.walk(out):
        files += [os.path.join(dp, f) for f in fs if f.endswith(".lua")]
    r = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "luacheck.py")] + files, capture_output=True, text=True)
    bad = [l for l in r.stdout.splitlines() if not l.endswith(" OK")]
    if bad:
        raise SystemExit("Lua balance check failed:\n" + "\n".join(bad))
    return len(files)


def build(name):
    v = VARIANTS[name]
    out = os.path.join(DIST, name)
    shutil.rmtree(out, ignore_errors=True)
    build_widgets(out, v)
    im = build_images(out, v)
    for t in [v["theme"]] + v.get("extra_themes", []):
        build_theme(out, v, im, t)
    build_leds(out, v)
    build_sounds(out, v)
    build_readme(out, v)
    n = check_lua(out)
    z = os.path.join(DIST, name + ".zip")
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
        for dp, _, fs in os.walk(out):
            for f in fs:
                p = os.path.join(dp, f)
                zf.write(p, os.path.relpath(p, out))
    print("%-22s %3d Lua files -> %s" % (name, n, os.path.relpath(z, ROOT)))


ETHOS_README = """TR4CEPIL0T v{ver} (beta) for FrSky Ethos (X18RS / X20 family, 800x480; scales to other screens)

INSTALL (FrSky Suite or the Ethos web simulator)
  Lua Library > Install from local .zip > choose this zip.
INSTALL (manual)
  Copy the "tr4ce" folder into the "scripts" folder of the radio and restart the radio.

SET UP
- Add a screen with a full screen layout and choose the TPTrails widget (page 1).
  Add a second screen with TPInputs (page 2) and a third one with TPTrace (page 3).
- Widget settings: accent and trail colours, stick mode, grid, alerts, and optional
  manual choice of the LQ / RSSI / battery / flight mode / GPS / satellite sensors
  (leave empty for automatic detection).
- Tap the time (or press ENTER while the widget has focus) to cycle time > T1 > T2.
- The last GPS position is saved to scripts/tr4ce/lastgps.txt.
- TPTrace (page 3): GPS track of the last 3 flights (scripts/tr4ce/track1..3.txt), live map while armed,
  flight summary after a landing and a crash finder (distance / direction from home + QR code to
  Google Maps) after a telemetry loss. Tap the page for the older flights.
  A short dropout (under 5 s) keeps recording; a link back within 30 s continues the same flight.
- Test it without a drone: TPTrace settings > Test mode (Lost / Disarm / Glitch), or put
  scripts/tr4ce/simtest.txt with the word lost, disarm or glitch. 15 s on the ground, a 60 s flight,
  then the chosen ending; every widget sees the same fake telemetry.

Use at your own risk. Always check the radio before flying.
Not affiliated with FrSky, ExpressLRS or Betaflight.

"""


def build_ethos():
    """FrSky Ethos pack: one script folder with both widgets + Lua library manifest."""
    name = "TR4CEPIL0T_ETHOS"
    out = os.path.join(DIST, name)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(os.path.join(out, "tr4ce"))
    common = open(os.path.join(SRC, "widgets", "common.lua")).read()
    raw = common[common.index("local RAW = {"):common.index("local GLYPH = {}")].rstrip() + "\n"
    code = open(os.path.join(SRC, "ethos", "main.lua")).read()
    assert "--@RAW@" in code and "--@CREDITS@" in code and "--@TRACE@\n" in code
    code = code.replace("--@TRACE@\n", open(os.path.join(SRC, "ethos", "trace.lua")).read())
    code = code.replace("--@RAW@\n", raw).replace("--@CREDITS@\n", credits("-- ").replace("v" + VERSION, "v" + ETHOS_VERSION + " (Ethos beta)"))
    open(os.path.join(out, "tr4ce", "main.lua"), "w").write(code)
    import json
    manifest = {
        "manifestVersion": 1, "name": "TR4CEPIL0T", "key": "com.tr4cepil0t.ethos",
        "version": ETHOS_VERSION,
        "introduction": "Dot-matrix TRON-style FPV widgets: gimbal trails, telemetry, inputs, GPS track and crash finder.",
        "releaseNotes": {"format": "markdown", "content": "## %s\n- TPTrace: GPS track of the last 3 flights, crash finder with QR code, test mode\n- Design revisions (alarm blocks, readable stale values, ARMED tag)\n- Stick dot stays ice white" % ETHOS_VERSION},
        "folder": "tr4ce", "files": ["tr4ce/main.lua"],
    }
    json.dump(manifest, open(os.path.join(out, "ethos_lua_manifest.json"), "w"), indent=2)
    open(os.path.join(out, "README.txt"), "w").write(ETHOS_README.format(ver=ETHOS_VERSION) + credits(""))
    n = check_lua(out)
    r = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "lua54.py"), os.path.join(out, "tr4ce", "main.lua")],
                       capture_output=True, text=True)
    if r.returncode:
        raise SystemExit("Lua 5.4 syntax check failed:\n" + r.stdout)
    z = os.path.join(DIST, name + ".zip")
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as zf:
        for dp, _, fs in os.walk(out):
            for f in fs:
                p = os.path.join(dp, f)
                zf.write(p, os.path.relpath(p, out))
    print("%-22s %3d Lua files -> %s" % (name, n, os.path.relpath(z, ROOT)))


if __name__ == "__main__":
    names = sys.argv[1:] or DEFAULT_BUILD + ["ethos"]
    for n in names:
        if n.lower() in ("ethos", "tr4cepil0t_ethos"):
            build_ethos()
        else:
            build(n)
