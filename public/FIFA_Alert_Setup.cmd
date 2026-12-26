@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul
title FC Online Discord Alert - Setup and Start
set "FC_LAUNCHER=%~f0"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -Command "$p=[IO.File]::ReadAllText($env:FC_LAUNCHER,[Text.Encoding]::UTF8);$m=[regex]::Match($p,'(?m)^:__POWERSHELL__\r?$');if(-not $m.Success){exit 1};try{& ([ScriptBlock]::Create($p.Substring($m.Index+$m.Length)))}catch{Write-Host $_.Exception.Message -ForegroundColor Red;exit 1}"
set "FC_EXIT=%ERRORLEVEL%"
if not "%FC_EXIT%"=="0" pause
exit /b %FC_EXIT%
:__POWERSHELL__
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'
$root = Join-Path $env:LOCALAPPDATA 'FCOnlineDiscordAlert'
$base = Join-Path $root 'app'
$venv = Join-Path $root 'runtime'
$py = Join-Path $venv 'Scripts\python.exe'

function Refresh-Path {
    $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path','Machine'), [Environment]::GetEnvironmentVariable('Path','User')) -join ';'
}
function Find-Exe([string]$Name, [string[]]$Candidates) {
    foreach ($p in $Candidates) { if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p } }
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}
function Find-Python {
    $ErrorActionPreference = 'Continue' # native probe failure is not fatal
    $known = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'),
        (Join-Path $env:ProgramFiles 'Python312\python.exe')
    )
    foreach ($candidate in $known) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            & $candidate -c 'import sys, tkinter, venv; assert sys.version_info >= (3,10)' 2>$null
            if ($LASTEXITCODE -eq 0) { return $candidate }
        }
    }
    $launcher = Find-Exe 'py.exe' @((Join-Path $env:WINDIR 'py.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Python\Launcher\py.exe'))
    if ($launcher) {
        foreach ($selector in @('-3.12','-3')) {
            $p = & $launcher $selector -c 'import sys, tkinter, venv; assert sys.version_info >= (3,10); print(sys.executable)' 2>$null
            if ($LASTEXITCODE -eq 0 -and $p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return [string]$p }
        }
    }
    return $null
}
function Find-Tesseract {
    return Find-Exe 'tesseract.exe' @(
        (Join-Path $env:ProgramFiles 'Tesseract-OCR\tesseract.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Tesseract-OCR\tesseract.exe'),
        (Join-Path $env:LOCALAPPDATA 'Tesseract-OCR\tesseract.exe')
    )
}
function Install-Package([string]$Id) {
    $ErrorActionPreference = 'Continue'
    $winget = Find-Exe 'winget.exe' @((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'))
    if (-not $winget) { throw 'Windows App Installer(winget)가 필요합니다. Microsoft Store에서 앱 설치 관리자를 설치한 후 다시 실행해 주세요.' }
    Write-Host "설치 중: $Id" -ForegroundColor Cyan
    & $winget install --id $Id --exact --source winget --accept-package-agreements --accept-source-agreements --silent | Out-Host
    $code = $LASTEXITCODE
    Refresh-Path
    if ($code -ne 0) { Write-Host "WinGet 설치 결과: $code. 설치 여부를 확인합니다." -ForegroundColor Yellow }
}
function Run-Checked([string]$Exe, [string[]]$Arguments, [string]$Explanation) {
    $ErrorActionPreference = 'Continue'
    & $Exe @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Explanation (코드: $LASTEXITCODE)" }
}
function Get-Languages([string]$Tesseract) {
    $ErrorActionPreference = 'Continue'
    $result = & $Tesseract --list-langs 2>$null
    return @($result | ForEach-Object { ([string]$_).Trim() })
}
function Test-Python([string]$Exe, [string]$Code) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $false }
    $ErrorActionPreference = 'Continue'
    & $Exe -c $Code 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}
