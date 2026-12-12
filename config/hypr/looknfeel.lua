-- Personal look'n'feel overrides layered on top of Omarchy 4.6 defaults.

-- Custom modern Bezier curves
hl.curve("overshoot", { type = "bezier", points = { { 0.05, 0.9 }, { 0.1, 1.05 } } })
hl.curve("smoothOut", { type = "bezier", points = { { 0.16, 1 }, { 0.3, 1 } } })
hl.curve("snappy", { type = "bezier", points = { { 0.2, 0.9 }, { 0.1, 1.0 } } })

-- Smooth workspace transition animation (Classic Slide)
hl.animation({
  leaf = "workspaces",
  enabled = true,
  speed = 4,
  bezier = "easeOutQuint",
  style = "slide",
})

-- Fluid window animations (open, close, splits, resize, moves)
hl.animation({ leaf = "windows", enabled = true, speed = 4.5, bezier = "smoothOut" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 4.2, bezier = "smoothOut", style = "popin 88%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 3.0, bezier = "smoothOut", style = "popin 88%" })
hl.animation({ leaf = "windowsMove", enabled = true, speed = 8.0, bezier = "snappy" })

-- Smooth window focus cross-fade
hl.animation({ leaf = "fadeSwitch", enabled = true, speed = 3.5, bezier = "smoothOut" })

-- Smooth scratchpad transition animation
hl.animation({ leaf = "specialWorkspace", enabled = true, speed = 4.5, bezier = "smoothOut", style = "slidevert" })
hl.animation({ leaf = "specialWorkspaceIn", enabled = true, speed = 4.0, bezier = "overshoot", style = "slidevert" })
hl.animation({ leaf = "specialWorkspaceOut", enabled = true, speed = 4.8, bezier = "smoothOut", style = "slidevert" })

-- Subtle corner rounding, inactive window dimming, and cursor tuning
hl.config({
  group = {
    groupbar = {
      enabled = false,
    },
  },
  decoration = {
    rounding = 8,
    dim_inactive = true,
    dim_strength = 0.1,
  },
  misc = {
    animate_manual_resizes = false,
    enable_swallow = false,
    close_special_on_empty = true,
  },
  cursor = {
    no_warps = true,
    inactive_timeout = 5,
  },
})

-- Inset scratchpad overlay (replaces deprecated dwindle.special_scale_factor)
hl.workspace_rule({
  workspace = "special:scratchpad",
  gaps_out = 50,
})

-- Smart floating & centering for extra system utilities
o.window(
  { class = "(zenity|file-roller|pavucontrol|nm-connection-editor|blueman-manager)" },
  {
    float = true,
    center = true,
    tag = "+floating-window",
  }
)

-- Distinct border highlight and 3px thickness for full-width / maximized mode (Super+E)
o.window({ fullscreen = 1 }, {
  border_color = { colors = { "rgba(ffb74dee)", "rgba(ff7043ee)" }, angle = 45 },
  border_size = 3,
})

-- Compositor blur for fullscreen prayer and break overlays (zero screenshot overhead)
hl.layer_rule({
  match = { namespace = "^han-adzan-overlay$" },
  blur = true,
  ignore_alpha = 0.0,
})

hl.layer_rule({
  match = { namespace = "^han-break-overlay$" },
  blur = true,
  ignore_alpha = 0.0,
})
