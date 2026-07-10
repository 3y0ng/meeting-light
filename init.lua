-- Meeting Light: white/tinted fill on chosen screen(s) while the camera is in use
-- (Zoom / Teams / Google Meet, including in a browser). Camera-on is the signal
-- that catches browser meetings too.
--
-- Controls live in a menu bar item (💡). "Adjust light…" opens a slider panel for
-- warmth (color temperature) + brightness, with live preview on the real monitor.
--
-- macOS Sequoia notes:
--   * Hammerspoon's wallpaper GETTER is unreliable on 15.x, so the original wallpaper
--     is captured & restored via AppleScript. Hammerspoon detects the camera, generates
--     the fill image (hs.canvas), and SETS it on the target displays.

local home    = os.getenv("HOME")
local hsDir   = home .. "/.hammerspoon"
local snapPath = hsDir .. "/wallpaper_snapshot.lua"
local setPath  = hsDir .. "/meeting_light_settings.lua"

-- ===== User config (safe to tweak) =====
local CONFIG = {
  defaultKelvin     = 4500,   -- starting warmth in Kelvin (warm 2700 .. cool 6500)
  defaultBrightness = 100,    -- starting brightness percent
  warmthMin     = 2700, warmthMax     = 6500,
  brightnessMin = 10,   brightnessMax = 100,
  -- One-click presets shown in the menu. Add, remove, or edit freely.
  presets = {
    { name = "Warm glow",       kelvin = 3000, brightness = 80  },
    { name = "Soft neutral",    kelvin = 4500, brightness = 90  },
    { name = "Bright daylight", kelvin = 6500, brightness = 100 },
  },
  -- Keyboard shortcut that opens the slider panel. Set to nil to disable.
  hotkey = { mods = { "cmd", "alt" }, key = "L" },
}

-- Forward declarations (functions reference each other / the menu / the panel).
local rebuildMenu, update, fullReconcile, openPanel

local snapshot = nil  -- { [desktopIndex] = "/path" }; merged over time, never shrunk by a bad read
-- fillDisplays holds per-screen OVERRIDES by name (true = light it, false = leave it).
-- A screen with no entry follows the default rule: lit unless it is the main display,
-- so a brand-new monitor lights up without any setup.
local settings = { enabled = true, kelvin = CONFIG.defaultKelvin, brightness = CONFIG.defaultBrightness,
                   coverScreen = false, fillApplied = false, fillDisplays = {} }
local menubar  = nil
local panel    = nil
local panelBackup = nil

-- ---------- helpers ----------
local function escapeAS(s)   return (s:gsub("\\","\\\\"):gsub('"','\\"')) end
local function screenName(s) return s:name() or ("Display " .. tostring(s:id())) end
local function isPrimary(s)  return s:id() == hs.screen.primaryScreen():id() end
local function clamp(x,lo,hi) if x<lo then return lo elseif x>hi then return hi else return x end end

-- A fill image is one of ours: white.png (legacy) or any mlfill_*.png.
local function isFillPath(p)
  local base = p:match("[^/]+$") or p
  return base == "white.png" or base:find("^mlfill_") ~= nil
end

-- ---------- color (color temperature -> RGB, Tanner Helland approximation) ----------
local function kelvinToRGB(kelvin)
  local t = kelvin / 100
  local r, g, b
  if t <= 66 then
    r = 255
    g = 99.4708025861 * math.log(t) - 161.1195681661
    if t <= 19 then b = 0 else b = 138.5177312231 * math.log(t - 10) - 305.0447927307 end
  else
    r = 329.698727446 * ((t - 60) ^ -0.1332047592)
    g = 288.1221695283 * ((t - 60) ^ -0.0755148492)
    b = 255
  end
  return { clamp(r,0,255), clamp(g,0,255), clamp(b,0,255) }
end

