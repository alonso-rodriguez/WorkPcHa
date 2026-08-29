$envFile = Join-Path $PSScriptRoot "work_pc_ha.env"

Get-Content $envFile | ForEach-Object {
    if ($_ -match '^\s*([^#][^=]+?)\s*=\s*(.*)\s*$') {
        [System.Environment]::SetEnvironmentVariable($matches[1], $matches[2], "Process")
    }
}

$haUrl     = $env:HA_URL.TrimEnd("/")
$entity    = $env:HA_ENTITY
$token     = $env:HA_TOKEN
$poll      = [int]$env:POLL_INTERVAL_SECONDS
$heartbeat = [int]$env:HEARTBEAT_SECONDS

$endpoint = "$haUrl/api/states/$entity"

$headers = @{
    Authorization = "Bearer $token"
    "Content-Type" = "application/json"
}

$lastPayload = $null
$lastSent = [datetime]::MinValue

Write-Host "Work PC HA agent started"
Write-Host "Endpoint: $endpoint"

while ($true) {

    $mic = @(
        Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone" -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.GetValue("LastUsedTimeStop") -eq 0 } |
        Select-Object -ExpandProperty PSChildName
    )

    $cam = @(
        Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam" -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.GetValue("LastUsedTimeStop") -eq 0 } |
        Select-Object -ExpandProperty PSChildName
    )

    $allApps = @($mic) + @($cam)

    $callApps = @(
        "MSTeams_8wekyb3d8bbwe",
        "msedge.exe",
        "chrome.exe",
        "zoom.exe"
    )

    $inCall = $false

    foreach ($app in $allApps) {
        foreach ($callApp in $callApps) {
            if ($app -like "*$callApp*") {
                $inCall = $true
            }
        }
    }

    $state = if ($inCall) { "on_call" } else { "idle" }

    $bodyObject = @{
        state = $state
        attributes = @{
            in_call = $inCall
            microphone_in_use = ($mic.Count -gt 0)
            camera_in_use = ($cam.Count -gt 0)
            apps = @($allApps | Sort-Object -Unique)
        }
    }

    $body = $bodyObject | ConvertTo-Json -Depth 5 -Compress

    $changed = ($body -ne $lastPayload)
    $heartbeatDue = ((Get-Date) - $lastSent).TotalSeconds -ge $heartbeat

    if ($changed -or $heartbeatDue) {
        try {
            Invoke-RestMethod `
                -Uri $endpoint `
                -Method POST `
                -Headers $headers `
                -Body $body | Out-Null

            Write-Host "$(Get-Date -Format 'HH:mm:ss') sent: $body"

            $lastPayload = $body
            $lastSent = Get-Date
        }
        catch {
            Write-Host "$(Get-Date -Format 'HH:mm:ss') ERROR: $($_.Exception.Message)"
        }
    }

    Start-Sleep -Seconds $poll
}