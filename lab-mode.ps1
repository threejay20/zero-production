# Zero_Production lab control.
#
# MUST BE DOT SOURCED, meaning run with a lone dot in front:
#
#     . .\lab-mode.ps1
#
# Without the dot, PowerShell runs this in its own little world, creates the
# functions there, and throws them away when it finishes. You then get "the term
# Start-LabMode is not recognized" and no clue why. Making this a proper module
# so the dot is unnecessary is still outstanding.

$LabApps   = 'Spotify','Discord','steam','steamwebhelper','Loom','Acrobat','EpicGamesLauncher'
$VBox      = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
$LabVMs    = 'zp-cp-1','zp-w-1'
$MinFreeGB = 4.5

# Where etcd backups land on this laptop. Deliberately OUTSIDE the repository.
# A snapshot contains every secret in the cluster, including the key that
# unlocks every sealed file in git. Git keeps everything forever, so one
# accidental commit would put the certificate authority's private key into the
# repository history permanently and no amount of deleting would fix it.
$BackupDir  = 'C:\Users\3Jay\dev\_lab-backups\etcd'
$BackupKeep = 7
$CpNode     = 'zp-cp-1'

function Get-AvailGB {
    [math]::Round((Get-Counter '\Memory\Available MBytes').CounterSamples.CookedValue/1024, 2)
}

function Get-LabVMState {
    param([string]$Name)
    $info = & $VBox showvminfo $Name --machinereadable 2>$null
    if (-not $info) { return 'unknown' }
    $line = $info | Select-String '^VMState='
    if (-not $line) { return 'unknown' }
    ($line -split '=')[1].Trim('"')
}

function Start-LabMode {
    Write-Host "Available before: $(Get-AvailGB) GB"

    # Ask politely first. Let each app save state and exit on its own terms.
    Get-Process -Name $LabApps -ErrorAction SilentlyContinue |
        ForEach-Object { $null = $_.CloseMainWindow() }
    Start-Sleep -Seconds 6

    # Then insist, for anything that ignored the request.
    Get-Process -Name $LabApps -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 4

    $avail = Get-AvailGB
    Write-Host "Available after:  $avail GB"

    if ($avail -lt $MinFreeGB) {
        Write-Warning "Only $avail GB available, need $MinFreeGB GB. Not starting VMs."
        Write-Host "The list below is what to close. Note that this script will not"
        Write-Host "force-close a browser or an editor, because that loses your work."
        Get-Process | Group-Object Name |
            Select-Object Name, Count,
                @{n='RAM_MB';e={[math]::Round((($_.Group|Measure-Object WS -Sum).Sum)/1MB,0)}} |
            Sort-Object RAM_MB -Descending | Select-Object -First 8 | Format-Table
        return
    }

    foreach ($vm in $LabVMs) { & $VBox startvm $vm --type headless }
}

function Backup-LabEtcd {
    <#
    Takes an etcd snapshot on the control plane node, copies it to this laptop,
    and checks it arrived intact.

    WHY THIS RUNS AT SHUTDOWN RATHER THAN ON A TIMER.

    K3s takes snapshots every twelve hours by default. That assumes a cluster
    which runs continuously. This one runs in bursts and is switched off between
    sessions, so the timer produced a backup only on the random days the lab
    happened to be up at midnight or noon UTC. Four backups in seven weeks.

    Worse, midnight and noon UTC are eight in the morning and eight at night
    local time, which is exactly when work happens. On 2026-09-15 the scheduled
    snapshot started at 00:00:02 and fourteen seconds later etcd was too slow to
    renew its leases and the control plane shut itself down. The snapshot died
    in the same contention, leaving a zero byte .part file that sat there for six
    weeks looking like a backup.

    Shutdown is the one moment when nothing else is happening, because the work
    has stopped. Measured 2026-10-30 on an idle cluster: about one second.
    #>
    param([string]$Node = $CpNode)

    if ((Get-LabVMState $Node) -ne 'running') {
        Write-Warning "$Node is not running, so there is nothing to back up. Skipping."
        return $false
    }

    New-Item -ItemType Directory -Force $BackupDir | Out-Null

    # ONE WORD OVER SSH, NOT A PARAGRAPH.
    #
    # The first version sent the whole bash sequence as an ssh argument and it
    # failed, because an argument containing double quotes does not reliably
    # survive PowerShell handing it to a native program. That was the fourth
    # quoting failure in this project. The script now lives on the node as a
    # file, deployed by Deploy-LabScripts, and there is nothing left to mangle.
    Write-Host "Taking etcd snapshot on $Node..."
    $out = ssh $Node 'bash ~/bin/zp-etcd-backup.sh' 2>&1 | Select-Object -Last 1

    if (-not $out -or "$out" -notmatch '^\S+\s+[0-9a-f]{64}$') {
        Write-Warning "Snapshot failed or returned something unexpected:"
        Write-Warning "  $out"
        Write-Warning "If it says 'No such file', run Deploy-LabScripts first."
        Write-Warning "The lab will still shut down. Investigate before relying on backups."
        return $false
    }

    $parts      = "$out".Split(' ')
    $snapName   = $parts[0]
    $remoteHash = $parts[1]
    $dest       = Join-Path $BackupDir $snapName

    Write-Host "Copying $snapName to the laptop..."
    scp "${Node}:/tmp/$snapName" $dest | Out-Null
    ssh $Node "rm -f /tmp/$snapName" | Out-Null

    if (-not (Test-Path $dest)) {
        Write-Warning "The copy did not arrive at $dest. Backup NOT taken."
        return $false
    }

    # The check that matters. A backup nobody verified is a zero byte file
    # waiting to be discovered during a rebuild.
    $localHash = (Get-FileHash -Algorithm SHA256 $dest).Hash.ToLower()
    if ($localHash -ne $remoteHash) {
        Write-Warning "FINGERPRINTS DO NOT MATCH. The copy is corrupt."
        Write-Warning "  node:   $remoteHash"
        Write-Warning "  laptop: $localHash"
        Remove-Item $dest -Force
        return $false
    }

    $sizeMB = [math]::Round((Get-Item $dest).Length / 1MB, 1)
    Write-Host "Backup verified: $snapName  ($sizeMB MB)" -ForegroundColor Green

    # Keep the most recent few and delete the rest. These are 17 MB each and the
    # contents barely change, because the only irreplaceable things inside are
    # three private keys that were created in September and have not moved since.
    $old = Get-ChildItem $BackupDir -File | Sort-Object LastWriteTime -Descending |
           Select-Object -Skip $BackupKeep
    if ($old) {
        $old | Remove-Item -Force
        Write-Host "Removed $($old.Count) older backup(s), keeping the newest $BackupKeep."
    }

    return $true
}

