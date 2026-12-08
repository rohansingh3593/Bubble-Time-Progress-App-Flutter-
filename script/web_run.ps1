<#
.SYNOPSIS
Runs Momentum's Flutter web development server or serves a static web build.

.DESCRIPTION
Run the examples from the repository root. Resolves the project from the script location.
The default runs Flutter on the web-server device at 127.0.0.1:8080 and can select a
nearby unused port. Static mode builds the app and serves build/web through Python.
Both modes run in the current terminal until stopped.

.PARAMETER HostAddress
Interface to bind to. Defaults to 127.0.0.1.

.PARAMETER Port
Preferred web port. Defaults to 8080.

.PARAMETER SkipConfig
Skips enabling Flutter web support in the user's Flutter configuration.

.PARAMETER SkipPubGet
Skips the explicit flutter pub get before launch. Flutter still manages dependencies
as needed during its run or build command.

.PARAMETER StaticBuild
Serves the compiled Flutter web app using Python's HTTP server.

.PARAMETER SkipBuild
With -StaticBuild, serves the existing build/web directory.

.PARAMETER StrictPort
Requires the requested port and fails if it remains busy. Otherwise the script can
look for an available port within the next 50 ports.

.PARAMETER StopExisting
Force-stops processes listening on the requested address and port before launch. This
can stop a service unrelated to Momentum.

.PARAMETER OpenBrowser
Opens the resolved local URL in the default browser.

.EXAMPLE
.\script\web_run.ps1 -OpenBrowser

.EXAMPLE
.\script\web_run.ps1 -StaticBuild -Port 8081 -OpenBrowser

.EXAMPLE
.\script\web_run.ps1 -StaticBuild -SkipBuild -SkipPubGet -StrictPort

.EXAMPLE
.\script\web_run.ps1 -HostAddress 127.0.0.1 -Port 8080 -StopExisting -StrictPort

.NOTES
Port detection uses Windows PowerShell networking commands. Static serving also requires
Python 3. The Chrome debug launcher in activate.ps1 opens a separate terminal.
#>

[CmdletBinding()]
param(
    [string]$HostAddress = "127.0.0.1",
    [int]$Port = 8080,
    [switch]$SkipConfig,
    [switch]$SkipPubGet,
    [switch]$StaticBuild,
    [switch]$SkipBuild,
    [switch]$StrictPort,
    [switch]$StopExisting,
    [switch]$OpenBrowser
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [string[]]$Arguments = @()
    )

    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "'$FilePath $($Arguments -join ' ')' exited with code $LASTEXITCODE."
    }
}

function Get-PythonCommand {
    $candidates = @(
        @{ FilePath = "python3"; Prefix = @() },
        @{ FilePath = "python"; Prefix = @() },
        @{ FilePath = "py"; Prefix = @("-3") }
    )

    foreach ($candidate in $candidates) {
        try {
            & $candidate.FilePath @($candidate.Prefix + @("--version")) *> $null
            if ($LASTEXITCODE -eq 0) {
                return $candidate
            }
        }
        catch {
            continue
        }
    }

    throw "Python 3 was not found on PATH. Install Python 3 or enable the Python launcher."
}

function Get-PortOwners {
    param(
        [Parameter(Mandatory = $true)] [string]$Address,
        [Parameter(Mandatory = $true)] [int]$PortNumber
    )

    $connections = Get-NetTCPConnection -LocalPort $PortNumber -ErrorAction SilentlyContinue |
        Where-Object {
            $_.State -eq "Listen" -and
            ($_.LocalAddress -eq $Address -or $_.LocalAddress -eq "0.0.0.0" -or $_.LocalAddress -eq "::")
        }

    return $connections | Select-Object -ExpandProperty OwningProcess -Unique
}

