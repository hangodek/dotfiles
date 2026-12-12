-- Personal keybinding overrides layered on top of Omarchy 4.6 defaults.
-- Window focus (SUPER + Arrows), swap (SUPER + SHIFT + Arrows), float (SUPER + T),
-- and scratchpad (SUPER + S / SUPER + ALT + S) use Omarchy 4.6's native bindings.

-- Super+E: Maximize / Full width (replaces Super+Alt+F)
hl.unbind("SUPER + ALT + F")
o.bind("SUPER + E", "Maximize window / Full width", hl.dsp.window.fullscreen({ mode = "maximized" }))

-- Step window resize (~10% of logical workspace) with Super + - and Super + =
o.rebind("SUPER + code:20", "Expand window left", hl.dsp.window.resize({ x = -135, y = 0, relative = true }))
o.rebind("SUPER + code:21", "Shrink window left", hl.dsp.window.resize({ x = 135, y = 0, relative = true }))
o.rebind("SUPER + SHIFT + code:20", "Shrink window up", hl.dsp.window.resize({ x = 0, y = -90, relative = true }))
o.rebind("SUPER + SHIFT + code:21", "Expand window down", hl.dsp.window.resize({ x = 0, y = 90, relative = true }))

-- Toggle Spotify Web window between background special:spotify and active workspace
o.bind("SUPER + SHIFT + M", "Toggle Spotify Web window", "python3 ~/.config/omarchy/plugins/han.spotify/spotify_ctl.py toggle-window")
