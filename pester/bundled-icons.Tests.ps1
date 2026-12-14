#===========================================================================
# Tests - Bundled app icons

BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    Add-Type -AssemblyName PresentationCore

    . (Join-Path $script:repoRoot "functions\private\Get-WinUtilAppIcon.ps1")

    $script:iconDirectory = Join-Path $script:repoRoot "config\icons"
    $script:iconFiles = @(Get-ChildItem -Path $script:iconDirectory -Filter *.png -File)
    $script:catalogue = Get-Content -Path (Join-Path $script:repoRoot "config\applications.json") -Raw | ConvertFrom-Json
    $script:appKeys = @($script:catalogue.PSObject.Properties.Name)
}

Describe "Get-WinUtilAppIcon" {
    BeforeEach {
        $script:sync = [hashtable]::Synchronized(@{
            configs = @{ icons = $null }
        })
        Remove-Variable -Name WinUtilAppIconCache -Scope Script -ErrorAction SilentlyContinue
    }

    AfterEach {
        Remove-Variable -Name sync -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name WinUtilAppIconCache -Scope Script -ErrorAction SilentlyContinue
    }

    It "decodes a bundled icon into a frozen bitmap that entries can share" {
        $file = $script:iconFiles[0]
        $key = $file.BaseName
        $script:sync.configs.icons = [pscustomobject]@{
            $key = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file.FullName))
        }

        $first = Get-WinUtilAppIcon -Key $key
        $second = Get-WinUtilAppIcon -Key $key

        $first | Should -Not -BeNullOrEmpty
        $first.IsFrozen | Should -BeTrue
        [object]::ReferenceEquals($first, $second) | Should -BeTrue
    }

    It "returns nothing for an app without a bundled icon" {
        $script:sync.configs.icons = [pscustomobject]@{}

        Get-WinUtilAppIcon -Key "DefinitelyNotAnApp" | Should -BeNullOrEmpty
    }

    It "returns nothing when the bundled data cannot be decoded, without throwing" {
        $script:sync.configs.icons = [pscustomobject]@{ broken = "not base64" }

        { Get-WinUtilAppIcon -Key "broken" } | Should -Not -Throw
        Get-WinUtilAppIcon -Key "broken" | Should -BeNullOrEmpty
    }
}

Describe "Shipped icon set" {
    It "has at least one icon" {
        $script:iconFiles.Count | Should -BeGreaterThan 0
    }

    It "names every icon after a catalogue key" {
        $orphans = @($script:iconFiles | Where-Object { $script:appKeys -inotcontains $_.BaseName })

        $orphans.Name | Should -BeNullOrEmpty
    }

    It "has no duplicate icon names that differ only by case" {
        $duplicates = @($script:iconFiles.BaseName | Group-Object | Where-Object { $_.Count -gt 1 })

        $duplicates.Name | Should -BeNullOrEmpty
    }

    It "ships a 48x48 icon of at most 8 KB" {
        foreach ($file in $script:iconFiles) {
            $file.Length | Should -BeLessOrEqual 8192 -Because "$($file.Name) is embedded in the script"

            $stream = [IO.MemoryStream]::new([IO.File]::ReadAllBytes($file.FullName))
            try {
                $frame = [Windows.Media.Imaging.BitmapFrame]::Create(
                    $stream,
                    [Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                    [Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
                $frame.PixelWidth | Should -Be 48 -Because "$($file.Name) is drawn at 48px"
                $frame.PixelHeight | Should -Be 48 -Because "$($file.Name) is drawn at 48px"
            } finally {
                $stream.Dispose()
            }
        }
    }
}

Describe "Icon wiring" {
    It "prefers a bundled icon and falls back to the website favicon" {
        $renderer = Get-Content -Path (Join-Path $script:repoRoot "functions\private\Initialize-InstallAppEntry.ps1") -Raw

        $bundledIndex = $renderer.IndexOf("Get-WinUtilAppIcon")
        $faviconIndex = $renderer.IndexOf("google.com/s2/favicons")

        $bundledIndex | Should -BeGreaterThan 0
        $faviconIndex | Should -BeGreaterThan $bundledIndex
        $renderer | Should -Match '\} elseif \(\$app\.link\) \{'
    }

    It "embeds config/icons into the compiled script" {
        $compile = Get-Content -Path (Join-Path $script:repoRoot "Compile.ps1") -Raw

        $compile | Should -Match 'config\\icons'
        $compile | Should -Match '\$sync\.configs\.icons'
        # A directory in config must not be parsed as JSON
        $compile | Should -Match 'Get-ChildItem config -File -Filter \*\.json'
    }
}
