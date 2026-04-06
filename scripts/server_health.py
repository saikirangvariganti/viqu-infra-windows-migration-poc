#!/usr/bin/env python3
"""
server_health.py — Windows Server Health Monitor

Checks CPU, memory, disk, and Active Directory connectivity for
Windows Server 2016/2025 migration health assessments.

Usage:
    python server_health.py --host 10.0.0.10 --ad-domain newdomain.local
    python server_health.py --host 10.0.0.10 --ad-domain newdomain.local --json-output
"""

import argparse
import datetime
import json
import os
import platform
import socket
import subprocess
import sys
import time
from dataclasses import dataclass, field, asdict
from typing import Optional


# ─── Data Classes ────────────────────────────────────────────────────────────

@dataclass
class CheckResult:
    name: str
    status: str       # PASS | WARN | FAIL | INFO
    value: str
    threshold: str = ""
    message: str = ""


@dataclass
class HealthReport:
    hostname: str
    timestamp: str
    os_version: str
    checks: list = field(default_factory=list)
    overall: str = "UNKNOWN"

    def add(self, result: CheckResult):
        self.checks.append(result)

    def compute_overall(self):
        statuses = [c.status for c in self.checks]
        if "FAIL" in statuses:
            self.overall = "FAIL"
        elif "WARN" in statuses:
            self.overall = "WARN"
        else:
            self.overall = "PASS"


# ─── Thresholds ──────────────────────────────────────────────────────────────

CPU_WARN_PCT      = 80
CPU_FAIL_PCT      = 95
MEM_WARN_PCT      = 85
MEM_FAIL_PCT      = 95
DISK_WARN_PCT     = 80
DISK_FAIL_PCT     = 90
AD_CONNECT_TIMEOUT = 5   # seconds


# ─── Helpers ─────────────────────────────────────────────────────────────────

def _get_os_version() -> str:
    if platform.system() == "Windows":
        return platform.version()
    return f"{platform.system()} {platform.release()}"


def _run_wmi(query: str) -> list:
    """Run a WMI query via PowerShell (Windows only)."""
    if platform.system() != "Windows":
        return []
    cmd = [
        "powershell", "-NoProfile", "-Command",
        f"Get-WmiObject -Query '{query}' | ConvertTo-Json -Depth 3"
    ]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        if result.returncode == 0 and result.stdout.strip():
            data = json.loads(result.stdout)
            return data if isinstance(data, list) else [data]
    except Exception:
        pass
    return []


def _try_psutil():
    """Return psutil module or None if not available."""
    try:
        import psutil
        return psutil
    except ImportError:
        return None


# ─── Check Functions ─────────────────────────────────────────────────────────

def check_cpu(report: HealthReport):
    """Check CPU utilisation."""
    ps = _try_psutil()
    if ps:
        cpu_pct = ps.cpu_percent(interval=1)
        status = "PASS"
        if cpu_pct >= CPU_FAIL_PCT:
            status = "FAIL"
        elif cpu_pct >= CPU_WARN_PCT:
            status = "WARN"
        report.add(CheckResult(
            name="CPU Utilisation",
            status=status,
            value=f"{cpu_pct:.1f}%",
            threshold=f"WARN>{CPU_WARN_PCT}% / FAIL>{CPU_FAIL_PCT}%",
            message=f"CPU at {cpu_pct:.1f}% — {'OK' if status=='PASS' else 'High CPU load detected'}"
        ))
        # CPU count info
        report.add(CheckResult(
            name="CPU Cores",
            status="INFO",
            value=str(ps.cpu_count(logical=True)),
            message=f"Physical: {ps.cpu_count(logical=False)}, Logical: {ps.cpu_count(logical=True)}"
        ))
    else:
        # Fallback: WMI
        wmi_data = _run_wmi("SELECT LoadPercentage FROM Win32_Processor")
        if wmi_data:
            loads = [int(p.get("LoadPercentage", 0)) for p in wmi_data]
            avg_load = sum(loads) / len(loads) if loads else 0
            status = "FAIL" if avg_load >= CPU_FAIL_PCT else ("WARN" if avg_load >= CPU_WARN_PCT else "PASS")
            report.add(CheckResult("CPU Utilisation", status, f"{avg_load:.1f}%",
                                   f"WARN>{CPU_WARN_PCT}% / FAIL>{CPU_FAIL_PCT}%"))
        else:
            report.add(CheckResult("CPU Utilisation", "WARN", "N/A",
                                   message="psutil not installed; WMI unavailable"))


