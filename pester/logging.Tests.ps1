#===========================================================================
# Tests - WinUtil Logging

BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

    . (Join-Path $script:repoRoot "functions\private\Write-WinUtilLog.ps1")
    . (Join-Path $script:repoRoot "functions\private\Write-WinUtilErrorRecord.ps1")
    . (Join-Path $script:repoRoot "functions\private\Write-WinUtilJobBanner.ps1")
    . (Join-Path $script:repoRoot "functions\private\Write-WinUtilConsoleProgress.ps1")
    . (Join-Path $script:repoRoot "functions\private\Measure-WinUtilStep.ps1")
}

Describe "Write-WinUtilLog" {
    BeforeEach {
        $script:testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "winutil-logging-$([guid]::NewGuid())"
        New-Item -Path $script:testRoot -ItemType Directory -Force | Out-Null
        Remove-Variable -Name WinUtilLogState -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilLogFallbackLock -Scope Script -ErrorAction SilentlyContinue
        Mock Write-WinUtilHost { }
    }

    AfterEach {
        # The writer holds the file open, so release it before the temporary folder is removed
        Close-WinUtilLog
        Remove-Variable -Name sync -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilLogState -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilLogFallbackLock -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilIsJobWorker -Scope Global -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilJobErrorCount -Scope Global -ErrorAction SilentlyContinue
        Remove-Item -Path $script:testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "writes to the active timestamped session log under logs" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            winutildir = $script:testRoot
            logPath = $logPath
        })

        Write-WinUtilLog -Component "Test" -Message "same session log"

        Test-Path -Path $logPath | Should -BeTrue
        Test-Path -Path (Join-Path $script:testRoot "winutil.log") | Should -BeFalse
        Get-Content -Path $logPath -Raw | Should -Match "\[INFO\] \[Test\] same session log"
    }

    It "writes INFO silently without touching the terminal" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Component "Test" -Message "silent entry"

        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
        Get-Content -Path $logPath -Raw | Should -Match "\[INFO\] \[Test\] silent entry"
    }

    It "echoes WARN to the terminal while also writing the session log" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Level "WARN" -Component "Test" -Message "visible warning"

        Get-Content -Path $logPath -Raw | Should -Match "\[WARN\] \[Test\] visible warning"
        Should -Invoke Write-WinUtilHost -Times 1 -Exactly -ParameterFilter {
            $Object -match "\[WARN\] \[Test\] visible warning"
        }
    }

    It "does not echo a record the console already showed" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Level "WARN" -Component "Test" -Message "already shown" -FileOnly

        Get-Content -Path $logPath -Raw | Should -Match "\[WARN\] \[Test\] already shown"
        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
    }

    It "keeps diagnostic entries out of the terminal" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            IsLocalCompile = $true
            logPath = $logPath
        })

        Write-WinUtilLog -Level "DEBUG" -Component "UI" -Message "timing detail"

        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
        Get-Content -Path $logPath -Raw | Should -Match "\[DEBUG\] \[UI\] timing detail"
    }

    It "echoes diagnostic entries when ESSENTIALS_DEBUG is set" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            IsLocalCompile = $true
            logPath = $logPath
        })

        $previousDebugFlag = $env:ESSENTIALS_DEBUG
        try {
            $env:ESSENTIALS_DEBUG = "1"
            Write-WinUtilLog -Level "DEBUG" -Component "UI" -Message "timing detail"
        } finally {
            if ($null -eq $previousDebugFlag) {
                Remove-Item Env:\ESSENTIALS_DEBUG -ErrorAction SilentlyContinue
            } else {
                $env:ESSENTIALS_DEBUG = $previousDebugFlag
            }
        }

        Should -Invoke Write-WinUtilHost -Times 1 -Exactly -ParameterFilter {
            $Object -match "\[DEBUG\] \[UI\] timing detail"
        }
        Get-Content -Path $logPath -Raw | Should -Match "\[DEBUG\] \[UI\] timing detail"
    }

    It "keeps the session log readable while it is open" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Component "Test" -Message "first entry"

        Get-Content -Path $logPath -Raw | Should -Match "first entry"
        Test-Path -Path $logPath | Should -BeTrue
    }

    It "releases the file when closed and appends to it if a later entry arrives" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Component "Test" -Message "before close"
        Close-WinUtilLog

        $stream = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $stream.Dispose()

        Write-WinUtilLog -Component "Test" -Message "after close"

        $content = Get-Content -Path $logPath -Raw
        $content | Should -Match "before close"
        $content | Should -Match "after close"
    }

    It "marks the session log as UTF-8 only once, even after reopening it" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })

        Write-WinUtilLog -Component "Test" -Message "first entry"
        Close-WinUtilLog
        Write-WinUtilLog -Component "Test" -Message "second entry"
        Close-WinUtilLog

        $bytes = [System.IO.File]::ReadAllBytes($logPath)
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        @([regex]::Matches($text, [string][char]0xFEFF)).Count | Should -Be 1
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeTrue
    }

    It "writes entries produced concurrently by several threads" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            winutildir = $script:testRoot
            logPath = $logPath
        })

        $logFunction = Get-Content -Path (Join-Path $script:repoRoot "functions\private\Write-WinUtilLog.ps1") -Raw
        $initialSessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $initialSessionState.Variables.Add(
            (New-Object System.Management.Automation.Runspaces.SessionStateVariableEntry -ArgumentList "sync", $script:sync, $null)
        )
        $pool = [runspacefactory]::CreateRunspacePool(1, 4, $initialSessionState, $Host)
        $pool.Open()

        try {
            $handles = foreach ($index in 1..12) {
                $shell = [powershell]::Create()
                $shell.RunspacePool = $pool
                [void]$shell.AddScript($logFunction)
                [void]$shell.AddScript("Write-WinUtilLog -Component 'Test' -Message 'entry $index'")
                [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
            }

            foreach ($item in $handles) {
                $item.Shell.EndInvoke($item.Handle)
                $item.Shell.Dispose()
            }
        } finally {
            $pool.Close()
            $pool.Dispose()
        }

        $content = Get-Content -Path $logPath
        foreach ($index in 1..12) {
            @($content | Where-Object { $_ -match "\[Test\] entry $index$" }).Count | Should -Be 1
        }
    }

    It "creates one fallback log under logs when only winutildir is available" {
        $script:sync = [hashtable]::Synchronized(@{
            winutildir = $script:testRoot
        })

        Write-WinUtilLog -Component "Test" -Message "first fallback entry"
        Write-WinUtilLog -Component "Test" -Message "second fallback entry"

        $logFiles = @(Get-ChildItem -Path (Join-Path $script:testRoot "logs") -Filter "essentials_*.log")
        $logFiles.Count | Should -Be 1
        Test-Path -Path (Join-Path $script:testRoot "winutil.log") | Should -BeFalse

        $content = Get-Content -Path $logFiles[0].FullName -Raw
        $content | Should -Match "first fallback entry"
        $content | Should -Match "second fallback entry"
    }

    It "still shows the entry when the log file cannot be opened" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        New-Item -Path (Split-Path -Path $logPath -Parent) -ItemType Directory -Force | Out-Null
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })
        Mock Write-Warning { }

        # Another process holds the file exclusively, so the writer cannot be opened
        $exclusive = [System.IO.File]::Open($logPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            Write-WinUtilLog -Level "WARN" -Component "Test" -Message "locked file fallback"
        } finally {
            $exclusive.Dispose()
        }

        Should -Invoke -CommandName Write-WinUtilHost -Times 1 -Exactly -ParameterFilter {
            $Object -match "\[WARN\] \[Test\] locked file fallback"
        }
        Should -Invoke -CommandName Write-Warning -Times 0 -Exactly
    }

    It "keeps INFO out of the terminal when the log file cannot be opened" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        New-Item -Path (Split-Path -Path $logPath -Parent) -ItemType Directory -Force | Out-Null
        $script:sync = [hashtable]::Synchronized(@{
            logPath = $logPath
        })
        Mock Write-Warning { }

        $exclusive = [System.IO.File]::Open($logPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            Write-WinUtilLog -Component "Test" -Message "locked file silent"
        } finally {
            $exclusive.Dispose()
        }

        Should -Invoke -CommandName Write-WinUtilHost -Times 0 -Exactly
        Should -Invoke -CommandName Write-Warning -Times 0 -Exactly
    }

    It "counts headline errors in the logging runspace whether or not it is a job worker" {
        $script:sync = [hashtable]::Synchronized(@{
            winutildir = $script:testRoot
            LoggedErrors = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
        })
        $global:WinUtilIsJobWorker = $true
        $global:WinUtilJobErrorCount = 0

        Write-WinUtilLog -Level "ERROR" -Component "Test" -Message "job error"
        Write-WinUtilLog -Level "ERROR" -Detail -Component "Test" -Message "error detail"
        $global:WinUtilIsJobWorker = $false
        Write-WinUtilLog -Level "ERROR" -Component "UI" -Message "toggle error"

        $global:WinUtilJobErrorCount | Should -Be 2
        $script:sync.LoggedErrors.Count | Should -Be 2
    }

    It "suppresses debug entries outside a local compile" {
        $logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        $script:sync = [hashtable]::Synchronized(@{
            IsLocalCompile = $false
            logPath = $logPath
        })

        Write-WinUtilLog -Level "DEBUG" -Component "UI" -Message "timing detail"

        Test-Path -Path $logPath | Should -BeFalse
    }

    It "does not record UI timing steps outside a local compile" {
        $script:sync = [hashtable]::Synchronized(@{
            IsLocalCompile = $false
            StepTimings = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
        })
        Mock Write-WinUtilLog { }

        $result = Measure-WinUtilStep -Scope "UI" -Name "parse XAML" -ScriptBlock { 42 }

        $result | Should -Be 42
        $script:sync.StepTimings.Count | Should -Be 0
        Should -Invoke Write-WinUtilLog -Times 0 -Exactly
    }

    It "records local UI timing steps as debug entries" {
        $script:sync = [hashtable]::Synchronized(@{
            IsLocalCompile = $true
            StepTimings = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
        })
        Mock Write-WinUtilLog { }

        Measure-WinUtilStep -Scope "UI" -Name "parse XAML" -ScriptBlock { } | Out-Null

        $script:sync.StepTimings.Count | Should -Be 1
        Should -Invoke Write-WinUtilLog -Times 1 -Exactly -ParameterFilter {
            $Level -eq "DEBUG" -and $Component -eq "UI" -and $Message -like "timing: parse XAML took*"
        }
    }
}

