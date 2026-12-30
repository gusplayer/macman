#!/usr/bin/env python3
"""Mi Mac: what this computer is and how it is doing (read-only, no serial numbers).

  machine.py [--json]
"""
import json
import os
import re
import subprocess
import sys
import time

HOME = os.path.expanduser("~")


def run(cmd, timeout=30):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def sysctl(name):
    return run(["/usr/sbin/sysctl", "-n", name]).strip()


def machine_data():
    sp = json.loads(run(["system_profiler", "SPHardwareDataType", "SPSoftwareDataType", "SPPowerDataType",
                         "SPDisplaysDataType", "SPStorageDataType", "-json", "-detailLevel", "mini"]) or "{}")
    hw = (sp.get("SPHardwareDataType") or [{}])[0]
    sw = (sp.get("SPSoftwareDataType") or [{}])[0]
    np = hw.get("number_processors")
    procs = re.match(r"proc (\d+):(\d+):(\d+)", np) if isinstance(np, str) else None   # Intel: a plain int
    data = {
        "name": run(["scutil", "--get", "ComputerName"]).strip() or sw.get("local_host_name"),
        "model": hw.get("machine_name"), "model_id": hw.get("machine_model"), "model_number": hw.get("model_number"),
        "chip": hw.get("chip_type") or hw.get("cpu_type"),
        "cores": {"total": int(procs.group(1)), "performance": int(procs.group(2)), "efficiency": int(procs.group(3))} if procs
        else ({"total": int(sysctl("hw.ncpu") or 0), "performance": None, "efficiency": None} if sysctl("hw.ncpu") else None),
        "gpu_cores": None,
        "memory_gb": int(sysctl("hw.memsize") or 0) // 1073741824,
        "macos": sw.get("os_version"), "kernel": sw.get("kernel_version"),
        "boot_time": int(re.search(r"sec = (\d+)", sysctl("kern.boottime")).group(1)),
        "firmware": hw.get("boot_rom_version"),
    }
    for g in sp.get("SPDisplaysDataType") or []:
        if g.get("sppci_cores"):
            data["gpu_cores"] = int(g["sppci_cores"])
        data["displays"] = [{"name": d.get("_name"), "resolution": d.get("_spdisplays_resolution") or d.get("spdisplays_resolution"),
                             "builtin": d.get("spdisplays_connection_type") == "spdisplays_internal" or d.get("_name") == "Color LCD"}
                            for d in g.get("spdisplays_ndrvs", [])]
    vols = []
    for v in sp.get("SPStorageDataType") or []:
        if v.get("mount_point", "").startswith("/Library/Developer/CoreSimulator"):
            continue
        vols.append({"name": v.get("_name"), "mount": v.get("mount_point"), "total_gb": round((v.get("size_in_bytes") or 0) / 1e9),
                     "free_gb": round((v.get("free_space_in_bytes") or 0) / 1e9), "fs": v.get("file_system"),
                     "medium": (v.get("physical_drive") or {}).get("medium_type")})
    data["volumes"] = vols
    st = os.statvfs("/System/Volumes/Data")
    data["disk"] = {"total_gb": round(st.f_blocks * st.f_frsize / 1e9), "free_gb": round(st.f_bavail * st.f_frsize / 1e9)}
    power = sp.get("SPPowerDataType") or []
    bat = next((p for p in power if "sppower_battery_health_info" in p), None)
    if bat:
        h, c = bat["sppower_battery_health_info"], bat.get("sppower_battery_charge_info", {})
        data["battery"] = {"cycles": h.get("sppower_battery_cycle_count"), "health": h.get("sppower_battery_health"),
                           "max_capacity": h.get("sppower_battery_health_maximum_capacity"),
                           "charge_pct": c.get("sppower_battery_state_of_charge"),
                           "charging": c.get("sppower_battery_is_charging") == "TRUE",
                           "plugged": "AC Power" in run(["pmset", "-g", "batt"])}
    therm = run(["pmset", "-g", "therm"])
    data["thermal"] = "normal" if "No thermal warning" in therm or not therm.strip() else "warning"
    data["protections"] = {
        "sip": "enabled" in run(["csrutil", "status"]),
        "filevault": "On" in run(["fdesetup", "status"]),
        "gatekeeper": "enabled" in run(["spctl", "--status"]),
        "firewall": "enabled" in run(["/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate"]),
    }
    data["apps"] = sum(len([a for a in os.listdir(d) if a.endswith(".app")])
                       for d in ("/Applications", os.path.join(HOME, "Applications")) if os.path.isdir(d))
    data["generated"] = time.time()
    return data


if __name__ == "__main__":
    print(json.dumps(machine_data(), indent=1, ensure_ascii=False))
