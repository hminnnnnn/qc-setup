<#
  QC 앱 한 번에 설치(인터넷 연결 필요)
  [1/4] 이 PC 점검(diagnose.ps1, 읽기만) → [2/4] Git → [3/4] 앱 받기(git clone, 다시 돌리면 fetch + 빨리 감기만) → [4/4] 설치.bat
  - Windows PowerShell 5.1에서 돌아요. PS7 전용 문법을 쓰지 않는다.
  - 앱 받기 권한은 휴대폰 승인(GitHub 기기 승인: 화면의 코드를 설치 담당자 휴대폰에서 넣고 승인)으로 받는다. 이 PC에는
    아이디·비밀번호·열쇠를 넣지 않는다. 예비 길: -PasteKey(숨긴 입력으로 읽기 전용 토큰 붙여 넣기)·-TokenFile.
    git에는 환경 변수 설정(GIT_CONFIG_COUNT/KEY/VALUE, git 2.31+)으로 그 실행에만 머리글을 넘긴다 —
    명령줄·.git/config·원격 주소·자격 증명 관리자·화면·결과 파일에 남지 않는다. 쓰고 나면 지운다.
  - 내려받은 Git 설치 파일은 GitHub가 알려 준 sha256·크기(200 MB 넘으면 받지 않음)·Authenticode 서명(유효 + 서명자
    Johannes Schindelin)을 모두 확인해야 실행한다. 하나라도 애매하면 실행하지 않고 공식 주소를 보이고 멈춘다.
  - 점검 파일(diagnose.ps1)은 이 파일과 같은 폴더에 있어야 한다(없으면 멈춘다 — 다른 곳에서 받아 돌리지 않는다).
  - git 네트워크 명령은 Windows 인증서 저장소(schannel)와 Windows 프록시 설정을 쓴다(회사 보안 장비·프록시).
  - -DryRun: 점검만 하고 나머지는 할 일을 보여 주기만 한다(CI용).
  종료 코드: 0 끝남 / 1 점검이 'AI 없이만'(DryRun) / 2 점검에서 막힘 / 3 입력값이 잘못됨 / 4 Git 문제 / 5 앱 받기 문제 / 6 설치.bat 실패
  저장 형식: UTF-8(BOM) + CRLF.
#>
[CmdletBinding()]
param(
    [string]$Repo = "",
    [string]$Branch = "release",
    [string]$Dir = "C:\QC",
    [string]$TokenFile = "",
    [switch]$NoToken,
    [switch]$PasteKey,
    [switch]$NoData,
    [string]$OutDir = "",
    [switch]$SkipDiagnose,
    [switch]$AllowAdmin,
    [switch]$Update,
    [switch]$DryRun
)

Set-StrictMode -Version 2
$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$UA = "QCSetup-Bootstrap/1.0 (WindowsPowerShell)"
$GitPublisher = "Johannes Schindelin"   # Git for Windows 설치 파일 서명자(CN·O). 2026-12 공식 릴리스 서명으로 확인
$GitApi = "https://api.github.com/repos/git-for-windows/git/releases/latest"
$GitDlPrefix = "https://github.com/git-for-windows/git/releases/download/"
$GitManualUrl = "https://git-scm.com/downloads/win"
$ClientId = "Iv23liIQf7X07aZSMCus"   # 휴대폰 승인(GitHub 기기 승인)용 공개 식별자. 비밀이 아니다 — 이 앱은 앱 저장소 하나의 읽기 권한만 가진다
$MoveTag = "qc-move-data"   # 옮겨 올 자료(예전 PC에서 내보낸 zip)를 올려 둔 릴리스 이름. 없으면 그냥 지나간다
$MoveMaxBytes = [int64]2000MB
$GitMaxBytes = [int64]200MB   # Git 설치 파일 크기 상한(지금 판은 약 70 MB)
$T0 = Get-Date
$Steps = New-Object System.Collections.ArrayList

function Say([string]$s) { Write-Host $s }
function Step-Head([int]$n, [string]$title, [string]$what, [string]$time) {
    Say ""
    Say ("=" * 60)
    Say ("[{0}/4] {1}" -f $n, $title)
    Say ("  {0} {1}" -f $what, $time)
    $script:StepStart = Get-Date
}
function Step-End([int]$n, [string]$title, [string]$mark, [string]$note) {
    $sec = [int]((Get-Date) - $script:StepStart).TotalSeconds
    [void]$Steps.Add(@($n, $title, $mark, $note, $sec))
    Say ("  {0} {1} ({2}초)" -f $mark, $note, $sec)
}
function Finish([int]$code) {
    Say ""
    Say ("=" * 60)
    Say "설치 도우미 결과"
    foreach ($s in $Steps) { Say ("  {0} [{1}/4] {2}: {3} ({4}초)" -f $s[2], $s[0], $s[1], $s[3], $s[4]) }
    $m = [int][math]::Floor(((Get-Date) - $T0).TotalMinutes); $sx = [int][math]::Floor(((Get-Date) - $T0).TotalSeconds) % 60
    Say ("  걸린 시간: {0}분 {1}초" -f $m, $sx)
    exit $code
}
function Stop-With([int]$code, [int]$n, [string]$title, [string]$msg) {
    Step-End $n $title "✗" $msg
    Finish $code
}