Describe "Collected runspace output" {
    BeforeEach {
        $script:testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "winutil-stream-$([guid]::NewGuid())"
        New-Item -Path $script:testRoot -ItemType Directory -Force | Out-Null
        $script:sync = [hashtable]::Synchronized(@{
            winutildir = $script:testRoot
            logPath = Join-Path $script:testRoot "logs\essentials_2026-07-01_12-00-00.log"
        })
        Mock Write-WinUtilLog { }
        Mock Write-WinUtilHost { }
    }

    AfterEach {
        Close-WinUtilLog
        Remove-Variable -Name sync -Scope Script -ErrorAction SilentlyContinue
        Remove-Item -Path $script:testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "logs redirected Write-Host output and puts it back on the console as it was" {
        $record = @(& { Write-Host "host line" -ForegroundColor Cyan } 6>&1)[0]

        Write-WinUtilStreamRecord -Record $record -Component "Job"

        Should -Invoke Write-WinUtilHost -Times 1 -Exactly -ParameterFilter { $Object -eq "host line" }
        Should -Invoke Write-WinUtilLog -Times 1 -Exactly -ParameterFilter {
            $Message -eq "host line" -and $FileOnly
        }
    }

    It "logs redirected warnings and non-terminating errors" {
        Mock Write-WinUtilErrorRecord { }
        $records = @(& { Write-Warning "careful"; Write-Error "broken" -ErrorAction Continue } 2>&1 3>&1)

        foreach ($record in $records) {
            Write-WinUtilStreamRecord -Record $record -Component "Job"
        }

        Should -Invoke Write-WinUtilLog -Times 1 -Exactly -ParameterFilter {
            $Level -eq "WARN" -and $Message -eq "careful"
        }
        Should -Invoke Write-WinUtilErrorRecord -Times 1 -Exactly -ParameterFilter {
            $ErrorRecord.Exception.Message -eq "broken"
        }
    }

    It "does not show again what the host already displayed" {
        $record = @(& { Write-Host "already displayed" } 6>&1)[0]

        Write-WinUtilStreamRecord -Record $record -Component "UI" -Shown

        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
        Should -Invoke Write-WinUtilLog -Times 1 -Exactly -ParameterFilter {
            $Message -eq "already displayed" -and $FileOnly
        }
    }

    It "ignores ordinary output and blank lines" {
        Write-WinUtilStreamRecord -Record "just output"
        Write-WinUtilStreamRecord -Record ([System.Management.Automation.InformationRecord]::new("", "test"))

        Should -Invoke Write-WinUtilLog -Times 0 -Exactly
        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
    }

    It "moves each record from a runspace that shares the console host into the log once" {
        Mock Write-WinUtilErrorRecord { }
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript('Write-Host "host line"; Write-Warning "careful"; Write-Error "broken"')
            [void]$shell.Invoke()

            Receive-WinUtilStreamOutput -PowerShell $shell -Component "Job"
        } finally {
            $shell.Dispose()
        }

        Should -Invoke Write-WinUtilLog -Times 2 -Exactly
        Should -Invoke Write-WinUtilErrorRecord -Times 1 -Exactly
        # The interface runspace shares the console host, so its Write-Host already appeared there
        Should -Invoke Write-WinUtilHost -Times 0 -Exactly
    }

    It "keeps console-only helpers out of the information stream" {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("boom"),
            "WinUtilTest",
            [System.Management.Automation.ErrorCategory]::NotSpecified,
            $null)

        $records = @(& {
            Write-WinUtilErrorRecord -ErrorRecord $errorRecord -Component "Test"
            Write-WinUtilJobBanner -Message "working"
            Write-WinUtilConsoleProgress -Status "installing" -Percent 10
        } 6>&1)

        @($records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should -Be 0
        Should -Invoke Write-WinUtilHost -Times 6 -Exactly
    }
}