local function currentRGB()
  local rgb = kelvinToRGB(settings.kelvin or 4500)
  local f = (settings.brightness or 100) / 100
  return { math.floor(rgb[1]*f+0.5), math.floor(rgb[2]*f+0.5), math.floor(rgb[3]*f+0.5) }
end

-- Render the current color to an image file and return its file:// URL.
-- We ALTERNATE between two filenames so the path always changes — otherwise
-- macOS caches the wallpaper by path and won't reload it when only the bytes change.
local fillToggle = 0
local function materializeFillURL()
  fillToggle = 1 - fillToggle
  local path = hsDir .. "/mlfill_live" .. fillToggle .. ".png"
  local rgb = currentRGB()
  local c = hs.canvas.new({ x = 0, y = 0, w = 256, h = 256 })
  c[1] = {
    type = "rectangle", action = "fill",
    frame = { x = "0%", y = "0%", w = "100%", h = "100%" },
    fillColor = { red = rgb[1]/255, green = rgb[2]/255, blue = rgb[3]/255, alpha = 1 },
  }
  local img = c:imageFromCanvas()
  if img then img:saveToFile(path) end
  c:delete()
  return "file://" .. path
end

-- ---------- persistence ----------
local function loadSnapshot()
  local ok, data = pcall(dofile, snapPath)
  if ok and type(data) == "table" then
    snapshot = {}
    for i, p in pairs(data) do  -- a fill in an old snapshot must never be "restored"
      if type(i) == "number" and type(p) == "string" and not isFillPath(p) then snapshot[i] = p end
    end
    if next(snapshot) == nil then snapshot = nil end
  end
end
local function saveSnapshot()
  if not snapshot or next(snapshot) == nil then return end  -- never persist an empty snapshot
  local f = io.open(snapPath, "w"); if not f then return end
  f:write("return {\n")
  for i, p in pairs(snapshot) do f:write(string.format("  [%d] = %q,\n", i, p)) end
  f:write("}\n"); f:close()
end

local function loadSettings()
  local ok, data = pcall(dofile, setPath)
  if ok and type(data) == "table" then
    if type(data.enabled) == "boolean" then settings.enabled = data.enabled end
    if type(data.coverScreen) == "boolean" then settings.coverScreen = data.coverScreen end
    if type(data.fillApplied) == "boolean" then settings.fillApplied = data.fillApplied end
    if type(data.kelvin) == "number" then settings.kelvin = data.kelvin end
    if type(data.brightness) == "number" then settings.brightness = data.brightness end
    if not data.kelvin and type(data.warmth) == "string" then           -- migrate old presets
      local map = { cool=6500, daylight=5500, neutral=4500, warm=3500, warmer=2900 }
      settings.kelvin = map[data.warmth] or CONFIG.defaultKelvin
    end
    -- whiteDisplays is the pre-rename key; its true-only entries read fine as overrides
    local displays = data.fillDisplays or data.whiteDisplays
    if type(displays) == "table" then settings.fillDisplays = displays end
  end
end
local function saveSettings()
  local f = io.open(setPath, "w"); if not f then return end
  f:write(string.format("return {\n  enabled = %s,\n  coverScreen = %s,\n  fillApplied = %s,\n  kelvin = %d,\n  brightness = %d,\n  fillDisplays = {\n",
    tostring(settings.enabled), tostring(settings.coverScreen), tostring(settings.fillApplied),
    math.floor(settings.kelvin or 4500), math.floor(settings.brightness or 100)))
  for name, lit in pairs(settings.fillDisplays) do f:write(string.format("    [%q] = %s,\n", name, tostring(lit))) end
  f:write("  },\n}\n"); f:close()
end

