---
layer: ops
status: living
---
# Hetzner Windows host bootstrap — Claude for Chrome prompt (MAT-T526)

Reusable prompt: paste it into Claude for Chrome, pointed at `robot.your-server.de` (Hetzner
**Robot**, the dedicated-server console — not `console.hetzner.cloud`, which is Cloud-only and has
no Windows image), already logged into the Hetzner account. Covers ordering one Windows dedicated
server end to end (server + Windows Server 2025 licence, SSH access, firewall). Re-run it for the
next server by changing the name in step 2 onward.

**Companion doc**: `hetzner-deploy-pipeline.md`'s Cloud/Linux runbook and
`hetzner-bootstrap-chrome-prompt.md` (MAT-T228) are the Ubuntu/Cloud precedent this prompt mirrors
for the Windows/Robot path. Once this prompt reports back, `MindAttic.Orchestrator\setup-host.ps1`
(the kit from `orchestrator machine handoff --kit <folder>`) takes over from there — SQL Server, the
dev environment, the workspace, becoming the host (M.ORCH-T1473, M.ORCH-T2537).

Before running this, reuse the existing keypair already used for Gadfly (don't generate a new one
unless it's gone):

```
C:\Users\ryand\.ssh\mindattic-hetzner(.pub)
```

If it doesn't exist yet: `ssh-keygen -t ed25519 -f C:\Users\ryand\.ssh\mindattic-hetzner -N "" -C "mindattic-hetzner-<date>"`.

---

```
You're in the Hetzner Robot console (robot.your-server.de or robot.hetzner.com), already logged in.
This is the dedicated-server side, separate from Hetzner Cloud — don't go to console.hetzner.cloud.
Do each step below, checking first whether it already exists before creating it (this prompt is
reused, so a repeat run should skip what's already there, not duplicate it).

1. SSH key
   Go to Settings > SSH keys (or Key management, whatever Robot currently calls it).
   If a key named "mindattic-hetzner" already exists, skip this step.
   Otherwise, add a new key, paste this public key, name it exactly "mindattic-hetzner":
   <PASTE PUBLIC KEY HERE>

2. Server
   Go to Server market / Order server (dedicated root servers, not vServer/Cloud).
   If a server named "mindattic-win-01" (or already labelled that way) exists, skip ordering and
   report its current public IPv4 and server number instead; stop here.
   Otherwise, pick a line in the EX44 class (or the closest current equivalent — report the exact
   model, CPU, RAM and price shown, since Hetzner's lineup and pricing change) and configure:
     - Location: Falkenstein (fsn1), Helsinki (hel1) or Nuremberg (nbg1) — whichever is cheapest for
       this model (check the live price per location before confirming).
     - Disks: if the order lets you choose independent disks (not just a RAID1 NVMe pair), pick a
       configuration with at least 2 extra disks beyond whatever holds the OS, so the OS, the dev
       workspace and the deploy/temp folder can each sit on their own volume. If the model only
       offers a RAID1 pair with no independent-disk option, say so plainly in your report instead
       of guessing — don't change the plan on your own.
     - Operating system: Windows Server 2025, **Standard edition, Desktop Experience** (the GUI
       install — NOT Server Core / headless). If the OS picker doesn't separate "Desktop
       Experience" from "Core" at order time, note that and pick Standard; it gets corrected during
       Windows setup (an administrator can swap the image) rather than at order time.
     - Windows Server 2025 licence add-on: make sure it's included (Hetzner bills it separately,
       roughly another EUR 49/month on top of the server itself) — don't order the server without it.
     - Name/label it "mindattic-win-01".
   Review the total monthly price shown (server + Windows licence) and report it before confirming
   the order — don't guess at the published list price, since add-ons and the current model's real
   price can differ from the brochure numbers.
   Confirm & order.
   Wait for Hetzner's provisioning email/notification (dedicated servers can take minutes to a few
   hours, unlike Cloud's near-instant boot) and for the server to show as active in Robot, then open
   its detail page.

3. Firewall (Robot's own firewall, separate from Cloud's)
   Go to the server's Firewall tab.
   If a firewall already active on this server looks reasonable (RDP 3389 and SSH 22 reachable),
   leave it; otherwise set up a basic rule set allowing:
     - TCP 3389 (RDP) from Any IPv4 and Any IPv6 — temporary, tightened to the tailnet once
       Tailscale is installed; note this in your report so it isn't forgotten.
     - TCP 22 (SSH, for OpenSSH Server once it's enabled) from Any IPv4 and Any IPv6 — same note.
   Leave everything else as Hetzner's default for a Windows server (it usually ships fairly open
   until a firewall is actively configured; don't lock yourself out of RDP before Windows setup
   finishes).
   Activate the rule set.

4. Report back, in one message, exactly:
   - SERVER NUMBER: <the numeric server/order ID from Robot>
   - SERVER IP: <public IPv4 from the server detail page>
   - LOCATION: <datacenter actually assigned>
   - MONTHLY COST: <server + Windows licence, as actually shown, in EUR>
   - DISK LAYOUT: <what was actually available — independent disks or a RAID1 pair — and what was
     chosen>
   - INITIAL CREDENTIALS: <however Hetzner delivered the administrator password — email, Robot's
     own page, a generated-password notice — tell me where to find it, never the password itself>
   - Anything that didn't match this prompt (a renamed plan, a different region offered, Desktop
     Experience not selectable at order time, an error)
```

---

## After it reports back (owner steps — RDP and the physical console aren't scriptable from Chrome)

1. RDP to the public IP (`mstsc /v:<server-ip>`) using the initial administrator credentials the
   report named. If Windows Setup is still running (first boot), finish it: confirm **Desktop
   Experience** is what's installed (`Get-ComputerInfo | Select WindowsProductName,
   WindowsInstallationType` — `InstallationType` should read `Client` for Desktop Experience builds,
   `Server Core` for headless; if it says `Server Core`, the OS needs reinstalling through Robot's
   "Install" tab with the Desktop Experience image before continuing).
2. Enable OpenSSH Server and add the `mindattic-hetzner` public key for the administrator (so later
   steps — Tailscale join, `setup-host.ps1` — can be scripted over SSH instead of RDP, same split as
   the Gadfly/Linux runbook):
   ```powershell
   Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
   Start-Service sshd; Set-Service -Name sshd -StartupType Automatic
   New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
   $adminKey = "$env:ProgramData\ssh\administrators_authorized_keys"
   # paste the same mindattic-hetzner.pub contents used in step 1 above into $adminKey
   icacls $adminKey /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F"
   ```
3. Confirm: `ssh -i %USERPROFILE%\.ssh\mindattic-hetzner administrator@<server-ip> hostname`
   answers from the PC (MAT-T515's acceptance).
4. **Tailscale** (owner step, ~2 minutes, reuses the exact account already used for Gadfly — no new
   signup): on the server, install Tailscale for Windows (`winget install Tailscale.Tailscale` or
   the MSI from tailscale.com/download), run `tailscale up`, sign in with the same account used for
   Gadfly and every other MindAttic device, and accept it into the existing tailnet (MAT-T516). From
   then on the gateway can bind to the server's `100.x` Tailscale address (`setup-host.ps1 -Bind
   <tailscale-ip>`) instead of `0.0.0.0`, so the Orchestrator connection and RDP both go over the
   tailnet rather than the public internet.
5. Hand off: on your PC, `orchestrator machine handoff --kit <folder>`, copy the kit to the server,
   then run `setup-host.ps1 -Kit <kit>` there (see `MindAttic.Orchestrator\docs\REMOTE_HOST.md`).
