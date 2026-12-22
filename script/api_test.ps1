<#
.SYNOPSIS
Starts the Momentum FastAPI backend and runs HTTP, WebSocket, and task CRUD checks.

.DESCRIPTION
Run the examples from the repository root. The script finds backend/ and requirements.txt
relative to its own location, prepares a Windows Python virtual environment, and starts
Uvicorn as a child process. The default checks include API readiness, a WebSocket handshake,
and creating, updating, and deleting a uniquely named test task as api-test. A reachable
MongoDB is required at backend startup. Use a development database for these checks.
The script pings MongoDB before starting Uvicorn.

.PARAMETER VenvName
Repository-relative virtual environment directory. Defaults to test1.

.PARAMETER HostAddress
Address Uvicorn binds to. Defaults to 127.0.0.1. Use 0.0.0.0 to test on the LAN.

.PARAMETER Port
HTTP and WebSocket port. Defaults to 8000.

.PARAMETER MongoUrl
MongoDB connection URI. Defaults to mongodb://localhost:27017.

.PARAMETER MongoDatabase
Database used by the backend and task checks. Defaults to momentum_api_test.

.PARAMETER TimeoutSeconds
Seconds to wait for the API health response. Defaults to 30.

.PARAMETER SkipInstall
Uses the virtual environment's existing dependencies, including websockets when needed.

.PARAMETER NoDatabaseTest
Skips the CRUD and task list checks. MongoDB is still required at startup.

.PARAMETER NoWebSocketTest
Skips the Python WebSocket handshake check.

.PARAMETER NoKeepAlive
Stops the API child process after the checks finish. The default keeps it running for
mobile testing until Ctrl+C or until the process exits.

.EXAMPLE
.\script\api_test.ps1 -MongoDatabase momentum_task_test -NoKeepAlive

.EXAMPLE
.\script\api_test.ps1 -Port 8001 -TimeoutSeconds 60 -SkipInstall

.EXAMPLE
.\script\api_test.ps1 -HostAddress 127.0.0.1 -NoDatabaseTest -NoWebSocketTest -NoKeepAlive

.NOTES
Requires Python 3 and MongoDB. Uvicorn output goes to api_test_server.log and
api_test_server_error.log in the repository root. The script stops its child process
when the checks end due to an error.
#>

[CmdletBinding()]
param(
    [string]$VenvName = "test1",
    [string]$HostAddress = "127.0.0.1",
    [ValidateRange(1, 65535)][int]$Port = 8000,
    [string]$MongoUrl = "mongodb://localhost:27017",
    [string]$MongoDatabase = "momentum_api_test",
    [ValidateRange(1, 600)][int]$TimeoutSeconds = 30,
    [switch]$SkipInstall,
    [switch]$NoDatabaseTest,
    [switch]$NoWebSocketTest,
    [switch]$NoKeepAlive
)

$ErrorActionPreference = "Stop"
if ($MongoDatabase -ieq 'momentum_task_app') {
    throw 'Use a dedicated smoke-test database instead of the application database momentum_task_app.'
}
if ($HostAddress -ieq 'localhost') { $HostAddress = '127.0.0.1' }
$listenAddress = [Net.IPAddress]::Parse($HostAddress)
$probeAddress = if ($listenAddress.Equals([Net.IPAddress]::Any)) { [Net.IPAddress]::Loopback }
    elseif ($listenAddress.Equals([Net.IPAddress]::IPv6Any)) { [Net.IPAddress]::IPv6Loopback }
    else { $listenAddress }
$apiTestOwner = 'api-test'

$root = Split-Path -Parent $PSScriptRoot