-- ---------- AppleScript wallpaper get/set (reliable on Sequoia) ----------
-- Returns { [desktopIndex] = picturePath } (desktops whose picture can't be read are
-- omitted) plus the desktop count, or nil when the whole read failed. Every desktop
-- emits an indexed line even when its picture reads empty — a plain list would
-- silently shift every later desktop down a slot and misfile the snapshot.
local function getAllWallpapers()
  local ok, result = hs.osascript.applescript([[
    set out to ""
    tell application "System Events"
      repeat with i from 1 to (count of desktops)
        set p to ""
        try
          set v to picture of desktop i
          if v is not missing value then set p to (v as text)
        end try
        set out to out & i & "|" & p & linefeed
      end repeat
    end tell
    return out
  ]])
  if not ok or type(result) ~= "string" then return nil end
  local pics, count = {}, 0
  for line in result:gmatch("[^\r\n]+") do
    local i, p = line:match("^(%d+)|(.*)$")
    if i then
      count = count + 1
      if p ~= "" then pics[tonumber(i)] = p end
    end
  end
  if count == 0 then return nil end   -- empty read (sleep/lock/hiccup) is a failure, not a snapshot
  return pics, count
end
local function setDesktopPicture(i, p)
  hs.osascript.applescript(string.format(
    'tell application "System Events" to set picture of desktop %d to "%s"', i, escapeAS(p)))
end
local function restoreAll(snap)
  for i, p in pairs(snap) do setDesktopPicture(i, p) end
end
local function listHasFill(pics)
  for _, p in pairs(pics) do if isFillPath(p) then return true end end
  return false
end

-- ---------- screens / camera ----------
-- Explicit override wins; otherwise every screen except the main one gets lit,
-- so a monitor this machine has never seen still works with zero setup.
local function screenLit(s)
  local override = settings.fillDisplays[screenName(s)]
  if override ~= nil then return override end
  return not isPrimary(s)
end
local function targetScreens()
  local out = {}
  for _, s in ipairs(hs.screen.allScreens()) do
    if screenLit(s) then out[#out + 1] = s end
  end
  return out
end
local function cameraInUse()
  for _, cam in ipairs(hs.camera.allCameras()) do if cam:isInUse() then return true end end
  return false
end

-- ---------- full-screen fill overlays (canvas; no wallpaper writes) ----------
-- Two users: the slider panel's live preview (a canvas color change is instant,
-- with none of the crossfade a wallpaper write triggers), and "Cover the whole
-- screen" mode, which lights over the menu bar, dock, and windows for a stronger,
-- more even light. Mouse events are disabled so clicks pass through.
local fillOverlays = {}  -- [screenId] = hs.canvas

local function overlayColor()
  local rgb = currentRGB()
  return { red = rgb[1]/255, green = rgb[2]/255, blue = rgb[3]/255, alpha = 1 }
end

local function showOverlays()
  local color = overlayColor()
  local wanted = {}
  for _, s in ipairs(targetScreens()) do
    local id = s:id(); wanted[id] = true
    local cv = fillOverlays[id]
    if not cv then
      cv = hs.canvas.new(s:fullFrame())
      cv:level(hs.canvas.windowLevels.overlay)
      cv:canvasMouseEvents(false, false, false, false)
      cv[1] = { type = "rectangle", action = "fill",
                frame = { x = "0%", y = "0%", w = "100%", h = "100%" }, fillColor = color }
      fillOverlays[id] = cv
      cv:show()
    else
      cv[1].fillColor = color; cv:frame(s:fullFrame()); cv:show()
    end
  end
  for id, cv in pairs(fillOverlays) do
    if not wanted[id] then cv:delete(); fillOverlays[id] = nil end
  end
end

local function updateOverlayColor()
  local color = overlayColor()
  for _, cv in pairs(fillOverlays) do cv[1].fillColor = color end
end

local function hideOverlays()
  for id, cv in pairs(fillOverlays) do cv:delete(); fillOverlays[id] = nil end
end

-- Overlays belong on screen while the slider panel previews, or during a
-- meeting in cover mode. Everything that changes state funnels through here.
local function syncOverlays()
  if panel ~= nil or (settings.coverScreen and settings.enabled and cameraInUse()) then
    showOverlays()
  else
    hideOverlays()
  end
end

