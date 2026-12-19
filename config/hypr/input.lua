-- Personal input overrides (keeps Omarchy 4.6 default keyboard layout & gestures).
-- See https://wiki.hypr.land/Configuring/Basics/Variables/#input

hl.config({
  input = {
    -- Keep NumLock off at startup on laptops without a dedicated numpad.
    numlock_by_default = false,

    -- Responsive pointer/trackpad tracking on HiDPI displays.
    sensitivity = 0.60,
    accel_profile = "adaptive",

    touchpad = {
      -- Natural (inverse) scrolling and macOS-style tap mapping.
      natural_scroll = true,
      clickfinger_behavior = true,
      tap_button_map = "lrm",
      tap_to_click = true,
      tap_and_drag = true,
      scroll_factor = 0.7,
      disable_while_typing = false,
      drag_3fg = 0,
      middle_button_emulation = false,
    },
  },
})

-- Use linear (flat) pointer response for the external USB mouse while keeping
-- adaptive acceleration on the laptop touchpad.
hl.device({
  name = "yjx-chip-usb-receiver-mouse",
  accel_profile = "flat",
})

-- Boost internal touchpad speed for native 1x scaling on 2160x1440 without
-- affecting external USB mice.
hl.device({
  name = "syna0103:00-06cb:ce53-touchpad",
  sensitivity = 0.90,
  accel_profile = "adaptive",
})

-- Ignore the Gojodq wireless mouse's phantom HID keyboard interfaces so they
-- cannot trigger Shift+Brightness or desync laptop keyboard modifiers.
for _, name in ipairs({
  "yjx-chip-usb-receiver",
  "yjx-chip-usb-receiver-keyboard",
  "yjx-chip-usb-receiver-1",
}) do
  hl.device({ name = name, enabled = false })
end
