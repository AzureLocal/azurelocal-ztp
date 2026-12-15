# Running from a pipeline

> How to run zero-touch provisioning from Azure DevOps, GitHub Actions or GitLab CI: the runner, the identity, secrets, run time, approval and resume.

A pipeline runs the same entry point as an operator: `Invoke-ZtpEnvironment.ps1 -InfrastructureFile <file>`, first as a plan, then with `-Execute`. Read the [Operator guide](./operator-guide.md) first. Every prerequisite there applies to the runner.

Example pipelines are in [`examples/pipelines/`](https://github.com/AzureLocal/azurelocal-ztp/tree/main/examples/pipelines):

| Platform | File | Approval mechanism |
| --- | --- | --- |
| Azure DevOps | `azure-pipelines.yml` | An environment with an **Approvals** check, on a deployment job |
| GitHub Actions | `github-actions.yml` | An environment with **required reviewers** |
| GitLab CI | `gitlab-ci.yml` | A `when: manual` job, plus a protected environment with deployment approvals if your tier has them |

Each one has a plan job, then the approval, then an execute job. Each passes `-InfrastructureFile`, and optionally `-Node` and `-From`.

## Why it needs a self-hosted Windows runner on the management network

Microsoft-hosted and Linux runners can't run this. The runner must be a **self-hosted Windows** runner (or agent) **on the management network**, and it must meet every management host requirement:

| Reason | Detail |
| --- | --- |
| The BMCs read the images from an SMB share on the runner | The Boot stage shares the images with Windows SMB, a local account and a Windows Firewall rule. Each BMC connects to the runner on TCP 445. A hosted runner isn't reachable from your BMCs: the runner must be on a path the site routes back to, with TCP 445 reachable from the BMC subnet. |
| The runner must reach the BMCs and the maintenance environment | Redfish over HTTPS to each BMC (Boot, Bootstrap, Vouchers, Restore), and TCP 20001 to each node's maintenance environment during Device: its `maintenance_address`, or every address of `networking.management.provisioning_dhcp_range` that the stage scans. ZTP's own stages make no WinRM connection to the nodes; with `hardware.sbe.delivery` `winrm_copy` the toolkit's last-stage call does. |
| Elevation | The share, the local account and the firewall rule need administrator rights. Run the runner as a service under an account in local Administrators. |
| State on disk | The images, vouchers, state file and handoff are in the media folder (`provisioning.simplified.media_path`), outside the checkout: a run refuses a folder inside a git working tree. A resume must run on the **same runner**, with the same `provisioning.simplified.media_path`. |

Set the runner up once:

- PowerShell 7, the Az modules, `powershell-yaml`, and the Azure CLI with Bicep. See [Management host](./operator-guide.md#management-host).
- Give it a dedicated label or capability (the examples use `ztp`) so that every job of a run lands on it.
- Don't let a workspace clean delete the parent of the checkout. In Azure DevOps, don't set `workspace: clean: all`. In GitLab, pin the clone path (see the GitLab example).
- Put the infrastructure file on the runner, or check it out from a private repository. The last stage calls the azurelocal-toolkit, so check it out on the runner too (`AZL_TOOLKIT_ROOT`, or a clone next to this repository), and the SBE package must be on a share the runner can read. The infrastructure file has no secrets, but it has your addresses and IDs; keep it out of this public repository.

## Identity

The run needs one Azure identity with the roles in [Azure prerequisites](./operator-guide.md#azure):

- Owner, or Contributor and Role Based Access Control Administrator, on the cluster resource group.
- Key Vault Secrets User on each vault a `keyvault://` reference of the infrastructure file names.
- On the vault that holds the provisioning administrator secret, rights to assign roles and deploy into its resource group.
- Reader on the subscription.
- Contributor on the subscription only if the run must create the resource group.

Set `azure.hci_resource_provider_object_id` in the infrastructure file. Otherwise the run looks the object up in Microsoft Entra ID, so the identity needs directory read rights.

| Option | How | Notes |
| --- | --- | --- |
| **Service principal** | Use a user or service principal with a **federated credential first**. GitHub Actions uses `azure/login` with `id-token: write` ([Azure/login](https://github.com/Azure/login)); GitLab uses `id_tokens` and `Connect-AzAccount -ServicePrincipal -FederatedToken` ([GitLab ID tokens](https://docs.gitlab.com/ci/secrets/id_token_authentication/), [Connect-AzAccount](https://learn.microsoft.com/powershell/module/az.accounts/connect-azaccount)); Azure DevOps uses the AzurePowerShell task with a workload identity federation service connection ([Azure DevOps workload identity federation](https://learn.microsoft.com/azure/devops/pipelines/release/configure-workload-identity)). For PowerShell service-principal sign-in, sign in before calling the script in the **same PowerShell session**. The second choice is a certificate kept in Azure Key Vault and installed on the runner; sign in with `Connect-AzAccount -ServicePrincipal -CertificateThumbprint` in the same session. A client secret is never used. | The pipeline examples do not use a managed identity, and do not use the script's `-UseManagedIdentity` switch. A federated token can expire during a long run. |

## Secrets

- Every credential is a secret reference in the infrastructure file, read by azurelocal-toolkit's one resolver (put a toolkit clone on the runner and set `AZL_TOOLKIT_ROOT`, or clone it next to the ZTP checkout; without it an `-Execute` run stops with exit code 2): the BMC login and the maintenance environment's `edgeuser` password (`provisioning.simplified.maintenance_password`) take `keyvault://`, `env://`, `file://` or `command://`; the provisioning administrator password is a `keyvault://` reference that Azure reads itself. ZTP creates no deployment admin, so it reads no password for one.
- Don't put passwords in pipeline variables, variable groups or CI/CD variables in plain text. The pipeline holds the client ID, tenant ID and subscription ID as variables (GitHub repository variables, GitLab project CI/CD variables, Azure DevOps service connection), never a secret value.
- The scripts never print a secret or a voucher. The share password is generated per run and exists only in memory.
- Vouchers are written to `<media_path>\vouchers` on the runner. Restrict that folder and never upload it as an artifact.

## Run time, approval and concurrency

- **Long run.** Execute took about 1.5 to 2 hours for two nodes, plus up to about 45 minutes if a node registers late. The scripts wait up to 30 minutes at Device, 180 minutes at Ready and 60 minutes per Network job. With `bios_during_provisioning`, Restore adds a BIOS restart, a 5-minute wait and up to 180 minutes for the machines to be ready to cluster again. The examples set the execute job's timeout to 8 hours.
- **Execute in its own job, behind a manual approval.** The Boot stage reinstalls every node. The plan job runs first and shows exactly what execute will do. A person reviews it and approves.
- **One run per environment at a time.** The state file is per set of nodes, and the share and the BMCs can't serve two runs. The examples serialize runs: Azure DevOps with an **Exclusive lock** check on the environment, GitHub with `concurrency`, GitLab with `resource_group`.
- **Exit codes.** A failed gate throws, so the step fails with a non-zero exit code.

## Resume

Run the execute job again with the **same node list**. Completed stages are skipped. To run a stage and every later one again, set the `from` input (`-From <Stage>`): `Resolve`, `Media`, `Boot`, `Bootstrap`, `Vouchers`, `Device`, `Azure`, `Ready`, `Network`, `Restore` or `Handoff`. See [Resume a stopped run](./operator-guide.md#resume-a-stopped-run) for which stage to pick, and for the extra step before you rerun `Boot` on a node that's already claimed.

Re-running the execute job asks for the approval again. That's intended: it can reinstall machines.

## After the run

The handoff is in `<media_path>\ztp-state\` on the runner: `<run>.ztp-handoff.json`, `<run>.ztp-cluster-inputs.yaml` and `<run>.arc-machine-names.json`. ZTP ends there: the machines are Provisioned and Arc-connected, with the management address on the management port. The next pipeline step is OS configuration (the SBE in `C:\SBE` (ZTP's last stage side-loads it through the toolkit; OS configuration checks the node and copies it only if missing), DHCP off on the other NICs, DNS and time, the deployment admin; [Phase 03 OS Configuration](https://azurelocal.cloud/docs/implementation/04-cluster-deployment/phase-03-os-configuration/)), then Validate and Deploy. Pass the `arcMachineResourceId` values to your cluster deployment pipeline, and check each node's `managementAddressVerified` first. The handoff holds Azure resource IDs but no secrets. If you publish it as a pipeline artifact, keep the artifact private.

## Hand-off artifact

GitHub Actions publishes the execute job's top-level `*.ztp-handoff.json` files as artifact `ztp-handoff`, with 7-day retention ([GitHub Actions artifacts](https://docs.github.com/actions/using-workflows/storing-workflow-data-as-artifacts)). GitLab CI publishes job `execute`'s `ztp-handoff/` folder as job artifacts for 7 days, with access `developer` ([GitLab job artifacts](https://docs.gitlab.com/ci/jobs/job_artifacts/)). The OS configuration pipeline of azurelocal-toolkit downloads these: GitHub uses `handoff_run_id`; GitLab uses `HANDOFF_FETCH`, `HANDOFF_REF` and `HANDOFF_JOB`. Azure DevOps publishes no hand-off artifact in this example. The hand-off holds Azure resource IDs but no secrets; keep the artifact private. The artifact is only published when the execute job succeeds.

The examples call only the parameters `Invoke-ZtpEnvironment.ps1` has: `-InfrastructureFile`, `-Node`, `-From` and `-Execute` only.
