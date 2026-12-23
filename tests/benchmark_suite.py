#!/usr/bin/env python3
"""
Verification Suite for Han's Omarchy 4.6+ Dotfiles.
Checks symlinks, Hyprland runtime config errors, and absence of legacy overrides.
"""

import json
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
        ("config/omarchy/shell.toml", ".config/omarchy/shell.toml"),
        ("config/omarchy/extensions/omarchy-menu.jsonc", ".config/omarchy/extensions/omarchy-menu.jsonc"),
        ("config/omarchy/hooks/post-update.d/han-apps-update", ".config/omarchy/hooks/post-update.d/han-apps-update"),
        ("config/omarchy/hooks/pre-refresh-pacman.d/10-cachyos-repos", ".config/omarchy/hooks/pre-refresh-pacman.d/10-cachyos-repos"),
        ("config/fontconfig/conf.d/99-macos-retina.conf", ".config/fontconfig/conf.d/99-macos-retina.conf"),
        ("config/uwsm/env.d/20-font-rendering", ".config/uwsm/env.d/20-font-rendering"),
        ("config/gtk-3.0/settings.ini", ".config/gtk-3.0/settings.ini"),
        ("config/gtk-4.0/settings.ini", ".config/gtk-4.0/settings.ini"),
        ("config/qtengine/config.json", ".config/qtengine/config.json"),
        ("config/foot/foot.ini", ".config/foot/foot.ini"),
        ("config/gamemode/gamemode.ini", ".config/gamemode.ini"),
        ("config/chrome/chrome-flags.conf", ".config/chrome-flags.conf"),
        ("config/chrome/spotify-bridge", ".config/han-spotify-bridge"),
        ("config/starship.toml", ".config/starship.toml"),
        ("config/git/config", ".config/git/config"),
        ("config/bash/aliases.sh", ".bash_aliases"),
        ("config/systemd/user/easyeffects.service", ".config/systemd/user/easyeffects.service"),
        ("config/easyeffects/output/Laptop.json", ".local/share/easyeffects/output/Laptop.json"),
        ("config/easyeffects/irs/Dolby ATMOS ((128K MP3)) 1.Default.irs", ".local/share/easyeffects/irs/Dolby ATMOS ((128K MP3)) 1.Default.irs"),
        (
            "config/easyeffects/autoload/output/alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink:Speaker.json",
            ".local/share/easyeffects/autoload/output/alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink:Speaker.json",
        ),
        ("local/bin/omarchy-download", ".local/bin/omarchy-download"),
        ("local/bin/han-gaming-setup", ".local/bin/han-gaming-setup"),
        ("local/bin/han-spotify-bridge-host", ".local/bin/han-spotify-bridge-host"),
        ("local/bin/han-spotify-bridge-install", ".local/bin/han-spotify-bridge-install"),
        ("local/bin/agyd", ".local/bin/agyd"),
        ("local/bin/oc", ".local/bin/oc"),
        ("local/bin/oca", ".local/bin/oca"),
        ("local/bin/studio-mcp-lazy", ".local/bin/studio-mcp-lazy"),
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

    for plugin_name in ("han.fullwidth", "han.agy-accounts", "han.system-monitor", "han.adzan", "han.break", "han.spotify", "han.idle-suspend", "han.power-control", "han.bettercap"):
        plugin_dir = os.path.join(HOME, ".config/omarchy/plugins", plugin_name)
        p_res = subprocess.run(["omarchy", "plugin", "validate", plugin_dir], capture_output=True, text=True)
        if p_res.returncode == 0:
            print(f"{PASS} omarchy plugin validate {plugin_name}")
        else:
            print(f"{FAIL} omarchy plugin validate {plugin_name}:\n{p_res.stdout}{p_res.stderr}")
            failures += 1

        # Plugins are copied, so a repo edit has no effect until it is installed (and vice versa).
        repo_dir = os.path.join(DOTFILES, "config/omarchy/plugins", plugin_name)
        drift = subprocess.run(["diff", "-rq", "-x", "__pycache__", repo_dir, plugin_dir], capture_output=True, text=True)
        if drift.returncode == 0:
            print(f"{PASS} installed {plugin_name} matches repo")
        else:
            print(f"{FAIL} installed {plugin_name} differs from repo:\n{drift.stdout}{drift.stderr}")
            failures += 1

    agy_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.agy-accounts/tests")
    py_test = subprocess.run(
        ["python3", "-B", "-m", "unittest", "discover", "-s", agy_tests, "-v"],
        capture_output=True,
        text=True,
    )
    if py_test.returncode == 0:
        print(f"{PASS} han.agy-accounts python unit tests")
    else:
        print(f"{FAIL} han.agy-accounts python unit tests:\n{py_test.stdout}{py_test.stderr}")
        failures += 1

    js_test = subprocess.run(["node", os.path.join(agy_tests, "test_model.mjs")], capture_output=True, text=True)
    if js_test.returncode == 0:
        print(f"{PASS} han.agy-accounts Model.js & UI safety tests")
    else:
        print(f"{FAIL} han.agy-accounts Model.js tests:\n{js_test.stdout}{js_test.stderr}")
        failures += 1

    sysmon_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.system-monitor/tests")
    sm_js = subprocess.run(["node", os.path.join(sysmon_tests, "test_model.mjs")], capture_output=True, text=True)
    if sm_js.returncode == 0:
        print(f"{PASS} han.system-monitor Model.js & UI safety tests")
    else:
        print(f"{FAIL} han.system-monitor Model.js tests:\n{sm_js.stdout}{sm_js.stderr}")
        failures += 1

    sm_sh = subprocess.run(["bash", os.path.join(sysmon_tests, "test_discovery.sh")], capture_output=True, text=True)
    if sm_sh.returncode == 0:
        print(f"{PASS} han.system-monitor sensor discovery & proc tests")
    else:
        print(f"{FAIL} han.system-monitor discovery tests:\n{sm_sh.stdout}{sm_sh.stderr}")
        failures += 1

    adzan_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.adzan/tests")
    adzan_js = subprocess.run(["node", os.path.join(adzan_tests, "test_prayer_math.mjs")], capture_output=True, text=True)
    if adzan_js.returncode == 0:
        print(f"{PASS} han.adzan PrayerMath & UI safety tests")
    else:
        print(f"{FAIL} han.adzan PrayerMath tests:\n{adzan_js.stdout}{adzan_js.stderr}")
        failures += 1

    break_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.break/tests")
    break_js = subprocess.run(["node", os.path.join(break_tests, "test_break_logic.mjs")], capture_output=True, text=True)
    if break_js.returncode == 0:
        print(f"{PASS} han.break BreakLogic & UI safety tests")
    else:
        print(f"{FAIL} han.break BreakLogic tests:\n{break_js.stdout}{break_js.stderr}")
        failures += 1

    spotify_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.spotify/tests")
    sp_js = subprocess.run(["node", os.path.join(spotify_tests, "test_model.mjs")], capture_output=True, text=True)
    if sp_js.returncode == 0:
        print(f"{PASS} han.spotify Model.js & UI safety tests")
    else:
        print(f"{FAIL} han.spotify Model.js tests:\n{sp_js.stdout}{sp_js.stderr}")
        failures += 1

    sp_py = subprocess.run(
        ["python3", "-B", "-m", "unittest", "discover", "-s", spotify_tests, "-v"],
        capture_output=True,
        text=True,
    )
    if sp_py.returncode == 0:
        print(f"{PASS} han.spotify bridge & controller python tests")
    else:
        print(f"{FAIL} han.spotify python tests:\n{sp_py.stdout}{sp_py.stderr}")
        failures += 1

    idle_suspend_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.idle-suspend/tests")
    is_js = subprocess.run(["node", os.path.join(idle_suspend_tests, "test_logic.mjs")], capture_output=True, text=True)
    if is_js.returncode == 0:
        print(f"{PASS} han.idle-suspend Logic tests")
    else:
        print(f"{FAIL} han.idle-suspend Logic tests:\n{is_js.stdout}{is_js.stderr}")
        failures += 1

    power_control_tests = os.path.join(DOTFILES, "config/omarchy/plugins/han.power-control/tests")
    pc_js = subprocess.run(["node", os.path.join(power_control_tests, "test_logic.mjs")], capture_output=True, text=True)
    if pc_js.returncode == 0:
        print(f"{PASS} han.power-control Logic tests")
    else:
        print(f"{FAIL} han.power-control Logic tests:\n{pc_js.stdout}{pc_js.stderr}")
        failures += 1

    pc_sh = subprocess.run(["bash", os.path.join(power_control_tests, "test_discovery.sh")], capture_output=True, text=True)
    if pc_sh.returncode == 0:
        print(f"{PASS} han.power-control discovery tests")
    else:
        print(f"{FAIL} han.power-control discovery tests:\n{pc_sh.stdout}{pc_sh.stderr}")
        failures += 1

    # Verify EasyEffects Laptop preset references an IRS kernel bundled in config/easyeffects/irs/.
    laptop_preset_path = os.path.join(DOTFILES, "config/easyeffects/output/Laptop.json")
    try:
        with open(laptop_preset_path, "r", encoding="utf-8") as fh:
            preset_data = json.load(fh)
        kernel_name = preset_data["output"]["convolver#0"]["kernel-name"]
        kernel_file = os.path.join(DOTFILES, "config/easyeffects/irs", f"{kernel_name}.irs")
        if os.path.isfile(kernel_file) and os.path.getsize(kernel_file) > 0:
            print(f"{PASS} easyeffects Laptop convolver kernel: {kernel_name}")
        else:
            print(f"{FAIL} easyeffects missing convolver kernel file: {kernel_file}")
            failures += 1
    except Exception as exc:
        print(f"{FAIL} easyeffects Laptop.json check failed: {exc}")
        failures += 1

    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
