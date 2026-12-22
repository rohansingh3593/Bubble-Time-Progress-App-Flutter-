<#
.SYNOPSIS
Starts the Momentum FastAPI development backend with Uvicorn reload.

.DESCRIPTION
Run the examples from the repository root. The script locates backend/ and requirements.txt
from its own path, creates a Windows Python virtual environment when needed, and
starts the API in the current terminal. It prints local and LAN HTTP and WebSocket URLs.
Press Ctrl+C to stop the server.

.PARAMETER VenvName
Repository-relative Python virtual environment directory. Defaults to .venv_backend.

.PARAMETER HostAddress
Uvicorn bind address. Defaults to 0.0.0.0, which exposes the server on available interfaces.
Use 127.0.0.1 for local-only development.

.PARAMETER Port
HTTP and WebSocket port. Defaults to 8000.

.PARAMETER MongoUrl
MongoDB connection URI. Overrides MONGO_URL from the environment or .env.
Without either setting, the backend uses mongodb://localhost:27017.

.PARAMETER MongoDatabase
MongoDB database name. Overrides MONGO_DATABASE from the environment or .env.
Without either setting, the backend uses momentum_task_app.

.PARAMETER SkipInstall
Skips the pip installation step. Use an environment that already has the backend dependencies.

.EXAMPLE
.\script\server_run.ps1

.EXAMPLE
.\script\server_run.ps1 -HostAddress 127.0.0.1 -Port 8001 -MongoDatabase momentum_task_test

.EXAMPLE
.\script\server_run.ps1 -VenvName .venv_backend -SkipInstall

.NOTES
Requires Python 3 and a reachable MongoDB. The backend creates its task index at startup.
The script checks MongoDB connectivity before starting the development server.
#>

[CmdletBinding()]
param(
    [string]$VenvName = ".venv_backend",
    [string]$HostAddress = "0.0.0.0",
    [ValidateRange(1, 65535)][int]$Port = 8000,
    [ValidateNotNullOrEmpty()][string]$MongoUrl,
    [ValidateNotNullOrEmpty()][string]$MongoDatabase,
    [switch]$SkipInstall
)

$ErrorActionPreference = "Stop"
if ($HostAddress -ieq 'localhost') { $HostAddress = '127.0.0.1' }
$listenAddress = [Net.IPAddress]::Parse($HostAddress)
$localAddress = if ($listenAddress.Equals([Net.IPAddress]::Any)) { [Net.IPAddress]::Loopback }
    elseif ($listenAddress.Equals([Net.IPAddress]::IPv6Any)) { [Net.IPAddress]::IPv6Loopback }
    else { $listenAddress }

$root = Split-Path -Parent $PSScriptRoot

$backendPath = Join-Path $root "backend"
$requirementsPath = Join-Path $backendPath "requirements.txt"
$venvPath = Join-Path $root $VenvName
$venvPython = Join-Path $venvPath "Scripts\python.exe"

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [string[]]$Arguments = @()
    )

    # Uvicorn writes normal startup logs to stderr.
    $ErrorActionPreference = 'Continue'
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

function Invoke-SystemPython {
    param([string[]]$Arguments = @())

    $python = Get-PythonCommand
    Invoke-Native -FilePath $python.FilePath -Arguments @($python.Prefix + $Arguments)
}

function Get-LanAddresses {
    $addresses = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike "127.*" -and
            $_.IPAddress -notlike "169.254.*" -and
            $_.PrefixOrigin -ne "WellKnown" -and
            $_.InterfaceAlias -notlike "*VirtualBox*" -and
            $_.InterfaceAlias -notlike "*VMware*" -and
            $_.InterfaceAlias -notlike "*Hyper-V*"
        } |
        Select-Object -ExpandProperty IPAddress -Unique

    if (-not $addresses) {
        $addresses = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
            Where-Object { $_.AddressFamily -eq "InterNetwork" -and $_.IPAddressToString -notlike "127.*" } |
            ForEach-Object { $_.IPAddressToString }
    }

    return $addresses
}

if (-not (Test-Path -LiteralPath $backendPath)) {
    throw "Backend folder was not found at $backendPath."
}

if (-not (Test-Path -LiteralPath $requirementsPath)) {
    throw "Backend requirements file was not found at $requirementsPath."
}

if (-not (Test-Path -LiteralPath $venvPython)) {
    if ($SkipInstall) {
        throw "Backend environment $VenvName was not found. Rerun without -SkipInstall to recreate it and install dependencies."
    }
    Write-Host "[run] creating Python environment $VenvName"
    Invoke-SystemPython -Arguments @("-m", "venv", $venvPath)
    Write-Host "[ok] created Python environment $VenvName"
}
else {
    Write-Host "[ok] using Python environment $VenvName"
}

if (-not $SkipInstall) {
    Write-Host "[run] installing backend requirements"
    Invoke-Native -FilePath $venvPython -Arguments @("-m", "pip", "install", "--require-hashes", "--only-binary=:all:", "-r", $requirementsPath)
    Write-Host "[ok] installed backend requirements"
}
else {
    Write-Host "[warn] skipped backend requirements install"
}

$previousMongoUrl = $env:MONGO_URL
$previousMongoDatabase = $env:MONGO_DATABASE
$previousPythonPath = $env:PYTHONPATH
Push-Location -LiteralPath $backendPath
try {
    if ($PSBoundParameters.ContainsKey('MongoUrl')) { $env:MONGO_URL = $MongoUrl }
    if ($PSBoundParameters.ContainsKey('MongoDatabase')) { $env:MONGO_DATABASE = $MongoDatabase }
    $env:PYTHONPATH = $backendPath

    Write-Host '[run] checking MongoDB connectivity'
    $mongoError = & $venvPython (Join-Path $backendPath 'check_mongo.py')
    if ($LASTEXITCODE -ne 0) { throw "$mongoError The API server was not started." }
    Write-Host '[ok] MongoDB responded'

    Write-Host ""
    Write-Host "Backend starting:"
    Write-Host "  API: $([UriBuilder]::new('http', $localAddress.ToString(), $Port).Uri.AbsoluteUri)"
    Write-Host "  WebSocket: $([UriBuilder]::new('ws', $localAddress.ToString(), $Port, '/ws').Uri.AbsoluteUri)"
    if ($env:MONGO_DATABASE) { Write-Host "  MongoDB database: $env:MONGO_DATABASE" }

    $lanAddresses = if ($listenAddress.Equals([Net.IPAddress]::Any)) { Get-LanAddresses }
    if ($lanAddresses) {
        Write-Host ""
        Write-Host "Mobile test URLs:"
        foreach ($address in $lanAddresses) {
            Write-Host "  API: http://$address`:$Port"
            Write-Host "  Tasks: http://$address`:$Port/tasks"
            Write-Host "  WebSocket: ws://$address`:$Port/ws"
        }
    }
    Write-Host ""

    Invoke-Native -FilePath $venvPython -Arguments @(
        "-m",
        "uvicorn",
        "main:app",
        "--host",
        $HostAddress,
        "--port",
        "$Port",
        "--reload"
    )
}
finally {
    $env:MONGO_URL = $previousMongoUrl
    $env:MONGO_DATABASE = $previousMongoDatabase
    $env:PYTHONPATH = $previousPythonPath
    Pop-Location
}
