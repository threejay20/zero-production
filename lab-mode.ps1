$LabApps   = 'Spotify','Discord','steam','steamwebhelper','Loom','Acrobat','EpicGamesLauncher'
$VBox      = 'C:\Program Files\Oracle\VirtualBox\VBoxManage.exe'
$LabVMs    = 'zp-cp-1','zp-w-1'
$MinFreeGB = 4.5

function Get-AvailGB {
    [math]::Round((Get-Counter '\Memory\Available MBytes').CounterSamples.CookedValue/1024, 2)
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
        Get-Process | Group-Object Name |
            Select-Object Name, Count,
                @{n='RAM_MB';e={[math]::Round((($_.Group|Measure-Object WS -Sum).Sum)/1MB,0)}} |
            Sort-Object RAM_MB -Descending | Select-Object -First 8 | Format-Table
        return
    }

    foreach ($vm in $LabVMs) { & $VBox startvm $vm --type headless }
}

function Stop-LabMode {
    foreach ($vm in $LabVMs) { & $VBox controlvm $vm acpipowerbutton }
    Start-Sleep -Seconds 20
    & $VBox list runningvms
    Write-Host "Available: $(Get-AvailGB) GB"
}