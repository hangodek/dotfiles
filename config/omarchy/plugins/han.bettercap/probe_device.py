#!/usr/bin/env python3
"""Multi-protocol LAN device identifier for han.bettercap (stdlib only).

Combines safe local-only probes:
  1. mDNS / DNS-SD via avahi-browse (TXT records: md, am, model, fn, ty)
  2. SSDP / UPnP M-SEARCH + XML descriptor (RFC1918 only, capped to 16 KB)
  3. WS-Discovery Probe (UDP 3702, ONVIF hardware/name scopes & Windows/NAS)
  4. Reverse DNS (PTR) against local router resolver (DHCP hostnames)
  5. NetBIOS NBSTAT (UDP 137 unicast, Windows/Samba names)
  6. Safe HTTP/Cast/RTSP banner & <title> peek (ports 80, 8080, 8008, 554)
"""

from __future__ import annotations

import concurrent.futures
import html
import ipaddress
import json
import re
import shutil
import socket
import ssl
import subprocess
import sys
import urllib.parse
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from typing import Any

MAX_TARGETS = 64
MAX_HTTP_BYTES = 16384
MAX_STR = 64

SERVICES_FRIENDLY = {
    "_googlecast._tcp": "Cast",
    "_airplay._tcp": "AirPlay",
    "_raop._tcp": "AirPlay",
    "_rdlink._tcp": "Apple",
    "_companion-link._tcp": "Apple",
    "_device-info._tcp": "Apple",
    "_ipp._tcp": "Printer",
    "_ipps._tcp": "Printer",
    "_printer._tcp": "Printer",
    "_smb._tcp": "SMB/PC",
    "_afpovertcp._tcp": "macOS",
    "_ssh._tcp": "SSH",
    "_rtsp._tcp": "Camera",
    "_hap._tcp": "HomeKit",
    "_spotify-connect._tcp": "Spotify",
}


def clean(val: Any, limit: int = MAX_STR) -> str:
    if val is None:
        return ""
    s = re.sub(r"[\x00-\x1f\x7f]+", " ", str(val)).strip()
    if len(s) > limit:
        s = s[: limit - 1] + "..."
    return s


def is_private_ipv4(ip: str) -> bool:
    try:
        addr = ipaddress.ip_address(ip)
        return isinstance(addr, ipaddress.IPv4Address) and addr.is_private and not addr.is_loopback
    except ValueError:
        return False


def ensure_entry(results: dict[str, dict[str, Any]], ip: str) -> dict[str, Any]:
    if ip not in results:
        results[ip] = {
            "name": "",
            "model": "",
            "vendor": "",
            "os": "",
            "services": [],
            "sources": [],
        }
    return results[ip]


def merge(
    results: dict[str, dict[str, Any]],
    ip: str,
    *,
    name: str = "",
    model: str = "",
    vendor: str = "",
    os_hint: str = "",
    service: str = "",
    source: str = "",
) -> None:
    if not is_private_ipv4(ip):
        return
    e = ensure_entry(results, ip)
    n = clean(name)
    m = clean(model)
    v = clean(vendor)
    o = clean(os_hint, 32)
    if n and not e["name"]:
        e["name"] = n
    if m and (not e["model"] or len(m) > len(e["model"])):
        e["model"] = m
    if v and not e["vendor"]:
        e["vendor"] = v
    if o and not e["os"]:
        e["os"] = o
    if service and service not in e["services"] and len(e["services"]) < 6:
        e["services"].append(service)
    if source and source not in e["sources"] and len(e["sources"]) < 6:
        e["sources"].append(source)