function Ensure-Ocr([string]$Tesseract) {
    $env:Path = (Split-Path -Parent $Tesseract) + ';' + $env:Path
    $dataDir = Join-Path $root 'tessdata'
    $languages = Get-Languages $Tesseract
    if (($languages -contains 'kor') -and ($languages -contains 'eng')) { return }
    New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    foreach ($lang in @('kor','eng')) {
        $dest = Join-Path $dataDir ($lang + '.traineddata')
        if ((Test-Path -LiteralPath $dest) -and ((Get-Item -LiteralPath $dest).Length -gt 100000)) { continue }
        $existing = Join-Path (Split-Path -Parent $Tesseract) ('tessdata\' + $lang + '.traineddata')
        if ((Test-Path -LiteralPath $existing) -and ((Get-Item -LiteralPath $existing).Length -gt 100000)) {
            Copy-Item -LiteralPath $existing -Destination $dest -Force
            continue
        }
        Write-Host "OCR 언어팩 다운로드: $lang" -ForegroundColor Cyan
        $temp = $dest + '.partial'
        try {
            Invoke-WebRequest -UseBasicParsing -Uri ("https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/4.1.0/" + $lang + '.traineddata') -OutFile $temp -TimeoutSec 180
            if ((Get-Item -LiteralPath $temp).Length -lt 100000) { throw '언어팩 다운로드가 올바르지 않습니다.' }
            Move-Item -LiteralPath $temp -Destination $dest -Force
        } finally {
            if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
        }
    }
    $env:TESSDATA_PREFIX = $dataDir
    $languages = Get-Languages $Tesseract
    if (-not (($languages -contains 'kor') -and ($languages -contains 'eng'))) { throw '한국어/영어 OCR 언어팩을 확인할 수 없습니다.' }
}
function Verify-Core([string]$Directory) {
    try {
        $manifest = Get-Content -LiteralPath (Join-Path $Directory 'public_version.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $version = [version]$manifest.version
        if ($version -lt [version]'0.5.3') { return $false }
        $managed = @('alert.py','idle_input.py','updater.py','README.txt')
        if (@($manifest.files.PSObject.Properties).Count -ne $managed.Count) { return $false }
        foreach ($n in $managed) {
            $hash = $manifest.files.$n
            if ($hash -notmatch '^[a-f0-9]{64}$') { return $false }
            $p = Join-Path $Directory $n
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
            if ((Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash -ne $hash) { return $false }
        }
        return $true
    } catch { return $false }
}

# All app files are included in this one launcher, not downloaded from an unknown source.
$embedded = @'
{"alert.py":"aW1wb3J0IHRraW50ZXIgYXMgdGsKZnJvbSB0a2ludGVyIGltcG9ydCBtZXNzYWdlYm94CmltcG9ydCB0aHJlYWRpbmcsdGltZSxqc29uLG9zLHJlLHJlcXVlc3RzCmZyb20gdXJsbGliLnBhcnNlIGltcG9ydCB1cmxzcGxpdApmcm9tIGNvbGxlY3Rpb25zIGltcG9ydCBkZXF1ZQpmcm9tIFBJTCBpbXBvcnQgSW1hZ2VHcmFiLEltYWdlT3BzCmltcG9ydCBweXRlc3NlcmFjdApmcm9tIHBhdGhsaWIgaW1wb3J0IFBhdGgKZnJvbSBpZGxlX2lucHV0IGltcG9ydCBBY3Rpdml0eVRpbWVyLCBXaW5kb3dzQWN0aXZpdHkKVkVSU0lPTj0nMC41LjMgKOqzteqwnCDsnpDrj5kg7JeF642w7J207Yq4KScKQkFTRT1QYXRoKF9fZmlsZV9fKS5yZXNvbHZlKCkucGFyZW50CkNGRz1CQVNFLydzZXR0aW5ncy5qc29uJwpleGU9UGF0aChvcy5lbnZpcm9uLmdldCgnUHJvZ3JhbUZpbGVzJyxyJ0M6XFByb2dyYW0gRmlsZXMnKSkvJ1Rlc3NlcmFjdC1PQ1InLyd0ZXNzZXJhY3QuZXhlJwppZiBleGUuZXhpc3RzKCk6IHB5dGVzc2VyYWN0LnB5dGVzc2VyYWN0LnRlc3NlcmFjdF9jbWQ9c3RyKGV4ZSkKcm9vdD10ay5UaygpOyByb290LnRpdGxlKCdGQ+yYqOudvOyduCDrlJTsiqTsvZTrk5wg7JWM66a8IHYnK1ZFUlNJT04pOyByb290Lmdlb21ldHJ5KCc2MjB4NTUwJykKdHJ5OiBjZmc9anNvbi5sb2FkcyhDRkcucmVhZF90ZXh0KGVuY29kaW5nPSd1dGY4JykpCmV4Y2VwdCBFeGNlcHRpb246IGNmZz17fQpmaWVsZHM9e30KZm9yIGtleSxsYWJlbCxkZWZhdWx0IGluIFsoJ3Rva2VuJywn65SU7Iqk7L2U65OcIOybue2bhSBVUkwnLCcnKSwoJ3BhdHRlcm4nLCfqt5Psho3rp5Ag7YyQ67OEIOygleq3nOyLnScsJ+q3k+yGjeunkCcpLCgncmVnaW9uJywn6rCQ7IucIOyYgeyXrSAoeDEseTEseDIseTIpJywnJyldOgogdGsuTGFiZWwocm9vdCx0ZXh0PWxhYmVsKS5wYWNrKGFuY2hvcj0ndycscGFkeD0xMik7IHY9dGsuU3RyaW5nVmFyKHZhbHVlPWNmZy5nZXQoa2V5LGRlZmF1bHQpKTsgZmllbGRzW2tleV09djsgdGsuRW50cnkocm9vdCx0ZXh0dmFyaWFibGU9dixzaG93PScqJyBpZiBrZXk9PSd0b2tlbicgZWxzZSAnJykucGFjayhmaWxsPSd4JyxwYWR4PTEyKQpzdGF0dXM9dGsuU3RyaW5nVmFyKHZhbHVlPSfrjIDquLAg7KSRJyk7IHJ1bm5pbmc9dGhyZWFkaW5nLkV2ZW50KCk7IHdvcmtlcj1Ob25lCmtlZXBhbGl2ZV9lbmFibGVkPXRrLkJvb2xlYW5WYXIodmFsdWU9Y2ZnLmdldCgna2VlcGFsaXZlJyxGYWxzZSkgaXMgVHJ1ZSkKa2VlcGFsaXZlX3N0YXR1cz10ay5TdHJpbmdWYXIodmFsdWU9J+yekOumrOu5hOybgCDrsKnsp4A6IOuMgOq4sCDspJEnKQphY3Rpdml0eV90aW1lcj1BY3Rpdml0eVRpbWVyKCkKYWN0aXZpdHk9Tm9uZQpsYXN0X2FjdGl2aXR5X3RleHQ9JycKZGVmIHJlcG9ydChzKTogcm9vdC5hZnRlcigwLGxhbWJkYTpzdGF0dXMuc2V0KHMpKQpkZWYgdmFsdWVzKCk6IHJldHVybiB7azp2LmdldCgpLnN0cmlwKCkgZm9yIGssdiBpbiBmaWVsZHMuaXRlbXMoKX0KZGVmIHNhdmUoKToKIGM9dmFsdWVzKCk7IGNbJ2tlZXBhbGl2ZSddPWtlZXBhbGl2ZV9lbmFibGVkLmdldCgpCiBDRkcud3JpdGVfdGV4dChqc29uLmR1bXBzKGMsZW5zdXJlX2FzY2lpPUZhbHNlKSxlbmNvZGluZz0ndXRmOCcpCmRlZiBjb25maXJtX2tlZXBhbGl2ZSgpOgogaWYga2VlcGFsaXZlX2VuYWJsZWQuZ2V0KCk6CiAgb2s9bWVzc2FnZWJveC5hc2t5ZXNubygn7J6Q66as67mE7JuAIOuwqeyngCDsgqzsmqkg7ZmV7J24JywKICAgJ+ydtCDquLDriqXsnYAgNeu2hCDsnbTsg4Eg7J6F66Cl7J20IOyXhuydhCDrlYwgRkPsmKjrnbzsnbgg7LC97JeQIFNoaWZ066W8IO2VnCDrsogg7J6F66Cl7ZWp64uI64ukLlxuXG4nCiAgICfrsJjrs7Ug7J6Q64+ZIOyhsOyekeydgCDqsozsnoQg7Jq07JiB7KCV7LGFIOychOuwmOycvOuhnCDtjJDri6jrkKAg7IiYIOyeiOyKteuLiOuLpC4gJwogICAn7Iuk7KCcIOyYqOudvOyduCDsnKDsp4Ag7Zqo6rO864qUIO2ZleyduOuQmOyngCDslYrslZjsirXri4jri6QuIOuMgOq4sOyLpOyXkOyEnOunjCDsgqzsmqntlZjqs6Ag6rK96riwIOyghOyXkCDrsJjrk5zsi5wg6rCQ7Iuc66W8IOykkeyngO2VmOyEuOyalC5cblxuJwogICAn6rCc7J247JqpIOyYteyFmOydhCDtmZzshLHtmZTtlZjsi5zqsqDsirXri4jquYw/JykKICBpZiBub3Qgb2s6IGtlZXBhbGl2ZV9lbmFibGVkLnNldChGYWxzZSkKIHNhdmUoKQoga2VlcGFsaXZlX3N0YXR1cy5zZXQoJ+yekOumrOu5hOybgCDrsKnsp4A6IOqwkOyLnCDsi5zsnpEg7IucIOyekeuPmScgaWYga2VlcGFsaXZlX2VuYWJsZWQuZ2V0KCkgZWxzZSAn7J6Q66as67mE7JuAIOuwqeyngDog6rq87KeQJykKZGVmIHN0YXJ0X2FjdGl2aXR5KCk6CiBnbG9iYWwgYWN0aXZpdHksbGFzdF9hY3Rpdml0eV90ZXh0CiBhY3Rpdml0eV90aW1lci5zdG9wKCk7IGFjdGl2aXR5PU5vbmU7IGxhc3RfYWN0aXZpdHlfdGV4dD0nJwogaWYgbm90IGtlZXBhbGl2ZV9lbmFibGVkLmdldCgpOgogIGtlZXBhbGl2ZV9zdGF0dXMuc2V0KCfsnpDrpqzruYTsm4Ag67Cp7KeAOiDqurzsp5AnKTsgcmV0dXJuCiB0cnk6CiAgYWN0aXZpdHk9V2luZG93c0FjdGl2aXR5KCkKICBhY3Rpdml0eV90aW1lci5zdGFydCh0aW1lLm1vbm90b25pYygpKQogIGtlZXBhbGl2ZV9zdGF0dXMuc2V0KCfsnpDrpqzruYTsm4Ag67Cp7KeAOiA167aEIOustOyeheugpSDrjIDquLAnKQogZXhjZXB0IEV4Y2VwdGlvbiBhcyBlOgogIGtlZXBhbGl2ZV9zdGF0dXMuc2V0KCfsnpDrpqzruYTsm4Ag67Cp7KeAIOyYpOulmDogJytzdHIoZSkpCmRlZiBzdG9wX2FjdGl2aXR5KCk6CiBnbG9iYWwgYWN0aXZpdHkKIGFjdGl2aXR5X3RpbWVyLnN0b3AoKTsgYWN0aXZpdHk9Tm9uZQoga2VlcGFsaXZlX3N0YXR1cy5zZXQoJ+yekOumrOu5hOybgCDrsKnsp4A6IOykkeyngCcpCmRlZiBhY3Rpdml0eV90aWNrKCk6CiBnbG9iYWwgbGFzdF9hY3Rpdml0eV90ZXh0CiBpZiBydW5uaW5nLmlzX3NldCgpIGFuZCBhY3Rpdml0eSBpcyBub3QgTm9uZSBhbmQgYWN0aXZpdHlfdGltZXIuZGVhZGxpbmUgaXMgbm90IE5vbmU6CiAgdHJ5OgogICBzdGF0ZSx2YWx1ZT1hY3Rpdml0eV90aW1lci5jaGVjayh0aW1lLm1vbm90b25pYygpLGFjdGl2aXR5LmlkbGVfc2Vjb25kcygpLAogICAgIGFjdGl2aXR5LmZvcmVncm91bmRfZ2FtZSxsYW1iZGEgaHduZDogcnVubmluZy5pc19zZXQoKSBhbmQgYWN0aXZpdHkuc2VuZF9zaGlmdChod25kKSkKICAgaWYgc3RhdGU9PSdzZW50JzoKICAgIGxhc3RfYWN0aXZpdHlfdGV4dD0nIC8g7LWc6re8IOyghOyGoSAnK3RpbWUuc3RyZnRpbWUoJyVIOiVNOiVTJykrJyAoJytzdHIodmFsdWUpKyftmowpJwogICAga2VlcGFsaXZlX3N0YXR1cy5zZXQoJ1NoaWZ0IOyeheugpSDsoITshqEnK2xhc3RfYWN0aXZpdHlfdGV4dCkKICAgZWxpZiBzdGF0ZT09J3dhaXRpbmcnOgogICAga2VlcGFsaXZlX3N0YXR1cy5zZXQoJ+yekOumrOu5hOybgCDrsKnsp4A6IOustOyeheugpSDsnKDsp4Ag7IucIOuLpOydjCDsnoXroKXquYzsp4AgJytmJ3t2YWx1ZS8vNjB9Ont2YWx1ZSU2MDowMmR9JytsYXN0X2FjdGl2aXR5X3RleHQpCiAgIGVsaWYgc3RhdGU9PSdub19nYW1lJzoKICAgIGtlZXBhbGl2ZV9zdGF0dXMuc2V0KCfsnpDrpqzruYTsm4Ag67Cp7KeAOiBGQ+yYqOudvOyduCDssL0g7Zmc7ISx7ZmUIOuMgOq4sCcrbGFzdF9hY3Rpdml0eV90ZXh0KQogICBlbGlmIHN0YXRlPT0nc2tpcHBlZCc6CiAgICBrZWVwYWxpdmVfc3RhdHVzLnNldCgn7J6Q66as67mE7JuAIOuwqeyngDog7J6F66ClIOyhsOqxtCDrs4Dqsr0sIOuMgOq4sCcrbGFzdF9hY3Rpdml0eV90ZXh0KQogIGV4Y2VwdCBFeGNlcHRpb24gYXMgZToKICAgYWN0aXZpdHlfdGltZXIuc3RvcCgpCiAgIGtlZXBhbGl2ZV9zdGF0dXMuc2V0KCfsnpDrpqzruYTsm4Ag67Cp7KeAIOykkeuLqDogJytzdHIoZSkpCiByb290LmFmdGVyKDEwMDAsYWN0aXZpdHlfdGljaykKZGVmIHNlbmQoYyxzKToKIHU9dXJsc3BsaXQoY1sndG9rZW4nXSkKIGlmIHUuc2NoZW1lIT0naHR0cHMnIG9yIHUubmV0bG9jIT0nZGlzY29yZC5jb20nIG9yIG5vdCByZS5mdWxsbWF0Y2gocicvYXBpL3dlYmhvb2tzL1xkKy9bQS1aYS16MC05Xy1dKycsdS5wYXRoKSBvciB1LnF1ZXJ5IG9yIHUuZnJhZ21lbnQ6IHJhaXNlIFZhbHVlRXJyb3IoJ+ybue2bhSBVUkwg7ZmV7J24JykKIHI9cmVxdWVzdHMucG9zdChjWyd0b2tlbiddLGpzb249eydjb250ZW50JzpzWzoyMDAwXSwnYWxsb3dlZF9tZW50aW9ucyc6eydwYXJzZSc6W119fSx0aW1lb3V0PTEyLGFsbG93X3JlZGlyZWN0cz1GYWxzZSkKIGlmIG5vdCAyMDA8PXIuc3RhdHVzX2NvZGU8MzAwOiByYWlzZSBSdW50aW1lRXJyb3IoJ0Rpc2NvcmQgSFRUUCAnK3N0cihyLnN0YXR1c19jb2RlKSkKZGVmIHNlbGVjdCgpOgogcm9vdC53aXRoZHJhdygpOyByb290LmFmdGVyKDQwMCxvdmVybGF5KQpkZWYgb3ZlcmxheSgpOgogdz10ay5Ub3BsZXZlbChyb290KTsgdy5hdHRyaWJ1dGVzKCctZnVsbHNjcmVlbicsVHJ1ZSk7IHcuYXR0cmlidXRlcygnLWFscGhhJywuMjUpOyBjdj10ay5DYW52YXModyxiZz0nYmxhY2snLGN1cnNvcj0nY3Jvc3MnKTsgY3YucGFjayhmaWxsPSdib3RoJyxleHBhbmQ9VHJ1ZSk7IHA9W10KIGRlZiBkb3duKGUpOiBwWzpdPVtlLnhfcm9vdCxlLnlfcm9vdF07IGN2LmRlbGV0ZSgnYWxsJyk7IGN2LmNyZWF0ZV9yZWN0YW5nbGUoZS54LGUueSxlLngsZS55LG91dGxpbmU9J3JlZCcsd2lkdGg9Myx0YWdzPSdyJykKIGRlZiBtb3ZlKGUpOgogIGlmIHA6IGN2LmNvb3JkcygncicscFswXS13LndpbmZvX3Jvb3R4KCkscFsxXS13LndpbmZvX3Jvb3R5KCksZS54LGUueSkKIGRlZiB1cChlKToKICBpZiBwOiBmaWVsZHNbJ3JlZ2lvbiddLnNldCgnLCcuam9pbihtYXAoc3RyLFttaW4ocFswXSxlLnhfcm9vdCksbWluKHBbMV0sZS55X3Jvb3QpLG1heChwWzBdLGUueF9yb290KSxtYXgocFsxXSxlLnlfcm9vdCldKSkpCiAgdy5kZXN0cm95KCk7IHJvb3QuZGVpY29uaWZ5KCk7IHNhdmUoKQogY3YuYmluZCgnPEJ1dHRvblByZXNzLTE+Jyxkb3duKTsgY3YuYmluZCgnPEIxLU1vdGlvbj4nLG1vdmUpOyBjdi5iaW5kKCc8QnV0dG9uUmVsZWFzZS0xPicsdXApOyB3LmJpbmQoJzxFc2NhcGU+JyxsYW1iZGEgZToody5kZXN0cm95KCkscm9vdC5kZWljb25pZnkoKSkpCmRlZiBidXR0b25zKGFjdGl2ZSk6CiBzdGFydF9idG4uY29uZmlndXJlKGJnPScjMjI4YjQ1JyBpZiBhY3RpdmUgZWxzZSAnI2RkZGRkZCcsdGV4dD0n6rCQ7IucIOykkScgaWYgYWN0aXZlIGVsc2UgJ+qwkOyLnCDsi5zsnpEnLHN0YXRlPSdkaXNhYmxlZCcgaWYgYWN0aXZlIGVsc2UgJ25vcm1hbCcsZGlzYWJsZWRmb3JlZ3JvdW5kPSd3aGl0ZScpCiBzdG9wX2J0bi5jb25maWd1cmUoc3RhdGU9J25vcm1hbCcgaWYgYWN0aXZlIGVsc2UgJ2Rpc2FibGVkJykKIGtlZXBhbGl2ZV9jaGVjay5jb25maWd1cmUoc3RhdGU9J2Rpc2FibGVkJyBpZiBhY3RpdmUgZWxzZSAnbm9ybWFsJykKIGlmIG5vdCBhY3RpdmU6IHN0b3BfYWN0aXZpdHkoKQpkZWYgc3RvcCgpOiBydW5uaW5nLmNsZWFyKCk7IHN0b3BfYWN0aXZpdHkoKTsgc3RhdHVzLnNldCgn6rCQ7IucIOykkeyngCDspJEuLi4nKQpkZWYgbG9vcChjLGJveCxwYXQpOgogc2Vlbj1kZXF1ZShtYXhsZW49MTAwKTsgZmlyc3Q9VHJ1ZQogdHJ5OgogIGlmICdrb3InIG5vdCBpbiBweXRlc3NlcmFjdC5nZXRfbGFuZ3VhZ2VzKGNvbmZpZz0nJyk6IHJhaXNlIFJ1bnRpbWVFcnJvcign7ZWc6rWt7Ja0IE9DUiDslrjslrTtjKkg7ZWE7JqUJykKICBzZW5kKGMsJ0ZD7Jio65287J24IOq3k+yGjeunkCDqsJDsi5zqsIAg7Iuc7J6R65CY7JeI7Iq164uI64ukLiAo7J6Q64+ZIOyXsOqysCDthYzsiqTtirgpJykKICB3aGlsZSBydW5uaW5nLmlzX3NldCgpOgogICBpbT1JbWFnZU9wcy5hdXRvY29udHJhc3QoSW1hZ2VPcHMuZ3JheXNjYWxlKEltYWdlR3JhYi5ncmFiKGJib3g9Ym94LGFsbF9zY3JlZW5zPVRydWUpKSk7IGltPWltLnJlc2l6ZSgoaW0ud2lkdGgqMixpbS5oZWlnaHQqMikpCiAgIHJhdz1weXRlc3NlcmFjdC5pbWFnZV90b19zdHJpbmcoaW0sbGFuZz0na29yK2VuZycsY29uZmlnPSctLXBzbSA2Jyx0aW1lb3V0PTE1KQogICBsaW5lcz1bJyAnLmpvaW4oeC5zcGxpdCgpKSBmb3IgeCBpbiByYXcuc3BsaXRsaW5lcygpIGlmIHBhdC5zZWFyY2goeCldCiAgIGZvciBsaW5lIGluIGxpbmVzOgogICAgaWYgbGluZSBub3QgaW4gc2VlbjoKICAgICBpZiBub3QgZmlyc3Q6IHNlbmQoYywnRkPsmKjrnbzsnbgg6reT7IaN66eQIOqwkOyngCAoT0NSKVxuJytsaW5lKQogICAgIHNlZW4uYXBwZW5kKGxpbmUpCiAgIGZpcnN0PUZhbHNlOyByZXBvcnQoJ+qwkOyLnCDspJEgLyAnKygnIC8gJy5qb2luKGxpbmVzKVstMTMwOl0gb3IgJ+ydvOy5mCDsl4bsnYwnKSk7IHRpbWUuc2xlZXAoMikKICByZXBvcnQoJ+qwkOyLnCDspJHsp4DrkKgnKQogZXhjZXB0IEV4Y2VwdGlvbiBhcyBlOiByZXBvcnQoJ+ykkeuLqDogJysodHlwZShlKS5fX25hbWVfXyBpZiBpc2luc3RhbmNlKGUscmVxdWVzdHMuUmVxdWVzdEV4Y2VwdGlvbikgZWxzZSBzdHIoZSkucmVwbGFjZShjWyd0b2tlbiddLCdb7Ju57ZuFXScpKSkKIGZpbmFsbHk6CiAgcnVubmluZy5jbGVhcigpOyByb290LmFmdGVyKDAsbGFtYmRhOmJ1dHRvbnMoRmFsc2UpKQpkZWYgc3RhcnQoKToKIGdsb2JhbCB3b3JrZXIKIGlmIHdvcmtlciBhbmQgd29ya2VyLmlzX2FsaXZlKCk6IHJldHVybgogYz12YWx1ZXMoKQogdHJ5OgogIGJveD10dXBsZShtYXAoaW50LGNbJ3JlZ2lvbiddLnNwbGl0KCcsJykpKTsgYXNzZXJ0IGxlbihib3gpPT00IGFuZCBib3hbMl0+Ym94WzBdIGFuZCBib3hbM10+Ym94WzFdOyBwYXQ9cmUuY29tcGlsZShjWydwYXR0ZXJuJ10pOyBhc3NlcnQgY1sndG9rZW4nXSBhbmQgY1sncGF0dGVybiddOyBzYXZlKCkKIGV4Y2VwdCBFeGNlcHRpb246IG1lc3NhZ2Vib3guc2hvd2Vycm9yKCfshKTsoJUg7Jik66WYJywn7Ju57ZuFIFVSTCwg6rCQ7IucIOyYgeyXrSwg7YyQ67OE7Iud7J2EIO2ZleyduO2VmOyEuOyalC4nKTsgcmV0dXJuCiBydW5uaW5nLnNldCgpOyBidXR0b25zKFRydWUpOyBzdGF0dXMuc2V0KCfsl7DqsrAg7YWM7Iqk7Yq4IOykkS4uLicpOyB3b3JrZXI9dGhyZWFkaW5nLlRocmVhZCh0YXJnZXQ9bG9vcCxhcmdzPShjLGJveCxwYXQpLGRhZW1vbj1UcnVlKTsgc3RhcnRfYWN0aXZpdHkoKTsgd29ya2VyLnN0YXJ0KCkKZGVmIHRlc3QoKToKIGM9dmFsdWVzKCk7IHNhdmUoKQogZGVmIGpvYigpOgogIHRyeTogc2VuZChjLCdGQ+yYqOudvOyduCDslYzrprwg7Jew6rKwIO2FjOyKpO2KuCcpOyByZXBvcnQoJ+2FjOyKpO2KuCDsoITshqEg7ISx6rO1JykKICBleGNlcHQgRXhjZXB0aW9uIGFzIGU6IHJlcG9ydCgn7KCE7IahIOyLpO2MqDogJyt0eXBlKGUpLl9fbmFtZV9fKQogdGhyZWFkaW5nLlRocmVhZCh0YXJnZXQ9am9iLGRhZW1vbj1UcnVlKS5zdGFydCgpCmRlZiBjbG9zZSgpOgogc2F2ZSgpOyBydW5uaW5nLmNsZWFyKCk7IHN0b3BfYWN0aXZpdHkoKTsgcm9vdC5kZXN0cm95KCkKZm9yIGxhYmVsLGZuIGluIFsoJ+qwkOyLnCDsmIHsl60g7ISg7YOdICjso7wg66qo64uI7YSwKScsc2VsZWN0KSwoJ+uUlOyKpOy9lOuTnCDthYzsiqTtirgg7KCE7IahJyx0ZXN0KSwoJ+yEpOyglSDsoIDsnqUnLHNhdmUpXTogdGsuQnV0dG9uKHJvb3QsdGV4dD1sYWJlbCxjb21tYW5kPWZuKS5wYWNrKGZpbGw9J3gnLHBhZHg9MTIscGFkeT0zKQprZWVwYWxpdmVfY2hlY2s9dGsuQ2hlY2tidXR0b24ocm9vdCx0ZXh0PSfsnpDrpqzruYTsm4Ag67Cp7KeAICg167aEIOustOyeheugpSDsi5wgU2hpZnQgMe2ajCDCtyDrjIDquLDsi6Qg7KCE7JqpKScsdmFyaWFibGU9a2VlcGFsaXZlX2VuYWJsZWQsY29tbWFuZD1jb25maXJtX2tlZXBhbGl2ZSkKa2VlcGFsaXZlX2NoZWNrLnBhY2soYW5jaG9yPSd3JyxwYWR4PTEyLHBhZHk9NCkKc3RhcnRfYnRuPXRrLkJ1dHRvbihyb290LGNvbW1hbmQ9c3RhcnQpOyBzdGFydF9idG4ucGFjayhmaWxsPSd4JyxwYWR4PTEyLHBhZHk9MykKc3RvcF9idG49dGsuQnV0dG9uKHJvb3QsdGV4dD0n6rCQ7IucIOykkeyngCcsY29tbWFuZD1zdG9wKTsgc3RvcF9idG4ucGFjayhmaWxsPSd4JyxwYWR4PTEyLHBhZHk9MykKYnV0dG9ucyhGYWxzZSkKdGsuTGFiZWwocm9vdCx0ZXh0dmFyaWFibGU9c3RhdHVzLHdyYXBsZW5ndGg9NTkwKS5wYWNrKHBhZHg9MTIscGFkeT04KQp0ay5MYWJlbChyb290LHRleHR2YXJpYWJsZT1rZWVwYWxpdmVfc3RhdHVzLHdyYXBsZW5ndGg9NTkwLGZnPScjMTg1YjM1JykucGFjayhwYWR4PTEyLHBhZHk9NCkKcm9vdC5hZnRlcigxMDAwLGFjdGl2aXR5X3RpY2spCnJvb3QucHJvdG9jb2woJ1dNX0RFTEVURV9XSU5ET1cnLGNsb3NlKTsgcm9vdC5tYWlubG9vcCgpCg==","idle_input.py":"IiIiT3B0aW9uYWwsIGxvY2FsLW9ubHkgV2luZG93cyBsb2JieSBhY3Rpdml0eSBpbnB1dC4iIiIKaW1wb3J0IGN0eXBlcwpmcm9tIGN0eXBlcyBpbXBvcnQgd2ludHlwZXMKaW1wb3J0IG9zCmltcG9ydCB0aW1lCgpJTlRFUlZBTCA9IDMwMApHQU1FX0VYRVMgPSBmcm96ZW5zZXQoKCJmY3pmLmV4ZSIsICJmaWZhNHpmLmV4ZSIpKQoKCmNsYXNzIEFjdGl2aXR5VGltZXI6CiAgICBkZWYgX19pbml0X18oc2VsZiwgaW50ZXJ2YWw9SU5URVJWQUwpOgogICAgICAgIHNlbGYuaW50ZXJ2YWwgPSBpbnRlcnZhbAogICAgICAgIHNlbGYuZGVhZGxpbmUgPSBOb25lCiAgICAgICAgc2VsZi5jb3VudCA9IDAKICAgICAgICBzZWxmLmxhc3Rfc2VudCA9IE5vbmUKCiAgICBkZWYgc3RhcnQoc2VsZiwgbm93KToKICAgICAgICBzZWxmLmRlYWRsaW5lID0gbm93ICsgc2VsZi5pbnRlcnZhbAogICAgICAgIHNlbGYuY291bnQgPSAwCiAgICAgICAgc2VsZi5sYXN0X3NlbnQgPSBOb25lCgogICAgZGVmIHN0b3Aoc2VsZik6CiAgICAgICAgc2VsZi5kZWFkbGluZSA9IE5vbmUKCiAgICBkZWYgY2hlY2soc2VsZiwgbm93LCBpZGxlX3NlY29uZHMsIGZvcmVncm91bmQsIHNlbmQpOgogICAgICAgIGlmIHNlbGYuZGVhZGxpbmUgaXMgTm9uZToKICAgICAgICAgICAgcmV0dXJuICJvZmYiLCAwCiAgICAgICAgcmVtYWluaW5nID0gbWF4KHNlbGYuZGVhZGxpbmUgLSBub3csIHNlbGYuaW50ZXJ2YWwgLSBpZGxlX3NlY29uZHMsIDApCiAgICAgICAgaWYgcmVtYWluaW5nID4gMDoKICAgICAgICAgICAgcmV0dXJuICJ3YWl0aW5nIiwgaW50KHJlbWFpbmluZyArIDAuOTk5KQogICAgICAgIHRhcmdldCA9IGZvcmVncm91bmQoKQogICAgICAgIGlmIG5vdCB0YXJnZXQ6CiAgICAgICAgICAgIHJldHVybiAibm9fZ2FtZSIsIDAKICAgICAgICAjIFJlLWNoZWNrIGZvY3VzIGFuZCBhY3R1YWwgaWRsZW5lc3MgaW5zaWRlIHRoZSBXaW5kb3dzIHNlbmRlci4KICAgICAgICBpZiBub3Qgc2VuZCh0YXJnZXQpOgogICAgICAgICAgICByZXR1cm4gInNraXBwZWQiLCAwCiAgICAgICAgc2VsZi5jb3VudCArPSAxCiAgICAgICAgc2VsZi5sYXN0X3NlbnQgPSBub3cKICAgICAgICBzZWxmLmRlYWRsaW5lID0gbm93ICsgc2VsZi5pbnRlcnZhbAogICAgICAgIHJldHVybiAic2VudCIsIHNlbGYuY291bnQKCgpjbGFzcyBXaW5kb3dzQWN0aXZpdHk6CiAgICBkZWYgX19pbml0X18oc2VsZik6CiAgICAgICAgaWYgb3MubmFtZSAhPSAibnQiOgogICAgICAgICAgICByYWlzZSBSdW50aW1lRXJyb3IoIldpbmRvd3Psl5DshJzrp4wg7IKs7Jqp7ZWgIOyImCDsnojsirXri4jri6QuIikKICAgICAgICBzZWxmLnVzZXIgPSBjdHlwZXMuV2luRExMKCJ1c2VyMzIiLCB1c2VfbGFzdF9lcnJvcj1UcnVlKQogICAgICAgIHNlbGYua2VybmVsID0gY3R5cGVzLldpbkRMTCgia2VybmVsMzIiLCB1c2VfbGFzdF9lcnJvcj1UcnVlKQoKICAgICAgICBjbGFzcyBMQVNUSU5QVVRJTkZPKGN0eXBlcy5TdHJ1Y3R1cmUpOgogICAgICAgICAgICBfZmllbGRzXyA9IFsoImNiU2l6ZSIsIHdpbnR5cGVzLlVJTlQpLCAoImR3VGltZSIsIHdpbnR5cGVzLkRXT1JEKV0KCiAgICAgICAgY2xhc3MgTU9VU0VJTlBVVChjdHlwZXMuU3RydWN0dXJlKToKICAgICAgICAgICAgX2ZpZWxkc18gPSBbCiAgICAgICAgICAgICAgICAoImR4Iiwgd2ludHlwZXMuTE9ORyksICgiZHkiLCB3aW50eXBlcy5MT05HKSwKICAgICAgICAgICAgICAgICgibW91c2VEYXRhIiwgd2ludHlwZXMuRFdPUkQpLCAoImR3RmxhZ3MiLCB3aW50eXBlcy5EV09SRCksCiAgICAgICAgICAgICAgICAoInRpbWUiLCB3aW50eXBlcy5EV09SRCksICgiZHdFeHRyYUluZm8iLCBjdHlwZXMuY19zaXplX3QpLAogICAgICAgICAgICBdCgogICAgICAgIGNsYXNzIEtFWUJESU5QVVQoY3R5cGVzLlN0cnVjdHVyZSk6CiAgICAgICAgICAgIF9maWVsZHNfID0gWwogICAgICAgICAgICAgICAgKCJ3VmsiLCB3aW50eXBlcy5XT1JEKSwgKCJ3U2NhbiIsIHdpbnR5cGVzLldPUkQpLAogICAgICAgICAgICAgICAgKCJkd0ZsYWdzIiwgd2ludHlwZXMuRFdPUkQpLCAoInRpbWUiLCB3aW50eXBlcy5EV09SRCksCiAgICAgICAgICAgICAgICAoImR3RXh0cmFJbmZvIiwgY3R5cGVzLmNfc2l6ZV90KSwKICAgICAgICAgICAgXQoKICAgICAgICBjbGFzcyBIQVJEV0FSRUlOUFVUKGN0eXBlcy5TdHJ1Y3R1cmUpOgogICAgICAgICAgICBfZmllbGRzXyA9IFsKICAgICAgICAgICAgICAgICgidU1zZyIsIHdpbnR5cGVzLkRXT1JEKSwgKCJ3UGFyYW1MIiwgd2ludHlwZXMuV09SRCksCiAgICAgICAgICAgICAgICAoIndQYXJhbUgiLCB3aW50eXBlcy5XT1JEKSwKICAgICAgICAgICAgXQoKICAgICAgICBjbGFzcyBJTlBVVFVOSU9OKGN0eXBlcy5Vbmlvbik6CiAgICAgICAgICAgIF9maWVsZHNfID0gWygibWkiLCBNT1VTRUlOUFVUKSwgKCJraSIsIEtFWUJESU5QVVQpLCAoImhpIiwgSEFSRFdBUkVJTlBVVCldCgogICAgICAgIGNsYXNzIElOUFVUKGN0eXBlcy5TdHJ1Y3R1cmUpOgogICAgICAgICAgICBfYW5vbnltb3VzXyA9ICgiZGF0YSIsKQogICAgICAgICAgICBfZmllbGRzXyA9IFsoInR5cGUiLCB3aW50eXBlcy5EV09SRCksICgiZGF0YSIsIElOUFVUVU5JT04pXQoKICAgICAgICBzZWxmLkxBU1RJTlBVVElORk8gPSBMQVNUSU5QVVRJTkZPCiAgICAgICAgc2VsZi5JTlBVVCA9IElOUFVUCiAgICAgICAgc2VsZi5LRVlCRElOUFVUID0gS0VZQkRJTlBVVAogICAgICAgIHNlbGYudXNlci5HZXRMYXN0SW5wdXRJbmZvLmFyZ3R5cGVzID0gW2N0eXBlcy5QT0lOVEVSKExBU1RJTlBVVElORk8pXQogICAgICAgIHNlbGYudXNlci5HZXRMYXN0SW5wdXRJbmZvLnJlc3R5cGUgPSB3aW50eXBlcy5CT09MCiAgICAgICAgc2VsZi51c2VyLkdldEZvcmVncm91bmRXaW5kb3cuYXJndHlwZXMgPSBbXQogICAgICAgIHNlbGYudXNlci5HZXRGb3JlZ3JvdW5kV2luZG93LnJlc3R5cGUgPSB3aW50eXBlcy5IV05ECiAgICAgICAgc2VsZi51c2VyLkdldFdpbmRvd1RocmVhZFByb2Nlc3NJZC5hcmd0eXBlcyA9IFsKICAgICAgICAgICAgd2ludHlwZXMuSFdORCwgY3R5cGVzLlBPSU5URVIod2ludHlwZXMuRFdPUkQpCiAgICAgICAgXQogICAgICAgIHNlbGYudXNlci5HZXRXaW5kb3dUaHJlYWRQcm9jZXNzSWQucmVzdHlwZSA9IHdpbnR5cGVzLkRXT1JECiAgICAgICAgc2VsZi51c2VyLkdldEFzeW5jS2V5U3RhdGUuYXJndHlwZXMgPSBbY3R5cGVzLmNfaW50XQogICAgICAgIHNlbGYudXNlci5HZXRBc3luY0tleVN0YXRlLnJlc3R5cGUgPSBjdHlwZXMuY19zaG9ydAogICAgICAgIHNlbGYudXNlci5TZW5kSW5wdXQuYXJndHlwZXMgPSBbCiAgICAgICAgICAgIHdpbnR5cGVzLlVJTlQsIGN0eXBlcy5QT0lOVEVSKElOUFVUKSwgY3R5cGVzLmNfaW50CiAgICAgICAgXQogICAgICAgIHNlbGYudXNlci5TZW5kSW5wdXQucmVzdHlwZSA9IHdpbnR5cGVzLlVJTlQKICAgICAgICBzZWxmLmtlcm5lbC5HZXRUaWNrQ291bnQuYXJndHlwZXMgPSBbXQogICAgICAgIHNlbGYua2VybmVsLkdldFRpY2tDb3VudC5yZXN0eXBlID0gd2ludHlwZXMuRFdPUkQKICAgICAgICBzZWxmLmtlcm5lbC5PcGVuUHJvY2Vzcy5hcmd0eXBlcyA9IFsKICAgICAgICAgICAgd2ludHlwZXMuRFdPUkQsIHdpbnR5cGVzLkJPT0wsIHdpbnR5cGVzLkRXT1JECiAgICAgICAgXQogICAgICAgIHNlbGYua2VybmVsLk9wZW5Qcm9jZXNzLnJlc3R5cGUgPSB3aW50eXBlcy5IQU5ETEUKICAgICAgICBzZWxmLmtlcm5lbC5RdWVyeUZ1bGxQcm9jZXNzSW1hZ2VOYW1lVy5hcmd0eXBlcyA9IFsKICAgICAgICAgICAgd2ludHlwZXMuSEFORExFLCB3aW50eXBlcy5EV09SRCwgd2ludHlwZXMuTFBXU1RSLAogICAgICAgICAgICBjdHlwZXMuUE9JTlRFUih3aW50eXBlcy5EV09SRCksCiAgICAgICAgXQogICAgICAgIHNlbGYua2VybmVsLlF1ZXJ5RnVsbFByb2Nlc3NJbWFnZU5hbWVXLnJlc3R5cGUgPSB3aW50eXBlcy5CT09MCiAgICAgICAgc2VsZi5rZXJuZWwuQ2xvc2VIYW5kbGUuYXJndHlwZXMgPSBbd2ludHlwZXMuSEFORExFXQogICAgICAgIHNlbGYua2VybmVsLkNsb3NlSGFuZGxlLnJlc3R5cGUgPSB3aW50eXBlcy5CT09MCgogICAgZGVmIGlkbGVfc2Vjb25kcyhzZWxmKToKICAgICAgICBpbmZvID0gc2VsZi5MQVNUSU5QVVRJTkZPKCkKICAgICAgICBpbmZvLmNiU2l6ZSA9IGN0eXBlcy5zaXplb2YoaW5mbykKICAgICAgICBpZiBub3Qgc2VsZi51c2VyLkdldExhc3RJbnB1dEluZm8oY3R5cGVzLmJ5cmVmKGluZm8pKToKICAgICAgICAgICAgcmFpc2UgUnVudGltZUVycm9yKCJXaW5kb3dzIOyeheugpSDrjIDquLAg7Iuc6rCE7J2EIO2ZleyduO2VoCDsiJgg7JeG7Iq164uI64ukLiIpCiAgICAgICAgcmV0dXJuICgoc2VsZi5rZXJuZWwuR2V0VGlja0NvdW50KCkgLSBpbmZvLmR3VGltZSkgJiAweEZGRkZGRkZGKSAvIDEwMDAKCiAgICBkZWYgZm9yZWdyb3VuZF9nYW1lKHNlbGYpOgogICAgICAgIGh3bmQgPSBzZWxmLnVzZXIuR2V0Rm9yZWdyb3VuZFdpbmRvdygpCiAgICAgICAgaWYgbm90IGh3bmQ6CiAgICAgICAgICAgIHJldHVybiBOb25lCiAgICAgICAgcGlkID0gd2ludHlwZXMuRFdPUkQoKQogICAgICAgIGlmIG5vdCBzZWxmLnVzZXIuR2V0V2luZG93VGhyZWFkUHJvY2Vzc0lkKGh3bmQsIGN0eXBlcy5ieXJlZihwaWQpKToKICAgICAgICAgICAgcmV0dXJuIE5vbmUKICAgICAgICBoYW5kbGUgPSBzZWxmLmtlcm5lbC5PcGVuUHJvY2VzcygweDEwMDAsIEZhbHNlLCBwaWQudmFsdWUpCiAgICAgICAgaWYgbm90IGhhbmRsZToKICAgICAgICAgICAgcmV0dXJuIE5vbmUKICAgICAgICB0cnk6CiAgICAgICAgICAgIGJ1ZmZlciA9IGN0eXBlcy5jcmVhdGVfdW5pY29kZV9idWZmZXIoMzI3NjgpCiAgICAgICAgICAgIHNpemUgPSB3aW50eXBlcy5EV09SRChsZW4oYnVmZmVyKSkKICAgICAgICAgICAgaWYgbm90IHNlbGYua2VybmVsLlF1ZXJ5RnVsbFByb2Nlc3NJbWFnZU5hbWVXKGhhbmRsZSwgMCwgYnVmZmVyLCBjdHlwZXMuYnlyZWYoc2l6ZSkpOgogICAgICAgICAgICAgICAgcmV0dXJuIE5vbmUKICAgICAgICAgICAgZXhlID0gb3MucGF0aC5iYXNlbmFtZShidWZmZXIudmFsdWUpLmNhc2Vmb2xkKCkKICAgICAgICAgICAgaWYgZXhlIG5vdCBpbiBHQU1FX0VYRVM6CiAgICAgICAgICAgICAgICByZXR1cm4gTm9uZQogICAgICAgIGZpbmFsbHk6CiAgICAgICAgICAgIHNlbGYua2VybmVsLkNsb3NlSGFuZGxlKGhhbmRsZSkKICAgICAgICBpZiBzZWxmLnVzZXIuR2V0Rm9yZWdyb3VuZFdpbmRvdygpICE9IGh3bmQ6CiAgICAgICAgICAgIHJldHVybiBOb25lCiAgICAgICAgcmV0dXJuIGh3bmQKCiAgICBkZWYgc2VuZF9zaGlmdChzZWxmLCB0YXJnZXQpOgogICAgICAgICMgTmV2ZXIgYWN0aXZhdGUgYSB3aW5kb3cgb3Igc2VuZCBpbnB1dCBpbnRvIGEgZGlmZmVyZW50IGFwcC4KICAgICAgICBpZiBzZWxmLmZvcmVncm91bmRfZ2FtZSgpICE9IHRhcmdldCBvciBzZWxmLmlkbGVfc2Vjb25kcygpIDwgSU5URVJWQUw6CiAgICAgICAgICAgIHJldHVybiBGYWxzZQogICAgICAgIGlmIHNlbGYudXNlci5HZXRBc3luY0tleVN0YXRlKDB4MTApICYgMHg4MDAwOiAgIyBTaGlmdCBhbHJlYWR5IGhlbGQKICAgICAgICAgICAgcmV0dXJuIEZhbHNlCiAgICAgICAgZXZlbnRzID0gKHNlbGYuSU5QVVQgKiAyKSgpCiAgICAgICAgZXZlbnRzWzBdLnR5cGUgPSBldmVudHNbMV0udHlwZSA9IDEgICMgSU5QVVRfS0VZQk9BUkQKICAgICAgICBldmVudHNbMF0ua2kgPSBzZWxmLktFWUJESU5QVVQoMHhBMCwgMCwgMCwgMCwgMCkgICMgTGVmdCBTaGlmdAogICAgICAgIGV2ZW50c1sxXS5raSA9IHNlbGYuS0VZQkRJTlBVVCgweEEwLCAwLCAyLCAwLCAwKSAgIyBLZXkgdXAKICAgICAgICBpZiBzZWxmLnVzZXIuR2V0Rm9yZWdyb3VuZFdpbmRvdygpICE9IHRhcmdldDoKICAgICAgICAgICAgcmV0dXJuIEZhbHNlCiAgICAgICAgc2VudCA9IHNlbGYudXNlci5TZW5kSW5wdXQoMiwgZXZlbnRzLCBjdHlwZXMuc2l6ZW9mKHNlbGYuSU5QVVQpKQogICAgICAgIGlmIHNlbnQgPT0gMToKICAgICAgICAgICAgIyBCZXN0IGVmZm9ydCBrZXkgcmVsZWFzZSB0byBhdm9pZCBsZWF2aW5nIGEgbW9kaWZpZXIgcHJlc3NlZC4KICAgICAgICAgICAgc2VsZi51c2VyLlNlbmRJbnB1dCgxLCBjdHlwZXMuYnlyZWYoZXZlbnRzWzFdKSwgY3R5cGVzLnNpemVvZihzZWxmLklOUFVUKSkKICAgICAgICBpZiBzZW50ICE9IDI6CiAgICAgICAgICAgIHJhaXNlIFJ1bnRpbWVFcnJvcigiV2luZG93cyDsnoXroKUg7KCE7IahIOyLpO2MqC4g6rKM7J6E7JeQ7IScIOywqOuLqO2WiOydhCDsiJgg7J6I7Iq164uI64ukLiIpCiAgICAgICAgcmV0dXJuIFRydWUK","updater.py":"IiIiQW5vbnltb3VzIEhUVFBTIHVwZGF0ZXIgZm9yIHRoZSBwdWJsaWMgRkMgT25saW5lIEFsZXJ0IHJlcG9zaXRvcnkuIiIiCmltcG9ydCBoYXNobGliCmltcG9ydCBqc29uCmltcG9ydCBvcwpmcm9tIHBhdGhsaWIgaW1wb3J0IFBhdGgKaW1wb3J0IHJlCmltcG9ydCBzaHV0aWwKaW1wb3J0IHRlbXBmaWxlCmZyb20gdXJsbGliLnJlcXVlc3QgaW1wb3J0IFJlcXVlc3QsIHVybG9wZW4KClJFUE8gPSAienp6aXp6emk4MC10ZWNoL2ZpZmEiCkJBU0UgPSBQYXRoKF9fZmlsZV9fKS5yZXNvbHZlKCkucGFyZW50Ck1BTklGRVNUID0gInB1YmxpY192ZXJzaW9uLmpzb24iCk1BTkFHRUQgPSB7ImFsZXJ0LnB5IiwgImlkbGVfaW5wdXQucHkiLCAidXBkYXRlci5weSIsICJSRUFETUUudHh0In0KTUFYX0ZJTEUgPSA1MDBfMDAwCgoKZGVmIHJlYWRfaHR0cHModXJsLCBsaW1pdCk6CiAgICByZXEgPSBSZXF1ZXN0KHVybCwgaGVhZGVycz17IlVzZXItQWdlbnQiOiAiRkNPbmxpbmVEaXNjb3JkQWxlcnQiLCAiQWNjZXB0IjogImFwcGxpY2F0aW9uL2pzb24iIGlmICJhcGkuZ2l0aHViLmNvbS8iIGluIHVybCBlbHNlICIqLyoifSkKICAgIHdpdGggdXJsb3BlbihyZXEsIHRpbWVvdXQ9MTIpIGFzIHJlczoKICAgICAgICBpZiByZXMuZ2V0dXJsKCkgIT0gdXJsOgogICAgICAgICAgICByYWlzZSBWYWx1ZUVycm9yKCLsmIjsg4HtlZjsp4Ag66q77ZWcIOuLpOyatOuhnOuTnCDso7zshowiKQogICAgICAgIGRhdGEgPSByZXMucmVhZChsaW1pdCArIDEpCiAgICAgICAgaWYgbGVuKGRhdGEpID4gbGltaXQ6CiAgICAgICAgICAgIHJhaXNlIFZhbHVlRXJyb3IoIuuLpOyatOuhnOuTnCDtgazquLAg7LSI6rO8IikKICAgICAgICByZXR1cm4gZGF0YQoKCmRlZiBjdXJyZW50X2NvbW1pdCgpOgogICAgdXJsID0gZiJodHRwczovL2FwaS5naXRodWIuY29tL3JlcG9zL3tSRVBPfS9naXQvcmVmL2hlYWRzL21haW4iCiAgICBkYXRhID0ganNvbi5sb2FkcyhyZWFkX2h0dHBzKHVybCwgMTAwXzAwMCkpCiAgICBjb21taXQgPSBkYXRhWyJvYmplY3QiXVsic2hhIl0KICAgIGlmIG5vdCBpc2luc3RhbmNlKGNvbW1pdCwgc3RyKSBvciBub3QgcmUuZnVsbG1hdGNoKHIiWzAtOWEtZl17NDB9IiwgY29tbWl0KToKICAgICAgICByYWlzZSBWYWx1ZUVycm9yKCLsu6TrsIsg7KCV67O0IOyYpOulmCIpCiAgICByZXR1cm4gY29tbWl0CgoKZGVmIHJlYWRfcmVtb3RlKG5hbWUsIGNvbW1pdCk6CiAgICBpZiBuYW1lIG5vdCBpbiBNQU5BR0VEIHwge01BTklGRVNUfSBvciBub3QgcmUuZnVsbG1hdGNoKHIiWzAtOWEtZl17NDB9IiwgY29tbWl0KToKICAgICAgICByYWlzZSBWYWx1ZUVycm9yKCLtl4jsmqnrkJjsp4Ag7JWK7J2AIO2MjOydvCDrmJDripQg7Luk67CLIikKICAgIHJldHVybiByZWFkX2h0dHBzKGYiaHR0cHM6Ly9yYXcuZ2l0aHVidXNlcmNvbnRlbnQuY29tL3tSRVBPfS97Y29tbWl0fS9wdWJsaWMve25hbWV9IiwgTUFYX0ZJTEUpCgoKZGVmIHZlcnNpb25fdHVwbGUodmVyc2lvbik6CiAgICBpZiBub3QgaXNpbnN0YW5jZSh2ZXJzaW9uLCBzdHIpIG9yIG5vdCByZS5mdWxsbWF0Y2gociJcZCtcLlxkK1wuXGQrIiwgdmVyc2lvbik6CiAgICAgICAgcmFpc2UgVmFsdWVFcnJvcigi67KE7KCEIO2YleyLnSDsmKTrpZgiKQogICAgcmV0dXJuIHR1cGxlKG1hcChpbnQsIHZlcnNpb24uc3BsaXQoIi4iKSkpCgoKZGVmIHBhcnNlX21hbmlmZXN0KHJhdyk6CiAgICBvYmogPSBqc29uLmxvYWRzKHJhdykKICAgIHZlcnNpb25fdHVwbGUob2JqWyJ2ZXJzaW9uIl0pCiAgICBmaWxlcyA9IG9ialsiZmlsZXMiXQogICAgaWYgbm90IGlzaW5zdGFuY2UoZmlsZXMsIGRpY3QpIG9yIHNldChmaWxlcykgIT0gTUFOQUdFRDoKICAgICAgICByYWlzZSBWYWx1ZUVycm9yKCLtjIzsnbwg66qp66GdIOyYpOulmCIpCiAgICBpZiBub3QgYWxsKGlzaW5zdGFuY2UoaCwgc3RyKSBhbmQgcmUuZnVsbG1hdGNoKHIiWzAtOWEtZl17NjR9IiwgaCkgZm9yIGggaW4gZmlsZXMudmFsdWVzKCkpOgogICAgICAgIHJhaXNlIFZhbHVlRXJyb3IoIu2MjOydvCDqsoDspp0g7KCV67O0IOyYpOulmCIpCiAgICByZXR1cm4gb2JqCgoKZGVmIGN1cnJlbnRfbWFuaWZlc3QoYmFzZSk6CiAgICB0cnk6CiAgICAgICAgcmV0dXJuIHBhcnNlX21hbmlmZXN0KChiYXNlIC8gTUFOSUZFU1QpLnJlYWRfYnl0ZXMoKSkKICAgIGV4Y2VwdCAoT1NFcnJvciwgVmFsdWVFcnJvciwgS2V5RXJyb3IsIFR5cGVFcnJvcik6CiAgICAgICAgcmV0dXJuIHsidmVyc2lvbiI6ICIwLjAuMCIsICJmaWxlcyI6IHt9fQoKCmRlZiBjaGVja19pbnRlZ3JpdHkoYmFzZSwgbWFuaWZlc3QpOgogICAgZm9yIG5hbWUsIGRpZ2VzdCBpbiBtYW5pZmVzdFsiZmlsZXMiXS5pdGVtcygpOgogICAgICAgIHRyeToKICAgICAgICAgICAgaWYgaGFzaGxpYi5zaGEyNTYoKGJhc2UgLyBuYW1lKS5yZWFkX2J5dGVzKCkpLmhleGRpZ2VzdCgpICE9IGRpZ2VzdDoKICAgICAgICAgICAgICAgIHJldHVybiBGYWxzZQogICAgICAgIGV4Y2VwdCBPU0Vycm9yOgogICAgICAgICAgICByZXR1cm4gRmFsc2UKICAgIHJldHVybiBzZXQobWFuaWZlc3RbImZpbGVzIl0pID09IE1BTkFHRUQKCgpkZWYgYXBwbHlfcGFja2FnZShiYXNlLCByZW1vdGVfbWFuaWZlc3RfYnl0ZXMsIHBheWxvYWRzKToKICAgIG1hbmlmZXN0ID0gcGFyc2VfbWFuaWZlc3QocmVtb3RlX21hbmlmZXN0X2J5dGVzKQogICAgaWYgc2V0KHBheWxvYWRzKSAhPSBNQU5BR0VEOgogICAgICAgIHJhaXNlIFZhbHVlRXJyb3IoIu2VhOyImCDtjIzsnbwg64iE6529IikKICAgIGZvciBuYW1lLCBkYXRhIGluIHBheWxvYWRzLml0ZW1zKCk6CiAgICAgICAgaWYgaGFzaGxpYi5zaGEyNTYoZGF0YSkuaGV4ZGlnZXN0KCkgIT0gbWFuaWZlc3RbImZpbGVzIl1bbmFtZV06CiAgICAgICAgICAgIHJhaXNlIFZhbHVlRXJyb3IoIu2VtOyLnCDrtojsnbzsuZg6ICIgKyBuYW1lKQogICAgICAgIGlmIG5hbWUuZW5kc3dpdGgoIi5weSIpOgogICAgICAgICAgICBjb21waWxlKGRhdGEsIG5hbWUsICJleGVjIikKICAgICMgU3RhZ2UgYWxsIHZhbGlkYXRlZCBmaWxlcyBmaXJzdC4gSWYgcmVwbGFjZW1lbnQgZmFpbHMsIHJlc3RvcmUgdGhlIGJhY2t1cHMuCiAgICB3aXRoIHRlbXBmaWxlLlRlbXBvcmFyeURpcmVjdG9yeShwcmVmaXg9Ii5mYy11cGRhdGUtIiwgZGlyPWJhc2UpIGFzIHRlbXA6CiAgICAgICAgc3RhZ2UgPSBQYXRoKHRlbXApCiAgICAgICAgbmV3ID0gc3RhZ2UgLyAibmV3Ijsgb2xkID0gc3RhZ2UgLyAib2xkIgogICAgICAgIG5ldy5ta2RpcigpOyBvbGQubWtkaXIoKQogICAgICAgIGVudHJpZXMgPSB7KipwYXlsb2FkcywgTUFOSUZFU1Q6IHJlbW90ZV9tYW5pZmVzdF9ieXRlc30KICAgICAgICBmb3IgbmFtZSwgZGF0YSBpbiBlbnRyaWVzLml0ZW1zKCk6CiAgICAgICAgICAgIChuZXcgLyBuYW1lKS53cml0ZV9ieXRlcyhkYXRhKQogICAgICAgICAgICBpZiAoYmFzZSAvIG5hbWUpLmV4aXN0cygpOgogICAgICAgICAgICAgICAgc2h1dGlsLmNvcHkyKGJhc2UgLyBuYW1lLCBvbGQgLyBuYW1lKQogICAgICAgIHJlcGxhY2VkID0gW10KICAgICAgICB0cnk6CiAgICAgICAgICAgIGZvciBuYW1lIGluIGVudHJpZXM6CiAgICAgICAgICAgICAgICBvcy5yZXBsYWNlKG5ldyAvIG5hbWUsIGJhc2UgLyBuYW1lKQogICAgICAgICAgICAgICAgcmVwbGFjZWQuYXBwZW5kKG5hbWUpCiAgICAgICAgZXhjZXB0IE9TRXJyb3I6CiAgICAgICAgICAgIGZvciBuYW1lIGluIHJldmVyc2VkKHJlcGxhY2VkKToKICAgICAgICAgICAgICAgIGlmIChvbGQgLyBuYW1lKS5leGlzdHMoKToKICAgICAgICAgICAgICAgICAgICBvcy5yZXBsYWNlKG9sZCAvIG5hbWUsIGJhc2UgLyBuYW1lKQogICAgICAgICAgICAgICAgZWxzZToKICAgICAgICAgICAgICAgICAgICAoYmFzZSAvIG5hbWUpLnVubGluayhtaXNzaW5nX29rPVRydWUpCiAgICAgICAgICAgIHJhaXNlCgoKZGVmIGluc3RhbGxfaWZfbmV3KGJhc2UsIGFzaz1sYW1iZGEgdmVyc2lvbjogVHJ1ZSk6CiAgICBjb21taXQgPSBjdXJyZW50X2NvbW1pdCgpCiAgICByYXcgPSByZWFkX3JlbW90ZShNQU5JRkVTVCwgY29tbWl0KQogICAgcmVtb3RlID0gcGFyc2VfbWFuaWZlc3QocmF3KQogICAgbG9jYWwgPSBjdXJyZW50X21hbmlmZXN0KGJhc2UpCiAgICBydiwgbHYgPSB2ZXJzaW9uX3R1cGxlKHJlbW90ZVsidmVyc2lvbiJdKSwgdmVyc2lvbl90dXBsZShsb2NhbFsidmVyc2lvbiJdKQogICAgaWYgcnYgPCBsdjoKICAgICAgICByZXR1cm4gIu2YhOyerCDrsoTsoITsnbQg642UIOy1nOyLoOyeheuLiOuLpC4iCiAgICBpZiBydiA9PSBsdiBhbmQgY2hlY2tfaW50ZWdyaXR5KGJhc2UsIHJlbW90ZSk6CiAgICAgICAgcmV0dXJuICLstZzsi6Ag67KE7KCE7J6F64uI64ukLiIKICAgIGlmIG5vdCBhc2socmVtb3RlWyJ2ZXJzaW9uIl0pOgogICAgICAgIHJldHVybiAi7JeF642w7J207Yq466W8IOqxtOuEiOubsOyXiOyKteuLiOuLpC4iCiAgICBwYXlsb2FkcyA9IHtuYW1lOiByZWFkX3JlbW90ZShuYW1lLCBjb21taXQpIGZvciBuYW1lIGluIHNvcnRlZChNQU5BR0VEKX0KICAgIGFwcGx5X3BhY2thZ2UoYmFzZSwgcmF3LCBwYXlsb2FkcykKICAgIHJldHVybiBmInZ7cmVtb3RlWyd2ZXJzaW9uJ119IOyXheuNsOydtO2KuCDsmYTro4wiCg==","README.txt":"RkPsmKjrnbzsnbgg65SU7Iqk7L2U65OcIOyVjOumvCB2MC41LjMg4oCUIOqzteqwnCDsnpDrj5kg7JeF642w7J207Yq4CgrsspjsnYzsl5DripQgRklGQV9BbGVydF9TZXR1cC5jbWQg7ZWcIO2MjOydvOydhCDrjZTruJTtgbTrpq3tlanri4jri6QuCu2VhOyalO2VnCBQeXRob24sIE9DUiDsl5Tsp4QsIO2VnOq1reyWtCDslrjslrTtjKnsnYQg7J6Q64+Z7Jy866GcIOykgOu5hO2VqeuLiOuLpC4K7ISk7LmY6rCAIOuBneuCmOuptCDrsJTtg5XtmZTrqbTqs7wg7Iuc7J6RIOuplOuJtOydmCBGQ+yYqOudvOyduCDrlJTsiqTsvZTrk5wg7JWM66a8IOuwlOuhnOqwgOq4sOuhnCDsi6Ttlontlanri4jri6QuCgpHaXRIdWIg6rO16rCcIOyggOyepeyGjOyXkOyEnCDsnbjspp0g7JeG7J20IOy1nOyLoCDrsoTsoITsnYQg7ZmV7J247ZWY6rOgIFNIQTI1NiDqsoDspp0g7ZuEIOyXheuNsOydtO2KuO2VqeuLiOuLpC4K7J247YSw64S3IOyYpOulmOuCmCDqsoDspp0g7Iuk7YyoIOyLnCDquLDsobQg7ZSE66Gc6re4656o7J2EIOyLpO2Wie2VqeuLiOuLpC4K65SU7Iqk7L2U65OcIOybue2bhSDrsI8g6rCQ7IucIOyEpOygleydgCBQQ+uzhCDroZzsu6wg7YyM7J287JeQ66eMIOyggOyepe2VqeuLiOuLpC4g6riw7KG0IOyEpOygleydgCDrs7TsobTtlanri4jri6QuCuq4sOyhtCB2MC41LjEg6rCQ7IucIOq4sOuKpeqzvCDshKDtg53tmJUg7J6Q66as67mE7JuAIOuwqeyngCDquLDriqXsnYQg7Jyg7KeA7ZaI7Iq164uI64ukLgrsnpDrpqzruYTsm4Ag67Cp7KeA64qUIOuMgOq4sOyLpOyXkOyEnOunjCDsgqzsmqntlZjrqbAg6rK96riwIOyghOyXkCDspJHsp4DtlZjshLjsmpQuIOyLpOygnCDtmqjqs7wg66+46rKA7KadIOuwjyDsmrTsmIHsoJXssYUg7JyE67CYIOqwgOuKpeyEseydtCDsnojsirXri4jri6QuCuyngOybkCDtmZjqsr06IFdpbmRvd3MgMTAvMTEsIOy0iOq4sCDshKTsuZgg7J247YSw64S3IOyXsOqysCwgV2luZG93cyBBcHAgSW5zdGFsbGVyKHdpbmdldCkuCg==","public_version.json":"ewogICJ2ZXJzaW9uIjogIjAuNS4zIiwKICAiZmlsZXMiOiB7CiAgICAiYWxlcnQucHkiOiAiYzZiZTQ0NGI4ZGE2M2ExZTdjOTBkYWFlYTcxYmNhYzY2ZjNhMjVlODI5ZTY1ODhmNDAzNmM4OTA2ZTk0ODBkOSIsCiAgICAiaWRsZV9pbnB1dC5weSI6ICI1N2IzMTMwYjgyNjg0NzZlNDg3ZDQyN2YzZWU0ZjZhZjBkNDYzMWNiMGJkOTJkYTRkYmZkZmY4OThkMWQ3Zjc5IiwKICAgICJ1cGRhdGVyLnB5IjogIjJhMDlkNmI5YzliNTE2YzZhY2U4NGYyOWJhMGM2ODExYzQwZjUzNTE3MmExMmE2YzM4ZGQ3YzBmNzg0YWE2ZmUiLAogICAgIlJFQURNRS50eHQiOiAiNjAzNzU4ZDFjNTI0YzI5ZWUwMTI5Y2VjMDQwMmI5YjcwNDU5Nzk2N2Q3OWQxN2EzOWI3YThmNmIzYTBkYTE5MSIKICB9Cn0K","_launch_once.py":"IiIiVXBkYXRlIHdpdGhvdXQgR2l0SHViIGNyZWRlbnRpYWxzIGFuZCBzdGFydCB0aGUgaW5zdGFsbGVkIGFwcC4iIiIKZnJvbSBwYXRobGliIGltcG9ydCBQYXRoCmltcG9ydCBzdWJwcm9jZXNzCmltcG9ydCBzeXMKaW1wb3J0IHVwZGF0ZXIKCkJBU0UgPSBQYXRoKF9fZmlsZV9fKS5yZXNvbHZlKCkucGFyZW50CgpkZWYgbWFpbigpOgogICAgdHJ5OgogICAgICAgIHByaW50KHVwZGF0ZXIuaW5zdGFsbF9pZl9uZXcoQkFTRSkpCiAgICBleGNlcHQgRXhjZXB0aW9uIGFzIGV4YzoKICAgICAgICBwcmludCgi7J6Q64+ZIOyXheuNsOydtO2KuCDtmZXsnbgg7Iuk7YyoOiIsIHR5cGUoZXhjKS5fX25hbWVfXykKICAgICAgICBwcmludCgi6riw7KG0IO2UhOuhnOq3uOueqOydhCDsi6Ttlontlanri4jri6QuIikKICAgIHJldHVybiBzdWJwcm9jZXNzLmNhbGwoW3N5cy5leGVjdXRhYmxlLCBzdHIoQkFTRSAvICJhbGVydC5weSIpXSwgY3dkPXN0cihCQVNFKSkKCmlmIF9fbmFtZV9fID09ICJfX21haW5fXyI6CiAgICBzeXMuZXhpdChtYWluKCkpCg=="}
'@ | ConvertFrom-Json
$mutex = [Threading.Mutex]::new($false, 'Local\FCOnlineDiscordAlertLauncher')
$acquired = $false
try {
    try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { Write-Host '프로그램이 이미 실행 중입니다.'; Start-Sleep -Seconds 2; exit 0 }
    Write-Host 'FC온라인 디스코드 알림 - 설치 및 실행 v0.5.3' -ForegroundColor Cyan
    Write-Host '내장 버전 v0.5.3 / GitHub 로그인 불필요'
    New-Item -ItemType Directory -Path $root,$base -Force | Out-Null
    if (-not (Verify-Core $base)) {
        $seed = Join-Path $root ('seed-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $seed | Out-Null
        try {
            foreach ($n in @('alert.py','idle_input.py','updater.py','README.txt','public_version.json')) {
                [IO.File]::WriteAllBytes((Join-Path $seed $n),[Convert]::FromBase64String($embedded.$n))
            }
            if (-not (Verify-Core $seed)) { throw '내장 프로그램 검증 실패' }
            foreach ($n in @('alert.py','idle_input.py','updater.py','README.txt','public_version.json')) {
                Copy-Item -LiteralPath (Join-Path $seed $n) -Destination (Join-Path $base $n) -Force
            }
        } finally { Remove-Item -LiteralPath $seed -Recurse -Force }
    }
    $oldSettings = Join-Path (Split-Path -Parent $env:FC_LAUNCHER) 'settings.json'
    $settings = Join-Path $base 'settings.json'
    if ((Test-Path -LiteralPath $oldSettings -PathType Leaf) -and (-not (Test-Path -LiteralPath $settings))) {
        Copy-Item -LiteralPath $oldSettings -Destination $settings
        Write-Host '기존 폴더의 설정을 가져왔습니다.'
    }
    [IO.File]::WriteAllBytes((Join-Path $base '_launch_once.py'),[Convert]::FromBase64String($embedded.'_launch_once.py'))
    Refresh-Path
    if ((Test-Path -LiteralPath $py) -and (-not (Test-Python $py 'import sys, tkinter'))) {
        Move-Item -LiteralPath $venv -Destination ($venv + '.broken-' + [Guid]::NewGuid().ToString('N'))
    }
    $python = Find-Python
    $tesseract = Find-Tesseract
    if ((-not (Test-Path -LiteralPath $py)) -or (-not $tesseract)) {
        Write-Host '첫 실행: 필요한 구성 요소만 확인하고 준비합니다.' -ForegroundColor Cyan
        Write-Host '새 PC는 인터넷 연결과 Windows 설치 확인(UAC)이 필요할 수 있습니다.'
        $answer = Read-Host '자동 설정을 진행할까요? (Y/n)'
        if ($answer -match '^(n|no)$') {
            if (-not (Test-Path -LiteralPath $py) -or -not $tesseract) { throw '필수 설정이 취소되었습니다. 다시 실행하여 설정해 주세요.' }
        } else {
            if (-not $python -and -not (Test-Path -LiteralPath $py)) {
                Install-Package 'Python.Python.3.12'
                $python = Find-Python
                if (-not $python) { throw 'Python 설치를 확인할 수 없습니다. 통합 실행기를 다시 실행해 주세요.' }
            }
            if (-not $tesseract) {
                Install-Package 'UB-Mannheim.TesseractOCR'
                $tesseract = Find-Tesseract
                if (-not $tesseract) {
                    Install-Package 'tesseract-ocr.tesseract'
                    $tesseract = Find-Tesseract
                }
                if (-not $tesseract) { throw 'Tesseract OCR 설치를 확인할 수 없습니다.' }
            }
        }
    }
    if (-not $tesseract) { throw 'OCR 엔진이 설치되지 않았습니다.' }
    if (-not (Test-Path -LiteralPath $py -PathType Leaf)) {
        if (-not $python) { $python = Find-Python }
        if (-not $python) { throw 'Python이 설치되지 않았습니다.' }
        Write-Host '전용 Python 실행 환경 만드는 중...'
        Run-Checked $python @('-m','venv',$venv) '전용 실행 환경 생성 실패'
    }
    if (-not (Test-Python $py 'import tkinter, PIL, pytesseract, requests')) {
        Write-Host '필수 Python 라이브러리 설치 중...'
        Run-Checked $py @('-m','pip','--disable-pip-version-check','install','--only-binary=:all:','pillow','pytesseract','requests') '라이브러리 설치 실패'
        Run-Checked $py @('-c','import tkinter, PIL, pytesseract, requests') '라이브러리 확인 실패'
    }
    Ensure-Ocr $tesseract
    # Install a persistent launcher and per-user shortcuts. No GitHub login required.
    $installed = Join-Path $root 'FCOnlineAlert.cmd'
    if ([IO.Path]::GetFullPath($env:FC_LAUNCHER) -ne [IO.Path]::GetFullPath($installed)) {
        Copy-Item -LiteralPath $env:FC_LAUNCHER -Destination $installed -Force
    }
    try {
        $wsh = New-Object -ComObject WScript.Shell
        $desktop = [Environment]::GetFolderPath('Desktop')
        $programs = [Environment]::GetFolderPath('Programs')
        foreach ($location in @($desktop,$programs)) {
            if ($location -and (Test-Path -LiteralPath $location -PathType Container)) {
                $shortcut = $wsh.CreateShortcut((Join-Path $location 'FC온라인 디스코드 알림.lnk'))
                $shortcut.TargetPath = $installed
                $shortcut.WorkingDirectory = $root
                $shortcut.Description = 'FC온라인 디스코드 알림'
                $shortcut.Save()
            }
        }
    } catch { Write-Host ('바로가기 생성 오류: '+$_.Exception.Message) -ForegroundColor Yellow }
    Write-Host '설치 완료 · 공개 저장소 업데이트 확인 후 프로그램을 실행합니다...' -ForegroundColor Cyan
    Push-Location -LiteralPath $base
    try {
        & $py (Join-Path $base '_launch_once.py')
        if ($LASTEXITCODE -ne 0) { throw "프로그램이 오류로 종료되었습니다. (코드: $LASTEXITCODE)" }
    } finally { Pop-Location }
} catch {
    Write-Host ("실행 오류: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host '인터넷 연결 및 설치 확인 후 같은 실행 파일을 다시 실행하세요.'
    exit 1
} finally {
    if ($acquired) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
