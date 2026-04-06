"""
test_migration.py — pytest test suite for viqu-infra-windows-migration-poc

Tests cover:
- server_health.py module (CPU, memory, disk, AD, network checks)
- AD migration logic simulation
- DNS/DHCP configuration validation helpers
- VM lifecycle management logic
- Terraform configuration validation
- Integration scenarios
"""

import json
import os
import platform
import socket
import subprocess
import sys
import tempfile
import textwrap
from pathlib import Path
from unittest.mock import MagicMock, patch, call

import pytest

# Add scripts/ to path
sys.path.insert(0, str(Path(__file__).parent.parent / "scripts"))


# ─── Fixtures ────────────────────────────────────────────────────────────────

@pytest.fixture
def sample_health_report():
    from server_health import HealthReport, CheckResult
    report = HealthReport(
        hostname="test-server.local",
        timestamp="2025-04-01T10:00:00Z",
        os_version="Windows Server 2025"
    )
    return report


@pytest.fixture
def mock_psutil():
    """Mock psutil module for testing without real hardware."""
    with patch("server_health._try_psutil") as mock:
        ps = MagicMock()
        ps.cpu_percent.return_value = 42.0
        ps.cpu_count.side_effect = lambda logical=True: 8 if logical else 4
        mem = MagicMock()
        mem.percent = 65.0
        mem.total = 16 * 1024 ** 3
        mem.available = 6 * 1024 ** 3
        ps.virtual_memory.return_value = mem
        part = MagicMock()
        part.mountpoint = "C:\\" if platform.system() == "Windows" else "/"
        part.fstype = "NTFS"
        ps.disk_partitions.return_value = [part]
        disk = MagicMock()
        disk.percent = 55.0
        disk.total = 100 * 1024 ** 3
        disk.free = 45 * 1024 ** 3
        ps.disk_usage.return_value = disk
        mock.return_value = ps
        yield ps


# ─── HealthReport Tests ───────────────────────────────────────────────────────

class TestHealthReport:
    def test_report_initialisation(self, sample_health_report):
        from server_health import HealthReport
        assert sample_health_report.hostname == "test-server.local"
        assert sample_health_report.overall == "UNKNOWN"
        assert sample_health_report.checks == []

    def test_add_check(self, sample_health_report):
        from server_health import CheckResult
        result = CheckResult(name="Test", status="PASS", value="OK")
        sample_health_report.add(result)
        assert len(sample_health_report.checks) == 1
        assert sample_health_report.checks[0].name == "Test"

    def test_compute_overall_all_pass(self, sample_health_report):
        from server_health import CheckResult
        for i in range(5):
            sample_health_report.add(CheckResult(f"Check {i}", "PASS", "OK"))
        sample_health_report.compute_overall()
        assert sample_health_report.overall == "PASS"

    def test_compute_overall_with_warn(self, sample_health_report):
        from server_health import CheckResult
        sample_health_report.add(CheckResult("A", "PASS", "OK"))
        sample_health_report.add(CheckResult("B", "WARN", "High"))
        sample_health_report.compute_overall()
        assert sample_health_report.overall == "WARN"

    def test_compute_overall_with_fail(self, sample_health_report):
        from server_health import CheckResult
        sample_health_report.add(CheckResult("A", "PASS", "OK"))
        sample_health_report.add(CheckResult("B", "WARN", "High"))
        sample_health_report.add(CheckResult("C", "FAIL", "Critical"))
        sample_health_report.compute_overall()
        assert sample_health_report.overall == "FAIL"

    def test_compute_overall_info_only(self, sample_health_report):
        from server_health import CheckResult
        sample_health_report.add(CheckResult("Info", "INFO", "N/A"))
        sample_health_report.compute_overall()
        assert sample_health_report.overall == "PASS"

    def test_report_to_dict(self, sample_health_report):
        from server_health import CheckResult
        from dataclasses import asdict
        sample_health_report.add(CheckResult("X", "PASS", "100%"))
        d = asdict(sample_health_report)
        assert "checks" in d
        assert d["hostname"] == "test-server.local"


