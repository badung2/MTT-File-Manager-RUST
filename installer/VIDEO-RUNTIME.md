# 별도 동영상 런타임 / Optional video runtime

이 한국어 포크의 설치 프로그램은 `libmpv-2.dll`을 재배포하지 않습니다. 일반 파일 관리, 검색, PDF는 해당 DLL 없이 사용할 수 있습니다. 내장 동영상 재생 및 기본 동영상 썸네일 디코더가 필요하면 아래의 원본 배포처에서 검증된 x64 DLL을 따로 받은 뒤 관리자 권한으로 BD Explorer 설치 폴더(`C:\Program Files\MTT File Manager`)에 복사하고 BD Explorer를 다시 실행하세요. 설치 프로그램이 다운로드를 실행하거나 기존 DLL을 삭제하지 않습니다.

- [원본 파일 다운로드: mpv-dev-x86_64-20260419-git-06f4ce7.7z](https://sourceforge.net/projects/mpv-player-windows/files/libmpv/mpv-dev-x86_64-20260419-git-06f4ce7.7z/download)
- DLL SHA-256: `AE7B7B6B3ECCC7AEEFF3CBEF30FD175F97B27F1B815F89D0BD0CCA926C8C2D99`
- [라이선스 및 출처](third_party_licenses/PROVENANCE.md)

The installer excludes libmpv. Built-in playback requires a separately obtained x64 libmpv DLL. Existing runtime files in the installation directory are not deliberately removed or overwritten by this installer. Verify the exact hash above before copying it beside the application.
