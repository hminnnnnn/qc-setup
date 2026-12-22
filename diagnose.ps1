<#
  QC 앱 설치 전 점검 (읽기만 해요)
  - Windows PowerShell 5.1에서 돌아요(powershell.exe). PS7 전용 문법을 쓰지 않는다.
  - 이 PC에 아무것도 설치하거나 바꾸지 않는다. 쓰는 것은 결과 파일 두 개뿐(-OutDir, 기본 %LOCALAPPDATA%\QCSetup).
  - 결과 파일에 사용자 이름·PC 이름·IP·MAC·프록시 주소를 적지 않는다(사용자 이름에 한글·빈칸이 있는지만 참/거짓).
  - 인터넷 확인은 설치에 필요한 공식 주소에 HEAD 요청만(계정·쿠키·PC 정보 없음, 일반 User-Agent).
  종료 코드: 0 설치할 수 있어요 / 1 AI 없이만 설치할 수 있어요 / 2 먼저 해결할 것이 있어요
  저장 형식: UTF-8(BOM) + CRLF — PS 5.1이 한글을 바르게 읽으려면 BOM이 필요하다.
#>
[CmdletBinding()]
param(
    [string]$OutDir = "",
    [string]$Dir = "C:\QC",
    [switch]$Json,
    [int]$TimeoutSec = 8
)

Set-StrictMode -Version 2
# 바깥 프로그램(powercfg·whoami·git)의 오류 출력이 멈춤으로 바뀌지 않게 Continue, 확인이 필요한 곳은 -ErrorAction Stop
$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
# HTTPS는 TLS 1.2로만(옛 기본값 SSL3/TLS1.0을 쓰지 않는다)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:Checks = New-Object System.Collections.ArrayList
$script:UA = "QCSetup-Diagnose/1.0 (WindowsPowerShell)"

function Add-Check {
    param([string]$Id, [string]$Group, [string]$Status, [string]$Title, [string]$Detail, [bool]$AiOnly = $false, [hashtable]$Data = @{})
    # Status: ready / needs-install / blocked / info
    [void]$script:Checks.Add([ordered]@{
        id = $Id; group = $Group; status = $Status; title = $Title; detail = $Detail; ai_only = $AiOnly; data = $Data
    })
}

function Hide-Profile([string]$s) {
    # 화면·파일에 사용자 폴더 이름이 나오지 않게
    if (-not $s) { return $s }
    $p = $env:USERPROFILE
    if ($p -and $s.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { return "%USERPROFILE%" + $s.Substring($p.Length) }
    return $s
}

function Find-Tool {
    param([string]$Name, [string[]]$Extra)
    # PATH(지금 폴더는 PowerShell이 찾지 않는다) → 기본 설치 폴더
    $c = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return @{ path = $c.Source; where = "PATH" } }
    foreach ($e in $Extra) {
        if ($e -and (Test-Path -LiteralPath $e -PathType Leaf)) { return @{ path = $e; where = "default-folder" } }
    }
    return $null
}

function Get-ToolVersion([string]$Path) {
    try {
        $o = & $Path --version 2>$null | Select-Object -First 1
        return ("" + $o).Trim()
    } catch { return "" }
}

# ---------------------------------------------------------------- PC
$pf = $env:ProgramFiles; if (-not $pf) { $pf = "C:\Program Files" }
$pf86 = ${env:ProgramFiles(x86)}; if (-not $pf86) { $pf86 = "C:\Program Files (x86)" }

try {
    $cv = Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop
    $build = [int]$cv.CurrentBuildNumber
    $ubr = 0; try { $ubr = [int]$cv.UBR } catch { }
    $verName = if ($build -ge 22000) { "Windows 11" } else { "Windows 10" }
    $disp = ""; try { $disp = "" + $cv.DisplayVersion } catch { try { $disp = "" + $cv.ReleaseId } catch { } }
    $ok = ([Environment]::OSVersion.Version.Major -ge 10) -and ($build -ge 17763)
    if ($ok) {
        Add-Check "os" "pc" "ready" "Windows 버전" ("{0} {1} (빌드 {2}.{3})" -f $verName, $disp, $build, $ubr) $false @{ build = $build; ubr = $ubr; win11 = ($build -ge 22000) }
    } else {
        Add-Check "os" "pc" "blocked" "Windows 버전" ("빌드 {0} — Windows 10 1809(빌드 17763) 이상이 필요해요. Windows 업데이트를 먼저 해 주세요" -f $build) $false @{ build = $build }
    }
} catch {
    Add-Check "os" "pc" "info" "Windows 버전" "버전을 읽지 못했어요" $false @{}
}