# ─── CheckResult Tests ────────────────────────────────────────────────────────

class TestCheckResult:
    def test_check_result_fields(self):
        from server_health import CheckResult
        r = CheckResult(name="CPU", status="PASS", value="30%",
                        threshold="WARN>80%", message="Normal load")
        assert r.name == "CPU"
        assert r.status == "PASS"
        assert r.value == "30%"
        assert r.threshold == "WARN>80%"
        assert r.message == "Normal load"

    def test_check_result_defaults(self):
        from server_health import CheckResult
        r = CheckResult(name="Test", status="INFO", value="N/A")
        assert r.threshold == ""
        assert r.message == ""

    @pytest.mark.parametrize("status", ["PASS", "WARN", "FAIL", "INFO"])
    def test_valid_statuses(self, status):
        from server_health import CheckResult
        r = CheckResult(name="X", status=status, value="val")
        assert r.status == status


# ─── CPU Check Tests ──────────────────────────────────────────────────────────

class TestCpuCheck:
    def test_cpu_pass_normal_load(self, sample_health_report, mock_psutil):
        from server_health import check_cpu
        mock_psutil.cpu_percent.return_value = 42.0
        check_cpu(sample_health_report)
        cpu_check = next(c for c in sample_health_report.checks if "CPU Utilisation" in c.name)
        assert cpu_check.status == "PASS"
        assert "42.0%" in cpu_check.value

    def test_cpu_warn_high_load(self, sample_health_report, mock_psutil):
        from server_health import check_cpu
        mock_psutil.cpu_percent.return_value = 85.0
        check_cpu(sample_health_report)
        cpu_check = next(c for c in sample_health_report.checks if "CPU Utilisation" in c.name)
        assert cpu_check.status == "WARN"

    def test_cpu_fail_critical_load(self, sample_health_report, mock_psutil):
        from server_health import check_cpu
        mock_psutil.cpu_percent.return_value = 97.0
        check_cpu(sample_health_report)
        cpu_check = next(c for c in sample_health_report.checks if "CPU Utilisation" in c.name)
        assert cpu_check.status == "FAIL"

    def test_cpu_check_adds_core_count(self, sample_health_report, mock_psutil):
        from server_health import check_cpu
        check_cpu(sample_health_report)
        names = [c.name for c in sample_health_report.checks]
        assert any("CPU Cores" in n for n in names)

    def test_cpu_zero_percent(self, sample_health_report, mock_psutil):
        from server_health import check_cpu
        mock_psutil.cpu_percent.return_value = 0.0
        check_cpu(sample_health_report)
        cpu_check = next(c for c in sample_health_report.checks if "CPU Utilisation" in c.name)
        assert cpu_check.status == "PASS"

    def test_cpu_boundary_warn_threshold(self, sample_health_report, mock_psutil):
        from server_health import check_cpu, CPU_WARN_PCT
        mock_psutil.cpu_percent.return_value = float(CPU_WARN_PCT)
        check_cpu(sample_health_report)
        cpu_check = next(c for c in sample_health_report.checks if "CPU Utilisation" in c.name)
        assert cpu_check.status == "WARN"


# ─── Memory Check Tests ───────────────────────────────────────────────────────

