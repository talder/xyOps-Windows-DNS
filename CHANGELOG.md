# Changelog

All notable changes to the **xyOps Windows DNS** plugin will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

---

## [1.0.0] — 2026-02-21

### Added
- Initial release
- **7 tools** for DNS record and zone management
- Add A/AAAA records with automatic PTR (reverse DNS) creation
- Add CNAME alias records
- Create forward lookup zones (AD-integrated or file-based)
- Create reverse lookup zones with configurable prefix (/24 to /16)
- Remove DNS records (A, AAAA, CNAME) with optional PTR cleanup
- Remove PTR records from reverse lookup zones
- Query DNS records with name and type filtering
- Input from Previous Job support for workflow chaining
- IP address validation (IPv4/IPv6)
- Reverse zone prefix support (/24 to /16): /17-/23 create multiple /24 zones, /16 creates a single /16 zone
- Auto-detection of reverse zone from IP address and prefix
- Optional auto-creation of reverse lookup zone (AD-integrated or file-based)

### Notes
- Requires PowerShell 7.0+
- Must run on the Windows DNS server itself (via xyOps Satellite)
- Requires DnsServer PowerShell module (RSAT or DNS Server role)
- Not available on Linux or macOS
