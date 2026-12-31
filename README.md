# KodYazilim120: Two-Site Windows Server Lab

**English** | [Türkçe](README.tr.md)

I wanted to see what it takes to run a company network across two offices, so I built one on a single computer. Istanbul is the head office, Ankara is the branch, and a VPN tunnel joins them. Eight virtual machines run on VirtualBox 7.2.18, and PowerShell 5.1 scripts do the setup.

It is a learning project. I list what I would not run in a real company under [known limitations](#known-limitations).

![Network topology](docs/images/topology.png)

## Machines

| Host | OS | Address | Role |
|---|---|---|---|
| `IST-DC01` | Server 2022 | `10.120.10.10` | Domain controller, Global Catalog, DNS, DHCP, backup |
| `IST-SRV01` | Server 2022 | `10.120.10.20` | File server, FSRM, print server, IIS, WSUS |
| `IST-RTR01` | Server 2022 | `10.120.10.1` / WAN `192.168.1.120` | RRAS, NAT, VPN server, NPS/RADIUS |
| `IST-CL01` | Windows 10 Enterprise | DHCP | Istanbul client |
| `ANK-DC01` | Server 2022 | `10.120.20.10` | Second writable domain controller, Global Catalog, DNS, DHCP |
| `ANK-RTR01` | Server 2022 | `10.120.20.1` / WAN `192.168.1.121` | RRAS, NAT, site-to-site initiator |
| `ANK-CL01` | Windows 10 Enterprise | DHCP | Ankara client |
| `VPN-CL01` | Windows 10 Enterprise | WAN `192.168.1.150` | Remote worker, not joined to the domain |

| Network | Range |
|---|---|
| Istanbul LAN | `10.120.10.0/24` |
| Ankara LAN | `10.120.20.0/24` |
| Simulated WAN | `192.168.1.0/24` |
| Site-to-site link | `10.120.254.0/30` |
| Remote VPN pool | `10.120.200.0/24` |

<img src="docs/images/virtualbox-vms.png" alt="The eight machines in VirtualBox" width="280">

The domain is `kodyazilim120.local`. It holds 20 made-up users in six departments: `Yazilim` (software), `Sistem` (systems), `IK` (HR), `BilgiIslem` (IT), `Test` and `Satis` (sales).

## Remote access

![Remote access flow](docs/images/vpn-access-flow.png)

Only members of `GRP_VPN_Gelistiriciler` (the software and test departments) are allowed to connect. Access is limited in three layers:

1. **Identity:** NPS applies the `Kod120-VPN-Developers` network policy.
2. **Packet filters:** VPN clients can reach three servers: both domain controllers and `IST-SRV01`.
3. **Management firewall:** the routers accept WinRM only from the local subnets, so the VPN pool is excluded.

| User | Department | Result | NPS event |
|---|---|---|---|
| `ademir` | Software | Connected, 3/3 allowed ports open, 2/2 WinRM ports blocked | `6272` |
| `nyavuz` | Test | Connected, 3/3 allowed ports open, 2/2 WinRM ports blocked | `6272` |
| `hcelik` | HR | Refused, client error `812` | `6273`, reason 65 |
| `skurt` | Sales | Refused, client error `812` | `6273`, reason 65 |

The two refusals work like this. HR and Sales accounts are not in the VPN group, so my policy does not match them. The request falls through to `Connections to Microsoft Routing and Remote Access server`, a policy that ships with NPS, and is denied there. The event text blames the user's dial-in setting, which is misleading: that attribute (`msNPAllowDialin`) is empty on both accounts.

![Event 6272: nyavuz is granted access](docs/images/nps-event-6272.png)

![Event 6273: hcelik is denied access](docs/images/nps-event-6273.png)

## Group Policy

| GPO | Applies to | Effect |
|---|---|---|
| `GPO_Domain_Password_Policy` | Whole domain | 10+ characters, complexity, history of 12, lockout after 5 failures for 30 minutes |
| `GPO_Disable_USB_Storage` | HR | Blocks all removable storage |
| `GPO_Software_Restriction` | Sales | Blocks `utorrent.exe` and `steam.exe` |
| `GPO_Local_Admin_Rights` | Software and Test computers | Adds `GRP_Lokal_Adminler` to local administrators |
| `GPO_Deploy_Printers` | All users | Maps the printer that matches the department |
| `GPO_WSUS_Client_Config` | All computers | Points to WSUS on port 8530, installs at 03:00 |
| `GPO_WSUS_Ring_*` (6 GPOs) | One per department | Assigns each department to an update ring |

![The GPO list in Group Policy Management](docs/images/gpo-list.png)

There are three WSUS rings. `Test_Ring` (IT) is approved automatically. `Production_Yazilim_Test` is approved by hand after at least 7 days of pilot use. `Production_Diger` (HR, sales, systems) is also approved by hand.

## File, print and backup

`IST-SRV01` holds six shares under `D:\SirketPaylasim`. Access-Based Enumeration hides folders a user cannot open. `Ortak` (shared) has a 20 GB hard quota and rejects media files, scripts and executables. `IK` (HR) has a 50 GB soft quota and rejects archives and disk images. Quota warnings go to a local SMTP sink that saves them as `.eml` files.

The same server shares four printers. Drivers are installed beforehand, so standard users can connect without an admin prompt.

`IST-DC01` takes a System State backup with `wbadmin` every day at 02:00.

## Test results

| Area | Result | Evidence file |
|---|---|---|
| AD replication | 5 partitions in both directions, 10/10 with 0 failures | `AD-Ankara-health.json`, `AD-replication-summary.txt` |
| RIPv2 routes | Each router learned the other site's network | `IST-RTR01-RIP-validation.json`, `ANK-RTR01-RIP-validation.json` |
| VPN access | 4/4 department scenarios as expected | `VPN-functional-tests.json` |
| NPS decisions | 2 grants, 2 denials logged | `NPS-vpn-evidence.json` |
| File server | Quotas, file screens and 2 e-mail alerts passed | `Storage-functional-tests.json` |
| Print queues | 4/4 jobs captured on TCP/9100 | `Printer-functional-tests.json` |
| Backup | Job finished with result 0 | `SystemState-backup-test.json` |
| Istanbul client | 23/23 checks | `IST-CL01-tests.json` |
| Ankara client | 23/23 checks | `ANK-CL01-tests.json` |

`VPN-functional-tests.json` has `"Passed": false` at the top level. The client writes that file before the server log is read, so it only records that all client cases passed. `NPS-vpn-evidence.json` completes the test.

I also checked the user policies on `IST-CL01` with three real logons (`ademir`, `hcelik`, `skurt`). Those outputs are not included here.

**Not tested:** I did not capture an interactive logon for `nyavuz` on `ANK-CL01`. The policy prerequisites on that client were checked, but not the result of a real user session.

## Problems I ran into

**Large AD packets got stuck in the tunnel.** Replication and LDAP traffic stalled between the sites. Setting a permanent MTU of 1360 on the LAN interface of `ANK-DC01` fixed it.

**Error 913 after a cold start.** The L2TP miniport on `IST-RTR01` was not ready for RRAS. I enabled it for RAS and routing, set `RouterType=7` and restarted cleanly.

**VPN clients could not reach Ankara.** `ANK-DC01` had no way back to the VPN pool. I added a permanent route for `10.120.200.0/24` on `ANK-RTR01`.

**`rasdial /DISCONNECT` did not disconnect.** With the `/PHONEBOOK:` parameter it only printed help text. I removed the parameter and added a 3-second wait. Windows 10 also returns `812` where I expected `691`, so the test accepts both but still requires event `6273` on the server.

**Still open: address pool overlap.** After reconnecting, `ANK-RTR01` sometimes receives an address from the remote VPN pool instead of `10.120.254.2`, and the VPN filters then block it. I documented the cause. The fix is to isolate the site-to-site pool and assign that address deterministically.

## Known limitations

- The VPN uses a pre-shared key and MS-CHAPv2. Both should be replaced by certificates.
- `IST-RTR01` runs routing, VPN and NPS together, so it is a single point of failure.
- The lab uses one password for every account, including the administrator and directory restore mode. A real network needs separate ones.
- Devices plugged into a LAN are not authenticated.
- `DisallowRun` matches file names only, so renaming a program bypasses it. AppLocker or WDAC would be stronger.
- The evidence covers creating a backup, not restoring one.

## Roadmap (v2, not implemented)

1. IPsec Domain Isolation with Kerberos machine authentication
2. DHCP allow-listing by MAC address (useful for hygiene, but MAC addresses can be spoofed)
3. IEEE 802.1X using the existing NPS role
4. AD CS and certificate-based IKEv2 VPN
5. DFS for files, and central logging with Wazuh or Elastic

## Repository layout

```text
scripts/
  host/               VM lifecycle on the VirtualBox host
  bootstrap/          Unattended guest setup and the script runner
  active-directory/   Domain, OUs, users, GPOs
  services/           File, print, IIS, WSUS, backup
  networking-vpn/     RRAS, NPS, site-to-site and remote VPN
  clients/            Client configuration
  validation/         Functional tests
config/               Made-up user list, example settings file
evidence/             Test output
docs/images/          Diagrams
```

Each machine runs `Runner.ps1` once a minute during setup. It retries the machine's script until it succeeds, and uses the SHA-256 hash to avoid running the same version again. `Laboratuvari-Baslat.ps1`, `Laboratuvar-Durumu.ps1` and `Laboratuvari-Kapat.ps1` start the lab, show its status and shut it down.

The eight VMs are assigned 18 GB of RAM in total. Windows images, passwords and the pre-shared key are not part of this repository. `config/lab-config.example.json` contains placeholders for the password and the key, so you need to supply your own.

The scripts are here to be read, not to be run as they are. In the lab they sat in one flat shared folder, and creating the virtual machines and a few helper scripts are not included.
