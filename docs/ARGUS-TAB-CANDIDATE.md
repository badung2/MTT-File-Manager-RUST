# BD Explorer 작업 관리자 탭 (Windows x64)

- 설치판에는 Argus v0.10.1 기반 내장 탭용 별도 실행 파일이 들어 있습니다. 인터넷 연결이나 파일 선택 없이 쓸 수 있습니다. 내장 모드에서만 Argus 로고/이름과 자체 창 제어 버튼, 앱 정보 탭 및 포터블 다운로드 안내 팝업을 제거하고 가운데 이름/PID/경로/서비스 검색 기능은 그대로 둡니다. 독립 실행에서는 안내를 유지하며 기타 보안·트레이 공지는 변경하지 않습니다. 기존 라이선스·제3자 공지는 내장 Argus 설정에서 바로 열 수 있으며, 앱 정보는 명시적으로 Ctrl+9로 확인할 수 있습니다.
- BD Explorer 창이 먼저 표시된 뒤 Argus를 화면과 트레이에 띄우지 않고 준비합니다. **+ → 작업 관리자**를 선택하면 왼쪽 첫 탭에 표시됩니다. 작업 관리자 탭은 한 개만 열리고 옮길 수 없습니다. 탭을 닫았다 열면 준비된 프로세스를 재사용합니다. BD Explorer를 닫으면 BD Explorer가 시작한 Argus만 종료됩니다.
- BD Explorer 포터블판에는 Argus가 없습니다. **+ → 작업 관리자**에서 공식 [v0.10.1 릴리스](https://github.com/Ray-lea/Argus/releases/tag/v0.10.1)의 `Argus_0.10.1_x64.exe`를 선택하면 됩니다. 설치판의 동일 버전 내장용 Argus 실행 파일을 선택해도 됩니다. 기존 공식 포터블 EXE는 내장 전용 기능을 갖지 않아 기존 Argus 제목줄이 보입니다. `-setup.exe` 파일은 사용할 수 없습니다.
- `mtt-file-manager.exe --task-manager`는 기존 BD Explorer 창이 있으면 그 창에서 탭을 엽니다. 이 기능 자체는 Windows 기본 작업 관리자나 시작 프로그램을 바꾸지 않습니다.
- BD Explorer는 항상 관리자 권한을 요청합니다. 일반 권한의 탐색기에서 BD Explorer로 파일을 끌어 놓는 동작은 Windows가 막을 수 있습니다. BD Explorer에서 열리는 셸 확장과 외부 앱도 관리자 권한으로 실행될 수 있으니 신뢰하는 항목만 여세요.
- Argus는 독립된 프로세스입니다. BD Explorer는 실행 전에 컴파일할 때 지정한 내장용 EXE의 SHA-256 또는 기존 공식 포터블 EXE의 고정 해시를 확인하고 관리자 전용 작업 폴더에 복사합니다. 기존의 Argus 설정, 프로세스와 서비스를 변경하지 않습니다.

## Argus 라이선스와 소스

- 저작권과 제3자 구성 요소 공지는 설치 폴더 `argus/THIRD-PARTY-NOTICES.txt`를 참고하세요. Argus는 `AGPL-3.0-or-later`로 배포되며 라이선스 전문은 `argus/LICENSE.txt`에 있습니다. BD Explorer는 별도로 루트 `LICENSE`와 `NOTICE`를 따릅니다.
- `argus/Argus-0.10.1-source.zip`에는 동봉한 수정 Argus 실행 파일의 [업스트림 릴리스 소스](https://github.com/Ray-lea/Argus/tree/f5dcdf717a2207e322218ed03a403c9b4dbb54e8), 기록된 변경 사항, 잠금 파일, 벤더 소스, 빌드 스크립트, 빌드 안내서가 들어 있습니다. `argus/Argus-bundle.json`은 수정 소스 트리와 실행 파일의 해시를 기록합니다. 패치는 저장소 `third_party_patches/argus/`에서 AGPL-3.0-or-later로 제공합니다.
- 소스 압축을 푼 다음 `BD-EXPLORER-MODIFICATIONS.md`와 `docs-en/development/`의 빌드 요구 사항을 확인하세요. 업스트림 도구로 서명 없는 내장용 실행 파일을 빌드하며 배포용 서명 키는 필요하지 않습니다.
- Windows x64에서 Rust 1.101.0 및 Node 26.15.1과 MSVC/Windows SDK를 설치한 뒤 PowerShell 7에서 `./installer/stage-argus.ps1 -OutputDirectory argus-stage`로 소스·실행 파일을 준비합니다. `$env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256 = (Get-Content argus-stage/Argus-bundle.json -Raw | ConvertFrom-Json).binary_sha256`로 동일 해시를 설정한 상태에서 BD Explorer를 빌드하고 설치판을 패키징해야 합니다. 설치 시 내장용 실행 파일을 직접 갱신하지 말고 동일 검증을 거친 BD Explorer 설치판을 갱신하세요. MTT 포터블에는 계속 Argus가 포함되지 않습니다.
