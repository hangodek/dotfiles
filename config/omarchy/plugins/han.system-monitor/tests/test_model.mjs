import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "Model.js"), "utf8");
const runnableJs = rawJs.replace(/^\.pragma\s+library\s*/m, "");

const context = {};
vm.createContext(context);
vm.runInContext(runnableJs, context);

// 1. UI Safety: markup-shaped input and control chars must be neutralized
const malicious = '<img src="https://example.invalid/x">eth0\n\r\t\x00';
const clean = context.neutralizeMarkup(malicious);
assert.equal(clean.includes("<"), false);
assert.equal(clean.includes(">"), false);
assert.equal(clean.includes("\n"), false);
assert.equal(clean.includes("\r"), false);
assert.equal(clean.includes("\x00"), false);

const sanitized = context.sanitizeLabel("  <script>\nchrome\tworker  ", 12);
assert.equal(sanitized.includes("\n"), false);
assert.equal(sanitized.includes("\t"), false);
assert.ok(sanitized.length <= 12);

// 2. CPU delta parsing
const stat1 = "cpu  100 0 100 800 0 0 0 0 0 0\ncpu0 50 0 50 400 0 0 0 0 0 0\ncpu1 50 0 50 400 0 0 0 0 0 0\n";
const stat2 = "cpu  150 0 150 900 0 0 0 0 0 0\ncpu0 90 0 60 450 0 0 0 0 0 0\ncpu1 60 0 90 450 0 0 0 0 0 0\n";
const step1 = context.parseCpu(stat1, {});
assert.equal(step1.overall, -1);
const step2 = context.parseCpu(stat2, step1.snapshot);
assert.equal(Math.round(step2.overall), 50);
assert.equal(step2.cores.length, 2);

// Closed-panel fast path skips per-core parsing & allocations
const closed1 = context.parseCpu(stat1, {}, false);
const closed2 = context.parseCpu(stat2, closed1.snapshot, false);
assert.equal(Math.round(closed2.overall), 50);
assert.equal(closed2.cores.length, 0);

// 3. Memory + ZRAM parsing
const memRaw = "MemTotal: 16000000 kB\nMemAvailable: 12000000 kB\nSwapTotal: 8000000 kB\nSwapFree: 6000000 kB\n";
const mem = context.parseMemory(memRaw);
assert.equal(Math.round(mem.percent), 25);
assert.equal(Math.round(mem.swapPercent), 25);

const zram = context.parseZramMmStat("104857600 26214400 30000000 0 26214400 0 0 0 0", "8194621440");
assert.equal(zram.origBytes, 104857600);
assert.equal(zram.comprBytes, 26214400);
assert.equal(zram.ratio, 4);

// 4. Intel xe idle_residency_ms GPU busy % computation
const g0 = context.computeIdleResidencyBusy("1000", null, 10000);
assert.equal(g0.busyPercent, -1);
const g1 = context.computeIdleResidencyBusy("1250", g0.snapshot, 11000); // idle 250ms of 1000ms -> 75% busy
assert.equal(Math.round(g1.busyPercent), 75);
const gJitter = context.computeIdleResidencyBusy("2260", g1.snapshot, 12000); // slight jitter -> clamped to 0%
assert.equal(gJitter.busyPercent, 0);
const gStale = context.computeIdleResidencyBusy("5000", gJitter.snapshot, 90000); // > 65s -> reset
assert.equal(gStale.busyPercent, -1);

// 5. Battery wattage parsing (power_now and fallback V*I)
assert.equal(context.parseBatteryWatts("12500000", "", ""), 12.5);
assert.equal(Math.round(context.parseBatteryWatts("", "12000000", "1000000") * 10) / 10, 12);

// 6. Filesystems btrfs dedup + exclusion of pseudo mounts
const dfRaw = [
  "Filesystem     Type  1024-blocks     Used Available Capacity Mounted on",
  "tmpfs          tmpfs     8000000    10000   7990000       1% /tmp",
  "/dev/nvme0n1p2 btrfs    40000000 10000000  30000000      25% /",
  "/dev/nvme0n1p2 btrfs    40000000 10000000  30000000      25% /home",
  "/dev/nvme0n1p1 vfat      2000000   500000   1500000      25% /boot"
].join("\n");
const filesystems = context.parseFilesystems(dfRaw);
assert.equal(filesystems.length, 2);
assert.equal(filesystems[0].mount, "/");
assert.equal(filesystems[1].mount, "/boot");

// 7. Top processes sanitization & protected guard
const procsRaw = "1\t0.1\t0.1\t1024\tsystemd\n4242\t34.5\t4.2\t524288\t<img src=x>worker\n";
const procs = context.parseTopProcesses(procsRaw);
assert.equal(procs.length, 1);
assert.equal(procs[0].pid, 4242);
assert.equal(procs[0].cpuPercent, 34.5);
assert.equal(procs[0].rssBytes, 524288 * 1024);
assert.equal(context.isProtectedProcess("Hyprland"), true);
assert.equal(context.isProtectedProcess("omarchy-shell"), true);
assert.equal(context.isProtectedProcess("cargo"), false);

// 8. Discovery parsing
const discRaw = [
  "cpu_temp\t/sys/class/hwmon/hwmon8/temp1_input",
  "gpu_driver\txe",
  "gpu_idle_ms\t/sys/class/drm/card0/device/tile0/gt0/gtidle/idle_residency_ms",
  "gpu_freq_act\t/sys/class/drm/card0/device/tile0/gt0/freq0/act_freq",
  "gpu_freq_max\t/sys/class/drm/card0/device/tile0/gt0/freq0/rp0_freq",
  "cpufreq_cur\t/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq",
  "bat_power\t/sys/class/power_supply/BAT1/power_now",
  "zram_mm_stat\t/sys/block/zram0/mm_stat",
  "platform_sensor\t/sys/class/hwmon/hwmon6/temp1_input\ttemp\tNVMe Composite",
  "disk\tnvme0n1"
].join("\n");
const disc = context.parseDiscovery(discRaw);
assert.equal(disc.gpuDriver, "xe");
assert.equal(disc.cpufreqCurPaths.length, 1);
assert.equal(disc.platformSensors.length, 1);
assert.equal(disc.devices[0], "nvme0n1");

// 9. i18n JSON consistency check against Panel.qml keys
const enJson = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/en.json"), "utf8"));
const panelQml = fs.readFileSync(path.join(pluginDir, "Panel.qml"), "utf8");
for (const m of panelQml.matchAll(/strings\.tn?\(\s*"([^"]+)"/g)) {
  const key = m[1];
  assert.ok(key in enJson, `Missing i18n key in en.json: ${key}`);
}

console.log("han.system-monitor Model.js & UI safety tests passed!");
