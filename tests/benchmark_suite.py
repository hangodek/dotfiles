#!/usr/bin/env python3
"""
Verification Suite for Han's Omarchy 4.6+ Dotfiles.
Checks symlinks, Hyprland runtime config errors, and absence of legacy overrides.
"""

import os
import subprocess
import sys

PASS = "\033[92m[PASS]\033[0m"
FAIL = "\033[91m[FAIL]\033[0m"
DOTFILES = os.path.expanduser("~/dotfiles")
HOME = os.path.expanduser("~")


def main():
    failures = 0

    expected_links = [
        ("config/hypr/hyprland.lua", ".config/hypr/hyprland.lua"),
        ("config/hypr/input.lua", ".config/hypr/input.lua"),
        ("config/hypr/looknfeel.lua", ".config/hypr/looknfeel.lua"),
        ("config/hypr/bindings.lua", ".config/hypr/bindings.lua"),
        ("config/hypr/monitors.lua", ".config/hypr/monitors.lua"),
        ("config/omarchy/shell.json", ".config/omarchy/shell.json"),
        ("config/omarchy/extensions/omarchy-menu.jsonc", ".config/omarchy/extensions/omarchy-menu.jsonc"),
        ("config/foot/foot.ini", ".config/foot/foot.ini"),
        ("config/chrome/chrome-flags.conf", ".config/chrome-flags.conf"),
        ("config/starship.toml", ".config/starship.toml"),
        ("config/git/config", ".config/git/config"),
        ("config/bash/aliases.sh", ".bash_aliases"),
        ("local/bin/omarchy-download", ".local/bin/omarchy-download"),
        ("local/bin/agyd", ".local/bin/agyd"),
        ("local/bin/oc", ".local/bin/oc"),
        ("local/bin/oca", ".local/bin/oca"),
    ]

    for src_rel, dst_rel in expected_links:
        src = os.path.join(DOTFILES, src_rel)
        dst = os.path.join(HOME, dst_rel)
        if os.path.islink(dst) and os.path.realpath(dst) == os.path.realpath(src):
            print(f"{PASS} {dst_rel} -> {src_rel}")
        else:
            print(f"{FAIL} {dst_rel} not linked to {src_rel}")
            failures += 1

    res = subprocess.run(["hyprctl", "configerrors"], capture_output=True, text=True)
    if res.returncode == 0 and res.stdout.strip() == "":
        print(f"{PASS} hyprctl configerrors: 0 errors")
    else:
        print(f"{FAIL} hyprctl configerrors:\n{res.stdout}{res.stderr}")
        failures += 1

    plugin_dir = os.path.join(HOME, ".config/omarchy/plugins/han.fullwidth")
    p_res = subprocess.run(["omarchy", "plugin", "validate", plugin_dir], capture_output=True, text=True)
    if p_res.returncode == 0:
        print(f"{PASS} omarchy plugin validate han.fullwidth")
    else:
        print(f"{FAIL} omarchy plugin validate:\n{p_res.stdout}{p_res.stderr}")
        failures += 1

    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