-- ---------- core actions ----------
local function hasSnapshot() return snapshot ~= nil and next(snapshot) ~= nil end

-- Fold a read into the snapshot: adopt real wallpapers per desktop, never adopt a
-- fill, and never drop an entry just because one desktop's picture read empty.
-- Replacing the snapshot wholesale is what used to lose desktops that happened to
-- be unreadable (or absent — laptop undocked) at capture time.
local function mergeSnapshot(pics)
  local changed = false
  for i, p in pairs(pics) do
    if not isFillPath(p) then                      -- never memorize a fill
      snapshot = snapshot or {}
      if snapshot[i] ~= p then snapshot[i] = p; changed = true end
    end
  end
  if changed then saveSnapshot() end
end

-- Read the current wallpapers into the snapshot. Returns the desktop count, or nil
-- when the read failed (the snapshot is left untouched either way).
local function captureWallpapers()
  local pics, count = getAllWallpapers()
  if not pics then return nil end
  mergeSnapshot(pics)
  return count
end

-- The way back must exist for EVERY desktop, not just some. A snapshot that predates
-- the current monitor setup passes hasSnapshot() but would strand the new screens.
local function snapshotCoversAll(count)
  if not snapshot then return false end
  for i = 1, count do if snapshot[i] == nil then return false end end
  return true
end

local function setFillApplied(v)
  if settings.fillApplied == v then return end
  settings.fillApplied = v; saveSettings()
end

local function applyFillToTargets()
  local count = captureWallpapers()                -- make sure we have a way back first
  if not count or not snapshotCoversAll(count) then return end  -- do NOT strand any screen on a fill
  local img = materializeFillURL()
  for _, s in ipairs(targetScreens()) do s:desktopImageURL(img) end
  setFillApplied(true)
end

local function restoreFromSnapshot()
  if hasSnapshot() then restoreAll(snapshot) end
  -- A desktop can still be showing our fill with nothing to put back — typically the
  -- snapshot predates that monitor, so it has no entry for the desktop's index.
  -- Reusing another desktop's picture beats leaving the screen stuck on the fill.
  local fallback = nil
  if snapshot then
    for i = 1, 64 do
      local p = snapshot[i]
      if p and not isFillPath(p) then fallback = p; break end
    end
  end
  if fallback then
    local pics = getAllWallpapers()
    if pics then
      for i, p in pairs(pics) do
        if isFillPath(p) and snapshot[i] == nil then setDesktopPicture(i, fallback) end
      end
    end
  end
  setFillApplied(false)
end

function fullReconcile()
  restoreFromSnapshot()
  if settings.enabled and cameraInUse() and not settings.coverScreen then applyFillToTargets() end
  syncOverlays()
  rebuildMenu()
end

function update()
  if not settings.enabled then
    restoreFromSnapshot()
  elseif cameraInUse() then
    -- Cover mode lights with an overlay and leaves the wallpaper alone
    if not settings.coverScreen then applyFillToTargets() end
  else
    local cur = getAllWallpapers()
    -- fillApplied survives reloads, so a fill we set gets taken down even when the
    -- wallpaper read can't see it (or fails outright)
    if settings.fillApplied or (cur and listHasFill(cur)) then restoreFromSnapshot()
    elseif cur then mergeSnapshot(cur) end
  end
  syncOverlays()
  rebuildMenu()
end