$backendPath = Join-Path $root "backend"
$requirementsPath = Join-Path $backendPath "requirements.txt"
$venvPath = Join-Path $root $VenvName
$venvPython = Join-Path $venvPath "Scripts\python.exe"
$apiUrl = [UriBuilder]::new('http', $probeAddress.ToString(), $Port).Uri.GetLeftPart([UriPartial]::Authority)
$wsUrl = [UriBuilder]::new('ws', $probeAddress.ToString(), $Port, '/ws').Uri.AbsoluteUri
$tokenBytes = New-Object byte[] 32
$tokenRng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$tokenRng.GetBytes($tokenBytes)
$tokenRng.Dispose()
$apiTestToken = [Convert]::ToBase64String($tokenBytes)
$tokenHasher = [System.Security.Cryptography.SHA256]::Create()
$tokenDigest = [BitConverter]::ToString($tokenHasher.ComputeHash([Text.Encoding]::ASCII.GetBytes($apiTestToken))).Replace('-', '').ToLowerInvariant()
$tokenHasher.Dispose()
$apiTestHeaders = @{ Authorization = "Bearer $apiTestToken" }
$logPath = Join-Path $root "api_test_server.log"
$errorLogPath = Join-Path $root "api_test_server_error.log"
$serverProcess = $null

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [string[]]$Arguments = @()
    )

    $application = Get-Command -Name $FilePath -CommandType Application -ErrorAction Stop |
        Select-Object -First 1
    # Windows PowerShell can surface native stderr as error records in a log pipeline.
    $ErrorActionPreference = 'Continue'
    & $application.Source @Arguments
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "'$FilePath $($Arguments -join ' ')' exited with code $exitCode."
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

function Test-HttpJsonWithHeaders {
    param(
        [Parameter(Mandatory = $true)] [string]$Url,
        [Parameter(Mandatory = $true)] [string]$Name,
        [hashtable]$Headers = @{},
        [switch]$WarningOnly
    )

    Write-Host "[run] $Name"
    try {
        $response = Invoke-RestMethod -Uri $Url -Method Get -Headers $Headers -TimeoutSec 5
        Write-Host "[ok] $Name"
        return $response
    }
    catch {
        if ($WarningOnly) {
            Write-Host "[warn] $Name"
            Write-Host "   $($_.Exception.Message)"
            return $null
        }

        throw
    }
}

function Test-WebSocket {
    Write-Host "[run] websocket handshake $wsUrl"

    $script = @"
import asyncio
import json
import os
import websockets

async def main():
    async with websockets.connect("$wsUrl", open_timeout=5) as socket:
        await socket.send(json.dumps({"event": "authenticate", "token": os.environ["MOMENTUM_API_TEST_TOKEN"]}))
        response = await asyncio.wait_for(socket.recv(), timeout=5)
        if json.loads(response)["event"] != "authenticated":
            raise RuntimeError("WebSocket did not authenticate")

asyncio.run(main())
"@

    $previousTestToken = $env:MOMENTUM_API_TEST_TOKEN
    try {
        $env:MOMENTUM_API_TEST_TOKEN = $apiTestToken
        $script | & $venvPython -
        if ($LASTEXITCODE -ne 0) { throw "WebSocket authentication failed." }
    }
    finally {
        $env:MOMENTUM_API_TEST_TOKEN = $previousTestToken
    }

    Write-Host "[ok] websocket handshake $wsUrl"
}

function Test-TaskRestCrud {
    Write-Host "[run] REST task CRUD with bearer authentication"

    $headers = $apiTestHeaders
    $taskId = "api-test-$([guid]::NewGuid().ToString('N'))"
    $body = @{
        task_id = $taskId
        title = "API Test Task"
        start_time = "07:00"
        end_time = "08:00"
        status = "scheduled"
    } | ConvertTo-Json

    $created = Invoke-RestMethod -Uri "$apiUrl/tasks" -Method Post -Headers $headers -Body $body -ContentType "application/json" -TimeoutSec 5
    try {
        if ($created.task.task_id -ne $taskId -or $created.task.user_id -cne $apiTestOwner) {
            throw "POST /tasks did not return the expected owned task."
        }

        $updateBody = @{
            title = "API Test Task"
            status = "completed"
            done = $true
        } | ConvertTo-Json
        $updated = Invoke-RestMethod -Uri "$apiUrl/tasks/$taskId" -Method Put -Headers $headers -Body $updateBody -ContentType "application/json" -TimeoutSec 5
        if ($updated.task.status -ne "completed" -or -not $updated.task.done) {
            throw "PUT /tasks/$taskId did not update completion state."
        }
    }
    finally {
        Invoke-RestMethod -Uri "$apiUrl/tasks/$taskId" -Method Delete -Headers $headers -TimeoutSec 5 | Out-Null
    }

    Write-Host "[ok] REST task CRUD with bearer authentication"
}

