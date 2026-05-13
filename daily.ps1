Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$OpenClawProfile = "openclaw"
$TargetUrl = "https://morning-coast.facilitron.com/"
$DashboardUrl = "https://morning-coast.facilitron.com/dashboard/home"
$LoginUrlPattern = "/accounts/signin/"
$ExpectedCdpPort = "18800"
$ChromePath = "C:\Program Files\Google\Chrome\Application\chrome.exe"
$GongPath = Join-Path (Split-Path $PSScriptRoot -Parent) "gong.mp3"
$OpenClaw = Join-Path $PSScriptRoot "node_modules\.bin\openclaw.cmd"

function Invoke-OpenClaw {
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]] $Arguments
    )

    & $OpenClaw @Arguments
}

function Wait-ForGateway {
    param([int] $TimeoutSeconds = 45)

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        & $OpenClaw gateway health *> $null
        if ($LASTEXITCODE -eq 0) {
            return
        }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)

    throw "OpenClaw gateway did not become healthy within $TimeoutSeconds seconds."
}

function Get-RefFromSnapshot {
    param(
        [string] $Snapshot,
        [string] $Pattern
    )

    $match = [regex]::Match($Snapshot, $Pattern, "IgnoreCase")
    if ($match.Success) {
        return $match.Groups["ref"].Value
    }

    return $null
}

function Play-Gong {
    if (-not (Test-Path $GongPath)) {
        Write-Warning "gong.mp3 was not found at $GongPath"
        return
    }

    try {
        Add-Type -AssemblyName PresentationCore
        $player = New-Object System.Windows.Media.MediaPlayer
        $player.Open([Uri]::new($GongPath))
        $player.Volume = 1
        $player.Play()
        Start-Sleep -Seconds 3
    }
    catch {
        Write-Warning "Could not play gong.mp3: $($_.Exception.Message)"
    }
}

function Assert-ManagedDebugBrowser {
    $status = Invoke-OpenClaw browser --browser-profile $OpenClawProfile status | Out-String

    if ($status -notmatch "profile:\s+$([regex]::Escape($OpenClawProfile))") {
        throw "Safety stop: OpenClaw is not using the '$OpenClawProfile' browser profile."
    }

    if ($status -notmatch "cdpUrl:\s+http://127\.0\.0\.1:$ExpectedCdpPort") {
        throw "Safety stop: browser control is not pinned to the expected local debug CDP port $ExpectedCdpPort."
    }

    if ($status -match "profile:\s+user") {
        throw "Safety stop: refusing to automate a user Chrome profile."
    }

    return $status
}

function Test-OnLoginPage {
    $tabs = Invoke-OpenClaw browser --browser-profile $OpenClawProfile tabs | Out-String
    return $tabs -match [regex]::Escape($LoginUrlPattern)
}

function Test-OnDashboard {
    $tabs = Invoke-OpenClaw browser --browser-profile $OpenClawProfile tabs | Out-String
    return $tabs -match [regex]::Escape("/dashboard/home")
}

function Test-AuthenticatedSnapshot {
    param([string] $Snapshot)

    return (
        $Snapshot -match 'button\s+"[^"]+@facilitron\.com"' -or
        $Snapshot -match 'button\s+"Hi,\s+[^"]+"' -or
        $Snapshot -match 'link\s+"Waiting for Me"' -or
        $Snapshot -match 'link\s+"Details"'
    )
}

function Test-AuthenticatedHomepageSnapshot {
    param([string] $Snapshot)

    return (
        $Snapshot -match 'button\s+"Hi,\s+Richard"' -and
        $Snapshot -match 'button\s+"Shopping Cart"' -and
        (
            $Snapshot -match 'button\s+"Find My Space"' -or
            $Snapshot -match 'button\s+"Search"'
        )
    )
}

function Wait-ForAuthenticatedHomepage {
    param([int] $TimeoutSeconds = 90)

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Assert-ManagedDebugBrowser | Out-Null
        $snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 8 | Out-String
        if (Test-AuthenticatedHomepageSnapshot $snapshot) {
            return $snapshot
        }

        Start-Sleep -Seconds 3
    } while ((Get-Date) -lt $deadline)

    throw "Timed out after $TimeoutSeconds seconds waiting for the authenticated homepage."
}

function Open-AccountsAndDashboard {
    param([string] $Snapshot)

    $nameRef = Get-RefFromSnapshot $Snapshot 'button\s+"Hi,\s+Richard" \[ref=(?<ref>e?\d+)\]'
    if (-not $nameRef) {
        throw "Could not find the Hi, Richard account menu on the homepage."
    }

    Write-Host "Opening the Hi, Richard account menu..."
    Invoke-OpenClaw browser --browser-profile $OpenClawProfile hover $nameRef
    Start-Sleep -Seconds 1

    $menuSnapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 10 | Out-String
    $accountsRef = Get-RefFromSnapshot $menuSnapshot 'link\s+"Accounts and Dashboard" \[ref=(?<ref>e?\d+)\]'
    if (-not $accountsRef) {
        throw "Could not find the Accounts and Dashboard link after hovering Hi, Richard."
    }

    Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $accountsRef
    Invoke-OpenClaw browser --browser-profile $OpenClawProfile wait --load networkidle --timeout-ms 30000
}

