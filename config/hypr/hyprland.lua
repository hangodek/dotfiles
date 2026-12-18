-- Learn how to configure Hyprland: https://wiki.hypr.land/Configuring/Start/

-- Omarchy's bootstrap keeps path setup out of this user config.
dofile((os.getenv("OMARCHY_PATH") or "/usr/share/omarchy") .. "/default/hypr/bootstrap.lua")

-- Disable all Omarchy default bindings. Add your own in hypr/bindings.lua.
-- omarchy_default_bindings = false
--
-- Or disable only bindings for Omarchy's preinstalled apps/web apps while
-- keeping core window-manager bindings:
omarchy_preinstalled_bindings = false

-- Disable Omarchy's default touchpad gestures. Add your own in hypr/input.lua.
-- omarchy_default_gestures = false

-- Load Omarchy defaults.
require("default.hypr.omarchy")

-- Put your personal overrides in these files. They're loaded after Omarchy's
-- defaults so package updates can improve the defaults without rewriting your
-- ~/.config/hypr files.
require("hypr.monitors")
require("hypr.input")
require("hypr.bindings")
require("hypr.looknfeel")
require("hypr.autostart")

-- Toggle config flags dynamically.
require("default.hypr.toggles")

-- Add any other personal Hyprland configuration below.
-- o.window("qemu", { workspace = "5" })

-- Keep Spotify WebApp tucked silently in special:spotify by default.
o.window("^chrome-open\\.spotify\\.com__.*", {
  workspace = "special:spotify silent",
  float = true,
  center = true,
  size = { 1280, 920 },
})

-- Roblox Studio (TuxBlox / Wine XWayland): avoid compositor blur artifacts and
-- prevent focus-follows-mouse from hijacking floating plugin/animation panels.
o.window("^(?i)robloxstudio(beta)?\\.exe$", {
  no_blur = true,
  no_follow_mouse = true,
  idle_inhibit = "focus",
})