function Get-LanAddresses {
    $addresses = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike "127.*" -and
            $_.IPAddress -notlike "169.254.*" -and
            $_.PrefixOrigin -ne "WellKnown"
        } |
        Select-Object -ExpandProperty IPAddress -Unique

    if (-not $addresses) {
        $addresses = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
            Where-Object { $_.AddressFamily -eq "InterNetwork" -and $_.IPAddressToString -notlike "127.*" } |
            ForEach-Object { $_.IPAddressToString }
    }

    return $addresses
}

try {
    if (-not (Test-Path $backendPath)) {
        throw "Backend folder was not found at $backendPath."
    }

    if (-not (Test-Path $requirementsPath)) {
        throw "Backend requirements file was not found at $requirementsPath."
    }

    if (-not (Test-Path $venvPython)) {
        if ($SkipInstall) {
            throw "Python environment '$VenvName' is missing. Rerun without -SkipInstall to recreate it."
        }
        Write-Host "[run] creating Python environment '$VenvName'"
        Invoke-SystemPython -Arguments @("-m", "venv", $venvPath)
        Write-Host "[ok] creating Python environment '$VenvName'"
    }
    else {
        Write-Host "[ok] using Python environment '$VenvName'"
    }

    if (-not $SkipInstall) {
        Write-Host "[run] installing API test dependencies"
        Invoke-Native -FilePath $venvPython -Arguments @("-m", "pip", "install", "--require-hashes", "--only-binary=:all:", "-r", $requirementsPath)
        Write-Host "[ok] installing API test dependencies"
    }
    else {
        Write-Host "[warn] installing API test dependencies"
        Write-Host "   Skipped by -SkipInstall."
    }

    # Establish that an existing listener cannot serve requests meant for this test.
    $listener = [Net.Sockets.TcpListener]::new($listenAddress, $Port)
    try { $listener.Start() }
    catch { throw "Cannot bind the API smoke-test server to $HostAddress on port $Port. $($_.Exception.Message)" }
    finally { $listener.Stop() }
    $previousMongoUrl = $env:MONGO_URL
    $previousMongoDatabase = $env:MONGO_DATABASE
    $previousPythonPath = $env:PYTHONPATH
    $previousDigests = $env:MOMENTUM_SYNC_TOKEN_DIGESTS
    $previousLegacyOwner = $env:MOMENTUM_LEGACY_TASK_OWNER

    try {
        $env:MONGO_URL = $MongoUrl
        $env:MONGO_DATABASE = $MongoDatabase
        $env:PYTHONPATH = $backendPath
        Write-Host '[run] checking MongoDB connectivity'
        $mongoError = & $venvPython (Join-Path $backendPath 'check_mongo.py')
        if ($LASTEXITCODE -ne 0) { throw "$mongoError The API server was not started." }
        Write-Host '[ok] MongoDB responded'

        Write-Host "[run] starting API server"
        $env:MOMENTUM_SYNC_TOKEN_DIGESTS = @{ $apiTestOwner = $tokenDigest } | ConvertTo-Json -Compress
        $env:MOMENTUM_LEGACY_TASK_OWNER = ' '

        $serverProcess = Start-Process `
            -FilePath $venvPython `
            -ArgumentList @("-m", "uvicorn", "main:app", "--host", $HostAddress, "--port", "$Port") `
            -WorkingDirectory $backendPath `
            -RedirectStandardOutput $logPath `
            -RedirectStandardError $errorLogPath `
            -PassThru `
            -WindowStyle Hidden
    }
    finally {
        $env:MONGO_URL = $previousMongoUrl
        $env:MONGO_DATABASE = $previousMongoDatabase
        $env:PYTHONPATH = $previousPythonPath
        $env:MOMENTUM_SYNC_TOKEN_DIGESTS = $previousDigests
        $env:MOMENTUM_LEGACY_TASK_OWNER = $previousLegacyOwner
    }

    Write-Host "[ok] started API server, pid $($serverProcess.Id)"

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $health = $null
    do {
        Start-Sleep -Milliseconds 500
        try {
            $session = Invoke-RestMethod -Uri "$apiUrl/sync/session" -Headers $apiTestHeaders -Method Get -TimeoutSec 2
            if ($session.user_id -ceq $apiTestOwner -and -not $serverProcess.HasExited) { $health = $session }
        }
        catch {
            if ($serverProcess.HasExited) {
                throw "API server exited early. Check $errorLogPath."
            }
        }
    } while ($null -eq $health -and (Get-Date) -lt $deadline)

    if ($null -eq $health) {
        throw "MongoDB responded, but the API did not become ready within $TimeoutSeconds seconds. Check startup and index creation in $errorLogPath."
    }

    Write-Host "[ok] authenticated readiness check $apiUrl"

    if (-not $NoWebSocketTest) {
        Test-WebSocket
    }
    else {
        Write-Host "[warn] websocket handshake $wsUrl"
        Write-Host "   Skipped by -NoWebSocketTest."
    }

    if (-not $NoDatabaseTest) {
        Test-TaskRestCrud

        $tasks = Test-HttpJsonWithHeaders -Url "$apiUrl/tasks" -Name "database-backed GET /tasks" -Headers $apiTestHeaders
        if ($null -ne $tasks) {
            Write-Host "   tasks returned: $($tasks.Count)"
        }
    }
    else {
        Write-Host "[warn] database-backed GET /tasks"
        Write-Host "   Skipped by -NoDatabaseTest."
    }

    Write-Host ""
    Write-Host "API is ready for this computer:"
    Write-Host "   $apiUrl"
    Write-Host "   $wsUrl"

    $lanAddresses = if ($listenAddress.Equals([Net.IPAddress]::Any)) { Get-LanAddresses }
    if ($lanAddresses) {
        Write-Host ""
        Write-Host "Use one of these from your mobile app when the phone is on the same network:"
        foreach ($address in $lanAddresses) {
            $lanApiUrl = "http://$address`:$Port"
            $lanWsUrl = "ws://$address`:$Port/ws"
            Write-Host "   $lanApiUrl"
            Write-Host "   $lanWsUrl"

            $lanTasks = Test-HttpJsonWithHeaders `
                -Url $lanApiUrl `
                -Name "LAN health check at $lanApiUrl" `
                -WarningOnly
            if ($null -ne $lanTasks) {
                Write-Host "   status: $($lanTasks.status)"
            }
        }
    }

    Write-Host ""
    Write-Host "Server logs:"
    Write-Host "   $logPath"
    Write-Host "   $errorLogPath"

    if ($NoKeepAlive) {
        Write-Host "[ok] tests complete; stopping API server because -NoKeepAlive was used."
    }
    else {
        Write-Host ""
        Write-Host "API server is still running for mobile app testing. Press Ctrl+C to stop it."
        while (-not $serverProcess.HasExited) {
            Start-Sleep -Seconds 1
        }
    }
}
finally {
    if ($null -ne $serverProcess -and -not $serverProcess.HasExited) {
        # The Windows venv launcher can have a separate Uvicorn child process.
        & taskkill.exe /PID $serverProcess.Id /T /F | Out-Null
        if ($LASTEXITCODE -eq 0 -or $serverProcess.HasExited) {
            Write-Host '[ok] stopped API server'
        } else {
            Write-Warning "Could not stop the API server process tree (PID $($serverProcess.Id))."
        }
    }
}