function Stop-LabMode {
    <#
    Backs up, then shuts both machines down, then says plainly what happened.

    The old version sent a power button press to every machine whether it was
    running or not, waited a fixed twenty seconds whether that was enough or not,
    and then printed nothing at all when it worked. Silence meaning success is
    indistinguishable from silence meaning the command never ran.
    #>
    param([switch]$SkipBackup)

    if (-not $SkipBackup) {
        $null = Backup-LabEtcd
    } else {
        Write-Host "Backup skipped at your request."
    }

    # Only press the button on machines that are actually running, so running
    # this twice is harmless.
    $running = @($LabVMs | Where-Object { (Get-LabVMState $_) -eq 'running' })
    if ($running.Count -eq 0) {
        Write-Host "Both machines are already off."
    } else {
        foreach ($vm in $running) {
            Write-Host "Shutting down $vm..."
            & $VBox controlvm $vm acpipowerbutton 2>$null
        }
    }

    # Wait until they are actually off rather than guessing at a duration.
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        $still = @($LabVMs | Where-Object { (Get-LabVMState $_) -eq 'running' })
        if ($still.Count -eq 0) { break }
        Start-Sleep -Seconds 3
    }

    $still = @($LabVMs | Where-Object { (Get-LabVMState $_) -eq 'running' })
    if ($still.Count -eq 0) {
        Write-Host "Both machines are off." -ForegroundColor Green
    } else {
        Write-Warning "Still running after 90 seconds: $($still -join ', ')"
        Write-Warning "Check the machine directly before forcing it off, because a"
        Write-Warning "hard power off while etcd is writing is how databases break."
    }

    Write-Host "Available: $(Get-AvailGB) GB"
}

function Deploy-LabScripts {
    <#
    Copies the repository's node scripts onto the nodes.

    This exists because of a gap found on 2026-09-30: the chaos scripts reached
    zp-cp-1 by a manual scp that nothing recorded anywhere. They are in git, so
    they survive, but after a rebuild they would simply be absent and nobody
    would know until a chaos test was wanted.

    A script that only exists on a machine by hand is not reproducible, however
    carefully it was written.

    Run this after changing anything under scripts/, and as a step in the
    rebuild runbook.
    #>
    param([string[]]$Nodes = @('zp-cp-1','zp-w-1'))

    $repo = Split-Path -Parent $PSCommandPath
    if (-not $repo) { $repo = 'C:\Users\3Jay\dev\zero-production' }

    $files = @(
        "$repo\scripts\backup\zp-etcd-backup.sh",
        "$repo\scripts\chaos\fault-01-network-policy.sh",
        "$repo\scripts\chaos\fault-02-crashloop.sh"
    ) | Where-Object { Test-Path $_ }

    foreach ($node in $Nodes) {
        if ((Get-LabVMState $node) -ne 'running') {
            Write-Warning "$node is not running, skipping."
            continue
        }
        ssh $node 'mkdir -p ~/bin ~/chaos' | Out-Null
        foreach ($f in $files) {
            $name = Split-Path -Leaf $f
            $dest = if ($name -like 'fault-*') { "~/chaos/" } else { "~/bin/" }
            scp $f "${node}:$dest" | Out-Null
            Write-Host "  $node  $dest$name"
        }
        ssh $node 'chmod +x ~/bin/*.sh ~/chaos/*.sh 2>/dev/null; true' | Out-Null
    }
    Write-Host "Scripts deployed." -ForegroundColor Green
}

function Get-LabBackups {
    # What backups exist, newest first. Worth glancing at occasionally, because
    # the whole point of this exercise was discovering a failed backup nobody
    # had looked at for six weeks.
    if (-not (Test-Path $BackupDir)) { Write-Host "No backups yet."; return }
    Get-ChildItem $BackupDir -File | Sort-Object LastWriteTime -Descending |
        Select-Object Name,
            @{n='MB';e={[math]::Round($_.Length/1MB,1)}},
            @{n='Taken';e={$_.LastWriteTime}} |
        Format-Table -AutoSize
}

if ($MyInvocation.InvocationName -ne '.') {
    Write-Warning "This script was run, not dot sourced, so the functions will"
    Write-Warning "vanish when it finishes. Run it like this instead:"
    Write-Warning "    . .\lab-mode.ps1"
}
