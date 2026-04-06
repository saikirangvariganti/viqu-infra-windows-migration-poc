# viqu-infra-windows-migration-poc

## Windows Server Migration Automation Toolkit

A production-ready automation toolkit demonstrating Windows Server 2016 → 2025 migration capabilities,
including Active Directory migration, DNS/DHCP configuration, VM lifecycle management, and hybrid cloud
integration via Terraform on AWS.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                    Migration Automation Toolkit                  │
│                                                                  │
│  ┌──────────────┐   ┌──────────────┐   ┌──────────────────────┐ │
│  │ AD Migration  │   │ DNS/DHCP Cfg │   │  VM Lifecycle Mgmt   │ │
│  │ (PowerShell) │   │ (PowerShell) │   │  (VMware/Hyper-V)    │ │
│  └──────┬───────┘   └──────┬───────┘   └──────────┬───────────┘ │
│         │                  │                       │             │
│         └──────────────────┼───────────────────────┘             │
│                            │                                     │
│                  ┌─────────▼──────────┐                          │
│                  │  Server Health     │                          │
│                  │  Monitor (Python)  │                          │
│                  └─────────┬──────────┘                          │
│                            │                                     │
│              ┌─────────────▼─────────────────┐                   │
│              │    AWS Terraform (Hybrid)      │                   │
│              │  VPC + EC2 Windows + IAM + SG  │                   │
│              └───────────────────────────────┘                   │
└─────────────────────────────────────────────────────────────────┘
```

### Components

| Component | Technology | Purpose |
|-----------|------------|---------|
| `scripts/ad_migration.ps1` | PowerShell + ADUC | Migrate users, groups, OUs from 2016→2025 |
| `scripts/dns_dhcp_config.ps1` | PowerShell + DHCP/DNS modules | Configure and validate DNS/DHCP post-migration |
| `scripts/vm_lifecycle.ps1` | PowerShell + VMware PowerCLI / Hyper-V | VM provisioning, snapshots, decommission |
| `scripts/server_health.py` | Python 3.10+ | Health checks: CPU, memory, disk, AD connectivity |
| `terraform/main.tf` | Terraform 1.6+ | AWS EC2 Windows Server (hybrid migration demo) |
| `tests/test_migration.py` | pytest | Automated tests for all migration components |

---

## Prerequisites

### PowerShell
- Windows Server 2016 or 2025
- RSAT: Active Directory, DNS, DHCP modules
- VMware PowerCLI 13+ (for VMware environments)
- Hyper-V PowerShell module (for Hyper-V environments)

### Python
```
pip install -r requirements.txt
```

### Terraform
- Terraform >= 1.6.0
- AWS CLI configured with appropriate IAM permissions

---

## Setup

### 1. Clone the repository
```bash
git clone https://github.com/saikirangvariganti/viqu-infra-windows-migration-poc.git
cd viqu-infra-windows-migration-poc
```

### 2. Install Python dependencies
```bash
pip install -r requirements.txt
```

### 3. Configure environment variables
```powershell
# AD Migration
$env:SOURCE_DC = "dc01.legacy.local"
$env:TARGET_DC = "dc01.newdomain.local"
$env:MIGRATION_OU = "OU=MigratedUsers,DC=newdomain,DC=local"

# DNS/DHCP
$env:DNS_SERVER = "10.0.0.10"
$env:DHCP_SERVER = "10.0.0.11"
```

### 4. Deploy AWS infrastructure (optional hybrid demo)
```bash
cd terraform
terraform init
terraform plan -var="region=eu-west-2"
terraform apply -auto-approve
```

---

## Usage

### Active Directory Migration
```powershell
# Migrate all users from source OU
.\scripts\ad_migration.ps1 -SourceOU "OU=Users,DC=legacy,DC=local" `
  -TargetOU "OU=Users,DC=newdomain,DC=local" `
  -ExportPath "C:\migration_reports\ad_users.csv"
```

### DNS/DHCP Configuration
```powershell
# Configure DNS forwarders and validate DHCP scopes
.\scripts\dns_dhcp_config.ps1 -DnsServer "10.0.0.10" `
  -DhcpServer "10.0.0.11" `
  -ValidateOnly $false
```

### VM Lifecycle Management
```powershell
# Create snapshot before migration
.\scripts\vm_lifecycle.ps1 -Action "Snapshot" -VMName "SERVER-001" `
  -SnapshotName "PreMigration-$(Get-Date -Format 'yyyyMMdd')"
```

### Server Health Check
```bash
python scripts/server_health.py --host 10.0.0.10 --ad-domain newdomain.local
```

---

## Running Tests

```bash
pytest tests/ -v --tb=short
```

Expected: **35+ tests passing**

---

## Key Capabilities Demonstrated

- **Zero-downtime AD migration** — staged migration with rollback capability
- **DNS/DHCP validation** — automated pre/post-migration DNS record verification
- **VMware + Hyper-V support** — platform-agnostic VM lifecycle management
- **Hybrid AWS integration** — Terraform-managed Windows Server EC2 instances
- **Health monitoring** — real-time server health metrics with alerting thresholds
- **Infrastructure as Code** — full Terraform state management for AWS resources

---

## Author

Sai Kiran Goud Variganti
GitHub: [saikirangvariganti](https://github.com/saikirangvariganti)
