# 작업 관리자 탭 (Windows 후보 빌드)

- 상단 **+ → 작업 관리자**를 누르고 공식 [Argus v0.10.1 릴리스](https://github.com/Ray-lea/Argus/releases/tag/v0.10.1)의 `Argus_0.10.1_x64.exe` 포터블 파일을 선택하세요. 설치용 `-setup.exe`는 사용할 수 없습니다.
- Argus는 포함하거나 자동으로 다운로드하지 않습니다. MTT가 이 후보 빌드에서 지원하는 공식 파일인지 확인한 뒤 별도 프로세스로 실행합니다. 기존 Argus 설정과 프로세스에는 손대지 않습니다.
- 선택한 파일을 한 번 정상적으로 열고 나면 괄호 없이 `mtt-file-manager.exe --task-manager`로 바로 열 수 있습니다. 이미 MTT가 열려 있으면 그 창으로 연결합니다.
- Windows 작업 표시줄의 기본 작업 관리자와 `Ctrl+Shift+Esc`는 바꾸지 않습니다. Argus 권한 서비스, 시작 프로그램 설정, 기본 작업 관리자 교체도 하지 않습니다.
- MTT와 Argus는 배율 인식 방식이 같을 때만 연결합니다. 화면이 떴는지 확인할 수 없는 환경에서는 Windows 기본 작업 관리자를 사용하세요.
- MTT의 소스 및 공지는 루트 LICENSE와 THIRD_PARTY_NOTICES를 따릅니다. 별도로 받은 Argus는 [Argus의 AGPL-3.0 라이선스](https://github.com/Ray-lea/Argus/blob/v0.10.1/LICENSE)를 따릅니다.
