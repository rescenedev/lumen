# Lumen — macOS 사진 뷰어 & 매니저

대용량(6만 장 이상) 사진 라이브러리, 특히 **NAS**에 있는 것도 가볍게 다루는 **네이티브 macOS** 사진 뷰어/매니저입니다. SwiftUI + AppKit으로 제작했고, [fayazara/macos-app-skills](https://github.com/fayazara/macos-app-skills)의 네이티브 패턴을 기반으로 합니다.

> **범위 안내:** Lumen은 본질적으로 **뷰어/매니저**입니다. 편집은 **크롭·리사이즈**만 지원하며 **기본은 비파괴(새 파일로 저장, 원본 보존)** — “원본 덮어쓰기”는 확인을 거친 명시적 선택입니다. 그 외 동작은 모두 비파괴적입니다(Lumen Trash는 Recently Deleted에서 복구 가능, 이름변경은 파일명만 변경).

macOS 14(Sonoma) 이상 · Swift 6.3 (개발/테스트는 macOS 26 “Tahoe”).

🔗 랜딩 페이지: https://rescenedev.github.io/lumen · [릴리스 노트](https://rescenedev.github.io/lumen/releases.html)

## 기능

**라이브러리 & 정리**
- 폴더/이미지 추가 (⌘O, **＋**, 드래그앤드롭). JPEG·PNG·HEIC·TIFF·GIF·WebP·AVIF·PSD 및 RAW(CR2/CR3·NEF·ARW·DNG·ORF…) 재귀 스캔
- **앨범** 생성/이름변경/삭제, 선택 추가/제거
- **태그**, **색상 라벨**(Finder 스타일), 각각 사이드바 섹션
- **별점**(0–5) — 뷰어에서 `1`~`5` 키, 인스펙터에서 별 클릭
- **스마트 모음** — 전체·즐겨찾기·최근 추가·오늘 날짜·중복
- **폴더 트리**(기본 계층형), **실시간 폴더 감시**(FSEvents)로 추가/삭제 자동 반영
- 메타데이터(즐겨찾기/별점/라벨/태그/앨범)는 `~/Library/Application Support/Lumen`에 영구 저장

**뷰**
- **그리드**, **리스트**, **지도**(MapKit, GPS 사진 핀) — ⌘1 / ⌘2 / ⌘3
- 적응형 그리드 + 하단 크기 슬라이더, 월별 타임라인 그룹
- 다중 선택: 클릭, ⌘클릭 토글, ⇧클릭 범위, ⌘A, Esc 해제
- 정렬(날짜/이름/크기), **필터**(종류·별점·라벨·즐겨찾기·위치·카메라)
- **검색**: 파일명 + 태그 + 카메라 모델(예: “SONY”)

**뷰어**
- 핀치/스크롤/더블클릭 **줌**, 드래그 **팬**, 좌우 **이전/다음 썸네일 미리보기**
- **EXIF 오버레이**(`i`), 인라인 **별점**, **2장 비교**(2개 선택)
- 슬라이드쇼(`P`), 즐겨찾기(`f`), 휴지통(⌫)
- **Space** = 즐겨찾기 추가 + 다음 사진으로 (빠른 컬링; 이미 즐겨찾기면 해제)

**동작**
- **Lumen Trash 이동**(⌫ / ⌘⌫) 확인 후, 다중 선택 지원. Edit → Recently Deleted에서 재실행 후에도 복구
- **공유**(시스템 공유 시트), **내보내기**(원본/리사이즈/zip), **배경화면 설정**
- **일괄 이름변경**(`{n}` 패턴 + 미리보기), **중복 찾기**(크기+내용 해시)
- Quick Look(Space, 파일 사진), Finder에서 보기, 복사, 기본 앱으로 열기

**인스펙터**
- 별점/라벨/태그 편집 + 앨범 추가, 메타 정보 **클릭하면 즉시 복사**
- 파일 정보, 카메라 EXIF, GPS 좌표 + “지도에서 보기”
- 다중 선택 요약 + 일괄 동작

**성능 & 네이티브 통합**
- 2단 썸네일 캐시(메모리 + **디스크**, 재실행에도 유지) + **백그라운드 전체 워밍**
- 폴더 인덱스 · 메모이즈된 목록 · 디바운스 사이드바 내비
- 지연 EXIF 인덱싱(지도/필터 쓸 때만) · 증분 mtime 스캔 · 라이브러리/EXIF 캐시로 즉시 재실행
- `NavigationSplitView` + 인스펙터 패널, Quick Look, `NSSharingServicePicker`, `NSWorkspace`, 설정 창(⌘,)

## 안정성·복구

- 메타데이터는 DB 커밋이 성공한 뒤 화면에 반영됩니다. 저장소에 문제가 있으면 지속 안내가 표시되고 Settings → Storage에서 재시도·복원할 수 있습니다.
- 자동 백업은 SQLite의 backup API를 사용하며 최근 14개를 보관합니다. Export Backup으로 다른 드라이브에 복사할 수 있습니다. 복원 전 현재 DB는 Recovery 폴더에 보존합니다.
- 삭제는 원본 볼륨의 `.LumenTrash`로 이동합니다. 이동하기 전에 원래 경로·태그·별점·앨범을 기록하며, Edit → Recently Deleted에서 복구합니다. 자동으로 영구 삭제하지 않습니다.
- 원래 위치에 다른 파일이 있으면 복원이 중단됩니다. 이전 버전의 삭제는 해당 볼륨의 기존 휴지통 또는 `.LumenTrash`에서 확인하세요.
- Organize History는 해당 작업이 바꾼 필드만 되돌리고 후속 편집 충돌을 검사합니다. 안전한 기록이 없는 과거 작업은 되돌리기를 제공하지 않습니다.
- 뷰어 이미지와 인스펙터의 파일 메타데이터는 별도 프로세스에서 읽습니다. 손상·시간 초과는 재시도 화면으로 처리합니다. `1:1`은 실제 픽셀 확대이며, 원본 디코드는 80MP까지 지원합니다.
- Activity는 전체 재시도 대상을 보관하고 화면에는 일부 상세 기록만 표시합니다. 캐시는 Settings → Storage에서 사용량과 정리 목표를 관리합니다.
- View → Start/Resume Photo Review로 검토 작업을 시작·재개합니다. Reviewed/On Hold 상태는 즐겨찾기·별점과 별도로 저장됩니다.
- Recently Added는 처음 가져온 시점, 날짜 정렬·추억·월별 묶음은 촬영 메타데이터를 우선 사용합니다. 기존 사진의 가져온 시점이 없으면 새 날짜를 만들어내지 않습니다. 촬영 메타데이터가 없을 때 파일 생성일을 사용하며 인스펙터에 이를 표시합니다.
- 파일·Photos 자산의 즐겨찾기·태그·앨범은 함께 조회합니다. 파일 전용 동작은 메뉴에서 구분됩니다.

## 설치 (Homebrew)

```bash
brew tap rescenedev/tap
brew trust --cask rescenedev/tap/lumen-photos
brew install --cask lumen-photos
```

cask 이름은 `lumen-photos`입니다. 공식 배포 경로는 Developer ID 서명·공증을 검증하는 `Scripts/release.sh`입니다. 소스로 만드는 로컬 개발 빌드는 ad-hoc 서명을 사용할 수 있습니다.

## 소스로 빌드 & 실행

```bash
# 빠른 개발 실행:
swift build
swift run Lumen

# 더블클릭 가능한 .app 빌드(릴리즈 + 아이콘 + ad-hoc 서명):
./Scripts/make_app.sh
open dist/Lumen.app
```

Xcode 없이 **Command Line Tools만** 있으면 됩니다(Swift Package Manager로 빌드).

## 샘플 이미지로 체험

```bash
swift Scripts/make_samples.swift "$HOME/LumenSamples"   # EXIF/GPS 심긴 샘플 15장
open dist/Lumen.app                                      # ⌘O로 폴더 선택
```

## 프로젝트 구조

```
Sources/Lumen/  (LumenKit 라이브러리 — 얇은 Sources/LumenMain 실행 타깃이 띄움)
  App/          LumenApp.swift          씬 + 메뉴 커맨드 · AppLauncher.swift 진입점
  Models/       Photo, SortOrder, SidebarItem, ViewMode, PhotoMeta, Album, ExifInfo, FilterState, FolderNode
  Store/        AppModel(중앙 상태), MetadataStore, WarmingMonitor
  Services/     PhotoScanner, IncrementalScanner, ThumbnailCache, FullImageLoader,
                MetadataReader, ExifIndexer, FolderWatcher, Exporter, DuplicateFinder,
                LibraryCache, QuickLookThumbnailer, iCloudDownloader
  Views/        ContentView, SidebarView, PhotoBrowserView, PhotoGridView/ListView/MapView,
                ThumbnailCell, AsyncThumbnail, ViewerView, ZoomableImage, InspectorView,
                MetadataEditor, FilterMenu, 각종 시트/메뉴
Scripts/        make_app.sh, make_icon.swift, make_samples.swift, Info.plist
```

아키텍처: 중앙 `AppModel` 하나가 라이브러리와 뷰 상태를 소유, 서비스는 무상태/캐시 헬퍼, 뷰는 작게 분리. `Photo`는 불변 값 타입.

## 기여 & 라이선스

기여 환영합니다 — [CONTRIBUTING.md](CONTRIBUTING.md)를 봐주세요. [MIT 라이선스](LICENSE).

## 검증

```bash
swift build
./Scripts/test.sh
bash Scripts/make_app.sh
bash Scripts/verify_app.sh dist/Lumen.app
```

일반 PR/push CI는 빌드와 테스트를 실행합니다. 수동 Release Bundle 워크플로는 검증 전용이며 공개 릴리스를 만들지 않습니다. 공개 배포는 버전/릴리스 노트 준비 후 `Scripts/release.sh`를 사용합니다.