def check_memory(report: HealthReport):
    """Check memory utilisation."""
    ps = _try_psutil()
    if ps:
        mem = ps.virtual_memory()
        used_pct = mem.percent
        total_gb = mem.total / (1024 ** 3)
        avail_gb = mem.available / (1024 ** 3)
        status = "FAIL" if used_pct >= MEM_FAIL_PCT else ("WARN" if used_pct >= MEM_WARN_PCT else "PASS")
        report.add(CheckResult(
            name="Memory Utilisation",
            status=status,
            value=f"{used_pct:.1f}%",
            threshold=f"WARN>{MEM_WARN_PCT}% / FAIL>{MEM_FAIL_PCT}%",
            message=f"Total: {total_gb:.1f} GB, Available: {avail_gb:.1f} GB"
        ))
    else:
        wmi_data = _run_wmi("SELECT TotalVisibleMemorySize, FreePhysicalMemory FROM Win32_OperatingSystem")
        if wmi_data:
            total_kb = int(wmi_data[0].get("TotalVisibleMemorySize", 0))
            free_kb = int(wmi_data[0].get("FreePhysicalMemory", 0))
            used_pct = ((total_kb - free_kb) / total_kb * 100) if total_kb > 0 else 0
            status = "FAIL" if used_pct >= MEM_FAIL_PCT else ("WARN" if used_pct >= MEM_WARN_PCT else "PASS")
            report.add(CheckResult("Memory Utilisation", status, f"{used_pct:.1f}%"))
        else:
            report.add(CheckResult("Memory Utilisation", "WARN", "N/A",
                                   message="psutil not installed; WMI unavailable"))


def check_disk(report: HealthReport):
    """Check disk utilisation for all mounted volumes."""
    ps = _try_psutil()
    if ps:
        partitions = ps.disk_partitions(all=False)
        for part in partitions:
            try:
                usage = ps.disk_usage(part.mountpoint)
                used_pct = usage.percent
                total_gb = usage.total / (1024 ** 3)
                free_gb = usage.free / (1024 ** 3)
                status = "FAIL" if used_pct >= DISK_FAIL_PCT else ("WARN" if used_pct >= DISK_WARN_PCT else "PASS")
                report.add(CheckResult(
                    name=f"Disk {part.mountpoint}",
                    status=status,
                    value=f"{used_pct:.1f}%",
                    threshold=f"WARN>{DISK_WARN_PCT}% / FAIL>{DISK_FAIL_PCT}%",
                    message=f"Total: {total_gb:.0f} GB, Free: {free_gb:.1f} GB | {part.fstype}"
                ))
            except PermissionError:
                report.add(CheckResult(f"Disk {part.mountpoint}", "WARN", "N/A",
                                       message="Permission denied reading disk usage"))
    else:
        wmi_data = _run_wmi("SELECT DeviceID, Size, FreeSpace FROM Win32_LogicalDisk WHERE DriveType=3")
        for disk in wmi_data:
            size = int(disk.get("Size", 0) or 0)
            free = int(disk.get("FreeSpace", 0) or 0)
            dev = disk.get("DeviceID", "?")
            if size > 0:
                used_pct = (size - free) / size * 100
                status = "FAIL" if used_pct >= DISK_FAIL_PCT else ("WARN" if used_pct >= DISK_WARN_PCT else "PASS")
                report.add(CheckResult(f"Disk {dev}", status, f"{used_pct:.1f}%"))