# ---------------------------------------------------------------- 입력값 확인(무엇보다 먼저)
function Test-SafeDir([string]$p) {
    if (-not $p -or $p.Length -gt 100) { return "폴더 경로가 비었거나 너무 길어요(100자까지)" }
    if ($p -notmatch '^[A-Za-z]:\\[A-Za-z0-9 _.\\-]+$') { return "폴더는 C:\QC처럼 드라이브 글자로 시작하고 영문·숫자·빈칸·_ - . 만 쓸 수 있어요" }
    $parts = $p.Substring(3).TrimEnd('\').Split('\')
    foreach ($seg in $parts) {
        if ($seg -eq "") { return "폴더 경로에 빈 조각(\\)이 있어요" }
        if ($seg -match '^\.+$') { return "폴더 경로에 . 이나 .. 를 쓸 수 없어요" }
        if ($seg -match '[ .]$' -or $seg -match '^ ') { return "폴더 이름 앞뒤에 빈칸이나 끝에 점을 쓸 수 없어요" }
        if ($seg -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$') { return "Windows에서 쓸 수 없는 이름이에요: $seg" }
    }
    if ($p -match '^[A-Za-z]:\\(Windows|Program Files|Program Files \(x86\)|ProgramData|Users)(\\|$)') { return "Windows·프로그램·사용자 폴더 안에는 설치하지 않아요. C:\QC처럼 따로 만들어 주세요" }
    return ""
}
$why = Test-SafeDir $Dir
if ($why) { Say ("[입력] -Dir: " + $why); exit 3 }
$Dir = $Dir.TrimEnd('\')
# -Repo를 주지 않으면 [3/4]에서 토큰이 읽을 수 있는 비공개 저장소(정확히 하나여야 함)를 GitHub에 물어 정한다
$RepoPat = '^https://github\.com/[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$'
if (-not $Repo -and $NoToken) { Say "[입력] -NoToken을 쓰려면 -Repo에 앱 저장소 주소를 넣어 주세요"; exit 3 }
if ($Repo -and $Repo -notmatch '^https://github\.com/[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$' -or $Repo -match '/\.+(\.git)?$') {
    Say "[입력] -Repo는 https://github.com/<계정>/<저장소>(.git) 모양이어야 해요(계정·토큰을 주소에 넣지 마세요)"; exit 3
}
if ($Branch -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$' -or $Branch -match '\.\.|//|/$|\.lock$|\.$') {
    Say "[입력] -Branch 이름이 올바르지 않아요"; exit 3
}
if ($TokenFile -and -not (Test-Path -LiteralPath $TokenFile -PathType Leaf)) { Say "[입력] -TokenFile 파일이 없어요"; exit 3 }
# 관리자 권한 창에서 받으면 폴더 주인이 관리자 그룹으로 남아, 나중에 보통 창의 git(새 판 받기·개선 봇·정기 작업)이 그 폴더를 거부할 수 있다 → 막는다
$isAdmin = $false
try { $isAdmin = (New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { $isAdmin = $false }
if ($isAdmin -and -not $AllowAdmin -and -not $DryRun) {
    Say "[멈춤] 이 창은 관리자 권한으로 열렸어요. 창을 닫고, 시작 메뉴에서 Windows PowerShell을 그냥(관리자 권한 없이) 열어 다시 실행해 주세요."
    Say "       프로그램을 설치할 때 필요한 관리자 확인은 설치 프로그램이 따로 물어봐요."
    exit 3
}

Say "QC 앱 설치 도우미"
Say ("  설치할 폴더 {0} · 받을 판 {1}" -f $Dir, $Branch)
Say "  단계: [1/4] 이 PC 점검 → [2/4] Git → [3/4] 앱 받기 → [4/4] 설치.bat(앱 준비·계정·AI 연결 등). 모두 30~40분쯤 걸려요"
if ($DryRun) { Say "  (시험 실행: 점검만 하고 나머지는 할 일을 보여 주기만 해요)" }

# ---------------------------------------------------------------- 공용 도구
$pf = $env:ProgramFiles; if (-not $pf) { $pf = "C:\Program Files" }
function Find-Git {
    $c = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    $d = Join-Path $pf "Git\cmd\git.exe"
    if (Test-Path -LiteralPath $d -PathType Leaf) { return $d }
    return $null
}
function Git-Version([string]$g) {
    $v = ("" + (& $g --version 2>$null | Select-Object -First 1)).Trim()
    if ($v -match '(\d+)\.(\d+)') { return @([int]$Matches[1], [int]$Matches[2], $v) }
    return $null
}
function Git-Ok($ver) { return ($ver -and (($ver[0] -gt 2) -or ($ver[0] -eq 2 -and $ver[1] -ge 40))) }
function Save-Capped([string]$u, [string]$path, [int64]$max) {
    # 받는 동안 크기를 세어 상한을 넘으면 바로 멈춘다(Invoke-WebRequest는 끝까지 받는다)
    $req = [System.Net.HttpWebRequest]::Create($u)
    $req.UserAgent = $UA; $req.AllowAutoRedirect = $true; $req.Timeout = 60000; $req.ReadWriteTimeout = 300000
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $resp = $req.GetResponse()
    try {
        if ($resp.ContentLength -gt $max) { throw "받을 파일이 예상보다 커요" }
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Create($path)
        try {
            $buf = New-Object byte[] 1048576
            $total = [int64]0
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $total += $n
                if ($total -gt $max) { throw "받은 파일이 예상보다 커요" }
                if ($sw.Elapsed.TotalSeconds -gt 900) { throw "내려받기가 15분 안에 끝나지 않았어요" }
                $out.Write($buf, 0, $n)
            }
        } finally { $out.Dispose(); $in.Dispose() }
    } finally { $resp.Close() }
}
function Get-DnValue([string]$subject, [string]$key) {
    # 인증서 주체('CN=…, O="A, B"')에서 key 값 하나. 없거나 둘 이상이거나 읽을 수 없으면 '' (qcops.py _signer_cn과 같은 규칙)
    $t = ("" + $subject).Trim(); $pos = 0; $vals = @()
    $rx = New-Object regex '\G\s*([^=,"]+)=("(?:[^"]|"")*"|[^,"]*)\s*(?:,|$)'
    while ($pos -lt $t.Length) {
        $m = $rx.Match($t, $pos)
        if (-not $m.Success -or $m.Index -ne $pos -or $m.Length -eq 0) { return "" }
        if ($m.Groups[1].Value.Trim().ToUpperInvariant() -eq $key) {
            $v = $m.Groups[2].Value.Trim()
            if ($v.StartsWith('"')) { $v = $v.Substring(1, $v.Length - 2).Replace('""', '"') }
            $vals += , $v.Trim()
        }
        $pos = $m.Index + $m.Length
    }
    if ($vals.Count -eq 1) { return $vals[0] }
    return ""
}
function Add-GitToPath {
    $d = Join-Path $pf "Git\cmd"
    if ((Test-Path -LiteralPath $d) -and (($env:Path -split ';') -notcontains $d)) { $env:Path = $d + ";" + $env:Path }
}

# ---------------------------------------------------------------- [1/4] 점검
Step-Head 1 "이 PC 점검" "설치에 필요한 것이 있는지 읽기만 해요(아무것도 바꾸지 않아요)." "1분 안쪽 걸려요."
$verdict = -1
$script:DiagJson = $null
if ($SkipDiagnose) {
    Step-End 1 "이 PC 점검" "-" "건너뜀(-SkipDiagnose)"
} else {
    $diag = $null
    if ($PSScriptRoot) { $cand = Join-Path $PSScriptRoot "diagnose.ps1"; if (Test-Path -LiteralPath $cand -PathType Leaf) { $diag = $cand } }
    if (-not $diag) {
        Stop-With 2 1 "이 PC 점검" "점검 파일(diagnose.ps1)을 찾지 못했어요. 안내받은 한 줄 명령을 처음부터 다시 실행해 두 파일을 같은 폴더에 받아 주세요"
    }
    $ps = Join-Path $PSHOME "powershell.exe"
    $dArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $diag, "-Dir", $Dir)
    if ($OutDir) { $dArgs += @("-OutDir", $OutDir) }
    & $ps @dArgs
    $verdict = $LASTEXITCODE
    $script:DiagJson = Join-Path $(if ($OutDir) { $OutDir } elseif ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA "QCSetup" } else { Join-Path ([IO.Path]::GetTempPath()) "QCSetup" }) "diagnose.json"
    if ($verdict -eq 2) { Stop-With 2 1 "이 PC 점검" "먼저 해결할 것이 있어요 — 위 '막힘' 목록을 해결한 뒤 다시 실행해 주세요" }
    elseif ($verdict -eq 1) { Step-End 1 "이 PC 점검" "⚠" "AI 없이만 설치할 수 있어요(AI 주소가 막힘). 계속해요" }
    elseif ($verdict -eq 0) { Step-End 1 "이 PC 점검" "✓" "설치할 수 있어요" }
    else { Stop-With 2 1 "이 PC 점검" ("점검이 끝까지 돌지 않았어요(종료 코드 {0})" -f $verdict) }
}

if ($DryRun) {
    $g = Find-Git; $gv = $null; if ($g) { $gv = Git-Version $g }
    $script:StepStart = Get-Date
    if (Git-Ok $gv) { Step-End 2 "Git" "-" ("시험 실행: 이미 있어요({0}) — 건너뛰어요" -f $gv[2]) }
    elseif (Get-Command winget.exe -ErrorAction SilentlyContinue) { Step-End 2 "Git" "-" "시험 실행: winget install --id Git.Git -e --source winget" }
    else { Step-End 2 "Git" "-" ("시험 실행: {0}에서 64비트 설치 파일 → sha256·서명 확인 → 설치" -f $GitApi) }
    $script:StepStart = Get-Date
    if (Test-Path -LiteralPath (Join-Path $Dir ".git")) { Step-End 3 "앱 받기" "-" ("시험 실행: {0}에서 {1} 받아 빨리 감기" -f $Dir, $Branch) }
    elseif ((Test-Path -LiteralPath $Dir) -and @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue).Count) { Step-End 3 "앱 받기" "⚠" "시험 실행: 폴더가 비어 있지 않아 실제로는 멈춰요" }
    else { Step-End 3 "앱 받기" "-" ("시험 실행: git clone --branch {0} {1} {2} (권한은 휴대폰 승인)" -f $Branch, $(if ($Repo) { $Repo } else { "<휴대폰으로 승인한 앱 저장소>" }), $Dir) }
    $script:StepStart = Get-Date
    if (-not $NoData) { Say ("  시험 실행: 앱 저장소에 옮겨 올 자료({0})가 올라와 있으면 {1}\qc-move-download.zip 으로 받아요" -f $MoveTag, $Dir) }
    Step-End 4 "설치.bat" "-" ("시험 실행: {0}\설치.bat" -f $Dir)
    if ($verdict -eq 1) { Finish 1 } else { Finish 0 }
}

# ---------------------------------------------------------------- [2/4] Git
Step-Head 2 "Git" "판 바꾸기·개선 반영에 쓰는 Git을 확인하고, 없거나 낡았으면(2.40 미만) 설치해요." "있으면 몇 초, 설치하면 보통 1~5분 걸려요."
$git = Find-Git; $gver = $null; if ($git) { $gver = Git-Version $git }
if (Git-Ok $gver) {
    Step-End 2 "Git" "✓" ("있어요({0})" -f $gver[2])
} else {
    $done = $false
    $wg = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wg) {
        Say "  공식 설치 명령: winget install --id Git.Git -e --source winget"
        & $wg.Source install --id Git.Git -e --source winget --accept-source-agreements --accept-package-agreements
        Add-GitToPath
        $git = Find-Git; if ($git) { $gver = Git-Version $git }
        $done = Git-Ok $gver
        if (-not $done) { Say "  winget으로 설치하지 못했어요 — 공식 설치 파일로 해 볼게요" }
    }
    if (-not $done) {
        # 공식 릴리스 정보 → 64비트 설치 파일 하나 → 크기·sha256·서명 모두 맞아야 실행
        $tmp = $null
        try {
            $rel = Invoke-RestMethod -UseBasicParsing -Uri $GitApi -UserAgent $UA -TimeoutSec 60 -ErrorAction Stop
            if ($rel.draft -or $rel.prerelease) { throw "릴리스가 정식판이 아니에요" }
            $assets = @($rel.assets | Where-Object { $_.name -match '^Git-\d+\.\d+\.\d+(\.\d+)?-64-bit\.exe$' })
            if ($assets.Count -ne 1) { throw "64비트 설치 파일을 하나로 정하지 못했어요" }
            $a = $assets[0]
            $url = "" + $a.browser_download_url
            if (-not $url.StartsWith($GitDlPrefix) -or $url -notmatch '/Git-[0-9.]+-64-bit\.exe$') { throw "내려받기 주소가 공식 주소가 아니에요" }
            $dig = ""; if ($a.PSObject.Properties.Name -contains "digest") { $dig = "" + $a.digest }
            if ($dig -notmatch '^sha256:([0-9a-fA-F]{64})$') { throw "GitHub가 파일 지문(sha256)을 알려 주지 않았어요" }
            $want = $Matches[1].ToUpper()
            $size = [int64]0; try { $size = [int64]$a.size } catch { $size = 0 }
            if ($size -le 0 -or $size -gt $GitMaxBytes) { throw ("GitHub가 알려 준 파일 크기가 이상해요({0} 바이트, 상한 200 MB)" -f $size) }
            $tmp = Join-Path ([IO.Path]::GetTempPath()) ("qcsetup-git-" + [guid]::NewGuid().ToString("N"))
            [void](New-Item -ItemType Directory -Path $tmp -ErrorAction Stop)
            $exe = Join-Path $tmp $a.name
            Say ("  공식 설치 파일을 받아요: {0}" -f $url)
            Save-Capped $url $exe $size
            if ((Get-Item -LiteralPath $exe).Length -ne $size) { throw "받은 파일 크기가 달라요" }
            if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToUpper() -ne $want) { throw "받은 파일 지문(sha256)이 달라요" }
            $sig = Get-AuthenticodeSignature -LiteralPath $exe
            if ("" + $sig.Status -ne "Valid" -or -not $sig.SignerCertificate) { throw ("서명이 유효하지 않아요({0})" -f $sig.Status) }
            $subj = $sig.SignerCertificate.Subject
            $cn = Get-DnValue $subj "CN"; $o = Get-DnValue $subj "O"
            if (-not $cn -or $cn -cne $GitPublisher -or $o -cne $GitPublisher) { throw ("서명자가 예상과 달라요({0})" -f $subj) }
            Say ("  확인했어요: 크기·sha256·서명(서명자 {0})" -f $GitPublisher)
            Say "  Git 설치 화면이 잠깐 보여요. '이 앱이 디바이스를 변경하도록 허용'이 뜨면 '예'를 눌러 주세요"
            $p = Start-Process -FilePath $exe -ArgumentList @("/SILENT", "/NORESTART", "/NOCANCEL", "/SP-", "/CLOSEAPPLICATIONS") -Wait -PassThru
            if ($p.ExitCode -ne 0) { throw ("설치 프로그램이 오류로 끝났어요(종료 코드 {0})" -f $p.ExitCode) }
            Add-GitToPath
            $git = Find-Git; if ($git) { $gver = Git-Version $git }
            $done = Git-Ok $gver
        } catch {
            Say ("  설치 파일을 실행하지 않았어요: {0}" -f $_.Exception.Message)
        } finally {
            if ($tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    if (-not $done) {
        Stop-With 4 2 "Git" ("Git을 설치하지 못했어요. 공식 주소 {0} 에서 64비트 설치 파일을 받아 설치한 뒤 이 도우미를 다시 실행해 주세요" -f $GitManualUrl)
    }
    Step-End 2 "Git" "✓" ("설치했어요({0})" -f $gver[2])
}

# ---------------------------------------------------------------- [3/4] 앱 받기
Step-Head 3 "앱 받기" "앱 파일을 받아요(이미 있으면 새 내용만 받아 이어 붙여요)." "처음에는 1~3분 걸려요."

function Git-Out([string[]]$a) {
    $o = & $git @a 2>$null
    return @{ code = $LASTEXITCODE; out = (("" + ($o -join "`n")).Trim()) }
}
$script:AuthHeader = $null
$script:ApiAuth = $null
$script:RepoUrl = $Repo
function Find-Repo([string]$tok) {
    # 토큰이 읽을 수 있는 비공개 저장소가 정확히 하나일 때만 그 주소를 쓴다(애매하면 막는다). 토큰은 이 요청의 머리글로만 간다
    try {
        $hd = @{ Authorization = ("Bearer " + $tok); Accept = "application/vnd.github+json" }
        if ($tok -like "ghu_*") {
            # 휴대폰 승인으로 받은 권한: 이 앱이 연결된 저장소만 보인다
            $ins = (Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/user/installations?per_page=100" -Headers $hd -UserAgent $UA -TimeoutSec 30)
            $list = @()
            foreach ($i in @($ins.installations | ForEach-Object { $_ })) {
                if (("" + $i.id) -notmatch '^\d{1,15}$') { continue }
                $rr = (Invoke-RestMethod -UseBasicParsing -Uri ("https://api.github.com/user/installations/{0}/repositories?per_page=100" -f $i.id) -Headers $hd -UserAgent $UA -TimeoutSec 30)
                $list += @($rr.repositories | ForEach-Object { $_ })
            }
        } else {
            $resp = (Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/user/repos?visibility=private&per_page=100" -Headers $hd -UserAgent $UA -TimeoutSec 30)
            $list = @($resp | ForEach-Object { $_ })   # PS 5.1은 배열 답을 한 덩어리로 주므로 변수에 담아 풀어 센다
        }
    } catch {
        Say "  받을 앱을 확인하지 못했어요(승인한 계정에 앱 읽기 권한이 없거나, 열쇠가 틀렸거나, 인터넷이 막혔어요)"
        return ""
    }
    $list = @($list | Where-Object { $_ -and $_.private -eq $true })
    if ($list.Count -ne 1) {
        Say ("  받을 앱이 하나여야 하는데 {0}개가 보여요. 승인한 계정이 맞는지(열쇠를 썼다면 앱 저장소 하나만 읽게 만든 열쇠인지) 확인해 주세요" -f $list.Count)
        return ""
    }
    $u = ("" + $list[0].clone_url) -replace '\.git$', ''
    if ($u -notmatch $RepoPat) { Say "  받을 앱의 주소 모양이 올바르지 않아요"; return "" }
    return $u
}
function Get-DeviceToken {
    # GitHub 기기 승인: 이 PC에는 코드만 보이고, 승인은 설치 담당자 휴대폰에서 한다. 받은 권한은 이 실행의 메모리에만 있다
    $d = $null
    try { $d = Invoke-RestMethod -UseBasicParsing -Method Post -Uri "https://github.com/login/device/code" -Headers @{ Accept = "application/json" } -Body @{ client_id = $ClientId } -UserAgent $UA -TimeoutSec 30 } catch { }
    $uc = ""; $vu = ""; $dc = ""
    try { $uc = "" + $d.user_code; $vu = "" + $d.verification_uri; $dc = "" + $d.device_code } catch { }
    if ($uc -notmatch '^[A-Z0-9]{4}-[A-Z0-9]{4}$' -or $vu -ne "https://github.com/login/device" -or $dc -notmatch '^[A-Za-z0-9_]{10,200}$') {
        Say "  승인 코드를 받지 못했어요(인터넷이나 회사 보안 장비를 확인해 주세요)"
        return $null
    }
    $wait = 5; try { $wait = [math]::Max(5, [int]$d.interval) } catch { }
    $limit = 900; try { $limit = [math]::Min(900, [math]::Max(60, [int]$d.expires_in)) } catch { }
    Say ""
    Say "  설치 담당자의 노트북이나 휴대폰 브라우저(GitHub에 로그인된 것)로 승인해요. 이 PC에는 아이디도 비밀번호도 넣지 않아요."
    Say "    1) 그 브라우저에서 이 주소를 열어요:  github.com/login/device"
    Say "    2) 아래 코드를 넣고 초록색 단추(Continue → Authorize)를 눌러요"
    Say ""
    Say ("          " + $uc)
    Say ""
    Say ("  승인하면 알아서 이어져요. 기다리는 중… ({0}분 안에 해 주세요)" -f [int]($limit / 60))
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $limit) {
        Start-Sleep -Seconds $wait
        $r = $null
        try { $r = Invoke-RestMethod -UseBasicParsing -Method Post -Uri "https://github.com/login/oauth/access_token" -Headers @{ Accept = "application/json" } -Body @{ client_id = $ClientId; device_code = $dc; grant_type = "urn:ietf:params:oauth:grant-type:device_code" } -UserAgent $UA -TimeoutSec 30 } catch { continue }
        if ($r -and $r.PSObject.Properties["access_token"] -and $r.access_token) { Say "  ✓ 승인을 확인했어요"; return ("" + $r.access_token) }
        $e = ""; if ($r -and $r.PSObject.Properties["error"]) { $e = "" + $r.error }
        if ($e -eq "authorization_pending") { continue }
        if ($e -eq "slow_down") { $wait += 5; continue }
        if ($e -eq "access_denied") { Say "  승인 화면에서 취소했어요"; return $null }
        if ($e -eq "expired_token") { break }
        Say "  승인을 확인하지 못했어요"; return $null
    }
    Say "  시간이 지나 코드가 끝났어요. 같은 글을 다시 붙여 넣어 새 코드를 받아 주세요"
    return $null
}
function Get-Auth {
    if ($NoToken) { return }
    $plain = $null
    if ($TokenFile) {
        $plain = ("" + (Get-Content -LiteralPath $TokenFile -Raw -ErrorAction SilentlyContinue)).Trim()
    } elseif (-not $PasteKey) {
        $plain = Get-DeviceToken
        if (-not $plain) { return }
    } else {
        Say "  설치 열쇠(읽기 전용 토큰)를 붙여 넣고 Enter를 눌러 주세요."
        Say "  붙여 넣기는 마우스 오른쪽 단추예요. 글자가 화면에 보이지 않는 것이 정상이에요."
        $sec = Read-Host -AsSecureString "  토큰"
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr); $sec.Dispose() }
    }
    if (-not $plain) { Say "  토큰 없이 해 볼게요"; return }
    if ($plain -notmatch '^[A-Za-z0-9_]{20,255}$') { $plain = $null; Say "  토큰 모양이 아니에요(영문·숫자·_만) — 토큰 없이 해 볼게요"; return }
    if (-not $script:RepoUrl) { $script:RepoUrl = Find-Repo $plain }
    $b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("x-access-token:" + $plain))
    $script:AuthHeader = "AUTHORIZATION: basic " + $b64
    $script:ApiAuth = "Bearer " + $plain
    $plain = $null; $b64 = $null
}
function Git-Net([string[]]$a) {
    # 네트워크를 쓰는 git(clone·fetch): 토큰 머리글은 이 실행의 환경 변수로만, 자격 증명 관리자·입력 창은 끈다
    $env:GIT_TERMINAL_PROMPT = "0"
    $env:GCM_INTERACTIVE = "never"
    if ($script:AuthHeader) {
        $env:GIT_CONFIG_COUNT = "1"
        $env:GIT_CONFIG_KEY_0 = "http.https://github.com/.extraheader"
        $env:GIT_CONFIG_VALUE_0 = $script:AuthHeader
    }
    $net = @("-c", "http.sslBackend=schannel")   # Windows 인증서 저장소(회사 보안 장비 인증서도)
    try {
        $px = [System.Net.WebRequest]::GetSystemWebProxy().GetProxy((New-Object Uri "https://github.com/"))
        if ($px -and $px.Host -ne "github.com" -and $px.Scheme -eq "http" -and -not $px.UserInfo -and -not $env:HTTPS_PROXY -and -not $env:ALL_PROXY) { $net += @("-c", ("http.proxy=http://{0}:{1}" -f $px.Host, $px.Port)) }
    } catch { }
    $isNet = ($a -contains "clone") -or ($a -contains "fetch")
    if (-not $isNet) { $net = @() }   # merge 같은 로컬 명령에는 네트워크 설정을 붙이지 않는다
    try {
        & $git -c credential.helper= -c core.askPass= @net @a | Out-Host
        $rc1 = $LASTEXITCODE
        if ($rc1 -ne 0 -and $isNet) {
            # Windows 인증서 저장소·프록시 설정으로 안 되면 git 기본 설정으로 한 번 더(인증서 폐기 확인이 막힌 망, 로그인을 요구하는 프록시)
            Say "  다른 연결 방법으로 한 번 더 해 볼게요…"
            & $git -c credential.helper= -c core.askPass= @a | Out-Host
            return $LASTEXITCODE
        }
        return $rc1
    } finally {
        foreach ($n in @("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_TERMINAL_PROMPT", "GCM_INTERACTIVE")) {
            Remove-Item -LiteralPath ("Env:\" + $n) -ErrorAction SilentlyContinue
        }
    }
}
function Clear-Auth { $script:AuthHeader = $null; [GC]::Collect() }
function Get-MoveData {
    # 옮겨 올 자료: 앱 저장소의 릴리스($MoveTag)에 zip이 올라와 있으면 같은 승인 권한으로 받아 앱 폴더에 둔다(설치.bat 3단계가 검사하고 가져온다).
    # 돌려줌: $true 이어 가도 됨(없음·이미 있음·받음) / $false 있는데 받지 못함(빈 자료로 설치되지 않게 멈춘다). 권한은 api.github.com에만 보낸다
    $script:MoveFile = Join-Path $Dir "qc-move-download.zip"
    Remove-Item -LiteralPath ($script:MoveFile + ".part") -Force -ErrorAction SilentlyContinue   # 받다 만 조각
    if ($NoData -or -not $script:ApiAuth -or -not $script:RepoUrl) { return $true }
    if (Test-Path -LiteralPath (Join-Path $Dir "data\ops\imported.json") -PathType Leaf) { return $true }   # 이미 가져왔거나 빈 자료로 시작하기로 함
    if (@(Get-ChildItem -LiteralPath $Dir -Filter "qc-move*.zip" -File -ErrorAction SilentlyContinue).Count) { Say "  옮겨 올 자료 파일이 이미 앱 폴더에 있어 다시 받지 않아요"; return $true }
    $m = [regex]::Match((Norm-Url $script:RepoUrl), '^https://github\.com/([a-z0-9][a-z0-9-]{0,38})/([a-z0-9._-]{1,100})$')
    if (-not $m.Success) { return $true }
    $api = "https://api.github.com/repos/{0}/{1}" -f $m.Groups[1].Value, $m.Groups[2].Value
    $hd = @{ Authorization = $script:ApiAuth; Accept = "application/vnd.github+json" }
    $rel = $null
    try { $rel = Invoke-RestMethod -UseBasicParsing -Uri ("{0}/releases/tags/{1}" -f $api, $MoveTag) -Headers $hd -UserAgent $UA -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop }
    catch {
        $code = 0; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 404) { Say "  옮겨 올 자료는 올라와 있지 않아요(바탕 화면에 자료 파일을 두었다면 그것을 써요)"; return $true }
        Say "  옮겨 올 자료가 있는지 확인하지 못했어요(인터넷을 확인해 주세요)"; return $false
    }
    $as = @($rel.assets | ForEach-Object { $_ } | Where-Object { $_ -and ("" + $_.name) -match '^qc-move[A-Za-z0-9._-]{0,60}\.zip$' -and ("" + $_.state) -eq "uploaded" })
    if ($as.Count -ne 1) { Say ("  옮겨 올 자료 자리는 있는데 쓸 파일이 하나가 아니에요({0}개 — 올리다 끊겼거나 이름이 달라요). 담당자에게 알려 주세요" -f $as.Count); return $false }
    $a = $as[0]
    $size = [int64]0; try { $size = [int64]$a.size } catch { }
    if (("" + $a.id) -notmatch '^\d{1,18}$' -or $size -lt 1 -or $size -gt $MoveMaxBytes) { Say "  옮겨 올 자료 파일의 크기·번호가 올바르지 않아요"; return $false }
    $want = ""; try { if (("" + $a.digest) -match '^sha256:([0-9a-fA-F]{64})$') { $want = $Matches[1].ToLowerInvariant() } } catch { }
    Say ("  옮겨 올 자료를 받아요({0:N0} MB). 인터넷 속도에 따라 몇 분 걸려요…" -f ($size / 1MB))
    $part = $script:MoveFile + ".part"
    try {
        # 1) 권한을 붙여 받을 주소만 얻고(자동으로 따라가지 않는다) 2) 그 주소(https)는 권한 없이 받는다
        $req = [System.Net.HttpWebRequest]::Create(("{0}/releases/assets/{1}" -f $api, $a.id))
        $req.UserAgent = $UA; $req.Accept = "application/octet-stream"; $req.AllowAutoRedirect = $false; $req.Timeout = 60000
        $req.Headers["Authorization"] = $script:ApiAuth
        $resp = $req.GetResponse()
        try { $st = [int]$resp.StatusCode; $loc = "" + $resp.Headers["Location"] } finally { $resp.Close() }
        if ($st -lt 300 -or $st -ge 400 -or $loc -notmatch '^https://[A-Za-z0-9.-]+/') { throw "받을 주소를 얻지 못했어요" }
        Save-Capped $loc $part $size
        if ((Get-Item -LiteralPath $part).Length -ne $size -or ($want -and (Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash.ToLowerInvariant() -ne $want)) {
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
            Say "  받은 자료 파일이 올린 파일과 달라요(받다가 깨졌어요). 다시 실행해 주세요"
            return $false
        }
        Move-Item -LiteralPath $part -Destination $script:MoveFile -Force
        Say ("  ✓ 옮겨 올 자료를 받았어요" + $(if ($want) { "(올린 파일과 같은지 확인함)" } else { "" }))
        return $true
    } catch {
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
        Say "  옮겨 올 자료를 받지 못했어요(인터넷이 끊겼거나 회사 보안 장비가 막았어요)"
        return $false
    }
}
$script:MoveFile = ""
function Clear-ApiAuth { $script:ApiAuth = $null; [GC]::Collect() }
function Net-Hint([string]$plain) {
    # 받기가 실패했을 때: 점검 결과(diagnose.json)에 프록시·공용이 아닌 인증서가 보이면 그 이유를, 아니면 plain(토큰·인터넷)
    $proxy = $false; $tls = $false
    try {
        if ($script:DiagJson -and (Test-Path -LiteralPath $script:DiagJson -PathType Leaf) -and (Get-Item -LiteralPath $script:DiagJson).LastWriteTime -ge $T0) {
            $j = Get-Content -LiteralPath $script:DiagJson -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($c in @($j.checks)) {
                if ($c.id -eq "proxy" -and ($c.data.system -or $c.data.pac -or $c.data.env)) { $proxy = $true }
                if ($c.id -eq "tls" -and $c.data.public_root -eq $false) { $tls = $true }
            }
        }
    } catch { }
    if ($tls -or $proxy) {
        $why = if ($tls) { "이 PC는 회사 보안 장비가 인터넷 연결을 검사하는 것 같아요" } else { "이 PC는 회사 프록시를 거쳐 인터넷에 나가요" }
        return ("{0}. 회사 IT 담당자에게 github.com 접속(앱 받기)을 허용해 달라고 부탁한 뒤 다시 실행해 주세요(토큰이 맞는지도 확인해 주세요)" -f $why)
    }
    return $plain
}
function Norm-Url([string]$u) { return ($u.Trim().TrimEnd('/') -replace '\.git$', '').ToLowerInvariant() }

$installBat = Join-Path $Dir "설치.bat"
if ($Update) {
    # 이미 설치된 앱에 새 판만 올린다(끝에 -Update): 같은 기기 승인으로 새 판을 받아 운영 도구의 판 바꾸기에 넘긴다
    # (자료 백업 → 새 판을 따로 켜서 확인 → 교체, 안 켜지면 지금 판 그대로). 자료·계정·설정은 건드리지 않는다
    $opsBat = Join-Path $Dir "scripts\ops\qcops.bat"
    if (-not (Test-Path -LiteralPath (Join-Path $Dir ".git")) -or -not (Test-Path -LiteralPath $opsBat -PathType Leaf)) {
        Stop-With 5 3 "앱 받기" "이 PC에 설치된 앱을 찾지 못했어요. 처음 설치라면 끝의 -Update를 빼고 실행해 주세요"
    }
    $r = Git-Out @("-C", $Dir, "remote", "get-url", "origin")
    if ($r.code -ne 0 -or ((Norm-Url $r.out) -notmatch '^https://github\.com/[a-z0-9][a-z0-9-]{0,38}/[a-z0-9._-]{1,100}$')) { Stop-With 5 3 "앱 받기" "설치된 앱이 어디서 받은 것인지 알 수 없어요. 담당자에게 알려 주세요" }
    $script:RepoUrl = $r.out
    Get-Auth
    $rc = Git-Net @("-C", $Dir, "fetch", "--no-tags", "origin", $Branch)
    Clear-Auth; Clear-ApiAuth
    if ($rc -ne 0) { Stop-With 5 3 "앱 받기" ("새 판을 받지 못했어요 — " + (Net-Hint "승인한 계정이 맞는지·인터넷을 확인해 주세요")) }
    $n = Git-Out @("-C", $Dir, "rev-parse", "FETCH_HEAD")
    if ($n.code -ne 0 -or $n.out -notmatch '^[0-9a-f]{40}$') { Stop-With 5 3 "앱 받기" "받은 새 판을 확인하지 못했어요. 같은 글을 다시 붙여 넣어 주세요" }
    [void](Git-Out @("-C", $Dir, "update-ref", "refs/qcops/patch", $n.out))   # 받은 판이 저장소 정리로 사라지지 않게 이름을 붙여 둔다
    Step-End 3 "앱 받기" "✓" ("새 판을 받았어요({0})" -f $n.out.Substring(0, 7))
    Step-Head 4 "판 바꾸기" "자료를 백업하고 새 판을 따로 켜서 확인한 뒤 바꿔요(안 켜지면 지금 판 그대로 둬요)." "1~3분 걸려요."
    & cmd.exe /c ('"{0}" update {1}' -f $opsBat, $n.out)
    $uc = $LASTEXITCODE
    if ($uc -ne 0) { Stop-With 6 4 "판 바꾸기" ("판을 바꾸지 못했어요(코드 {0}). 위에 나온 글을 담당자에게 알려 주세요" -f $uc) }
    # 운영 도구(켜기·백업·점검·개선 봇)와 바탕 폴더 실행 파일은 판 폴더가 아니라 앱 폴더 맨 위의 사본으로 돈다 → 그것도 새 판으로 맞춘다.
    # 자료·판·백업 폴더는 저장소에 들어 있지 않아 건드리지 않는다
    $rs = Git-Out @("-C", $Dir, "reset", "--hard", $n.out)
    if ($rs.code -ne 0) { Stop-With 6 4 "판 바꾸기" "앱은 새 판으로 바꿨지만 운영 도구(개선 봇·점검)는 새 판으로 맞추지 못했어요. 같은 글을 다시 붙여 넣어 주세요" }
    Step-End 4 "판 바꾸기" "✓" "앱과 운영 도구를 새 판으로 바꿨어요. 브라우저에서 Ctrl+F5를 눌러 새로 읽어 주세요"
    Finish 0
}
if (Test-Path -LiteralPath (Join-Path $Dir ".git")) {
    # 다시 돌리는 경우: 같은 저장소·같은 판·고친 파일 없음·앱 꺼짐일 때만 빨리 감기
    $r = Git-Out @("-C", $Dir, "remote", "get-url", "origin")
    if ($r.code -ne 0 -or ($Repo -and (Norm-Url $r.out) -ne (Norm-Url $Repo)) -or ((Norm-Url $r.out) -notmatch '^https://github\.com/[a-z0-9][a-z0-9-]{0,38}/[a-z0-9._-]{1,100}$')) { Stop-With 5 3 "앱 받기" "이 폴더는 다른 저장소예요. 다른 폴더(-Dir)를 주세요" }
    $b = Git-Out @("-C", $Dir, "rev-parse", "--abbrev-ref", "HEAD")
    if ($b.out -ne $Branch) { Stop-With 5 3 "앱 받기" ("이 폴더는 다른 판({0})이에요. 판 바꾸기는 '되돌리기.bat'·운영 도구로 해 주세요" -f $b.out) }
    $s = Git-Out @("-C", $Dir, "status", "--porcelain", "--untracked-files=no")
    if ($s.code -ne 0 -or $s.out) { Stop-With 5 3 "앱 받기" "이 폴더에 고친 파일이 있어 덮어쓰지 않았어요. 담당자에게 알려 주세요" }
    # 앱 자리: 운영 도구(qcops.py Paths.port)와 같은 순서 — QC_PORT(숫자) → data\ops\ops.json의 port(1~65535) → 8765. 8765도 함께 본다
    $ports = @(8765)
    $ep = "" + $env:QC_PORT
    if ($ep -match '^\d{1,5}$') { $ports = @([int]$ep) + $ports }
    else {
        try {
            $oj = Join-Path $Dir "data\ops\ops.json"
            if (Test-Path -LiteralPath $oj -PathType Leaf) {
                $cfgPort = (Get-Content -LiteralPath $oj -Raw -Encoding UTF8 | ConvertFrom-Json).port
                if (($cfgPort -is [int] -or $cfgPort -is [long]) -and $cfgPort -ge 1 -and $cfgPort -le 65535) { $ports = @([int]$cfgPort) + $ports }
            }
        } catch { }
    }
    $ports = @($ports | Select-Object -Unique)
    $listen = $false
    try { $listen = [bool](@([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $ports -contains $_.Port }).Count) } catch { }
    if ($listen) { Stop-With 5 3 "앱 받기" ("앱이 켜져 있어요(앱 자리 {0}). 중지.bat으로 끈 뒤 다시 실행해 주세요" -f ($ports -join "·")) }
    $script:RepoUrl = $r.out   # 다시 돌릴 때는 이미 받아 둔 주소를 그대로 쓴다
    Get-Auth
    $rc = Git-Net @("-C", $Dir, "fetch", "--no-tags", "origin", $Branch)
    Clear-Auth
    if ($rc -ne 0) { Stop-With 5 3 "앱 받기" ("새 내용을 받지 못했어요 — " + (Net-Hint "승인한 계정이 맞는지·인터넷을 확인해 주세요")) }
    $rc = Git-Net @("-C", $Dir, "merge", "--ff-only", "FETCH_HEAD")
    if ($rc -ne 0) { Stop-With 5 3 "앱 받기" "받은 새 내용을 이어 붙이지 못했어요(이 폴더의 판이 달라졌어요). 담당자에게 알려 주세요" }
    $h = Git-Out @("-C", $Dir, "rev-parse", "--short", "HEAD")
    $dataOk = Get-MoveData; Clear-ApiAuth
    if (-not $dataOk) { Stop-With 5 3 "앱 받기" "앱은 최신으로 맞췄지만 옮겨 올 자료를 받지 못했어요. 같은 글을 다시 붙여 넣어 주세요(자료 없이 설치하려면 앱 폴더의 qc-move 자료 파일을 지우고 끝에 -NoData)" }
    Step-End 3 "앱 받기" "✓" ("이미 있던 앱을 최신으로 맞췄어요({0})" -f $h.out)
} else {
    if ((Test-Path -LiteralPath $Dir) -and @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue).Count) {
        Stop-With 5 3 "앱 받기" "이 폴더에 다른 파일이 있어 받지 않았어요. 빈 폴더나 새 폴더 이름(-Dir)을 주세요"
    }
    Get-Auth
    if (-not $script:RepoUrl) { Clear-Auth; Stop-With 5 3 "앱 받기" "받을 앱을 정하지 못했어요. 같은 글을 다시 붙여 넣어 승인부터 다시 해 주세요" }
    $rc = Git-Net @("clone", "--single-branch", "--no-tags", "--branch", $Branch, "--", $script:RepoUrl, $Dir)
    Clear-Auth
    if ($rc -ne 0) { Stop-With 5 3 "앱 받기" ("앱을 받지 못했어요 — " + (Net-Hint "승인한 계정이 맞는지·인터넷을 확인한 뒤 같은 글을 다시 붙여 넣어 주세요")) }
    $h = Git-Out @("-C", $Dir, "rev-parse", "--short", "HEAD")
    $dataOk = Get-MoveData; Clear-ApiAuth
    if (-not $dataOk) { Stop-With 5 3 "앱 받기" "앱은 받았지만 옮겨 올 자료를 받지 못했어요. 같은 글을 다시 붙여 넣어 주세요(자료 없이 설치하려면 앱 폴더의 qc-move 자료 파일을 지우고 끝에 -NoData)" }
    Step-End 3 "앱 받기" "✓" ("받았어요({0})" -f $h.out)
}
# 토큰이 어디에도 남지 않았는지(원격 주소·설정)
$cfg = Git-Out @("-C", $Dir, "config", "--local", "--list")
if ($cfg.out -match '(?i)extraheader|x-access-token|authorization|@github\.com') { Say "  ⚠ 저장소 설정에 인증 흔적이 보여요 — 담당자에게 알려 주세요" }
if ($TokenFile) { Say "  토큰 파일은 이제 지워도 돼요(이 도우미는 지우지 않아요)" }
if (-not (Test-Path -LiteralPath $installBat -PathType Leaf) -or -not (Test-Path -LiteralPath (Join-Path $Dir "app\backend\pyproject.toml") -PathType Leaf)) {
    Stop-With 5 3 "앱 받기" "받은 폴더에 설치.bat이 없어요(판 이름을 확인해 주세요)"
}

