# Windows 작업 관리자 연결 조사

이 브랜치는 시스템 작업 관리자 교체를 배포하지 않습니다. MTT의 기존 `--task-manager` 경로는 유지합니다.

- [Microsoft의 작업표시줄 문서](https://learn.microsoft.com/en-us/windows/desktop/shell/taskbar)는 빈 영역의 시스템 메뉴와 앱 아이콘의 메뉴를 구분합니다. [공개 Jump List API](https://learn.microsoft.com/en-us/windows/apps/develop/windows-integration/jump-list)는 MTT 아이콘의 메뉴만 확장할 수 있습니다.
- [Argus의 작업 관리자 교체 설계](https://github.com/Ray-lea/Argus/blob/main/docs-en/architecture/task-manager.md)는 Windows 전체의 `taskmgr.exe` 실행을 IFEO에서 전용 실행기로 바꿉니다. 앱 실행 오류는 실행기가 복구할 수 있지만, 실행기 자체가 차단되거나 삭제되면 복구 코드를 실행할 수 없습니다. Argus는 별도 복구 도구를 제공합니다.
- 검증 워크플로는 일회용 GitHub-hosted Windows x64 환경 전용입니다. 없는 실행기를 사용하는 경우의 Windows 기본 작업 관리자 시작 여부를 시험합니다. 기존 설정이 있으면 건드리지 않고, 새로 쓴 값은 값이 일치할 때만 지웁니다. 대체 실행기는 설치하지 않습니다.
- 실행기 누락 상황에도 Windows 기본 작업 관리자가 열리는 방식이 입증되기 전까지 시스템 교체 옵션은 표시하거나 설치하지 않습니다.