def check_ad_connectivity(report: HealthReport, ad_domain: str):
    """Test connectivity to Active Directory domain controllers."""
    if not ad_domain:
        return

    # Test DNS resolution for AD SRV records
    ad_hosts = [
        f"_ldap._tcp.{ad_domain}",
        f"_kerberos._tcp.{ad_domain}",
        ad_domain
    ]
    for hostname in ad_hosts:
        try:
            resolved = socket.getaddrinfo(hostname, None, socket.AF_INET)
            ips = list(set(r[4][0] for r in resolved))
            report.add(CheckResult(
                name=f"AD DNS: {hostname}",
                status="PASS",
                value=ips[0] if ips else "resolved",
                message=f"Resolved to: {', '.join(ips)}"
            ))
        except socket.gaierror as e:
            report.add(CheckResult(
                name=f"AD DNS: {hostname}",
                status="WARN",
                value="unresolved",
                message=f"DNS lookup failed: {e}"
            ))

    # Test LDAP port (389) connectivity to domain
    ldap_port = 389
    try:
        sock = socket.create_connection((ad_domain, ldap_port), timeout=AD_CONNECT_TIMEOUT)
        sock.close()
        report.add(CheckResult(
            name=f"AD LDAP Port {ad_domain}:389",
            status="PASS",
            value="open",
            message="LDAP port 389 is reachable"
        ))
    except (socket.timeout, ConnectionRefusedError, OSError) as e:
        report.add(CheckResult(
            name=f"AD LDAP Port {ad_domain}:389",
            status="WARN",
            value="unreachable",
            message=f"Cannot connect to LDAP: {e}"
        ))

    # Test Kerberos port (88)
    try:
        sock = socket.create_connection((ad_domain, 88), timeout=AD_CONNECT_TIMEOUT)
        sock.close()
        report.add(CheckResult(
            name=f"AD Kerberos {ad_domain}:88",
            status="PASS",
            value="open",
            message="Kerberos port 88 is reachable"
        ))
    except (socket.timeout, ConnectionRefusedError, OSError) as e:
        report.add(CheckResult(
            name=f"AD Kerberos {ad_domain}:88",
            status="WARN",
            value="unreachable",
            message=f"Cannot connect to Kerberos: {e}"
        ))


def check_services(report: HealthReport):
    """Check critical Windows services status."""
    if platform.system() != "Windows":
        report.add(CheckResult("Windows Services", "INFO", "N/A",
                               message="Service check only available on Windows"))
        return

    critical_services = [
        ("Netlogon", "Domain Authentication"),
        ("ADWS", "AD Web Services"),
        ("DNS", "DNS Server"),
        ("DHCPServer", "DHCP Server"),
        ("W32Time", "Windows Time Service"),
        ("Kerberos", "Kerberos Key Distribution"),
        ("LanmanServer", "Server Service"),
        ("LanmanWorkstation", "Workstation Service"),
    ]

    cmd = ["powershell", "-NoProfile", "-Command",
           "Get-Service | Select-Object Name,Status | ConvertTo-Json"]
    try:
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        if result.returncode == 0:
            services_data = json.loads(result.stdout)
            services_map = {s["Name"]: s["Status"] for s in services_data}

            for svc_name, svc_desc in critical_services:
                status_val = services_map.get(svc_name, "NotFound")
                if status_val == "Running":
                    status = "PASS"
                elif status_val == "NotFound":
                    status = "INFO"
                else:
                    status = "WARN"

                report.add(CheckResult(
                    name=f"Service: {svc_desc}",
                    status=status,
                    value=status_val,
                    message=f"Service '{svc_name}': {status_val}"
                ))
    except Exception as e:
        report.add(CheckResult("Windows Services", "WARN", "Error",
                               message=f"Could not query services: {e}"))


