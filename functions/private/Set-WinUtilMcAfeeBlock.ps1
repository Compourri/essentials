function Set-WinUtilMcAfeeBlock {
    <#

    .SYNOPSIS
        Removes McAfee extras that arrive bundled with other software and stops them coming back

    .DESCRIPTION
        Uninstalls WebAdvisor and Security Scan Plus with their own uninstallers and removes the McAfee Store app.
        A full McAfee antivirus is never switched off: McAfee's own removal tool is opened so the user decides.

    .PARAMETER Undo
        Removes the block, including anything left by older versions of this tweak

    .PARAMETER SoftwareRoot
        The registry root to work in. Only changed by tests.

    .EXAMPLE
        Set-WinUtilMcAfeeBlock

    .EXAMPLE
        Set-WinUtilMcAfeeBlock -Undo

    #>
    param(
        [switch]$Undo,
        [string]$SoftwareRoot = 'HKLM:\SOFTWARE'
    )

    $uninstallRoots = @(
        "$SoftwareRoot\Microsoft\Windows\CurrentVersion\Uninstall",
        "$SoftwareRoot\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    )
    # McAfee's bundled installers check this entry and stop when it exists.
    $webAdvisorId = '{35ED3F83-4BDC-4c44-8EC6-6A8301C7413A}'
    $webAdvisorKey = "$($uninstallRoots[1])\$webAdvisorId"
    $markerName = 'EssentialsBlock'

    $ifeoRoot = "$SoftwareRoot\Microsoft\Windows NT\CurrentVersion\Image File Execution Options"
    $backupRoot = "$SoftwareRoot\Essentials\McAfeeBlock"
    $blockDebugger = 'C:\Windows\System32\systray.exe'

    # The index is the backup key name. Older versions locked all five folders, so keep the order.
    $folders = @(
        "$env:ProgramFiles\McAfee",
        "$env:ProgramFiles\McAfee Security Scan",
        "$env:ProgramData\McAfee",
        "${env:ProgramFiles(x86)}\McAfee",
        "${env:ProgramFiles(x86)}\McAfee Security Scan"
    )

    # Release locked folders first: a locked folder also gets in the way of McAfee's uninstallers.
    for ($i = 0; $i -lt $folders.Count; $i++) {
        $saved = Get-ItemProperty -Path "$backupRoot\Stubs\$i" -ErrorAction SilentlyContinue
        if (-not $saved) { continue }
        if ($saved.AddedDeny -ne 0 -and (Test-Path -LiteralPath $folders[$i])) {
            icacls $folders[$i] /remove:d "*S-1-1-0" | Out-Null
        }
        if ($saved.DirExisted -eq 0 -and (Test-Path -LiteralPath $folders[$i]) -and
            -not (Get-ChildItem -LiteralPath $folders[$i] -Force)) {
            Remove-Item -LiteralPath $folders[$i] -Force
        }
        Remove-Item -Path "$backupRoot\Stubs\$i" -Recurse -Force
    }

    # Restore blocked program names, including the ones only older versions used.
    foreach ($backup in @(Get-ChildItem -Path "$backupRoot\IFEO" -ErrorAction SilentlyContinue)) {
        $ifeoKey = "$ifeoRoot\$($backup.PSChildName)"
        $priorDebugger = $backup.GetValue('PriorDebugger')
        if ($priorDebugger) {
            New-ItemProperty -Path $ifeoKey -Name 'Debugger' -Value $priorDebugger -PropertyType String -Force | Out-Null
        } elseif (Test-Path -Path $ifeoKey) {
            Remove-ItemProperty -Path $ifeoKey -Name 'Debugger' -ErrorAction SilentlyContinue
            $key = Get-Item -Path $ifeoKey
            if ($backup.GetValue('KeyExisted') -eq 0 -and $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) {
                Remove-Item -Path $ifeoKey -Force
            }
        }
        Remove-Item -Path $backup.PSPath -Recurse -Force
    }

    if ((Get-ItemProperty -Path $webAdvisorKey -ErrorAction SilentlyContinue).$markerName -eq 1) {
        Remove-Item -Path $webAdvisorKey -Recurse -Force
    }
    Remove-Item -Path $backupRoot -Recurse -Force -ErrorAction SilentlyContinue

    if ($Undo) {
        Write-Host "McAfee block removed."
        return
    }

    $getProducts = {
        Get-ItemProperty -Path ($uninstallRoots | ForEach-Object { "$_\*" }) -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like '*McAfee*' -or $_.Publisher -like '*McAfee*' }
    }
    $isWebAdvisor = { $args[0].DisplayName -match 'WebAdvisor|SiteAdvisor' }
    $isSecurityScan = { $args[0].DisplayName -match 'Security Scan' }

    foreach ($product in @(& $getProducts)) {
        if (& $isWebAdvisor $product) {
            $arguments = '/s'
        } elseif (& $isSecurityScan $product) {
            $arguments = '/S /inner'
        } else {
            continue
        }

        Write-Host "Uninstalling $($product.DisplayName)..."
        if ($product.UninstallString -notmatch '^\s*"?(?<path>.+?\.exe)') { continue }
        try {
            $process = Start-Process -FilePath $Matches.path -ArgumentList $arguments -WindowStyle Hidden -PassThru -ErrorAction Stop
            [void]$process.WaitForExit(120000)
            # Some uninstallers hand over to a copy of themselves, so wait for the entry to go.
            for ($wait = 0; $wait -lt 30 -and (Test-Path -LiteralPath $product.PSPath); $wait++) {
                Start-Sleep -Seconds 1
            }
        } catch {
            Write-WinUtilLog -Level "WARN" -Component "Tweaks" -Message "Could not start the uninstaller for $($product.DisplayName): $($_.Exception.Message)"
        }
    }

    $remaining = @(& $getProducts)
    $failed = @($remaining | Where-Object { (& $isWebAdvisor $_) -or (& $isSecurityScan $_) })
    $antivirus = @($remaining | Where-Object { -not (& $isWebAdvisor $_) -and -not (& $isSecurityScan $_) })

    # The Store app is the front end of the full antivirus, so leave it while that is installed.
    if ($antivirus.Count -eq 0) {
        Remove-WinUtilAPPX -Name "McAfee"
        Remove-WinUtilProvisionedAPPX -PackageList @("McAfee")
    }

    if (-not (Test-Path -LiteralPath $webAdvisorKey)) {
        # Without a DisplayName the entry stays out of the installed apps list.
        New-Item -Path $webAdvisorKey -Value 'Blocked by Essentials' -Force | Out-Null
        New-ItemProperty -Path $webAdvisorKey -Name $markerName -Value 1 -PropertyType DWord -Force | Out-Null
    }

    $ifeoKey = "$ifeoRoot\saBSI.exe"
    $ifeoBackup = "$backupRoot\IFEO\saBSI.exe"
    $ifeoExisted = Test-Path -Path $ifeoKey
    $priorDebugger = (Get-ItemProperty -Path $ifeoKey -ErrorAction SilentlyContinue).Debugger
    New-Item -Path $ifeoBackup -Force | Out-Null
    New-ItemProperty -Path $ifeoBackup -Name 'KeyExisted' -Value ([int]$ifeoExisted) -PropertyType DWord -Force | Out-Null
    if ($priorDebugger) {
        New-ItemProperty -Path $ifeoBackup -Name 'PriorDebugger' -Value $priorDebugger -PropertyType String -Force | Out-Null
    }
    if (-not $ifeoExisted) { New-Item -Path $ifeoKey -Force | Out-Null }
    New-ItemProperty -Path $ifeoKey -Name 'Debugger' -Value $blockDebugger -PropertyType String -Force | Out-Null

    # Security Scan Plus has a folder of its own, so locking it cannot affect other McAfee products.
    foreach ($i in 1, 4) {
        $existed = Test-Path -LiteralPath $folders[$i]
        if ($existed -and (Get-ChildItem -LiteralPath $folders[$i] -Force)) { continue }
        if (-not $existed) { New-Item -Path $folders[$i] -ItemType Directory -Force | Out-Null }
        $stubKey = "$backupRoot\Stubs\$i"
        New-Item -Path $stubKey -Force | Out-Null
        New-ItemProperty -Path $stubKey -Name 'DirExisted' -Value ([int]$existed) -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $stubKey -Name 'AddedDeny' -Value 1 -PropertyType DWord -Force | Out-Null
        icacls $folders[$i] /deny "*S-1-1-0:(W)" | Out-Null
    }

    foreach ($product in $failed) {
        Write-WinUtilLog -Level "ERROR" -Component "Tweaks" -Message "$($product.DisplayName) could not be removed. Uninstall it from Settings > Apps, then run this tweak again."
    }

    if ($antivirus.Count -gt 0) {
        $names = ($antivirus.DisplayName | Sort-Object -Unique) -join ', '
        Write-WinUtilLog -Level "WARN" -Component "Tweaks" -Message "Still installed and left working: $names. To remove it, follow the steps in McAfee's removal tool and restart."
        try {
            $toolPath = Join-Path ([System.IO.Path]::GetTempPath()) "MCPR.exe"
            Invoke-WebRequest -Uri "https://download.mcafee.com/molbin/iss-loc/SupportTools/MCPR/MCPR.exe" -OutFile $toolPath -UseBasicParsing -TimeoutSec 300 -ErrorAction Stop
            $signature = Get-AuthenticodeSignature -LiteralPath $toolPath
            if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O="?McAfee') {
                throw "the download is not signed by McAfee"
            }
            Start-Process -FilePath $toolPath -ErrorAction Stop
        } catch {
            Write-WinUtilLog -Level "WARN" -Component "Tweaks" -Message "Could not open McAfee's removal tool: $($_.Exception.Message)"
        }
    } elseif ((Get-MpComputerStatus -ErrorAction SilentlyContinue).AntivirusEnabled -eq $false) {
        Write-WinUtilLog -Level "WARN" -Component "Tweaks" -Message "Microsoft Defender is off. If you have no other antivirus, restart and check Windows Security."
    }

    if ($failed.Count -eq 0) {
        Write-Host "McAfee extras are removed and blocked."
    }
}
