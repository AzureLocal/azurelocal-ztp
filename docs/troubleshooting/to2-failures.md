# One node often fails the TO2 step

> A checklist for the case where the same node, or one of two, fails with `TO2 Protocol failed.` while its peer registers. It says what the evidence shows, what to collect and what to try. **No root cause is confirmed.**

This page backs the short entry [TO2 Protocol failed](./index.md#to2-protocol-failed). Everything marked **unconfirmed** is a lead to test, not a finding. The only behavior proven live is in [What was seen](#what-was-seen).

## What was seen

Seen live on 2026-11-07 on Dell AX-760 / iDRAC 7.30, maintenance image `10.2610.0.3063`, two nodes (**Verified live**):

- One node's Configurator status tree showed `Bootstrap [Failed]` with `TO2 Protocol failed.` on `ArcConfiguration` and `ArcRegistration`, about 20 seconds after `ArcRegistration` started. The recommended action was "Contact Microsoft Support." The other node registered.
- The device log of the failed node showed the call-home to Azure's onboarding service (FIDO Device Onboard, the second part, "TO2") exchanging service-info messages until it hit a limit: `TO2MaxServiceInfoTripsException: Exceeded maximum allowed ServiceInfo exchange round trips on the device.`, reported to the server as `TO2_MaxServiceInfoTripsValidationFailure`, then `TO2 Failed, all TO2 Attempts failed with servers.`
- The tree and the log lines are in [Appendix B](../appendix/configurator-app-api.md#the-status-model) and [Typical errors](../appendix/configurator-app-api.md#typical-errors).

**Not established:** why that node and not the other, whether it repeats on the same node, and whether a rerun passes. The repository holds one failed run and no side-by-side comparison. A claim that the node, the service, the network or the image is "the cause" would be a guess.

## Symptoms

| Where you see it | What it looks like |
| --- | --- |
| Configurator status tree (`GetArcBootstrapStatus`) | `Bootstrap [Failed]`, `ArcConfiguration [Failed]`, `ArcRegistration [Failed]`, all with `TO2 Protocol failed.`; `ConnectivityValidation`, `ArcExtensionInstall` and `LocalArcExtensionEnable` stay `NotStarted`. |
| Device log | `[Error]` near `TO2` or `StandardTOProtocolImpl`, `Reported Error Code TO2_...`, and `TO2 Failed, all TO2 Attempts failed with servers.` |
| Azure | The edge machine stays at lifecycle `AwaitingConnection` with `RegisterMachine` `NotStarted`, or the node never appears. This also happens with a slow, **healthy** registration (up to about 45 minutes, seen live), so a node at `AwaitingConnection` is not a TO2 failure until the device log or the status tree says so. |
| ZTP run | The Ready stage waits for the machine up to 180 minutes, then stops with `Not ready to cluster within 180 min`. It does not name TO2: the stage reads Azure's job and lifecycle, not the device log. |

## What to collect

Collect from the **failed** node and, for comparison, from the **passing** peer, in the same hour. Without the peer's copy nothing can be compared.

1. **The ZTP evidence folder** (`<evidence_path>`): `ztp-events.jsonl`, the stage evidence and the console transcript if you kept one ([Start the run so it survives your shell](../runbook/operator-guide.md#start-the-run-so-it-survives-your-shell)). Timings to note per node, from the event file and the console: the claim time (Azure stage), the time `RegisterMachine` started, the time the failure appeared, the number of attempts.
2. **The Configurator status tree** of each node, as it stands, before any rerun (`GetArcBootstrapStatus`, [Appendix B](../appendix/configurator-app-api.md#the-status-model)).
3. **The device log of each node.** In the maintenance environment, under `/var/log` (`messages`, `provisioningextension`, `trident-full.log`; `/var/log/bootstrap` did not exist on build `2610.0.3063`). Reading them: [Logs the app writes](../appendix/configurator-app-api.md#logs-the-app-writes-and-how-to-read-them). Search for `TO2`, `StandardTOProtocolImpl`, `Reported Error Code` and `Exceeded maximum`. After the OS install the logs are in `C:\Windows\System32\Bootstrap\Logs`.
4. **The Configurator support package** ([Learn](https://learn.microsoft.com/azure/azure-local/small-form-factor/small-form-factor-collect-system-logs?view=azloc-2611)).
5. **Per node:** firmware and BIOS versions, the maintenance image version (the Resolve stage's evidence has the ISO version and SHA256), the time of the node's clock at boot, the voucher's serial (not the voucher), and whether the node is the same physical machine as in a failed earlier run (swapping the two nodes' roles tells you whether the problem follows the machine or the position).
6. **The attempt table.** For every run: node, date, start time, result. One row per attempt. "Often" is a claim about this table; write it before you decide anything.

Don't attach the voucher or a BMC credential to a ticket.

## Likely causes, from the code and the docs

None of these is confirmed. They are what the evidence leaves open.

| Lead | Why it is plausible | How to test it | Status |
| --- | --- | --- | --- |
| A limit in the onboarding exchange, hit on the device | The log names it: `Exceeded maximum allowed ServiceInfo exchange round trips on the device`. The device gave up on its own. | Compare the two nodes' logs for the number of round trips and what the service-info messages carry. | Unconfirmed. The log names the limit, not why it was reached. |
| Something that differs per node: firmware, clock, number of adapters, a stale earlier registration | One node passes, so the service works for this site. | Table in "What to collect", item 5. Swap which machine goes first. | Unconfirmed. |
| A voucher or identity left over from an earlier attempt | A voucher is one-time use. An edge machine that already exists from an earlier claim blocks a second registration. | Check the Azure edge machine for the node: if it exists from before, delete it first ([Resume a stopped run](../runbook/operator-guide.md#resume-a-stopped-run), the voucher note), wait 15 minutes, then boot again. | Unconfirmed. |
| Network between the node and Azure | The call-home goes to Azure's onboarding service; a slow or interrupted path could prolong the exchange. | Check the node's outbound access ([Learn: firewall requirements](https://learn.microsoft.com/azure/azure-local/concepts/firewall-requirements?view=azloc-2611)), any proxy on the management network, and the DNS the node uses. Note that the maintenance environment gets its settings from DHCP, so check that scope. | Unconfirmed. The failure came 20 seconds in, which is short for a timeout. |
| The service side | The status's recommended action is "Contact Microsoft Support." | A support case with the log of the failed node **and** the passing peer. | Unconfirmed. |
| RBAC propagation | It explains the 5901 failure at `SetupHybridComputeRP` ([5901](./index.md#_5901-at-setuphybridcomputerp-and-the-automatic-resubmit)), also unconfirmed. It does **not** obviously explain TO2, which fails earlier, in the maintenance environment. | Don't spend time here unless the log says 403. | Unconfirmed, and probably a different failure. |

## What to try

In this order. Each step changes more than the last.

1. **Wait, then read.** If the node is only slow, it recovers by itself (up to about 45 minutes after the claim). Read the status tree and the log before you act.
2. **Collect first** (above). A rerun boots a new maintenance environment, which may not keep the old log (unconfirmed).
3. **Boot that node again** and run only that node: delete its Azure edge machine if it exists, wait 15 minutes, then run the same command with `-Node <node>` (and `-From Boot` if the run passed Boot). Boot reinstalls the machine. See [Resume a stopped run](../runbook/operator-guide.md#resume-a-stopped-run).
4. **Record the result** in the attempt table. If the node passes, keep the failed log anyway.
5. **If it fails again on the same machine:** swap the order of the nodes (boot the failed node first and alone). If the failure follows the machine, treat it as a node problem (firmware and BIOS to the level of the passing peer, clock, a power cycle with the BMC reset: `Reset-ZtpBmc.ps1`). If it follows the position or the time, treat it as a path or service problem.
6. **Open a Microsoft support case** with the logs of both nodes, the attempt table and the image version. That is the evidence that separates a node problem from a service problem.

What this page does **not** offer: a retry loop in ZTP, a longer timeout or a workaround that skips the step. None of these is proven to help, and ZTP doesn't read the TO2 error today, so it can't tell this failure from a slow registration.

## See also

- [Troubleshooting and known issues](./index.md)
- [Appendix B: Configurator service API](../appendix/configurator-app-api.md)
- [Monitoring a run](../runbook/monitoring.md)