def check_network_connectivity(report: HealthReport, target_host: str):
    """Ping test and port connectivity to a target host."""
    # Ping
    param = "-n" if platform.system() == "Windows" else "-c"
    try:
        result = subprocess.run(
            ["ping", param, "3", target_host],
            capture_output=True, text=True, timeout=15
        )
        is_reachable = result.returncode == 0
        report.add(CheckResult(
            name=f"Ping: {target_host}",
            status="PASS" if is_reachable else "FAIL",
            value="reachable" if is_reachable else "unreachable",
            message=f"Ping to {target_host}: {'OK' if is_reachable else 'FAILED'}"
        ))
    except Exception as e:
        report.add(CheckResult(f"Ping: {target_host}", "WARN", "error", message=str(e)))

    # RDP port check
    try:
        sock = socket.create_connection((target_host, 3389), timeout=3)
        sock.close()
        report.add(CheckResult(f"RDP Port {target_host}:3389", "PASS", "open",
                               message="RDP is reachable"))
    except Exception:
        report.add(CheckResult(f"RDP Port {target_host}:3389", "INFO", "closed/filtered",
                               message="RDP not reachable (may be intentional)"))


# ─── Reporter ────────────────────────────────────────────────────────────────

def print_report(report: HealthReport, json_output: bool = False):
    """Print health report to stdout."""
    if json_output:
        print(json.dumps(asdict(report), indent=2))
        return

    width = 80
    status_color = {
        "PASS": "\033[92m", "WARN": "\033[93m",
        "FAIL": "\033[91m", "INFO": "\033[96m", "UNKNOWN": "\033[90m"
    }
    RESET = "\033[0m"

    def colorize(text, status):
        return f"{status_color.get(status, '')}{text}{RESET}"

    print("=" * width)
    print(f"  SERVER HEALTH REPORT — {report.hostname}")
    print(f"  Generated: {report.timestamp}")
    print(f"  OS: {report.os_version}")
    print("=" * width)

    for check in report.checks:
        pad = max(1, 40 - len(check.name))
        status_str = colorize(f"[{check.status:4s}]", check.status)
        line = f"  {check.name}{' ' * pad}{status_str}  {check.value}"
        print(line)
        if check.message:
            print(f"         └─ {check.message}")

    print("-" * width)
    overall_str = colorize(f"  OVERALL STATUS: {report.overall}", report.overall)
    print(overall_str)
    print("=" * width)

    pass_count = sum(1 for c in report.checks if c.status == "PASS")
    warn_count = sum(1 for c in report.checks if c.status == "WARN")
    fail_count = sum(1 for c in report.checks if c.status == "FAIL")
    info_count = sum(1 for c in report.checks if c.status == "INFO")
    print(f"  PASS:{pass_count}  WARN:{warn_count}  FAIL:{fail_count}  INFO:{info_count}")
    print("=" * width)


def save_report(report: HealthReport, output_path: str):
    """Save report as JSON to file."""
    os.makedirs(os.path.dirname(output_path), exist_ok=True)
    with open(output_path, "w", encoding="utf-8") as f:
        json.dump(asdict(report), f, indent=2)
    print(f"\nReport saved: {output_path}")


# ─── Main ────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description="Windows Server Health Monitor for Migration Assessment"
    )
    parser.add_argument("--host", default="localhost",
                        help="Target server hostname or IP (default: localhost)")
    parser.add_argument("--ad-domain", default="",
                        help="Active Directory domain FQDN to test connectivity")
    parser.add_argument("--json-output", action="store_true",
                        help="Output report as JSON")
    parser.add_argument("--output-file", default="",
                        help="Save report to JSON file")
    parser.add_argument("--skip-services", action="store_true",
                        help="Skip Windows service checks")
    args = parser.parse_args()

    report = HealthReport(
        hostname=args.host,
        timestamp=datetime.datetime.utcnow().isoformat() + "Z",
        os_version=_get_os_version()
    )

    print(f"Running health checks on {args.host}...")
    check_cpu(report)
    check_memory(report)
    check_disk(report)

    if args.ad_domain:
        check_ad_connectivity(report, args.ad_domain)

    if not args.skip_services:
        check_services(report)

    if args.host and args.host != "localhost":
        check_network_connectivity(report, args.host)

    report.compute_overall()
    print_report(report, json_output=args.json_output)

    if args.output_file:
        save_report(report, args.output_file)

    return 0 if report.overall in ("PASS", "INFO") else 1


if __name__ == "__main__":
    sys.exit(main())