# ---------------------------------------------------------------- [4/4] 설치.bat
Step-Head 4 "설치.bat" "앱 준비 도구·Python·패키지·Claude Code 설치, 계정·로그인·정기 작업·Tailscale을 차례로 해요. 설치.bat이 단계 1~10을 따로 보여 줘요." "보통 10~30분 걸려요."
& (Join-Path $env:SystemRoot "System32\cmd.exe") /d /c $installBat
$rc = $LASTEXITCODE
if ($rc -ne 0) { Stop-With 6 4 "설치.bat" ("설치.bat이 오류로 끝났어요(종료 코드 {0}). 위 안내대로 고친 뒤, 처음에 붙여 넣은 한 줄 명령을 다시 붙여 넣어 주세요" -f $rc) }
# 받아 온 자료 파일(이 도우미만 쓰는 이름)에는 계정(비밀번호 해시)이 들어 있다: 가져오기가 끝났으면 이 PC에 남기지 않는다.
# 앞선 실행에서 받아 두고 이번에 끝난 경우도 지운다
$mvFile = Join-Path $Dir "qc-move-download.zip"
if (Test-Path -LiteralPath $mvFile -PathType Leaf) {
    $mk = Join-Path $Dir "data\ops\imported.json"
    if (Test-Path -LiteralPath $mk -PathType Leaf) {
        $fresh = $false; try { $fresh = [bool]((Get-Content -LiteralPath $mk -Raw -Encoding UTF8 | ConvertFrom-Json).fresh) } catch { }
        Remove-Item -LiteralPath $mvFile -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $mvFile) { Say ("  ⚠ 받아 온 자료 파일을 지우지 못했어요. 직접 지워 주세요: " + $mvFile) }
        elseif ($fresh) { Say "  받아 온 자료 파일은 쓰지 않기로 해서 지웠어요" }
        else { Say "  받아 온 자료 파일은 가져온 뒤 지웠어요" }
    } else {
        Say ("  ⚠ 받아 온 자료 파일을 가져오지 않아 그대로 남아 있어요(계정 정보가 들어 있어요). 쓰지 않을 거면 지워 주세요: " + $mvFile)
    }
}
Step-End 4 "설치.bat" "✓" "끝났어요(설치.bat의 결과 표를 확인해 주세요)"
Finish 0
