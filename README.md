<p align="center"><img src="https://raw.githubusercontent.com/talder/xyOps-Windows-DNS/refs/heads/main/logo.png" height="108" alt="Logo"/></p>
<h1 align="center">xyOps Windows DNS</h1>

# xyOps Windows DNS Plugin

[![Version](https://img.shields.io/badge/version-1.0.0-blue.svg)](https://github.com/xyops-tools/xyOps-Windows-DNS/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![PowerShell](https://img.shields.io/badge/PowerShell-7.0+-blue.svg)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows-0078D6.svg)]()

Manage Microsoft Windows DNS Server records directly from xyOps. **7 tools** for creating, removing, and querying DNS records and zones, including automatic PTR (reverse DNS) management.

**Input Data Support:** All tools support receiving values from a previous job or bucket, enabling automated DNS workflows chained with other xyOps plugins.

## Disclaimer

**USE AT YOUR OWN RISK.** This software is provided "as is", without warranty of any kind, express or implied. The author and contributors are not responsible for any damages, data loss, or other issues that may arise from the use of this software. Always test in non-production environments first.

---

## Table of Contents

- [xyOps Windows DNS Plugin](#xyops-windows-dns-plugin)
  - [Disclaimer](#disclaimer)
  - [Table of Contents](#table-of-contents)
  - [Quick Start](#quick-start)
  - [Installation](#installation)
    - [From xyOps Marketplace](#from-xyops-marketplace)
    - [Manual Installation](#manual-installation)
    - [Prerequisites](#prerequisites)
  - [Tools Overview](#tools-overview)
  - [Add A/AAAA Record](#add-aaaaa-record)
    - [PTR Auto-Creation](#ptr-auto-creation)
  - [Add CNAME Record](#add-cname-record)
  - [Create Forward Zone](#create-forward-zone)
  - [Create Reverse Zone](#create-reverse-zone)
    - [Prefix Examples](#prefix-examples)
  - [Remove DNS Record](#remove-dns-record)
  - [Remove PTR Record](#remove-ptr-record)
  - [Query DNS Records](#query-dns-records)
  - [Input Data (From Previous Job or Bucket)](#input-data-from-previous-job-or-bucket)
    - [How to Use Input Data](#how-to-use-input-data)
    - [Input Data Path Reference](#input-data-path-reference)
    - [Nested Data](#nested-data)
    - [Chaining with Other Plugins](#chaining-with-other-plugins)
  - [Output Data Reference](#output-data-reference)
  - [Dependencies](#dependencies)
  - [License](#license)
  - [Author](#author)
  - [Version History](#version-history)
    - [v1.0.0 (2026-02-21)](#v100-2026-02-21)

---

## Quick Start

1. Install the plugin in xyOps (copy to plugins directory or install from Marketplace)
2. This plugin **must run on the DNS server itself** via xyOps Satellite (requires the DnsServer PowerShell module)
3. Add the event to any job
4. Select a tool from the dropdown menu
5. Fill in the parameters for the selected tool
6. Run the job

---

## Installation

### From xyOps Marketplace

1. Navigate to xyOps Marketplace
2. Search for "Windows DNS"
3. Click Install

### Manual Installation

```bash
cd /opt/xyops/plugins
git clone https://github.com/xyops-tools/xyOps-Windows-DNS.git
```

### Prerequisites

This plugin **must run on the Windows DNS server itself** (via xyOps Satellite). The DnsServer PowerShell module is required and is available on:

- **Windows Server** with the DNS Server role installed
- **Windows 10/11 or Server** with RSAT DNS Server Tools installed

To install RSAT DNS Tools:

```powershell
Add-WindowsCapability -Online -Name Rsat.Dns.Tools~~~~0.0.1.0
```

> **Note:** The DnsServer module is **not available on Linux or macOS**, even with PowerShell 7 (pwsh) installed.

---

## Tools Overview

| Category | Tool | Description |
|----------|------|-------------|
| **Create** | Add A/AAAA Record | Add an IPv4 (A) or IPv6 (AAAA) record with optional automatic PTR creation |
| | Add CNAME Record | Add a CNAME alias record pointing to a target FQDN |
| **Zones** | Create Forward Zone | Create a forward lookup zone (no records) |
| | Create Reverse Zone | Create reverse lookup zone(s) with configurable prefix (/24 to /16) |
| **Delete** | Remove DNS Record | Remove A, AAAA, or CNAME records with optional PTR cleanup |
| | Remove PTR Record | Remove a PTR record from a reverse lookup zone |
| **Query** | Query DNS Records | List and filter DNS records in a zone by name and type |

---

## Add A/AAAA Record

Creates a forward DNS record (A for IPv4, AAAA for IPv6) in the specified zone. Optionally creates the corresponding PTR (reverse) record and reverse zone automatically.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Zone Name | Text | - | Forward lookup zone (e.g., `contoso.com`) |
| Record Name | Text | - | Hostname (e.g., `server01`) |
| Record Type | Select | A | `A` (IPv4) or `AAAA` (IPv6) |
| IP Address | Text | - | IPv4 or IPv6 address |
| TTL (seconds) | Number | 3600 | Time to live in seconds |
| Create PTR Record | Checkbox | On | Auto-create reverse DNS record |
| Create Reverse Zone | Checkbox | Off | Auto-create the reverse lookup zone if it does not exist |
| Reverse Zone Prefix | Select | /24 | Subnet size for reverse zone (/24 to /16) |
| Reverse Zone Override | Text | (auto) | Override the auto-detected reverse zone name |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

### PTR Auto-Creation

When **Create PTR Record** is enabled (default), the plugin:
1. Derives the reverse zone from the IP (e.g., `192.168.1.100` → zone `1.168.192.in-addr.arpa`, name `100`)
2. Creates the PTR record pointing back to the FQDN
3. If PTR creation fails (e.g., reverse zone doesn't exist), the A record is still created and a warning is shown

When **Create Reverse Zone** is also enabled, the plugin will automatically create the reverse lookup zone if it does not exist. It first tries AD-integrated replication (`Domain` scope), and falls back to file-based if AD is not available.

The **Reverse Zone Prefix** determines the zone granularity:
- **/24** (default): single zone `O3.O2.O1.in-addr.arpa`, PTR name = last octet
- **/23 to /17**: creates multiple /24 zones covering the subnet (e.g., /23 = 2 zones, /22 = 4 zones)
- **/16**: single zone `O2.O1.in-addr.arpa`, PTR name = `lastOctet.thirdOctet`

You can override the auto-detected reverse zone by specifying it in the **Reverse Zone Override** field.

**Example Output:**

```json
{
  "tool": "addRecord",
  "success": true,
  "zone": "contoso.com",
  "name": "server01",
  "fqdn": "server01.contoso.com",
  "type": "A",
  "ipAddress": "192.168.1.100",
  "ttl": 3600,
  "ptrCreated": true,
  "reverseZoneCreated": false,
  "ptr": {
    "zone": "1.168.192.in-addr.arpa",
    "name": "100",
    "target": "server01.contoso.com."
  },
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Bucket Input Example:**
```json
{
  "ipAddress": "192.168.1.100",
  "hostname": "server01",
  "domain": "contoso.com"
}
```
- Input Source: `From Previous Job`
- Data Path: `ipAddress` (for the IP Address field)

---

## Add CNAME Record

Creates a CNAME (alias) record in the specified zone.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Zone Name | Text | - | Forward lookup zone (e.g., `contoso.com`) |
| Alias Name | Text | - | Alias hostname (e.g., `www`, `mail`) |
| Target FQDN | Text | - | Target the alias points to (e.g., `server01.contoso.com`) |
| TTL (seconds) | Number | 3600 | Time to live in seconds |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

**Example Output:**

```json
{
  "tool": "addCname",
  "success": true,
  "zone": "contoso.com",
  "alias": "www",
  "fqdn": "www.contoso.com",
  "target": "server01.contoso.com.",
  "ttl": 3600,
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Bucket Input Example:**
```json
{
  "alias": "www",
  "target": "server01.contoso.com"
}
```
- Input Source: `From Previous Job`
- Data Path: `alias` (for the Alias Name field)

---

## Create Forward Zone

Creates a forward lookup zone on the DNS server without adding any records. Tries AD-integrated replication first, falls back to file-based.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Zone Name | Text | - | Forward zone name (e.g., `contoso.com`) |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

**Example Output:**

```json
{
  "tool": "createForwardZone",
  "success": true,
  "zone": "contoso.com",
  "existed": false,
  "created": true,
  "method": "AD-integrated (Domain)",
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

---

## Create Reverse Zone

Creates one or more reverse lookup zones based on the network ID and prefix. Tries AD-integrated replication first, falls back to file-based.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Network ID | Text | - | Network address (e.g., `192.168.1.0`) |
| Reverse Zone Prefix | Select | /24 | Subnet size — determines number of zones to create |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

### Prefix Examples

| Prefix | Network ID | Zones Created |
|--------|-----------|---------------|
| /24 | 192.168.1.0 | `1.168.192.in-addr.arpa` |
| /23 | 192.168.0.0 | `0.168.192.in-addr.arpa`, `1.168.192.in-addr.arpa` |
| /22 | 192.168.0.0 | `0.168.192.in-addr.arpa` through `3.168.192.in-addr.arpa` |
| /16 | 192.168.0.0 | `168.192.in-addr.arpa` |

**Example Output:**

```json
{
  "tool": "createReverseZone",
  "success": true,
  "networkId": "192.168.1.0",
  "prefix": 24,
  "zones": [
    {
      "zone": "1.168.192.in-addr.arpa",
      "existed": false,
      "created": true,
      "method": "AD-integrated (Domain)"
    }
  ],
  "created": 1,
  "existed": 0,
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Bucket Input Example:**
```json
{
  "networkId": "192.168.1.0"
}
```
- Input Source: `From Previous Job`
- Data Path: `networkId`

---

## Remove DNS Record

Removes A, AAAA, or CNAME records from a zone. When removing A records, optionally removes the associated PTR records.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Zone Name | Text | - | Forward lookup zone (e.g., `contoso.com`) |
| Record Name | Text | - | Hostname to remove (e.g., `server01`) |
| Record Type | Select | A | `A`, `AAAA`, or `CNAME` |
| Also Remove PTR | Checkbox | On | Remove associated PTR records (A records only) |
| Reverse Zone Prefix | Select | /24 | Subnet size for reverse zone lookup |
| Reverse Zone Override | Text | (auto) | Override the auto-detected reverse zone |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

**Example Output:**

```json
{
  "tool": "removeRecord",
  "success": true,
  "zone": "contoso.com",
  "name": "server01",
  "fqdn": "server01.contoso.com",
  "type": "A",
  "recordsRemoved": 1,
  "ipAddresses": ["192.168.1.100"],
  "ptrResults": [
    {
      "ip": "192.168.1.100",
      "zone": "1.168.192.in-addr.arpa",
      "name": "100",
      "removed": true
    }
  ],
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Bucket Input Example:**
```json
{
  "hostname": "server01",
  "domain": "contoso.com"
}
```
- Input Source: `From Previous Job`
- Data Path: `hostname` (for Record Name field)

---

## Remove PTR Record

Removes a specific PTR record from a reverse lookup zone.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Reverse Zone Name | Text | - | Reverse zone name (e.g., `1.168.192.in-addr.arpa`) |
| PTR Record Name | Text | - | Record name, typically the last IP octet (e.g., `100`) |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

**Example Output:**

```json
{
  "tool": "removePtr",
  "success": true,
  "zone": "1.168.192.in-addr.arpa",
  "name": "100",
  "target": "server01.contoso.com.",
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

---

## Query DNS Records

Lists DNS records in a zone with optional name and type filtering.

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| Zone Name | Text | - | Zone to query (e.g., `contoso.com` or `1.168.192.in-addr.arpa`) |
| Query Name | Text | (all) | Filter by record name (leave empty for all) |
| Query Type | Select | All | Filter by type: `A`, `AAAA`, `CNAME`, `PTR`, `MX`, `TXT`, `NS`, `SOA`, `SRV` |
| Input Source | Select | Manual Input | Where to get values: Manual or From Previous Job |
| Data Path | Text | - | Dot-notation path to value in previous job output |

**Example Output:**

```json
{
  "tool": "queryRecords",
  "success": true,
  "zone": "contoso.com",
  "nameFilter": "server01",
  "typeFilter": "A",
  "count": 1,
  "records": [
    {
      "name": "server01",
      "type": "A",
      "value": "192.168.1.100",
      "ttl": 3600
    }
  ],
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Example Output (all records in zone):**

```json
{
  "tool": "queryRecords",
  "success": true,
  "zone": "contoso.com",
  "nameFilter": "",
  "typeFilter": "ALL",
  "count": 5,
  "records": [
    { "name": "@", "type": "SOA", "value": "Primary: ns1.contoso.com", "ttl": 3600 },
    { "name": "@", "type": "NS", "value": "ns1.contoso.com.", "ttl": 3600 },
    { "name": "server01", "type": "A", "value": "192.168.1.100", "ttl": 3600 },
    { "name": "server02", "type": "A", "value": "192.168.1.101", "ttl": 3600 },
    { "name": "www", "type": "CNAME", "value": "server01.contoso.com.", "ttl": 3600 }
  ],
  "timestamp": "2026-02-21T12:00:00.0000000Z"
}
```

**Bucket Input Example:**
```json
{
  "zone": "contoso.com",
  "host": "server01"
}
```
- Input Source: `From Previous Job`
- Data Path: `host` (for Query Name field)

---

## Input Data (From Previous Job or Bucket)

All tools support receiving input data from a previous job's output or from a user-created bucket.

### How to Use Input Data

**IMPORTANT:** You must configure BOTH settings:

1. **Input Source** → Set to "From Previous Job"
2. **Data Path** → Set to the field name that contains your data (e.g., `ipAddress`, `hostname`)

> ⚠️ **The Data Path is required!** Without it, the tool won't find your data.

### Input Data Path Reference

| Tool | Supported Fields | Example Bucket Data | Data Path |
|------|-----------------|-------------------|-----------|
| Add A/AAAA Record | zoneName, recordName, ipAddress | `{"ipAddress": "192.168.1.100"}` | `ipAddress` |
| Add CNAME Record | zoneName, aliasName, targetFqdn | `{"target": "server01.contoso.com"}` | `target` |
| Create Forward Zone | zoneName | `{"zone": "contoso.com"}` | `zone` |
| Create Reverse Zone | networkId | `{"networkId": "192.168.1.0"}` | `networkId` |
| Remove DNS Record | zoneName, recordName | `{"hostname": "server01"}` | `hostname` |
| Remove PTR Record | zoneName, ptrRecordName | `{"ptrName": "100"}` | `ptrName` |
| Query DNS Records | zoneName, queryName | `{"zone": "contoso.com"}` | `zone` |

### Nested Data

For nested structures, use dot-notation:

```json
{
  "server": {
    "ip": "192.168.1.100",
    "hostname": "server01"
  }
}
```

Data Path: `server.ip` → resolves to `192.168.1.100`

### Chaining with Other Plugins

**Example 1: Network Scanner → Add DNS Record**

If the xyOps Network plugin's Network Scanner outputs:
```json
{
  "data": {
    "activeIPs": ["192.168.1.10", "192.168.1.20"],
    "hosts": [
      { "IP": "192.168.1.10", "Hostname": "server01.contoso.com" }
    ]
  }
}
```

Use in Add A/AAAA Record:
- Input Source: `From Previous Job`
- Data Path: `hosts.0.IP` → resolves to `192.168.1.10`

**Example 2: Add DNS Record → Query Records (verify)**

After adding a record, chain to Query DNS Records to verify:
- The Add A/AAAA Record tool outputs `data.zone` and `data.name`
- In Query Records, set Data Path: `zone` → uses the same zone name
- Data Path: `name` → uses the record name as query filter

**Example 3: Bucket with server data**

Create a bucket with server data:
```json
{
  "hostname": "webserver01",
  "ip": "10.0.1.50",
  "zone": "example.com"
}
```

Configure Add A/AAAA Record:
- Input Source: `From Previous Job`
- Data Path: `ip` (for IP Address field)
- Manually fill in Zone Name and Record Name, or set all from input

---

## Output Data Reference

All tools output structured data accessible to downstream workflow events via `data.*` paths.

**Create Tools:**

| Tool | Key Output Fields |
|------|-------------------|
| Add A/AAAA Record | `data.tool`, `data.fqdn`, `data.ipAddress`, `data.type`, `data.ttl`, `data.zone`, `data.name`, `data.ptrCreated`, `data.reverseZoneCreated`, `data.ptr`, `data.timestamp` |
| Add CNAME Record | `data.tool`, `data.fqdn`, `data.target`, `data.alias`, `data.zone`, `data.ttl`, `data.timestamp` |

**Zone Tools:**

| Tool | Key Output Fields |
|------|-------------------|
| Create Forward Zone | `data.tool`, `data.zone`, `data.created`, `data.existed`, `data.method`, `data.timestamp` |
| Create Reverse Zone | `data.tool`, `data.networkId`, `data.prefix`, `data.zones[]`, `data.created`, `data.existed`, `data.timestamp` |

**Delete Tools:**

| Tool | Key Output Fields |
|------|-------------------|
| Remove DNS Record | `data.tool`, `data.fqdn`, `data.type`, `data.recordsRemoved`, `data.ipAddresses[]`, `data.ptrResults[]`, `data.timestamp` |
| Remove PTR Record | `data.tool`, `data.zone`, `data.name`, `data.target`, `data.timestamp` |

**Query Tools:**

| Tool | Key Output Fields |
|------|-------------------|
| Query DNS Records | `data.tool`, `data.zone`, `data.count`, `data.records[]` (each: `name`, `type`, `value`, `ttl`), `data.nameFilter`, `data.typeFilter`, `data.timestamp` |

All tools include `data.tool` (tool identifier), `data.success` (boolean), and `data.timestamp` (ISO 8601 UTC).

---

## Dependencies

- PowerShell 7.0+
- Windows DnsServer PowerShell module (RSAT or DNS Server role)
- **Windows only** — must run on the DNS server itself (via xyOps Satellite)

---

## License

This project is licensed under the MIT License. See the [LICENSE.md](LICENSE.md) file for details.

---

## Author

**Tim Alderweireldt**
- Plugin: xyOps Windows DNS
- Year: 2026

---

## Version History

### v1.0.0 (2026-02-21)
- Initial release
- **7 tools** for DNS record and zone management
- Add A/AAAA records with automatic PTR creation
- Add CNAME records
- Create forward lookup zones
- Create reverse lookup zones with configurable prefix (/24 to /16)
- Remove DNS records (A, AAAA, CNAME) with PTR cleanup
- Remove PTR records
- Query DNS records with name and type filtering
- Reverse zone prefix support (/24 to /16)
- Input from Previous Job support for all tools
- Toolset-based parameter display (only shows relevant fields per tool)

---

**Need help?** Open an issue on GitHub or contact the author.