class TestMemoryCheck:
    def test_memory_pass(self, sample_health_report, mock_psutil):
        from server_health import check_memory
        mock_psutil.virtual_memory.return_value.percent = 50.0
        check_memory(sample_health_report)
        mem_check = next(c for c in sample_health_report.checks if "Memory" in c.name)
        assert mem_check.status == "PASS"

    def test_memory_warn(self, sample_health_report, mock_psutil):
        from server_health import check_memory
        mock_psutil.virtual_memory.return_value.percent = 88.0
        check_memory(sample_health_report)
        mem_check = next(c for c in sample_health_report.checks if "Memory" in c.name)
        assert mem_check.status == "WARN"

    def test_memory_fail(self, sample_health_report, mock_psutil):
        from server_health import check_memory
        mock_psutil.virtual_memory.return_value.percent = 96.0
        check_memory(sample_health_report)
        mem_check = next(c for c in sample_health_report.checks if "Memory" in c.name)
        assert mem_check.status == "FAIL"

    def test_memory_value_contains_percent(self, sample_health_report, mock_psutil):
        from server_health import check_memory
        mock_psutil.virtual_memory.return_value.percent = 72.5
        check_memory(sample_health_report)
        mem_check = next(c for c in sample_health_report.checks if "Memory" in c.name)
        assert "%" in mem_check.value


# ─── Disk Check Tests ─────────────────────────────────────────────────────────

class TestDiskCheck:
    def test_disk_pass(self, sample_health_report, mock_psutil):
        from server_health import check_disk
        mock_psutil.disk_usage.return_value.percent = 50.0
        check_disk(sample_health_report)
        disk_checks = [c for c in sample_health_report.checks if "Disk" in c.name]
        assert len(disk_checks) >= 1
        assert all(c.status == "PASS" for c in disk_checks)

    def test_disk_warn_high_usage(self, sample_health_report, mock_psutil):
        from server_health import check_disk
        mock_psutil.disk_usage.return_value.percent = 83.0
        check_disk(sample_health_report)
        disk_checks = [c for c in sample_health_report.checks if "Disk" in c.name]
        assert any(c.status == "WARN" for c in disk_checks)

    def test_disk_fail_critical_usage(self, sample_health_report, mock_psutil):
        from server_health import check_disk
        mock_psutil.disk_usage.return_value.percent = 92.0
        check_disk(sample_health_report)
        disk_checks = [c for c in sample_health_report.checks if "Disk" in c.name]
        assert any(c.status == "FAIL" for c in disk_checks)


# ─── AD Connectivity Tests ────────────────────────────────────────────────────

class TestAdConnectivity:
    def test_ad_check_skipped_when_no_domain(self, sample_health_report):
        from server_health import check_ad_connectivity
        check_ad_connectivity(sample_health_report, "")
        ad_checks = [c for c in sample_health_report.checks if "AD" in c.name]
        assert len(ad_checks) == 0

    @patch("socket.getaddrinfo")
    @patch("socket.create_connection")
    def test_ad_dns_resolution_pass(self, mock_conn, mock_dns, sample_health_report):
        from server_health import check_ad_connectivity
        mock_dns.return_value = [(None, None, None, None, ("10.0.0.10", 0))]
        mock_conn.return_value.__enter__ = MagicMock(return_value=MagicMock())
        mock_conn.return_value.__exit__ = MagicMock(return_value=False)
        check_ad_connectivity(sample_health_report, "newdomain.local")
        dns_checks = [c for c in sample_health_report.checks if "AD DNS" in c.name]
        assert len(dns_checks) >= 1

    @patch("socket.getaddrinfo", side_effect=socket.gaierror("Name not resolved"))
    @patch("socket.create_connection", side_effect=ConnectionRefusedError)
    def test_ad_dns_failure_recorded(self, mock_conn, mock_dns, sample_health_report):
        from server_health import check_ad_connectivity
        check_ad_connectivity(sample_health_report, "nonexistent.local")
        dns_checks = [c for c in sample_health_report.checks if "AD DNS" in c.name]
        assert all(c.status == "WARN" for c in dns_checks)


# ─── Network Connectivity Tests ───────────────────────────────────────────────

