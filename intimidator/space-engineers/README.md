# Space Engineers server

Windows VM on intimidator, installed by steamcmd to `C:\seserver`, reachable
as `se.rooday.com` (game/query port UDP 27016, forwarded to the VM's reserved
IP). Kuma watches it with a GameDig monitor on `se.rooday.com:27016`.

The GUI (`SpaceEngineersDedicated.exe` without arguments) is only for
configuring the world and mods. The server itself runs headless in console
mode, started by Scheduled Tasks through `se-server.ps1`:

| Task | Trigger | Runs |
|---|---|---|
| `SE server start` | VM boot (+1 min) | `se-server.ps1 -Action Start -InstancePath <folder>` |
| `SE server update` | daily 05:30 | `se-server.ps1 -Action Update -InstancePath <folder>`: if Steam has a newer build, stop, update, start; else make sure it is running |

Both run as your Windows account, whether or not you are logged in. Pass
`-InstancePath` with the folder holding `SpaceEngineers-Dedicated.cfg` and the
world (where the GUI saved it); without it the console server finds no world
and quits. Find it with:

```powershell
Get-ChildItem C:\ProgramData, $env:APPDATA, C:\seserver -Recurse -Filter SpaceEngineers-Dedicated.cfg -ErrorAction SilentlyContinue | Select-Object FullName, LastWriteTime
```

`Start` launches the server detached and hidden (through WMI, so it never
belongs to the window you ran it from) and only reports success once it
answers a Steam query on port 27016, the same check Kuma makes. A server
stuck at "press any key" is stopped and reported as a failure.

`Save` and `Stop` use the server's Remote API (`RemoteApiEnabled`,
`RemoteSecurityKey`, `RemoteApiPort` in the instance cfg; the key never
leaves the VM). `Stop` saves the world, asks the server to shut down, and
only force-kills it if the API does not answer.

## Install

In an admin PowerShell on the VM. Adjust `-SteamCmd` in the task arguments
if steamcmd is not at `C:\steamcmd\steamcmd.exe`.

```powershell
New-Item -ItemType Directory -Force C:\se-tools | Out-Null
Invoke-WebRequest -UseBasicParsing -OutFile C:\se-tools\se-server.ps1 `
  https://raw.githubusercontent.com/ROODAY/docker-compose/main/intimidator/space-engineers/se-server.ps1
Unblock-File C:\se-tools\se-server.ps1

# 1. Check what is installed vs. the latest Steam build (changes nothing)
powershell -NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action Check

# 2. Stop the server in the GUI and close it, then test the headless start
$inst = '<folder holding SpaceEngineers-Dedicated.cfg>'
powershell -NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action Start -InstancePath $inst