function Test-PortInUse {
    param(
        [Parameter(Mandatory = $true)] [string]$Address,
        [Parameter(Mandatory = $true)] [int]$PortNumber
    )

    $owners = @(Get-PortOwners -Address $Address -PortNumber $PortNumber)
    return $owners.Count -gt 0
}

function Stop-PortOwners {
    param(
        [Parameter(Mandatory = $true)] [string]$Address,
        [Parameter(Mandatory = $true)] [int]$PortNumber
    )

    $owners = @(Get-PortOwners -Address $Address -PortNumber $PortNumber)
    foreach ($owner in $owners) {
        $process = Get-Process -Id $owner -ErrorAction SilentlyContinue
        if ($null -ne $process) {
            Stop-Process -Id $owner -Force
            Write-Host "[ok] stopped $($process.ProcessName) on port $PortNumber (pid $owner)"
        }
    }
}

function Resolve-WebPort {
    param(
        [Parameter(Mandatory = $true)] [string]$Address,
        [Parameter(Mandatory = $true)] [int]$RequestedPort
    )

    if ($StopExisting -and (Test-PortInUse -Address $Address -PortNumber $RequestedPort)) {
        Stop-PortOwners -Address $Address -PortNumber $RequestedPort
    }

    if (-not (Test-PortInUse -Address $Address -PortNumber $RequestedPort)) {
        return $RequestedPort
    }

    if ($StrictPort) {
        throw "Port $RequestedPort is already in use. Stop the existing server or run without -StrictPort."
    }

    for ($candidate = $RequestedPort + 1; $candidate -le ($RequestedPort + 50); $candidate++) {
        if (-not (Test-PortInUse -Address $Address -PortNumber $candidate)) {
            Write-Host "[warn] port $RequestedPort is busy; using port $candidate instead"
            return $candidate
        }
    }

    throw "No free web port found between $RequestedPort and $($RequestedPort + 50)."
}

Push-Location $root
try {
    if (-not $SkipConfig) {
        Write-Host "[run] enabling Flutter web"
        Invoke-Native -FilePath flutter -Arguments @("config", "--enable-web")
    }
    else {
        Write-Host "[warn] skipped flutter config --enable-web"
    }

    if (-not $SkipPubGet) {
        Write-Host "[run] fetching Flutter packages"
        Invoke-Native -FilePath flutter -Arguments @("pub", "get")
    }
    else {
        Write-Host "[warn] skipped flutter pub get"
    }

    $resolvedPort = Resolve-WebPort -Address $HostAddress -RequestedPort $Port
    $url = "http://$HostAddress`:$resolvedPort"

    if ($StaticBuild) {
        if (-not $SkipBuild) {
            Write-Host "[run] building Flutter web"
            Invoke-Native -FilePath flutter -Arguments @("build", "web")
        }
        else {
            Write-Host "[warn] skipped flutter build web"
        }

        $webBuildPath = Join-Path $root "build\web"
        if (-not (Test-Path -LiteralPath $webBuildPath)) {
            throw "Web build folder was not found at $webBuildPath. Run without -SkipBuild first."
        }

        $python = Get-PythonCommand
        Write-Host ""
        Write-Host "Static web page serving:"
        Write-Host "  $url"
        Write-Host ""

        if ($OpenBrowser) {
            Start-Process $url
        }

        Push-Location $webBuildPath
        try {
            Invoke-Native -FilePath $python.FilePath -Arguments @($python.Prefix + @("-m", "http.server", "$resolvedPort", "--bind", $HostAddress))
        }
        finally {
            Pop-Location
        }

        return
    }

    Write-Host ""
    Write-Host "Flutter web starting:"
    Write-Host "  $url"
    Write-Host ""

    if ($OpenBrowser) {
        Start-Process $url
    }

    Invoke-Native -FilePath flutter -Arguments @(
        "run",
        "-d",
        "web-server",
        "--web-hostname",
        $HostAddress,
        "--web-port",
        "$resolvedPort"
    )
}
finally {
    Pop-Location
}