def parse_txt_fields(raw_txt: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for match in re.finditer(r'"([^"]+)"', raw_txt):
        item = match.group(1)
        if "=" in item:
            k, v = item.split("=", 1)
            out[k.strip().lower()] = v.strip()
    return out


def probe_avahi(results: dict[str, dict[str, Any]]) -> None:
    if not shutil.which("avahi-browse"):
        return
    try:
        proc = subprocess.run(
            ["avahi-browse", "-artp"],
            capture_output=True,
            text=True,
            timeout=2.8,
        )
    except (subprocess.TimeoutExpired, OSError):
        return

    for line in proc.stdout.splitlines():
        if not line.startswith("="):
            continue
        parts = line.split(";")
        if len(parts) < 10:
            continue
        proto = parts[2]
        if proto != "IPv4":
            continue
        svc_name = parts[3]
        svc_type = parts[4]
        host = parts[6].rstrip(".")
        ip = parts[7]
        txt_raw = ";".join(parts[9:])
        if not is_private_ipv4(ip):
            continue

        txt = parse_txt_fields(txt_raw)
        model = txt.get("model") or txt.get("am") or txt.get("md") or txt.get("ty") or ""
        friendly = txt.get("fn") or ""
        vendor = txt.get("manufacturer") or txt.get("mfg") or ""
        os_hint = ""
        if svc_type in ("_rdlink._tcp", "_companion-link._tcp", "_device-info._tcp", "_airplay._tcp", "_raop._tcp"):
            os_hint = "Apple"
        elif svc_type == "_googlecast._tcp":
            os_hint = "Android/Cast"
        elif svc_type == "_smb._tcp":
            os_hint = "PC/NAS"
        label = SERVICES_FRIENDLY.get(svc_type, "")
        name = friendly or (host if host and not host.endswith(".local") else "") or (
            svc_name if svc_name and svc_name != host else ""
        )
        merge(
            results,
            ip,
            name=name or host,
            model=model,
            vendor=vendor,
            os_hint=os_hint,
            service=label,
            source="mdns",
        )


def fetch_limited_url(url: str, timeout: float = 1.0) -> bytes:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https"):
        return b""
    host = parsed.hostname or ""
    if not is_private_ipv4(host):
        return b""
    req = urllib.request.Request(url, headers={"User-Agent": "han-bettercap-probe/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.read(MAX_HTTP_BYTES)
    except Exception:
        return b""


def parse_upnp_xml(ip: str, url: str, results: dict[str, dict[str, Any]]) -> None:
    data = fetch_limited_url(url, timeout=1.1)
    if not data:
        return
    try:
        root = ET.fromstring(data)
    except ET.ParseError:
        return
    ns_strip = lambda tag: tag.split("}", 1)[1] if "}" in tag else tag
    fields: dict[str, str] = {}
    for elem in root.iter():
        t = ns_strip(elem.tag).lower()
        if t in ("friendlyname", "manufacturer", "modelname", "modelnumber", "modeldescription"):
            val = clean(elem.text)
            if val and t not in fields:
                fields[t] = val
    model = fields.get("modelname") or fields.get("modelnumber") or fields.get("modeldescription") or ""
    merge(
        results,
        ip,
        name=fields.get("friendlyname", ""),
        model=model,
        vendor=fields.get("manufacturer", ""),
        service="UPnP",
        source="ssdp",
    )


def probe_ssdp(results: dict[str, dict[str, Any]]) -> None:
    msg = (
        "M-SEARCH * HTTP/1.1\r\n"
        "HOST: 239.255.255.250:1900\r\n"
        'MAN: "ssdp:discover"\r\n'
        "MX: 1\r\n"
        "ST: ssdp:all\r\n\r\n"
    ).encode("ascii")
    locations: list[tuple[str, str]] = []
    seen_loc: set[str] = set()
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.settimeout(1.4)
    try:
        sock.sendto(msg, ("239.255.255.250", 1900))
        while len(locations) < 24:
            try:
                raw, addr = sock.recvfrom(4096)
            except socket.timeout:
                break
            ip = addr[0]
            if not is_private_ipv4(ip):
                continue
            text = raw.decode("utf-8", errors="ignore")
            headers: dict[str, str] = {}
            for line in text.splitlines()[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()
            srv = headers.get("server", "")
            if srv:
                os_hint = ""
                su = srv.upper()
                if "ANDROID" in su:
                    os_hint = "Android"
                elif "WINDOWS" in su:
                    os_hint = "Windows"
                elif "IOS" in su or "DARWIN" in su:
                    os_hint = "Apple"
                elif "LINUX" in su:
                    os_hint = "Linux/IoT"
                merge(results, ip, os_hint=os_hint, service="UPnP", source="ssdp")
            loc = headers.get("location", "")
            if loc and loc not in seen_loc:
                seen_loc.add(loc)
                locations.append((ip, loc))
    except OSError:
        return
    finally:
        sock.close()

    if locations:
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            futs = [pool.submit(parse_upnp_xml, ip, loc, results) for ip, loc in locations]
            concurrent.futures.wait(futs, timeout=2.0)


def probe_wsd(results: dict[str, dict[str, Any]]) -> None:
    mid = uuid.uuid4()
    body = (
        '<?xml version="1.0" encoding="utf-8"?>'
        '<e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope"'
        ' xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing"'
        ' xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery">'
        f"<e:Header><w:MessageID>uuid:{mid}</w:MessageID>"
        "<w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>"
        "<w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>"
        "</e:Header><e:Body><d:Probe/></e:Body></e:Envelope>"
    ).encode("utf-8")
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.settimeout(1.2)
    try:
        sock.sendto(body, ("239.255.255.250", 3702))
        for _ in range(24):
            try:
                raw, addr = sock.recvfrom(8192)
            except socket.timeout:
                break
            ip = addr[0]
            if not is_private_ipv4(ip):
                continue
            text = raw.decode("utf-8", errors="ignore")
            model = ""
            name = ""
            os_hint = ""
            m_hw = re.search(r"onvif://www\.onvif\.org/hardware/([^\s<]+)", text, re.I)
            m_nm = re.search(r"onvif://www\.onvif\.org/name/([^\s<]+)", text, re.I)
            if m_hw:
                model = urllib.parse.unquote(m_hw.group(1))
                os_hint = "Camera/ONVIF"
            if m_nm:
                name = urllib.parse.unquote(m_nm.group(1))
            if "wsdp:Device" in text or "Computer" in text:
                os_hint = os_hint or "Windows/PC"
            merge(results, ip, name=name, model=model, os_hint=os_hint, service="WSD", source="wsd")
    except OSError:
        return
    finally:
        sock.close()


def probe_netbios(ip: str, results: dict[str, dict[str, Any]]) -> None:
    if not is_private_ipv4(ip):
        return
    packet = (
        b"\x82\x28\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00"
        b"\x20CKAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\x00\x00\x21\x00\x01"
    )
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(0.55)
    try:
        sock.sendto(packet, (ip, 137))
        data, _ = sock.recvfrom(1024)
        if len(data) < 57:
            return
        num_names = data[56]
        offset = 57
        for _ in range(min(num_names, 12)):
            if offset + 18 > len(data):
                break
            raw_name = data[offset : offset + 15].decode("ascii", errors="ignore").strip()
            suffix = data[offset + 15]
            flags = int.from_bytes(data[offset + 16 : offset + 18], "big")
            is_group = bool(flags & 0x8000)
            offset += 18
            if not is_group and suffix in (0x00, 0x20) and raw_name:
                merge(results, ip, name=raw_name, os_hint="Windows/SMB", service="NBNS", source="nbns")
                break
    except OSError:
        return
    finally:
        sock.close()


def probe_ptr(ip: str, results: dict[str, dict[str, Any]]) -> None:
    if not is_private_ipv4(ip):
        return
    try:
        host, _, _ = socket.gethostbyaddr(ip)
        host = clean(host).rstrip(".")
        if host and host != ip and host != "_gateway":
            merge(results, ip, name=host, source="ptr")
    except (socket.herror, socket.gaierror, OSError):
        return


def probe_http_banners(ip: str, results: dict[str, dict[str, Any]]) -> None:
    if not is_private_ipv4(ip):
        return
    # 1. Google Cast / Android TV info endpoint (port 8008)
    raw_cast = fetch_limited_url(f"http://{ip}:8008/setup/eureka_info", timeout=0.6)
    if raw_cast:
        try:
            j = json.loads(raw_cast.decode("utf-8", errors="ignore"))
            if isinstance(j, dict):
                merge(
                    results,
                    ip,
                    name=j.get("name", ""),
                    model=j.get("model_name", "") or j.get("cast_build_revision", ""),
                    os_hint="Android TV/Cast",
                    service="Cast",
                    source="cast",
                )
        except json.JSONDecodeError:
            pass

    def classify_http(port: int, text: str, src: str) -> None:
        hdr, _, body = text.partition("\r\n\r\n")
        m_srv = re.search(r"^Server:\s*(.+)$", hdr, re.I | re.M)
        m_ttl = re.search(r"<title[^>]*>(.*?)</title>", body, re.I | re.S)
        title = html.unescape(re.sub(r"\s+", " ", m_ttl.group(1))).strip() if m_ttl else ""
        srv = clean(m_srv.group(1)) if m_srv else ""
        if not title and not srv:
            return
        low_t = title.lower()
        model = title if title and len(title) <= 44 and low_t not in ("index", "login", "home", "welcome", "redirect", "document", "error", "301 moved permanently", "302 found", "403 forbidden", "404 not found") else ""
        vendor = ""
        os_hint = ""
        comb = (title + " " + srv).lower()
        if "hikvision" in comb or "dnvrs-webs" in comb or "app-webs" in comb:
            vendor = "Hikvision"
            os_hint = "Camera"
        elif "dahua" in comb:
            vendor = "Dahua"
            os_hint = "Camera"
        elif "huawei" in comb:
            vendor = "Huawei"
            os_hint = "Router"
        elif "mikrotik" in comb or "routeros" in comb:
            vendor = "MikroTik"
            os_hint = "Router"
        elif "tp-link" in comb:
            vendor = "TP-Link"
            os_hint = "Router"
        elif "openwrt" in comb or "luci" in comb:
            os_hint = "OpenWrt"
        elif "synology" in comb:
            vendor = "Synology"
            os_hint = "NAS"
        merge(results, ip, model=model or srv, vendor=vendor, service=f"{src.upper()}:{port}", source=src, os_hint=os_hint)

    # 2. HTTP title / Server header on common LAN ports (80, 8080)
    for port in (80, 8080):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.settimeout(0.55)
        try:
            if sock.connect_ex((ip, port)) != 0:
                continue
            sock.sendall(f"GET / HTTP/1.1\r\nHost: {ip}\r\nUser-Agent: han-bettercap-probe/1.0\r\nConnection: close\r\n\r\n".encode("ascii"))
            buf = b""
            while len(buf) < MAX_HTTP_BYTES:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                buf += chunk
            classify_http(port, buf.decode("utf-8", errors="ignore"), "http")
            break
        except OSError:
            continue
        finally:
            sock.close()

    # 3. HTTPS local cert/header peek (443, 8443) for routers/cameras/NAS (RFC1918 only)
    for port in (443, 8443):
        raw_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        raw_sock.settimeout(0.55)
        try:
            if raw_sock.connect_ex((ip, port)) != 0:
                continue
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            with ctx.wrap_socket(raw_sock, server_hostname=ip) as ssock:
                ssock.settimeout(0.55)
                ssock.sendall(f"GET / HTTP/1.1\r\nHost: {ip}\r\nUser-Agent: han-bettercap-probe/1.0\r\nConnection: close\r\n\r\n".encode("ascii"))
                buf = b""
                while len(buf) < MAX_HTTP_BYTES:
                    chunk = ssock.recv(4096)
                    if not chunk:
                        break
                    buf += chunk
                classify_http(port, buf.decode("utf-8", errors="ignore"), "https")
                break
        except OSError:
            continue
        finally:
            try:
                raw_sock.close()
            except OSError:
                pass

    # 4. RTSP banner (port 554) for IP cameras
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(0.45)
    try:
        if sock.connect_ex((ip, 554)) == 0:
            sock.sendall(f"OPTIONS rtsp://{ip}:554/ RTSP/1.0\r\nCSeq: 1\r\n\r\n".encode("ascii"))
            data = sock.recv(1024).decode("utf-8", errors="ignore")
            m_srv = re.search(r"^Server:\s*(.+)$", data, re.I | re.M)
            srv = clean(m_srv.group(1)) if m_srv else ""
            merge(results, ip, model=srv, os_hint="Camera", service="RTSP", source="rtsp")
    except OSError:
        pass
    finally:
        sock.close()

    # 5. Hikvision SDK port (8000) hint
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(0.35)
    try:
        if sock.connect_ex((ip, 8000)) == 0:
            merge(results, ip, os_hint="Camera/IoT", service="TCP:8000", source="port")
    except OSError:
        pass
    finally:
        sock.close()


def main() -> int:
    targets = [a.strip() for a in sys.argv[1:] if is_private_ipv4(a.strip())][:MAX_TARGETS]
    results: dict[str, dict[str, Any]] = {}

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        futs = [
            pool.submit(probe_avahi, results),
            pool.submit(probe_ssdp, results),
            pool.submit(probe_wsd, results),
        ]
        concurrent.futures.wait(futs, timeout=3.5)

    if targets:
        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
            futs = []
            for ip in targets:
                futs.append(pool.submit(probe_ptr, ip, results))
                futs.append(pool.submit(probe_netbios, ip, results))
                futs.append(pool.submit(probe_http_banners, ip, results))
            concurrent.futures.wait(futs, timeout=3.5)

    # Trim empty records
    out = {
        ip: info
        for ip, info in results.items()
        if info["name"] or info["model"] or info["vendor"] or info["os"] or info["services"]
    }
    print(json.dumps({"byIp": out, "scanned": len(targets)}, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