Describe "WinUtil job banner log location" {
    BeforeEach {
        $script:bannerLogPath = Join-Path $TestDrive "Session logs\winutil_2026-07-01_12-00-00.log"
        $script:sync = @{ LogWriterPath = $script:bannerLogPath }
        Mock Write-WinUtilHost { }
    }

    AfterEach {
        Remove-Variable -Name sync, bannerLogPath -Scope Script -ErrorAction SilentlyContinue
    }

    It "shows the open session log as a separate line for <Level>" -ForEach @(
        @{ Level = "WARN" }
        @{ Level = "ERROR" }
    ) {
        Write-WinUtilJobBanner -Message "Install encountered a problem" -Level $Level

        Should -Invoke Write-WinUtilHost -Times 1 -Exactly -ParameterFilter {
            $Object -eq "Session log: $script:bannerLogPath"
        }
    }

    It "does not show the log path for routine banners" {
        Write-WinUtilJobBanner -Message "Install finished"

        Should -Invoke Write-WinUtilHost -Times 0 -Exactly -ParameterFilter {
            $Object -like "Session log:*"
        }
    }

    It "omits a configured path when the log could not be opened" {
        $script:sync.logPath = $script:bannerLogPath
        $script:sync.LogWriterPath = $null
        Write-WinUtilJobBanner -Message "Install failed" -Level "ERROR"

        Should -Invoke Write-WinUtilHost -Times 0 -Exactly -ParameterFilter {
            $Object -like "Session log:*"
        }
    }
}