# 3. Register the two tasks (asks for your Windows password once)
$user = "$env:USERDOMAIN\$env:USERNAME"
$pw = (Get-Credential $user -Message 'Windows password for the SE tasks').GetNetworkCredential().Password
$run = { param($a) New-ScheduledTaskAction -Execute 'powershell.exe' `
  -Argument "-NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action $a -InstancePath `"$inst`"" }
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
  -StartWhenAvailable -DontStopIfGoingOnBatteries -AllowStartIfOnBatteries
$boot = New-ScheduledTaskTrigger -AtStartup; $boot.Delay = 'PT1M'
Register-ScheduledTask -TaskName 'SE server start' -Action (& $run Start) -Trigger $boot `
  -Settings $settings -User $user -Password $pw -RunLevel Highest -Force
Register-ScheduledTask -TaskName 'SE server update' -Action (& $run Update) `
  -Trigger (New-ScheduledTaskTrigger -Daily -At 05:30) `
  -Settings $settings -User $user -Password $pw -RunLevel Highest -Force
```

If you sign in to Windows with a Microsoft account, the password is that
account's password (not the PIN).

The GUI can also register an instance as a Windows service (named after the
instance, e.g. `Esemania`). Keep those disabled: a service starts the server
at boot before the task does, and it would fight `Update` over restarts.

```powershell
Get-CimInstance Win32_Service | Where-Object PathName -like '*SpaceEngineersDedicated*' |
  ForEach-Object { Stop-Service $_.Name -ErrorAction SilentlyContinue; Set-Service $_.Name -StartupType Disabled }
```

(Run `-Action Stop` first if one is running, so the world is saved.)

## Backup

`Backup` asks the server to save, waits until that is finished, and copies every
world (without the server's own `Backup` folders), the Workshop mods and the cfg
to a Samba share on intimidator. It compares checksums and keeps the newest 3 copies. The server
keeps running. If no new save appears, it logs a warning and copies the last one
(the server also saves by itself while people play). The host checks that the
copy is fresh, and the nightly Duplicacy run sends it to B2 (`../guest-backups`).

Make the share first: `install.sh spaceengineers` on the host. Then, in an
admin PowerShell on the VM, signed in as the account that runs the tasks:

```powershell
$share = '\\<intimidator's LAN address>\se-backup'
$inst = '<folder holding SpaceEngineers-Dedicated.cfg>'

# Download se-server.ps1 again (see Install), then store the share's password.
cmdkey "/add:$($share.Split('\')[2])" /user:se-backup /pass

# Try it once
powershell -NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action Backup -InstancePath $inst -Destination $share

# Every night at 01:00 (asks for your Windows password)
$user = "$env:USERDOMAIN\$env:USERNAME"
$pw = (Get-Credential $user -Message 'Windows password for the SE backup task').GetNetworkCredential().Password
Register-ScheduledTask -TaskName 'SE backup' -User $user -Password $pw -RunLevel Highest -Force `
  -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action Backup -InstancePath `"$inst`" -Destination $share") `
  -Trigger (New-ScheduledTaskTrigger -Daily -At 01:00) `
  -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 45) -StartWhenAvailable)
Start-ScheduledTask 'SE backup'     # must work from the task too, not only by hand
```

**Restore.** Stop the server (`-Action Stop`), move the world's folder out of
`Saves`, copy the one from the backup in, and start the server with
`Start-ScheduledTask 'SE server start'`. Do the same for the cfg if needed. The server
downloads mods by itself; for one that is gone from the Workshop, copy its folder
back into `content\244850`.

## Stop cleanly at Windows shutdown

A Group Policy shutdown script runs `Stop` (save, then stop) before Windows
ends the server, including when Proxmox shuts the VM down through the guest
agent. In `gpedit.msc`:

1. Computer Configuration > Windows Settings > Scripts (Startup/Shutdown) >
   **Shutdown** > **Scripts** tab (not the PowerShell tab) > **Add**.
2. Script Name: `powershell.exe`
3. Script Parameters:
   `-NoProfile -ExecutionPolicy Bypass -File C:\se-tools\se-server.ps1 -Action Stop -InstancePath "C:\ProgramData\SpaceEngineersDedicated\Esemania"`
4. OK, then `gpupdate /force` in an admin PowerShell.

Stop takes about 30-90 seconds, well inside Proxmox's shutdown timeout.

This only saves a server the boot task started. A server you start by hand
from a signed-in PowerShell belongs to that sign-in, and Windows ends it at
sign-out, before shutdown scripts run (the log then shows `[Stop] not
running`). Nothing breaks; you just lose what happened since the last
autosave. Reboot once afterwards, or start it with
`Start-ScheduledTask 'SE server start'` instead of by hand.

## Day to day

- **Check:** `se-server.ps1 -Action Check -InstancePath <folder>` shows the
  installed vs latest build, whether the server answers, and whether the
  Remote API accepts the key (`remote API: ok`).
- **Save now:** `se-server.ps1 -Action Save -InstancePath <folder>`.
- **Change config or mods:** `se-server.ps1 -Action Stop -InstancePath <folder>`, edit and save in
  the GUI (do not start the server from the GUI), then
  `Start-ScheduledTask 'SE server start'` (so it still saves at shutdown;
  see above). The log shows when it is up.
- **Update now:** `se-server.ps1 -Action Update`. Add `-Validate` to have
  steamcmd verify every file, or `-Force` to reinstall and restart anyway.
- **Log:** `C:\seserver\se-server.log` (steamcmd output included).