class TestNetworkCheck:
    @patch("subprocess.run")
    @patch("socket.create_connection")
    def test_ping_reachable(self, mock_conn, mock_run, sample_health_report):
        from server_health import check_network_connectivity
        mock_run.return_value = MagicMock(returncode=0)
        mock_conn.return_value.__enter__ = MagicMock(return_value=MagicMock())
        mock_conn.return_value.__exit__ = MagicMock(return_value=False)
        check_network_connectivity(sample_health_report, "10.0.0.10")
        ping_check = next(c for c in sample_health_report.checks if "Ping" in c.name)
        assert ping_check.status == "PASS"

    @patch("subprocess.run")
    @patch("socket.create_connection", side_effect=ConnectionRefusedError)
    def test_ping_unreachable(self, mock_conn, mock_run, sample_health_report):
        from server_health import check_network_connectivity
        mock_run.return_value = MagicMock(returncode=1)
        check_network_connectivity(sample_health_report, "192.168.99.99")
        ping_check = next(c for c in sample_health_report.checks if "Ping" in c.name)
        assert ping_check.status == "FAIL"


# ─── Report Output Tests ─────────────────────────────────────────────────────

class TestReportOutput:
    def test_print_report_json(self, sample_health_report, capsys):
        from server_health import CheckResult, print_report
        sample_health_report.add(CheckResult("CPU", "PASS", "40%"))
        sample_health_report.compute_overall()
        print_report(sample_health_report, json_output=True)
        captured = capsys.readouterr()
        data = json.loads(captured.out)
        assert data["hostname"] == "test-server.local"
        assert "checks" in data

    def test_print_report_text(self, sample_health_report, capsys):
        from server_health import CheckResult, print_report
        sample_health_report.add(CheckResult("Memory", "WARN", "86%"))
        sample_health_report.compute_overall()
        print_report(sample_health_report, json_output=False)
        captured = capsys.readouterr()
        assert "SERVER HEALTH REPORT" in captured.out
        assert "Memory" in captured.out

    def test_save_report_creates_file(self, sample_health_report):
        from server_health import CheckResult, save_report
        sample_health_report.add(CheckResult("Disk C:\\", "PASS", "55%"))
        sample_health_report.compute_overall()
        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "reports", "health.json")
            save_report(sample_health_report, output_path)
            assert os.path.exists(output_path)
            with open(output_path) as f:
                data = json.load(f)
            assert data["hostname"] == "test-server.local"


# ─── Terraform Config Tests ───────────────────────────────────────────────────