Describe "Session log wiring" {
    BeforeAll {
        $script:sourceFiles = @(Get-ChildItem -Path (Join-Path $script:repoRoot "scripts") -Filter "*.ps1" -File) +
            @(Get-ChildItem -Path (Join-Path $script:repoRoot "functions") -Filter "*.ps1" -File -Recurse)
    }

    It "does not hand the session log to a transcript" {
        $offenders = foreach ($file in $script:sourceFiles) {
            if ($file.Name -eq "Invoke-WinUtilISOScript.ps1") { continue }
            $matches = Select-String -Path $file.FullName -Pattern "Start-Transcript|transcriptPath" -ErrorAction SilentlyContinue
            foreach ($match in $matches) { "$($file.Name):$($match.LineNumber)" }
        }

        @($offenders) | Should -BeNullOrEmpty
    }

    It "logs the interface thread's output while the window is open" {
        $mainScript = Get-Content -Path (Join-Path $script:repoRoot "scripts\main.ps1") -Raw

        $mainScript | Should -Match "WaitOne\(250\)"
        $mainScript | Should -Match "Receive-WinUtilStreamOutput -PowerShell \`$uiShell -Component `"UI`""
    }

    It "closes the session log on both exits" {
        $mainScript = Get-Content -Path (Join-Path $script:repoRoot "scripts\main.ps1") -Raw

        @([regex]::Matches($mainScript, "Close-WinUtilLog")).Count | Should -BeGreaterOrEqual 2
    }
}
