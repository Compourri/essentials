#===========================================================================
# Tests - McAfee Block Tweak
#===========================================================================

BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    . (Join-Path $script:repoRoot "functions\private\Set-WinUtilMcAfeeBlock.ps1")

    function Write-WinUtilLog { param($Message, $Level, $Component) }
    function Remove-WinUtilAPPX { param($Name) }
    function Remove-WinUtilProvisionedAPPX { param($PackageList) }
    if (-not (Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue)) {
        function Get-MpComputerStatus { param() }
    }

    $script:originalFolders = @{
        ProgramFiles        = $env:ProgramFiles
        'ProgramFiles(x86)' = ${env:ProgramFiles(x86)}
        ProgramData         = $env:ProgramData
    }
    $script:root = "TestRegistry:\SOFTWARE"
    $script:uninstall = "$script:root\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    $script:webAdvisorKey = "$script:uninstall\{35ED3F83-4BDC-4c44-8EC6-6A8301C7413A}"
    $script:ifeoKey = "$script:root\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\saBSI.exe"

    function Add-Product {
        param($Key, $Name, $UninstallString)
        New-Item -Path $Key -Force | Out-Null
        New-ItemProperty -Path $Key -Name DisplayName -Value $Name | Out-Null
        New-ItemProperty -Path $Key -Name UninstallString -Value $UninstallString | Out-Null
    }
}

Describe "Set-WinUtilMcAfeeBlock" {
    BeforeEach {
        foreach ($name in $script:originalFolders.Keys) {
            Set-Item -LiteralPath "Env:$name" -Value (Join-Path $TestDrive ($name -replace '\W'))
        }
        Mock Write-Host { }
        Mock Start-Sleep { }
        Mock Write-WinUtilLog { }
        Mock Remove-WinUtilAPPX { }
        Mock Remove-WinUtilProvisionedAPPX { }
        Mock Invoke-WebRequest { }
        Mock Get-MpComputerStatus { [pscustomobject]@{ AntivirusEnabled = $true } }
        $script:uninstallWorks = $true
        Mock Start-Process {
            if ($script:uninstallWorks) { Remove-Item -Path "$script:uninstall\*" -Recurse -Force }
            $process = [pscustomobject]@{ }
            $process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { param($Timeout) $true } -PassThru
        }
    }

    AfterEach {
        Set-WinUtilMcAfeeBlock -Undo -SoftwareRoot $script:root
        Remove-Item -Path $script:root -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($name in $script:originalFolders.Keys) {
            Set-Item -LiteralPath "Env:$name" -Value $script:originalFolders[$name]
        }
    }

    It "uninstalls WebAdvisor with its own silent option and blocks it" {
        Add-Product $script:webAdvisorKey 'WebAdvisor by McAfee' 'C:\Program Files\McAfee\WebAdvisor\Uninstaller.exe'

        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'C:\Program Files\McAfee\WebAdvisor\Uninstaller.exe' -and $ArgumentList -eq '/s'
        }
        $block = Get-ItemProperty -Path $script:webAdvisorKey
        $block.EssentialsBlock | Should -Be 1
        $block.DisplayName | Should -BeNullOrEmpty
        (Get-ItemProperty -Path $script:ifeoKey).Debugger | Should -Match 'systray\.exe$'
        Should -Not -Invoke Write-WinUtilLog -ParameterFilter { $Level -eq 'ERROR' }
    }

    It "reports an uninstall that did not work and keeps the real entry" {
        $script:uninstallWorks = $false
        Add-Product $script:webAdvisorKey 'WebAdvisor by McAfee' 'C:\Program Files\McAfee\WebAdvisor\Uninstaller.exe'

        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root

        Should -Invoke Write-WinUtilLog -Times 1 -Exactly -ParameterFilter { $Level -eq 'ERROR' -and $Message -like 'WebAdvisor by McAfee*' }
        Should -Not -Invoke Write-Host -ParameterFilter { $Object -like '*removed and blocked*' }
        (Get-ItemProperty -Path $script:webAdvisorKey).DisplayName | Should -Be 'WebAdvisor by McAfee'
    }

    It "leaves a full antivirus and its Store app alone, and rejects an unsigned removal tool" {
        Add-Product "$script:uninstall\MSC" 'McAfee LiveSafe' 'C:\Program Files\McAfee\MSC\mcuihost.exe /uninstall'
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null } }

        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root

        Should -Not -Invoke Start-Process
        Should -Not -Invoke Remove-WinUtilAPPX
        Should -Invoke Write-WinUtilLog -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*McAfee LiveSafe*' }
        Test-Path "$script:uninstall\MSC" | Should -BeTrue
    }

    It "restores a debugger that was already set when undone, even after applying twice" {
        New-Item -Path $script:ifeoKey -Force | Out-Null
        New-ItemProperty -Path $script:ifeoKey -Name Debugger -Value 'C:\mine.exe' | Out-Null

        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root
        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root
        Set-WinUtilMcAfeeBlock -Undo -SoftwareRoot $script:root

        (Get-ItemProperty -Path $script:ifeoKey).Debugger | Should -Be 'C:\mine.exe'
        Test-Path $script:webAdvisorKey | Should -BeFalse
        Test-Path "$script:root\Essentials\McAfeeBlock" | Should -BeFalse
        Test-Path "$env:ProgramFiles\McAfee Security Scan" | Should -BeFalse
    }

    It "cleans up program names and folders blocked by older versions" {
        $oldName = 'McAfeeSetup.exe'
        $oldIfeo = (Split-Path $script:ifeoKey) + "\$oldName"
        New-Item -Path $oldIfeo -Force | Out-Null
        New-ItemProperty -Path $oldIfeo -Name Debugger -Value 'C:\Windows\System32\systray.exe' | Out-Null
        New-Item -Path "$script:root\Essentials\McAfeeBlock\IFEO\$oldName" -Force | Out-Null
        New-ItemProperty -Path "$script:root\Essentials\McAfeeBlock\IFEO\$oldName" -Name KeyExisted -Value 0 -PropertyType DWord | Out-Null
        New-Item -Path "$env:ProgramFiles\McAfee" -ItemType Directory -Force | Out-Null
        New-Item -Path "$script:root\Essentials\McAfeeBlock\Stubs\0" -Force | Out-Null
        New-ItemProperty -Path "$script:root\Essentials\McAfeeBlock\Stubs\0" -Name DirExisted -Value 0 -PropertyType DWord | Out-Null
        New-ItemProperty -Path "$script:root\Essentials\McAfeeBlock\Stubs\0" -Name AddedDeny -Value 1 -PropertyType DWord | Out-Null

        Set-WinUtilMcAfeeBlock -SoftwareRoot $script:root

        Test-Path $oldIfeo | Should -BeFalse
        Test-Path "$env:ProgramFiles\McAfee" | Should -BeFalse
    }

    It "is an opt-in tweak" {
        $presets = Get-Content -Path (Join-Path $script:repoRoot "config\preset.json") -Raw
        $presets | Should -Not -Match 'WPFTweaksMcAfeeBlock'
    }
}