function Switch-ToOusdDashboard {
    $snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 10 | Out-String

    if ($snapshot -notmatch 'option\s+"OUSD" \[ref=e?\d+\] \[selected\]') {
        $ousdRef = Get-RefFromSnapshot $snapshot 'button\s+"OUSD" \[ref=(?<ref>e?\d+)\]'
        $ousdOptionRef = Get-RefFromSnapshot $snapshot 'option\s+"OUSD" \[ref=(?<ref>e?\d+)\]'

        Write-Host "Selecting OUSD..."
        if ($ousdRef) {
            Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $ousdRef
            Start-Sleep -Seconds 1
            $snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 10 | Out-String
            $ousdOptionRef = Get-RefFromSnapshot $snapshot 'option\s+"OUSD" \[ref=(?<ref>e?\d+)\]'
        }

        if ($ousdOptionRef) {
            Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $ousdOptionRef
        }

        Start-Sleep -Seconds 1
        $snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 10 | Out-String
    }
    else {
        Write-Host "OUSD is already selected."
    }

    $dashboardRef = Get-RefFromSnapshot $snapshot 'button\s+"Dashboard" \[ref=(?<ref>e?\d+)\]'
    if (-not $dashboardRef) {
        $dashboardRef = Get-RefFromSnapshot $snapshot 'button\s+"Dashboards" \[ref=(?<ref>e?\d+)\]'
    }

    if (-not $dashboardRef) {
        throw "Could not find the Dashboard button for OUSD."
    }

    Write-Host "Opening the OUSD dashboard..."
    Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $dashboardRef
    Invoke-OpenClaw browser --browser-profile $OpenClawProfile wait --load networkidle --timeout-ms 30000
}

function Complete-DailyDashboardFlow {
    param([string] $HomepageSnapshot)

    if (Test-OnDashboard) {
        Write-Host "Already on the OUSD dashboard."
    }
    else {
        Open-AccountsAndDashboard $HomepageSnapshot
        Switch-ToOusdDashboard
    }

    if (-not (Test-OnDashboard)) {
        throw "Expected to land on $DashboardUrl, but the debug browser is not on /dashboard/home."
    }

    Write-Host "Daily UAT bootstrap complete. Leaving the OpenClaw Chrome window open."
    Assert-ManagedDebugBrowser
}

if (-not (Test-Path $OpenClaw)) {
    throw "OpenClaw is not installed locally. Run: npm.cmd install"
}

if (-not (Test-Path $ChromePath)) {
    throw "Chrome was not found at $ChromePath"
}

Write-Host "Configuring OpenClaw for local visible Chrome automation..."
Invoke-OpenClaw config set gateway.mode local
Invoke-OpenClaw config set browser.defaultProfile $OpenClawProfile
Invoke-OpenClaw config set browser.enabled true
Invoke-OpenClaw config set browser.headless false
Invoke-OpenClaw config set browser.executablePath $ChromePath
Invoke-OpenClaw plugins registry --refresh

& $OpenClaw gateway health *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Starting OpenClaw gateway..."
    Start-Process `
        -FilePath $OpenClaw `
        -ArgumentList @("gateway", "run") `
        -WorkingDirectory $PSScriptRoot `
        -WindowStyle Hidden
}

Wait-ForGateway

Write-Host "Starting OpenClaw-managed Chrome..."
Invoke-OpenClaw browser --browser-profile $OpenClawProfile start
Assert-ManagedDebugBrowser | Out-Null
Invoke-OpenClaw browser --browser-profile $OpenClawProfile open $TargetUrl
Invoke-OpenClaw browser --browser-profile $OpenClawProfile wait --load networkidle --timeout-ms 30000
Assert-ManagedDebugBrowser | Out-Null

$snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 8 | Out-String
if (Test-OnDashboard) {
    Complete-DailyDashboardFlow $snapshot
    exit 0
}

if (Test-AuthenticatedHomepageSnapshot $snapshot) {
    Write-Host "Already authenticated on the homepage in the OpenClaw debug browser."
    Complete-DailyDashboardFlow $snapshot
    exit 0
}

if (Test-OnLoginPage) {
    Write-Host "Already on the login page."
    Write-Host "Playing gong and waiting up to 90 seconds for login..."
    Play-Gong
    $snapshot = Wait-ForAuthenticatedHomepage 90
    Complete-DailyDashboardFlow $snapshot
    exit 0
}

$loginRef = Get-RefFromSnapshot $snapshot 'link\s+"Log\s*In" \[ref=(?<ref>e?\d+)\]'

if (-not $loginRef) {
    $navRef = Get-RefFromSnapshot $snapshot 'button\s+"Open main navigation" \[ref=(?<ref>e?\d+)\]'
    if (-not $navRef) {
        throw "Could not find the login link or main navigation button."
    }

    Write-Host "Opening main navigation..."
    Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $navRef
    Start-Sleep -Seconds 1
    $snapshot = Invoke-OpenClaw browser --browser-profile $OpenClawProfile snapshot --interactive --compact --depth 8 | Out-String
    $loginRef = Get-RefFromSnapshot $snapshot 'link\s+"Log\s*In" \[ref=(?<ref>e?\d+)\]'
}

if (-not $loginRef) {
    throw "Could not find the Log In link after opening navigation."
}

Write-Host "Clicking Log In..."
Invoke-OpenClaw browser --browser-profile $OpenClawProfile click $loginRef
Invoke-OpenClaw browser --browser-profile $OpenClawProfile wait --load networkidle --timeout-ms 30000

Write-Host "Playing gong and waiting up to 90 seconds for login..."
Play-Gong
$snapshot = Wait-ForAuthenticatedHomepage 90
Complete-DailyDashboardFlow $snapshot
