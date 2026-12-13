# Check the BMC to media share path (TCP 445)

**This is a manual check. ZTP does not run it.** Each BMC mounts the node's virtual USB image from an SMB share on the host that runs ZTP, so the BMC opens a connection **out** to that host on TCP 445 (SMB). If the site routes or filters that connection one way only, the first sign is a failed mount in the Boot stage, on the hardware. Run this check before the run, while nothing has touched a machine. ZTP cannot open a connection from a BMC subnet itself.

| Item | Value |
| --- | --- |
| Direction | From each BMC's address to the media share host: `media_share.host` (or the address of `media_share.host_adapter`), TCP 445 |
| Opened by | The BMC's SMB client. No inbound SMB port is needed on the BMC. |
| Host rule | `Publish-MaintenanceIso.ps1` creates an inbound Windows Firewall rule named `ZTP maintenance media SMB (<share name>)`, TCP 445, scoped to the BMC addresses plus any `-AllowedSourceAddress`, profile Any. The Boot stage creates it; a check before the run needs it created by hand ([step 2](#_2-put-the-host-rule-in-place)). |
| Also on the path | Every router, firewall and ACL between the BMC subnet and the host. Address translation changes the source the host sees ([Switch ports and the file host](index.md#switch-ports-and-the-file-host)). |

**What it checks.** One thing: that a TCP connection to port 445 on the media share host opens from the BMC subnet. **When to run it:** once per site, before the first execute run, and again when the host, a firewall or the BMC subnet changes. **Who:** an operator on a machine in the BMC subnet, plus an administrator on the host for step 2.

## 1. Test the route from the BMC subnet

From a machine on the **same subnet as the BMCs** (the most similar source address you can get, because a firewall may treat another subnet differently), against the host:

```powershell
# Windows. TcpTestSucceeded : True means the connection opened.
Test-NetConnection -ComputerName <media_share.host> -Port 445
```

```bash
# Linux or any host with netcat. "succeeded" or "open" means the connection opened.
nc -vz -w 5 <media_share.host> 445
```

`TcpTestSucceeded : False` (or a timeout) means the path or the host's firewall refuses it. Ignore `PingSucceeded`: ICMP is not part of the requirement. A result of `True` before the host rule exists means the network path is open and the host's own firewall is not yet involved; repeat after step 2.

## 2. Put the host rule in place

On the media share host, elevated. This **changes the host**: it creates the share, a local account and the firewall rule, so run it only when you accept that. Use the BMC addresses of your infrastructure file; the paths and the share name here are the script's own defaults:

```powershell
# Plan first: prints the share, the account and the firewall sources, changes nothing
./Publish-MaintenanceIso.ps1 -IsoPath <folder>\<image>.img -ShareHost <media_share.host> -AllowedBmcAddress <bmc 1>,<bmc 2> -ReadWrite

# Create them (needs -Execute and a confirmation)
./Publish-MaintenanceIso.ps1 -IsoPath <folder>\<image>.img -ShareHost <media_share.host> -AllowedBmcAddress <bmc 1>,<bmc 2> -ReadWrite -Execute

# Look at the rule that was created
Get-NetFirewallRule -DisplayName 'ZTP maintenance media SMB (*)' |
    ForEach-Object { [pscustomobject]@{ Name = $_.DisplayName; Enabled = $_.Enabled; Action = $_.Action; Port = ($_ | Get-NetFirewallPortFilter).LocalPort; Remote = (($_ | Get-NetFirewallAddressFilter).RemoteAddress -join ',') } }
```

Repeat step 1. Then remove what you created:

```powershell
./Publish-MaintenanceIso.ps1 -Remove -Execute
```

If you passed a different `-ShareName` (`media_share.name` in the file), pass the same `-ShareName` to `-Remove`. The images folder is kept.

## 3. Check the source address the host sees

The rule only admits the addresses it lists. If the BMCs reach the host through a firewall that translates their source, the host sees the firewall's address, and the rule refuses it even though step 1 passed from a machine in the BMC subnet. Find out which address arrives:

```powershell
# On the host: turn on the log of dropped packets, then try the connection from the BMC subnet
Set-NetFirewallProfile -Profile Domain,Private,Public -LogBlocked True
# Default log file (Microsoft Learn: Configure Windows Firewall logging)
Get-Content "$env:windir\System32\LogFiles\Firewall\pfirewall.log" -Tail 50

# During a real Boot attempt, or any test that completes the connection:
Get-NetTCPConnection -LocalPort 445 -State Established | Select-Object RemoteAddress, RemotePort
Get-SmbSession | Select-Object ClientComputerName, ClientUserName, NumOpens
```

The `src-ip` of a dropped TCP 445 line in the log, or the `RemoteAddress` of an established connection, is the address the host sees. If it is not a BMC address, pass it to ZTP:

```powershell
./Invoke-ZtpProvisioning.ps1 -ConfigPath <settings file> -NodeName <nodes> -AllowedSourceAddress <address or subnet> -Execute -ConfirmNotClustered
```

`-AllowedSourceAddress` is a parameter of `Invoke-ZtpProvisioning.ps1` and `Start-MaintenanceBoot.ps1`, and the settings file key `AllowedSourceAddress` ([Orchestrator reference](../reference/orchestrator.md)). `Invoke-ZtpEnvironment.ps1` has no parameter for it, and the infrastructure file has no key for it yet. Turn the log back off afterwards if it was off before (`Set-NetFirewallProfile -Profile Domain,Private,Public -LogBlocked False`).

## Reading the result

| What you see | What it means | Next |
| --- | --- | --- |
| Step 1 `TcpTestSucceeded : True` (or `succeeded`) from the BMC subnet, with the host rule in place | The route and the host's firewall admit that source. | Go on. A real BMC can still differ from your test machine: see step 3. |
| Step 1 `False`, a timeout, or `nc` hangs, **with the host rule in place** | Something on the path drops TCP 445: a router ACL, a firewall between the subnets, or the host's own firewall or a security product. | Go to step 3: if the host log shows the packet arriving and dropped, the host rule is the problem; if the log shows nothing, the path is. |
| Step 1 `False` **before** the rule exists, `True` after | Expected: the host firewall was the only thing closed. | None. |
| Step 1 `True`, but the Boot stage still fails to mount | The test machine's address is admitted, the BMC's isn't (translation, or another rule for another subnet). | Step 3: find the address the host sees, pass it with `-AllowedSourceAddress`. |
| The host log shows a dropped TCP 445 line whose `src-ip` is not a BMC address | A firewall translates the BMC source. | Pass that address or subnet with `-AllowedSourceAddress`. |
| `Connection refused` (immediate, not a timeout) | The host answered and nothing listens on 445: the SMB server service is stopped or another firewall rejects with a reset. | Check the `LanmanServer` service and that no other product owns port 445. |
| The test works from the BMC subnet and the Boot stage fails with an attach error from the BMC (for example the `Mount-ZtpVirtualUsb.ps1` read-back says the image isn't attached) | The path is open but the BMC couldn't use the share: the account, the share name or the image path, not the network. | Read [Troubleshooting: iDRAC quirks](../troubleshooting/index.md#idrac-quirks) and the stage's console output. |

A passing check proves the TCP path only. It does not prove the BMC's SMB sign-in, which the Boot stage tests by attaching the image.

## 4. If the path fails

- The host sits behind a one-way, translating hub firewall (the BMCs cannot open a connection back to it): move the run to a host on a path the site routes back to, or serve the share from another host.
- A firewall or ACL between the subnets drops TCP 445: ask for a rule from the BMC subnet to the host on TCP 445 only.
- The host's own firewall or a security product refuses it: add the source to the rule with `-AllowedSourceAddress`.

What ZTP itself checks, later and from the host's side only: the Boot stage's `Mount-ZtpVirtualUsb.ps1` reads back that the image is attached and stops if it is not.

Microsoft sources for the commands: [Test-NetConnection](https://learn.microsoft.com/powershell/module/nettcpip/test-netconnection), [Set-NetFirewallProfile](https://learn.microsoft.com/powershell/module/netsecurity/set-netfirewallprofile), [Configure Windows Firewall logging](https://learn.microsoft.com/windows/security/operating-system-security/network-security/windows-firewall/configure-logging).

See also: [Prerequisites](index.md#network), [Architecture: network paths](../concepts/architecture.md#network-paths), [Troubleshooting](../troubleshooting/index.md).