-- ---------- slider panel (live preview) ----------
local function panelHTML()
  local html = [[
<!DOCTYPE html><html><head><meta charset="utf-8"><style>
 body{font-family:-apple-system,system-ui;margin:0;padding:16px;background:#1e1e1e;color:#eee;-webkit-user-select:none;}
 h2{margin:0 0 4px;font-size:15px;font-weight:600;}
 .hint{font-size:11px;color:#888;margin-bottom:10px;}
 #sw{height:64px;border-radius:8px;border:1px solid #444;margin:10px 0 4px;}
 .row{margin:14px 0;}
 label{display:flex;justify-content:space-between;font-size:12px;margin-bottom:6px;color:#bbb;}
 label b{color:#fff;font-weight:600;}
 input[type=range]{width:100%;accent-color:#0a84ff;}
 .btns{display:flex;gap:8px;margin-top:18px;}
 button{flex:1;padding:9px;border-radius:6px;border:none;font-size:13px;cursor:pointer;}
 .done{background:#0a84ff;color:#fff;} .cancel{background:#3a3a3a;color:#ddd;}
</style></head><body>
 <h2>Meeting fill light</h2>
 <div class="hint">Preview shows live on your selected screen.</div>
 <div id="sw"></div>
 <div class="row"><label>Warmth <b id="kv"></b></label>
   <input id="k" type="range" min="__KMIN__" max="__KMAX__" step="50"></div>
 <div class="row"><label>Brightness <b id="bv"></b></label>
   <input id="b" type="range" min="__BMIN__" max="__BMAX__" step="1"></div>
 <div class="btns">
   <button class="cancel" onclick="send('cancel')">Cancel</button>
   <button class="done" onclick="send('done')">Done</button>
 </div>
<script>
 const k=document.getElementById('k'),b=document.getElementById('b');
 const kv=document.getElementById('kv'),bv=document.getElementById('bv'),sw=document.getElementById('sw');
 k.value=__KELVIN__; b.value=__BRIGHT__;
 function k2rgb(t){t/=100;let r,g,bb;
  if(t<=66){r=255;g=99.4708025861*Math.log(t)-161.1195681661;bb=(t<=19)?0:138.5177312231*Math.log(t-10)-305.0447927307;}
  else{r=329.698727446*Math.pow(t-60,-0.1332047592);g=288.1221695283*Math.pow(t-60,-0.0755148492);bb=255;}
  const c=x=>Math.max(0,Math.min(255,Math.round(x)));return[c(r),c(g),c(bb)];}
 function paint(){const rgb=k2rgb(+k.value),f=(+b.value)/100;
  const r=Math.round(rgb[0]*f),g=Math.round(rgb[1]*f),bb=Math.round(rgb[2]*f);
  sw.style.background='rgb('+r+','+g+','+bb+')';kv.textContent=k.value+'K';bv.textContent=b.value+'%';}
 let pending=false;
 function schedule(){if(pending)return;pending=true;setTimeout(()=>{pending=false;post('change');},80);}
 function post(t){window.webkit.messageHandlers.ml.postMessage({type:t,kelvin:+k.value,brightness:+b.value});}
 function send(t){post(t);}
 k.oninput=()=>{paint();schedule();};b.oninput=()=>{paint();schedule();};
 paint();
</script></body></html>]]
  html = html:gsub("__KELVIN__", tostring(math.floor(settings.kelvin or CONFIG.defaultKelvin)))
  html = html:gsub("__BRIGHT__", tostring(math.floor(settings.brightness or CONFIG.defaultBrightness)))
  html = html:gsub("__KMIN__", tostring(CONFIG.warmthMin)):gsub("__KMAX__", tostring(CONFIG.warmthMax))
  html = html:gsub("__BMIN__", tostring(CONFIG.brightnessMin)):gsub("__BMAX__", tostring(CONFIG.brightnessMax))
  return html
end

function openPanel()
  if panel then panel:show():bringToFront(true); return end
  captureWallpapers()  -- make sure we have a clean wallpaper for after the meeting
  panelBackup = { kelvin = settings.kelvin, brightness = settings.brightness }
  showOverlays()    -- smooth on-screen preview; does NOT touch the wallpaper

  local function finish(save)
    local p = panel; panel = nil
    if not save then
      settings.kelvin = panelBackup.kelvin
      settings.brightness = panelBackup.brightness
    end
    saveSettings()
    if p then p:delete() end
    fullReconcile()   -- writes the wallpaper ONCE (only if a meeting is active)
                      -- and drops or keeps the overlay via syncOverlays
  end

  local uc = hs.webview.usercontent.new("ml")
  uc:setCallback(function(msg)
    -- msg.body may be a table OR a JSON string depending on WebKit/HS version.
    local b = msg.body
    if type(b) == "string" then b = hs.json.decode(b) or {} end
    if type(b) ~= "table" then b = {} end
    if b.type == "change" then
      if tonumber(b.kelvin) then settings.kelvin = tonumber(b.kelvin) end
      if tonumber(b.brightness) then settings.brightness = tonumber(b.brightness) end
      updateOverlayColor()                 -- instant, smooth — no wallpaper write
    elseif b.type == "done" then finish(true)
    elseif b.type == "cancel" then finish(false) end
  end)

  local W, H = 380, 360
  local sf = hs.screen.primaryScreen():frame()
  panel = hs.webview.new({ x = sf.x + (sf.w - W)/2, y = sf.y + (sf.h - H)/2, w = W, h = H },
                         { developerExtrasEnabled = false }, uc)
  panel:windowStyle(hs.webview.windowMasks.titled + hs.webview.windowMasks.closable + hs.webview.windowMasks.utility)
  panel:windowTitle("Meeting Light")
  panel:allowTextEntry(true)
  panel:windowCallback(function(action)
    if action == "closing" and panel then finish(true) end  -- red-button close = keep
  end)
  panel:html(panelHTML())
  panel:show():bringToFront(true)
end

-- ---------- menu bar icon (template images: monochrome, adapts to light/dark) ----------
local ICON_ON, ICON_IDLE, ICON_OFF

local function bulbImage(filled, slash)
  local s = 22
  local k = { red = 0, green = 0, blue = 0, alpha = 1 }  -- color is ignored once template = true
  local c = hs.canvas.new({ x = 0, y = 0, w = s, h = s })
  -- glass
  c[#c + 1] = { type = "circle", center = { x = s * 0.5, y = s * 0.43 }, radius = s * 0.24,
                action = filled and "fill" or "stroke", fillColor = k, strokeColor = k, strokeWidth = 1.7 }
  -- base
  c[#c + 1] = { type = "rectangle", frame = { x = s * 0.42, y = s * 0.63, w = s * 0.16, h = s * 0.16 },
                roundedRectRadii = { xRadius = 1.5, yRadius = 1.5 },
                action = filled and "fill" or "stroke", fillColor = k, strokeColor = k, strokeWidth = 1.7 }
  if slash then
    c[#c + 1] = { type = "segments", coordinates = { { x = s * 0.15, y = s * 0.15 }, { x = s * 0.85, y = s * 0.85 } },
                  action = "stroke", strokeColor = k, strokeWidth = 2 }
  end
  local img = c:imageFromCanvas()
  c:delete()
  if img then img:template(true) end
  return img
end

local function buildIcons()
  local ok = pcall(function()
    ICON_ON   = bulbImage(true,  false)   -- camera live: filled bulb
    ICON_IDLE = bulbImage(false, false)   -- enabled, waiting: outline bulb
    ICON_OFF  = bulbImage(false, true)    -- paused: outline + slash
  end)
  if not ok then ICON_ON, ICON_IDLE, ICON_OFF = nil, nil, nil end
end

-- ---------- menu bar ----------
function rebuildMenu()
  if not menubar then return end
  local active = settings.enabled and cameraInUse()
  local icon = (not settings.enabled) and ICON_OFF or (active and ICON_ON or ICON_IDLE)
  if icon then
    menubar:setIcon(icon); menubar:setTitle("")
  else  -- fallback if template images couldn't be built
    menubar:setTitle(not settings.enabled and "🌙" or (active and "⚪" or "💡"))
  end

  local items = {}
  items[#items+1] = { title = settings.enabled and "✓ Auto fill light during meetings" or "Auto fill light during meetings",
                      fn = function() settings.enabled = not settings.enabled; saveSettings(); fullReconcile() end }
  items[#items+1] = { title = "-" }
  items[#items+1] = { title = "Fill these screens:", disabled = true }
  for _, s in ipairs(hs.screen.allScreens()) do
    local name = screenName(s)
    items[#items+1] = {
      title = name .. (isPrimary(s) and "  (main)" or "  (secondary)"),
      checked = screenLit(s),
      fn = function()
        settings.fillDisplays[name] = not screenLit(s)
        saveSettings(); fullReconcile()
      end,
    }
  end
  items[#items+1] = { title = "Cover the whole screen (stronger light)",
                      checked = settings.coverScreen,
                      fn = function() settings.coverScreen = not settings.coverScreen; saveSettings(); fullReconcile() end }
  items[#items+1] = { title = "-" }
  items[#items+1] = { title = string.format("Adjust light…  (%dK · %d%%)",
                        math.floor(settings.kelvin or 4500), math.floor(settings.brightness or 100)),
                      fn = function() openPanel() end }
  if CONFIG.presets and #CONFIG.presets > 0 then
    local sub = {}
    for _, p in ipairs(CONFIG.presets) do
      sub[#sub+1] = {
        title = string.format("%s  (%dK · %d%%)", p.name, p.kelvin, p.brightness),
        checked = math.floor(settings.kelvin or 0) == p.kelvin and math.floor(settings.brightness or 0) == p.brightness,
        fn = function()
          settings.kelvin = p.kelvin; settings.brightness = p.brightness
          saveSettings(); update()   -- update, not reconcile: repaints in place, no restore flash
        end,
      }
    end
    items[#items+1] = { title = "Presets", menu = sub }
  end
  items[#items+1] = { title = "-" }
  items[#items+1] = { title = cameraInUse() and "● Camera in use" or "○ Camera idle", disabled = true }
  items[#items+1] = { title = "-" }
  items[#items+1] = { title = "Save current wallpaper as default", fn = function()
      local cur = getAllWallpapers()
      if cur and not listHasFill(cur) then mergeSnapshot(cur); hs.alert.show("Wallpaper saved as default")
      else hs.alert.show("Can't save while a screen is lit — end the meeting first") end end }
  items[#items+1] = { title = "Restore wallpaper now", fn = function() restoreFromSnapshot(); rebuildMenu() end }
  items[#items+1] = { title = "-" }
  items[#items+1] = { title = "Reload config", fn = function() hs.reload() end }
  menubar:setMenu(items)
end

-- ---------- watchers ----------
local function watch(cam)
  cam:setPropertyWatcherCallback(function() update() end)
  cam:startPropertyWatcher()
end
for _, cam in ipairs(hs.camera.allCameras()) do watch(cam) end
hs.camera.setWatcherCallback(function(cam, change) if change == "Added" then watch(cam) end end)
hs.camera.startWatcher()
hs.screen.watcher.new(update):start()

-- ---------- startup ----------
hs.autoLaunch(true)
hs.pathwatcher.new(hsDir .. "/", function(files)
  for _, f in ipairs(files) do
    if f:sub(-4) == ".lua" and not f:find("wallpaper_snapshot") and not f:find("meeting_light_settings") then
      hs.reload(); return
    end
  end
end):start()

loadSnapshot()
loadSettings()

menubar = hs.menubar.new()
buildIcons()
require("hs.ipc")

if CONFIG.hotkey and CONFIG.hotkey.key then
  hs.hotkey.bind(CONFIG.hotkey.mods or {}, CONFIG.hotkey.key, function() openPanel() end)
end

MeetingLight = {
  update = update, reconcile = fullReconcile, openPanel = openPanel,
  status = function()
    local n = 0; for _ in pairs(fillOverlays) do n = n + 1 end
    return hs.inspect({ settings=settings, cameraInUse=cameraInUse(), rgb=currentRGB(), fillOverlays=n })
  end,
}

update()
hs.alert.show("Meeting Light ready — see the menu bar")
