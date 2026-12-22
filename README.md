# qc-setup

윈도 PC에 QC 앱을 설치할 때 쓰는 도우미 두 파일이에요. Windows PowerShell 5.1(윈도 기본)에서 돌아요.

- `diagnose.ps1` — 설치 전 점검. 읽기만 하고 PC의 아무것도 바꾸지 않아요. 결과 파일 두 개만 `%LOCALAPPDATA%\QCSetup`에 남겨요(사용자 이름·PC 이름·IP는 적지 않아요).
- `bootstrap.ps1` — 점검 → Git 설치 → 앱 받기 → 설치 순서로 진행해요. 앱 저장소 주소(`-Repo`)는 실행할 때 넣고, 읽기 전용 토큰은 숨긴 입력으로 받아 PC에 저장하지 않아요.

## 실행

시작 메뉴에서 **Windows PowerShell**을 그냥 열고(관리자 권한 아님) 아래 한 줄을 붙여 넣어요. `<REPO>`는 앱 저장소 주소로 바꿔요.

```powershell
$d="$env:TEMP\qcsetup"; New-Item -ItemType Directory -Force $d | Out-Null; [Net.ServicePointManager]::SecurityProtocol='Tls12'; $b='https://raw.githubusercontent.com/hminnnnnn/qc-setup/main'; 'bootstrap.ps1','diagnose.ps1' | ForEach-Object { Invoke-WebRequest -UseBasicParsing "$b/$_" -OutFile "$d\$_" }; powershell -NoProfile -ExecutionPolicy Bypass -File "$d\bootstrap.ps1" -Repo "<REPO>"
```

점검만 하려면 마지막 부분을 `-File "$d\diagnose.ps1"`로 바꿔요.

파일은 UTF-8(BOM) + CRLF예요(PowerShell 5.1이 한글을 바르게 읽으려면 필요해요).