if ([Environment]::Is64BitOperatingSystem) {
    $d = "64비트예요"
    if (-not [Environment]::Is64BitProcess) { $d = "64비트예요(지금 창은 32비트 PowerShell — 시작 메뉴의 'Windows PowerShell'로 다시 열면 좋아요)" }
    Add-Check "arch" "pc" "ready" "64비트 Windows" $d $false @{ os64 = $true; ps64 = [Environment]::Is64BitProcess }
} else {
    Add-Check "arch" "pc" "blocked" "64비트 Windows" "32비트 Windows에는 설치할 수 없어요(64비트 PC가 필요해요)" $false @{ os64 = $false }
}

# 설치할 드라이브 남은 공간
$drive = "C"
if ($Dir -match '^([A-Za-z]):') { $drive = $Matches[1].ToUpper() }
try {
    $di = New-Object System.IO.DriveInfo ($drive + ":\")
    if (-not $di.IsReady) { throw "not ready" }
    $gb = [math]::Round($di.AvailableFreeSpace / 1GB, 1)
    if ($gb -lt 3) {
        Add-Check "disk" "pc" "blocked" "남은 디스크 공간($drive`:)" ("{0} GB — 설치에 최소 3 GB, 넉넉히 10 GB 이상이 필요해요" -f $gb) $false @{ free_gb = $gb }
    } elseif ($gb -lt 10) {
        Add-Check "disk" "pc" "info" "남은 디스크 공간($drive`:)" ("{0} GB — 설치는 되지만 10 GB보다 적어요. 자료·백업이 쌓이면 모자랄 수 있어요" -f $gb) $false @{ free_gb = $gb; low = $true }
    } else {
        Add-Check "disk" "pc" "ready" "남은 디스크 공간($drive`:)" ("{0} GB" -f $gb) $false @{ free_gb = $gb }
    }
} catch {
    Add-Check "disk" "pc" "blocked" "남은 디스크 공간($drive`:)" "$drive`: 드라이브를 찾지 못했어요. 설치할 폴더(-Dir)를 확인해 주세요" $false @{}
}

try {
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    $ram = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    if ($ram -lt 4) {
        Add-Check "ram" "pc" "info" "메모리" ("{0} GB — 4 GB보다 적어 느릴 수 있어요" -f $ram) $false @{ ram_gb = $ram; low = $true }
    } else {
        Add-Check "ram" "pc" "ready" "메모리" ("{0} GB" -f $ram) $false @{ ram_gb = $ram }
    }
} catch { Add-Check "ram" "pc" "info" "메모리" "읽지 못했어요" $false @{} }

# 전원 연결 때 잠자기(읽기만 — powercfg /q는 설정을 바꾸지 않는다)
try {
    $q = & powercfg.exe /q SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 2>$null
    $hex = @($q | ForEach-Object { if ("$_" -match ':\s*(0x[0-9a-fA-F]{8})\s*$') { $Matches[1] } })
    if ($hex.Count -ge 2) {
        $ac = [Convert]::ToInt32($hex[$hex.Count - 2], 16)
        if ($ac -eq 0) {
            Add-Check "sleep" "pc" "ready" "전원 연결 때 잠자기" "잠자기 안 함이에요" $false @{ ac_sleep_min = 0 }
        } else {
            Add-Check "sleep" "pc" "info" "전원 연결 때 잠자기" ("{0}분 뒤 잠자기로 바뀌어요 — 잠들면 다른 PC에서 앱에 들어올 수 없어요. 설치.bat 7단계에서 다시 알려 드려요" -f [int]($ac / 60)) $false @{ ac_sleep_min = [int]($ac / 60) }
        }
    } else { throw "parse" }
} catch { Add-Check "sleep" "pc" "info" "전원 연결 때 잠자기" "읽지 못했어요" $false @{} }

$nonAscii = ($env:USERNAME -match '[^\x00-\x7F]') -or ($env:USERPROFILE -match '[^\x00-\x7F]')
$hasSpace = ($env:USERPROFILE -match ' ')
if ($nonAscii -or $hasSpace) {
    Add-Check "userpath" "pc" "info" "사용자 폴더 이름" "사용자 폴더 이름에 한글이나 빈칸이 있어요. 앱은 C:\QC처럼 영문 폴더에 설치하니 괜찮지만, 문제가 생기면 이 점을 알려 주세요" $false @{ has_non_ascii = [bool]$nonAscii; has_space = [bool]$hasSpace }
} else {
    Add-Check "userpath" "pc" "info" "사용자 폴더 이름" "영문이에요" $false @{ has_non_ascii = $false; has_space = $false }
}

$elevated = $false; $member = $false
try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $elevated = (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $g = & whoami.exe /groups /fo csv 2>$null
    $member = [bool](@($g) -match 'S-1-5-32-544')
} catch { }
$adminText = if ($elevated) { "관리자 권한으로 열린 창이에요" } elseif ($member) { "관리자 계정이에요(Git 설치 때 '예'를 한 번 눌러야 해요)" } else { "관리자 계정이 아니에요 — Git 설치 때 관리자 비밀번호가 필요할 수 있어요" }
Add-Check "admin" "pc" "info" "관리자 권한" $adminText $false @{ elevated = [bool]$elevated; admin_member = [bool]$member }

try {
    $lp = (Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" -ErrorAction Stop).LongPathsEnabled
} catch { $lp = $null }
$lpOn = ($lp -eq 1)
Add-Check "longpath" "pc" "info" "긴 경로 허용" $(if ($lpOn) { "켜져 있어요" } else { "꺼져 있어요(보통 괜찮아요 — 앱은 짧은 폴더에 설치해요)" }) $false @{ enabled = [bool]$lpOn }

# ---------------------------------------------------------------- 이미 설치된 것
$gitT = Find-Tool "git.exe" @("$pf\Git\cmd\git.exe")
if ($gitT) {
    $gv = Get-ToolVersion $gitT.path
    $okv = $false
    if ($gv -match '(\d+)\.(\d+)') { $okv = ([int]$Matches[1] -gt 2) -or (([int]$Matches[1] -eq 2) -and ([int]$Matches[2] -ge 40)) }
    if ($okv) { Add-Check "git" "tools" "ready" "Git" $gv $false @{ found = $true; version = $gv; where = $gitT.where } }
    else { Add-Check "git" "tools" "needs-install" "Git" ("{0} — 2.40 이상으로 새로 설치해야 해요" -f $gv) $false @{ found = $true; version = $gv; too_old = $true; where = $gitT.where } }
} else {
    Add-Check "git" "tools" "needs-install" "Git" "없어요 — 설치 도우미가 설치해요(winget, 없으면 공식 설치 파일)" $false @{ found = $false }
}

$uvT = Find-Tool "uv.exe" @("$env:USERPROFILE\.local\bin\uv.exe", "$env:USERPROFILE\.cargo\bin\uv.exe")
if ($uvT) { Add-Check "uv" "tools" "ready" "앱 준비 도구(uv)" (Get-ToolVersion $uvT.path) $false @{ found = $true; where = $uvT.where } }
else { Add-Check "uv" "tools" "needs-install" "앱 준비 도구(uv)" "없어요 — 설치.bat이 공식 방법으로 설치해요" $false @{ found = $false } }

$clT = Find-Tool "claude.exe" @("$env:USERPROFILE\.local\bin\claude.exe")
if ($clT) { Add-Check "claude" "tools" "ready" "Claude Code(AI 보조)" (Get-ToolVersion $clT.path) $true @{ found = $true; where = $clT.where } }
else { Add-Check "claude" "tools" "needs-install" "Claude Code(AI 보조)" "없어요 — 설치.bat 1단계에서 공식 방법으로 설치해요" $true @{ found = $false } }

$ndT = Find-Tool "node.exe" @("$pf\nodejs\node.exe")
if ($ndT) { Add-Check "node" "tools" "ready" "Node.js" (Get-ToolVersion $ndT.path) $false @{ found = $true; where = $ndT.where } }
else { Add-Check "node" "tools" "needs-install" "Node.js" "없어요 — 개선 봇이 화면을 고칠 때만 필요해요(앱을 쓰는 데는 필요 없어요). 설치.bat 1단계에서 설치할지 물어봐요" $false @{ found = $false } }

$tsT = Find-Tool "tailscale.exe" @("$pf\Tailscale\tailscale.exe", "$pf86\Tailscale\tailscale.exe")
if ($tsT) { Add-Check "tailscale" "tools" "ready" "Tailscale(다른 PC 접속)" "있어요" $false @{ found = $true; where = $tsT.where } }
else { Add-Check "tailscale" "tools" "needs-install" "Tailscale(다른 PC 접속)" "없어요 — 설치.bat 1단계에서 설치해요(다른 PC에서 접속할 때 써요)" $false @{ found = $false } }

$loT = Find-Tool "soffice.exe" @("$pf\LibreOffice\program\soffice.exe", "$pf86\LibreOffice\program\soffice.exe")
Add-Check "libreoffice" "tools" "info" "LibreOffice" $(if ($loT) { "있어요" } else { "없어요 — 없어도 돼요(Word 보고서 쪽 수를 한 번 더 재는 데만 써요). 설치.bat 1단계에서 설치할지 물어봐요" }) $false @{ found = [bool]$loT }

$wgT = Find-Tool "winget.exe" @("$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe")
Add-Check "winget" "tools" "info" "winget(앱 설치 관리자)" $(if ($wgT) { "있어요" } else { "없어요 — 괜찮아요. Git은 공식 설치 파일을 받아 서명을 확인한 뒤 설치해요" }) $false @{ found = [bool]$wgT }

function Test-AppPath([string]$exe) {
    foreach ($root in @("HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths", "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths")) {
        if (Test-Path -LiteralPath ($root + "\" + $exe) -ErrorAction SilentlyContinue) { return $true }
    }
    return $false
}
$xl = Test-AppPath "excel.exe"
$hwp = (Test-AppPath "Hwp.exe") -or (Test-AppPath "hwp.exe")
Add-Check "office" "tools" "info" "엑셀·한글" ("엑셀 {0}, 한글 {1} — 결과 파일을 열어 볼 때 써요(앱에는 필요 없어요)" -f $(if ($xl) { "있어요" } else { "못 찾았어요" }), $(if ($hwp) { "있어요" } else { "못 찾았어요" })) $false @{ excel = [bool]$xl; hancom = [bool]$hwp }

# ---------------------------------------------------------------- 인터넷
# role: core(없으면 설치 불가) / ai(없으면 AI 없이만) / optional(일부 기능)
# 확인한 공식 출처는 scripts/ops/win/README.md '확인할 주소' 표에.
$hosts = @(
    @{ h = "astral.sh";                         role = "core";     why = "앱 준비 도구(uv) 설치 스크립트" },
    @{ h = "releases.astral.sh";                role = "core";     why = "uv 내려받기(설치 스크립트 안의 주소)" },
    @{ h = "github.com";                        role = "core";     why = "앱 받기·Git·uv·Python 내려받기" },
    @{ h = "release-assets.githubusercontent.com"; role = "core";  why = "GitHub 내려받기가 넘겨주는 곳(Git·Python 파일)" },
    @{ h = "objects.githubusercontent.com";     role = "optional"; why = "예전 GitHub 내려받기 주소(지금은 안 쓸 수 있어요)" },
    @{ h = "api.github.com";                    role = "optional"; why = "winget이 없을 때 Git 최신판 찾기" },
    @{ h = "pypi.org";                          role = "core";     why = "Python 패키지 목록" },
    @{ h = "files.pythonhosted.org";            role = "core";     why = "Python 패키지 파일" },
    @{ h = "claude.ai";                         role = "ai";       why = "Claude Code 설치 스크립트·로그인" },
    @{ h = "downloads.claude.ai";               role = "ai";       why = "Claude Code 프로그램 내려받기" },
    @{ h = "api.anthropic.com";                 role = "ai";       why = "AI 요청" },
    @{ h = "platform.claude.com";               role = "ai";       why = "로그인 토큰 발급" },
    @{ h = "login.tailscale.com";               role = "optional"; why = "Tailscale 로그인" },
    @{ h = "controlplane.tailscale.com";        role = "optional"; why = "Tailscale 연결 관리" },
    @{ h = "pkgs.tailscale.com";                role = "optional"; why = "Tailscale 설치 파일" },
    @{ h = "nodejs.org";                        role = "optional"; why = "Node.js(개선 봇 화면 수정용)" }
)

$script:DateHeader = $null
function Test-Https([string]$h) {
    $r = @{ ok = $false; code = 0; reason = "" }
    try {
        $req = [System.Net.HttpWebRequest]::Create("https://$h/")
        $req.Method = "HEAD"
        $req.Timeout = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.AllowAutoRedirect = $false
        $req.UserAgent = $script:UA
        $req.KeepAlive = $false
        $resp = $req.GetResponse()
        $r.ok = $true; $r.code = [int]$resp.StatusCode
        if (-not $script:DateHeader -and $resp.Headers["Date"]) { $script:DateHeader = $resp.Headers["Date"] }
        $resp.Close()
    } catch {
        # .NET 메서드 예외는 MethodInvocationException에 싸여 온다 — 안쪽 WebException을 찾는다
        $ex = $_.Exception
        while ($ex -and -not ($ex -is [System.Net.WebException])) { $ex = $ex.InnerException }
        if (-not $ex) { $r.reason = "error"; return $r }
        if ($ex.Response) {
            $code = [int]$ex.Response.StatusCode
            if (-not $script:DateHeader -and $ex.Response.Headers["Date"]) { $script:DateHeader = $ex.Response.Headers["Date"] }
            $ex.Response.Close()
            $r.code = $code
            if ($code -eq 407) { $r.reason = "proxy-auth" } else { $r.ok = $true }   # 어떤 HTTP 응답이든 오면 닿는 것
        } else {
            $r.reason = "" + $ex.Status   # NameResolutionFailure / Timeout / TrustFailure / SecureChannelFailure / ConnectFailure …
        }
    }
    return $r
}

function Reason-Text([string]$reason) {
    switch ($reason) {
        "NameResolutionFailure" { return "주소를 찾지 못했어요(DNS)" }
        "Timeout"               { return "응답이 없어요(시간 초과)" }
        "TrustFailure"          { return "보안 인증서를 믿을 수 없어요(회사 보안 장비가 있을 수 있어요)" }
        "SecureChannelFailure"  { return "보안 연결(TLS)을 맺지 못했어요" }
        "ConnectFailure"        { return "연결이 막혔어요(방화벽)" }
        "proxy-auth"            { return "프록시가 로그인을 요구해요" }
        default                 { return "연결하지 못했어요($reason)" }
    }
}

$netFail = @{ core = @(); ai = @(); optional = @() }
$netData = @{}
foreach ($x in $hosts) {
    $t = Test-Https $x.h
    $netData[$x.h] = @{ ok = [bool]$t.ok; code = $t.code; reason = $t.reason; role = $x.role }
    if (-not $t.ok) { $netFail[$x.role] += , @($x.h, (Reason-Text $t.reason), $x.why) }
}
$okCount = @($netData.Values | Where-Object { $_.ok }).Count
if ($netFail.core.Count -eq 0) {
    Add-Check "net_core" "network" "ready" "설치에 필요한 인터넷 주소" ("{0}개 주소에 닿아요" -f @($hosts | Where-Object { $_.role -eq "core" }).Count) $false @{}
} else {
    $lines = ($netFail.core | ForEach-Object { "{0}: {1} ({2})" -f $_[0], $_[1], $_[2] }) -join "; "
    Add-Check "net_core" "network" "blocked" "설치에 필요한 인터넷 주소" ("닿지 않는 주소가 있어요 — {0}. 회사 IT에 이 주소 허용을 부탁해 주세요" -f $lines) $false @{}
}
if ($netFail.ai.Count -eq 0) {
    Add-Check "net_ai" "network" "ready" "AI 보조에 필요한 인터넷 주소" "닿아요" $true @{}
} else {
    $lines = ($netFail.ai | ForEach-Object { "{0}: {1}" -f $_[0], $_[1] }) -join "; "
    Add-Check "net_ai" "network" "blocked" "AI 보조에 필요한 인터넷 주소" ("닿지 않아요 — {0}. AI 없이 쓰거나 회사 IT에 허용을 부탁해 주세요" -f $lines) $true @{}
}
foreach ($f in $netFail.optional) {
    Add-Check ("net_opt_" + $f[0]) "network" "info" ("인터넷 주소 " + $f[0]) ("{0} — {1}에 써요" -f $f[1], $f[2]) $false @{}
}

# 프록시(주소는 적지 않는다 — 있는지만)
$proxyOn = $false; $pac = $false; $envProxy = [bool]($env:HTTPS_PROXY -or $env:https_proxy -or $env:HTTP_PROXY)
try {
    $is = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction Stop
    $proxyOn = ($is.PSObject.Properties.Name -contains "ProxyEnable") -and ($is.ProxyEnable -eq 1)
    $pac = ($is.PSObject.Properties.Name -contains "AutoConfigURL") -and [bool]$is.AutoConfigURL
} catch { }
$sysProxy = $false
try {
    $u = New-Object Uri "https://github.com/"
    $sysProxy = -not [System.Net.WebRequest]::GetSystemWebProxy().IsBypassed($u)
} catch { }
if ($proxyOn -or $pac -or $envProxy -or $sysProxy) {
    Add-Check "proxy" "network" "info" "프록시" "회사 프록시를 거쳐요. 설치가 막히면 회사 IT에 위 주소 허용을 부탁해 주세요" $false @{ system = [bool]($proxyOn -or $sysProxy); pac = [bool]$pac; env = [bool]$envProxy }
} else {
    Add-Check "proxy" "network" "info" "프록시" "없어요(바로 연결)" $false @{ system = $false; pac = $false; env = $false }
}

# 보안 장비(TLS 가로채기): github.com이 보여 주는 인증서의 최상위 인증서가 Microsoft 공용 목록(AuthRoot)에 있는지
$tlsInfo = "확인하지 못했어요(직접 연결이 막혀 있을 수 있어요)"; $tlsPublic = $null
$tcp = $null; $ssl = $null
try {
    $tcp = New-Object System.Net.Sockets.TcpClient
    $ar = $tcp.BeginConnect("github.com", 443, $null, $null)
    if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) { throw "timeout" }
    $tcp.EndConnect($ar)
    $tcp.ReceiveTimeout = $TimeoutSec * 1000; $tcp.SendTimeout = $TimeoutSec * 1000
    $script:SeenCert = $null
    $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $c, $ch, $e) $script:SeenCert = $c; return $true }
    $ssl = New-Object System.Net.Security.SslStream ($tcp.GetStream(), $false, $cb)
    $ssl.AuthenticateAsClient("github.com", $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
    if ($script:SeenCert) {
        $c2 = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 $script:SeenCert
        $chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
        $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::NoCheck
        [void]$chain.Build($c2)
        $root = $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate
        $inAuth = Test-Path -LiteralPath ("Cert:\LocalMachine\AuthRoot\" + $root.Thumbprint)
        # 공용 목록 자동 받기를 끈 PC도 있어 이름으로도 본다(회사 가로채기 인증서는 보통 회사·장비 이름)
        if (-not $inAuth -and $root.Subject -match '(?i)USERTrust|Sectigo|DigiCert|ISRG|GlobalSign|Baltimore|Amazon Root|GTS Root|Microsoft Root|Entrust|Starfield|Go Daddy') { $inAuth = $true }
        $tlsPublic = [bool]$inAuth
        if ($inAuth) { $tlsInfo = "공용 인증서예요(가로채는 보안 장비 없음)" }
        else { $tlsInfo = "회사 보안 장비가 있을 수 있어요(공용이 아닌 인증서가 보여요). 설치 도구는 Windows 인증서 저장소를 쓰도록 해 두었어요 — 설치가 인증서 오류로 멈추면 회사 IT에 알려 주세요" }   # 발급자 이름은 회사 이름일 수 있어 적지 않는다
    }
} catch { } finally {
    if ($ssl) { try { $ssl.Dispose() } catch { } }
    if ($tcp) { try { $tcp.Close() } catch { } }
}
Add-Check "tls" "network" "info" "보안 연결 검사" $tlsInfo $false @{ public_root = $tlsPublic }

# ---------------------------------------------------------------- 막을 수 있는 것
$lm = "" + $ExecutionContext.SessionState.LanguageMode
if ($lm -ne "FullLanguage") {
    Add-Check "langmode" "blockers" "blocked" "PowerShell 제한 모드" "회사 보안 정책(AppLocker 등)으로 PowerShell이 제한돼 있어요. 회사 IT에 설치 허용을 부탁해 주세요" $false @{ mode = $lm }
}
try {
    $eff = "" + (Get-ExecutionPolicy)
    $mp = "" + (Get-ExecutionPolicy -Scope MachinePolicy)
    $up = "" + (Get-ExecutionPolicy -Scope UserPolicy)
    $gpoStrict = (@("Restricted", "AllSigned") -contains $mp) -or (@("Restricted", "AllSigned") -contains $up)
    if ($gpoStrict) {
        Add-Check "execpolicy" "blockers" "blocked" "PowerShell 실행 정책" ("회사 정책이 스크립트 실행을 막아요({0}). 설치 도구(uv·Claude Code)의 공식 설치 방법이 돌지 않을 수 있어요 — 회사 IT에 문의해 주세요" -f $(if ($mp -ne "Undefined") { $mp } else { $up })) $false @{ effective = $eff; machine_policy = $mp; user_policy = $up }
    } else {
        Add-Check "execpolicy" "blockers" "ready" "PowerShell 실행 정책" "설치 도구를 돌릴 수 있어요" $false @{ effective = $eff; machine_policy = $mp; user_policy = $up }
    }
} catch { Add-Check "execpolicy" "blockers" "info" "PowerShell 실행 정책" "읽지 못했어요" $false @{} }

try {
    $av = @(Get-CimInstance -Namespace "root/SecurityCenter2" -ClassName AntiVirusProduct -ErrorAction Stop | ForEach-Object { "" + $_.displayName } | Where-Object { $_ } | Select-Object -Unique)
    $names = if ($av.Count) { $av -join ", " } else { "못 찾았어요" }
    Add-Check "antivirus" "blockers" "info" "백신 프로그램" ("{0} — 설치 중 백신이 막으면 '허용'을 눌러 주세요" -f $names) $false @{ products = $av }
} catch {
    Add-Check "antivirus" "blockers" "info" "백신 프로그램" "확인하지 못했어요" $false @{ products = @() }
}

$listen = $false; $looksQc = $false
try {
    $conns = @(Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction Stop)
    $listen = $conns.Count -gt 0
    foreach ($c in $conns) {
        $pn = ""; try { $pn = (Get-Process -Id $c.OwningProcess -ErrorAction Stop).ProcessName } catch { }
        if ($pn -match '^(python|pythonw|uv)$') { $looksQc = $true }
    }
} catch {
    try { $listen = [bool](@([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq 8765 }).Count) } catch { }
}
if (-not $listen) {
    Add-Check "port" "blockers" "ready" "앱 자리(8765)" "비어 있어요" $false @{ in_use = $false }
} elseif ($looksQc) {
    Add-Check "port" "blockers" "info" "앱 자리(8765)" "이미 쓰고 있어요 — QC 앱이 켜져 있는 것 같아요(다시 설치하는 경우면 괜찮아요)" $false @{ in_use = $true; looks_like_app = $true }
} else {
    Add-Check "port" "blockers" "blocked" "앱 자리(8765)" "다른 프로그램이 앱 자리(8765)를 쓰고 있어요 — 그 프로그램을 끄거나 회사 IT에 문의해 주세요" $false @{ in_use = $true; looks_like_app = $false }
}

if ($script:DateHeader) {
    try {
        $srv = [DateTime]::Parse($script:DateHeader, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
        $skew = [math]::Round(([DateTime]::UtcNow - $srv).TotalMinutes, 1)
        if ([math]::Abs($skew) -gt 5) {
            Add-Check "clock" "blockers" "info" "PC 시계" ("인터넷 시각과 {0}분 차이가 나요 — 설정 > 시간 및 언어에서 '자동으로 시간 설정'을 켜 주세요(차이가 크면 보안 연결이 실패해요)" -f [math]::Abs($skew)) $false @{ skew_min = $skew; warn = $true }
        } else {
            Add-Check "clock" "blockers" "ready" "PC 시계" "맞아요" $false @{ skew_min = $skew }
        }
    } catch { Add-Check "clock" "blockers" "info" "PC 시계" "확인하지 못했어요" $false @{} }
} else {
    Add-Check "clock" "blockers" "info" "PC 시계" "확인하지 못했어요(인터넷 응답 없음)" $false @{}
}

# ---------------------------------------------------------------- 판정
$blocked = @($script:Checks | Where-Object { $_.status -eq "blocked" })
$hard = @($blocked | Where-Object { -not $_.ai_only })
if ($hard.Count) { $verdict = 2; $vText = "먼저 해결할 것이 있어요" }
elseif ($blocked.Count) { $verdict = 1; $vText = "AI 없이만 설치할 수 있어요" }
else { $verdict = 0; $vText = "설치할 수 있어요" }

$summary = [ordered]@{
    ready = @($script:Checks | Where-Object { $_.status -eq "ready" }).Count
    needs_install = @($script:Checks | Where-Object { $_.status -eq "needs-install" }).Count
    blocked = $blocked.Count
    info = @($script:Checks | Where-Object { $_.status -eq "info" }).Count
}
$result = [ordered]@{
    schema = 1
    tool = "qc-diagnose"
    time_utc = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
    verdict = $verdict
    verdict_text = $vText
    summary = $summary
    network = $netData
    checks = @($script:Checks)
}
$jsonText = $result | ConvertTo-Json -Depth 8
# 화면 출력용 JSON은 ASCII로(코드 페이지와 상관없이 그대로 읽히게)
$jsonAscii = [regex]::Replace($jsonText, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })

# 사람이 읽는 글
$groups = @(
    @("ready", "준비됨", "✓"),
    @("needs-install", "설치 필요(설치 도우미·설치.bat이 설치해요)", "⚠"),
    @("blocked", "막힘", "✗"),
    @("info", "참고", "-")
)
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("QC 앱 설치 전 점검 (이 PC를 바꾸지 않고 읽기만 했어요)")
[void]$sb.AppendLine(("점검 시각(UTC) {0}" -f $result.time_utc))
foreach ($g in $groups) {
    $items = @($script:Checks | Where-Object { $_.status -eq $g[0] })
    if (-not $items.Count) { continue }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine(("[{0}] {1}개" -f $g[1], $items.Count))
    foreach ($i in $items) {
        $tag = if ($i.ai_only -and $i.status -eq "blocked") { " (AI만 해당)" } else { "" }
        [void]$sb.AppendLine(("  {0} {1}: {2}{3}" -f $g[2], $i.title, $i.detail, $tag))
    }
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine(("판정: {0}" -f $vText))
if ($verdict -eq 1) { [void]$sb.AppendLine("  AI 보조 없이 설치하면 AI 단계는 '담당자 직접 입력'으로 바뀌어요. 나중에 주소가 열리면 설치.bat을 다시 실행하면 돼요.") }
if ($verdict -eq 2) { [void]$sb.AppendLine("  위 '막힘' 항목을 먼저 해결한 뒤 다시 점검해 주세요.") }
$humanText = $sb.ToString()

# 결과 파일(이 두 개만 쓴다)
if (-not $OutDir) {
    $base = $env:LOCALAPPDATA; if (-not $base) { $base = [IO.Path]::GetTempPath() }
    $OutDir = Join-Path $base "QCSetup"
}
$written = $null
try {
    if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force -ErrorAction Stop) }
    [IO.File]::WriteAllText((Join-Path $OutDir "diagnose.json"), $jsonText, (New-Object System.Text.UTF8Encoding $false))
    [IO.File]::WriteAllText((Join-Path $OutDir "diagnose.txt"), $humanText.Replace("`n", "`r`n").Replace("`r`r`n", "`r`n"), (New-Object System.Text.UTF8Encoding $true))
    $written = $OutDir
} catch { }

if ($Json) {
    [Console]::Out.Write($jsonAscii)
    [Console]::Out.WriteLine()
} else {
    Write-Host ""
    Write-Host $humanText
    if ($written) { Write-Host ("결과 파일: {0}" -f (Hide-Profile (Join-Path $written "diagnose.txt"))) }
}
exit $verdict