class TestTerraformConfig:
    def test_main_tf_exists(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "main.tf"
        assert tf_path.exists(), "terraform/main.tf not found"

    def test_variables_tf_exists(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "variables.tf"
        assert tf_path.exists(), "terraform/variables.tf not found"

    def test_outputs_tf_exists(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "outputs.tf"
        assert tf_path.exists(), "terraform/outputs.tf not found"

    def test_main_tf_contains_aws_provider(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "main.tf"
        content = tf_path.read_text()
        assert 'provider "aws"' in content

    def test_main_tf_contains_windows_ec2(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "main.tf"
        content = tf_path.read_text()
        assert "aws_instance" in content

    def test_main_tf_contains_vpc(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "main.tf"
        content = tf_path.read_text()
        assert "aws_vpc" in content

    def test_variables_tf_has_region(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "variables.tf"
        content = tf_path.read_text()
        assert 'variable "region"' in content

    def test_variables_tf_default_region_eu(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "variables.tf"
        content = tf_path.read_text()
        assert "eu-west-2" in content

    def test_outputs_tf_has_public_ip(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "outputs.tf"
        content = tf_path.read_text()
        assert "public_ip" in content

    def test_main_tf_uses_encryption(self):
        tf_path = Path(__file__).parent.parent / "terraform" / "main.tf"
        content = tf_path.read_text()
        assert "encrypted" in content


# ─── PowerShell Script Tests ──────────────────────────────────────────────────

class TestPowerShellScripts:
    def test_ad_migration_script_exists(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "ad_migration.ps1"
        assert ps_path.exists()

    def test_dns_dhcp_script_exists(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "dns_dhcp_config.ps1"
        assert ps_path.exists()

    def test_vm_lifecycle_script_exists(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "vm_lifecycle.ps1"
        assert ps_path.exists()

    def test_ad_migration_has_param_block(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "ad_migration.ps1"
        content = ps_path.read_text()
        assert "param(" in content

    def test_ad_migration_has_source_ou_param(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "ad_migration.ps1"
        content = ps_path.read_text()
        assert "SourceOU" in content

    def test_dns_script_has_dns_server_param(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "dns_dhcp_config.ps1"
        content = ps_path.read_text()
        assert "DnsServer" in content

    def test_dns_script_has_dhcp_server_param(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "dns_dhcp_config.ps1"
        content = ps_path.read_text()
        assert "DhcpServer" in content

    def test_vm_lifecycle_has_action_param(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "vm_lifecycle.ps1"
        content = ps_path.read_text()
        assert "Action" in content

    def test_vm_lifecycle_has_platform_param(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "vm_lifecycle.ps1"
        content = ps_path.read_text()
        assert "Platform" in content

    def test_vm_lifecycle_supports_vmware(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "vm_lifecycle.ps1"
        content = ps_path.read_text()
        assert "VMware" in content

    def test_vm_lifecycle_supports_hyperv(self):
        ps_path = Path(__file__).parent.parent / "scripts" / "vm_lifecycle.ps1"
        content = ps_path.read_text()
        assert "HyperV" in content


# ─── Integration Scenario Tests ──────────────────────────────────────────────

class TestIntegrationScenarios:
    def test_full_health_report_pipeline(self, mock_psutil):
        from server_health import HealthReport, check_cpu, check_memory, check_disk
        report = HealthReport(
            hostname="migration-server-01",
            timestamp="2025-04-01T12:00:00Z",
            os_version="Windows Server 2025"
        )
        check_cpu(report)
        check_memory(report)
        check_disk(report)
        report.compute_overall()
        assert len(report.checks) >= 3
        assert report.overall in ("PASS", "WARN", "FAIL")

    def test_fail_status_propagates_to_overall(self, mock_psutil):
        from server_health import HealthReport, check_cpu, CheckResult
        report = HealthReport(
            hostname="critical-server",
            timestamp="2025-04-01T12:00:00Z",
            os_version="Windows Server 2016"
        )
        mock_psutil.cpu_percent.return_value = 99.0
        check_cpu(report)
        report.add(CheckResult("Disk C:\\", "FAIL", "91%"))
        report.compute_overall()
        assert report.overall == "FAIL"

    def test_report_serialisation_round_trip(self):
        from server_health import HealthReport, CheckResult
        from dataclasses import asdict
        report = HealthReport("srv01", "2025-04-01T00:00:00Z", "WS2025")
        report.add(CheckResult("CPU", "PASS", "35%", "WARN>80%", "Normal"))
        report.add(CheckResult("Memory", "WARN", "87%", "WARN>85%", "High"))
        report.compute_overall()
        serialised = json.dumps(asdict(report))
        deserialised = json.loads(serialised)
        assert deserialised["overall"] == "WARN"
        assert len(deserialised["checks"]) == 2

    def test_readme_exists_and_has_content(self):
        readme = Path(__file__).parent.parent / "README.md"
        assert readme.exists()
        content = readme.read_text(encoding="utf-8")
        assert len(content) > 500
        assert "Windows Server" in content

    def test_requirements_txt_exists(self):
        req = Path(__file__).parent.parent / "requirements.txt"
        assert req.exists()

    def test_gitignore_exists(self):
        gi = Path(__file__).parent.parent / ".gitignore"
        assert gi.exists()

    def test_all_script_files_present(self):
        scripts_dir = Path(__file__).parent.parent / "scripts"
        expected = [
            "ad_migration.ps1",
            "dns_dhcp_config.ps1",
            "vm_lifecycle.ps1",
            "server_health.py",
        ]
        for script in expected:
            assert (scripts_dir / script).exists(), f"Missing script: {script}"
