> Historical planning notes from June 2026. This is not the current implementation status.

# Lumen — TODO / 로드맵

> 대용량(6만+)·NAS·Apple Photos를 다루는 네이티브 macOS 사진 **뷰어/매니저**. 비파괴·편집 없음.
> 현재 main: 파일/NAS + Apple Photos(iCloud) 소스, 앨범/Favorites, 맵, 테스트 62개.

범례: 🔴 출시 필수 · 🟠 중요 · 🟡 개선 · 🔵 선택/장기

---

## 1. Photos Library (Phase 2+)

- [ ] 🟠 **에셋 원본 내보내기** — PhotoKit `requestImageDataAndOrientation`로 원본 추출 → 사용자가 고른 폴더에 실제 파일 저장 (현재 에셋은 파일 동작 비활성)
- [ ] 🟡 **인스펙터 "Where" 폴리시** — 합성 URL(`photos-library://…`) 대신 "Photos Library / 앨범명" 표시
- [ ] 🟡 **에셋 검색** — 현재 `lowerNames`가 파일 기준이라 에셋 파일명 검색 안 됨. PHAsset의 원본 파일명/날짜 인덱스 추가
- [ ] 🔵 **맵 핀 클러스터링** — `MKMapView`(NSViewRepresentable) + `MKClusterAnnotation`으로 줌별 묶음. 현재 500개 상한 제거
- [ ] 🔵 **PHFetchResult 지연 데이터소스** — 수십만 장 대응(현재는 `[Photo]` 합성 배열, 6만은 수 MB로 OK)
- [ ] 🔵 **사진앱 즐겨찾기 양방향 동기화** (PHPhotoLibrary change request) — 쓰기 권한 필요 (Phase 4)
- [ ] 🔵 **`.limited` 권한 UX** — 일부만 허용 시 "더 선택" 안내

## 2. 상업화 / 배포 (🔴 팔기 전 필수)

- [ ] 🔴 **노타라이즈** — Apple Developer($99/년) + Developer ID 서명 + `notarytool`. 현재 ad-hoc → 산 사람이 "손상됐다"며 못 엶
- [ ] 🔴 **결제 + 라이선스** — Gumroad/Paddle/Lemon Squeezy 라이선스 키 발급 + 앱 내 검증. (MAS 입점은 샌드박스에서 NAS 접근 제약 → 별도 검토)
- [ ] 🟠 **자동 업데이트** — Sparkle 프레임워크(EdDSA 서명 appcast)
- [ ] 🟠 **랜딩/구매 페이지** — 현재 docs/ Pages 있음, 결제 연동 추가
- [ ] 🟡 **버전/릴리스 자동화** — 태그 → 빌드 → 노타라이즈 → appcast 갱신

## 3. 신뢰성 / 데이터 안전 (🔴 유료의 핵심)

- [ ] 🔴 **엣지 케이스 하드닝** — NAS 끊김, 손상 이미지, 권한 거부, 마운트 해제 중 동작
- [ ] 🟠 **테스트 확대** — 스캐너/IncrementalScanner/ExifIndexer/AppModel 필터 (현재: 정렬·필터·리네임·중복·내보내기·메타 store·오프라인루트·합성URL)
- [ ] 🟠 **크래시 리포팅** — 익명·옵트인 (예: 자체 수집 또는 Sentry). 무엇이 깨지는지 알아야 함
- [ ] 🟠 **메타데이터 백업/복원** — SQLite 손상 대비 export/import + 자동 백업
- [ ] 🟡 **삭제 안전망** — 휴지통 복구/실행취소 UI (현재 Trash 이동만)

## 4. 품질 / 성능

- [ ] 🟡 **메모리 상한 검증** — 6만+ 스크롤 시 NSCache/디스크캐시 압박 프로파일
- [ ] 🟡 **접근성(a11y)** — VoiceOver, 키보드 전용 내비, Dynamic Type
- [ ] 🟡 **다국어(l10n)** — UI 영문 하드코딩 → String Catalog (현재 한/영 혼재)
- [ ] 🔵 **다크/라이트 모드 점검**, 고대비

## 5. CI / 개발 인프라

- [ ] 🟠 **CI 파이프라인** — push마다 `swift build` + `./Scripts/test.sh` (테스트 러너가 exit code 반환하므로 바로 가능). GitHub Actions(macOS runner)
- [ ] 🟡 **린트/포맷** — swiftformat / swiftlint
- [ ] 🟡 **릴리스 노트 자동 생성** (conventional commits 기반)

---

## 6. 🏢 엔터프라이즈 레벨로 가려면 (별도 트랙)

> "엔터프라이즈"는 *개인 유료 앱*과 요구사항이 다릅니다. 조직 단위 배포·관리·보안·규정 준수가 핵심.

**배포 / 관리**
- [ ] 🔴 **MDM 배포 지원** — Jamf/Kandji/Intune로 조직 일괄 설치 (`.pkg` 서명 배포)
- [ ] 🔴 **볼륨 라이선싱 / 좌석 관리** — 조직 단위 라이선스, 관리자 콘솔에서 좌석 할당·회수
- [ ] 🟠 **관리형 설정(Managed Preferences)** — MDM이 정책 주입(`.mobileconfig`): 허용 폴더, 기능 토글, 업데이트 채널
- [ ] 🟠 **사일런트 설치/업데이트** — 사용자 개입 없이 배포

**인증 / 보안**
- [ ] 🔴 **SSO** — SAML / OIDC (Okta, Azure AD, Google Workspace)
- [ ] 🔴 **앱 샌드박스 + 최소 권한** — App Sandbox 활성화, 보안 스코프 북마크로 NAS/폴더 접근
- [ ] 🟠 **감사 로그(Audit log)** — 누가 무엇을 열람/내보내기/삭제했는지 (규정 대응)
- [ ] 🟠 **데이터 거버넌스** — 워터마크, 내보내기 제한/금지 정책, DLP 연동
- [ ] 🟠 **암호화** — 메타데이터 DB 암호화(SQLCipher), 캐시 암호화 옵션

**규정 준수 (Compliance)**
- [ ] 🔴 **개인정보 처리방침 + DPA** — GDPR/CCPA, 사진=민감정보
- [ ] 🟠 **SOC 2 / ISO 27001** — B2B 영업 시 요구됨 (텔레메트리·서버가 있다면)
- [ ] 🟠 **접근성 규정** — Section 508 / EN 301 549 (공공·대기업 조달 필수)

**협업 / 자산관리 (DAM 영역)**
- [ ] 🔵 **공유 카탈로그** — 팀이 같은 NAS 라이브러리 메타데이터(태그/라벨) 공유 (서버/동기화 필요)
- [ ] 🔵 **역할/권한(RBAC)** — 뷰어/편집자/관리자
- [ ] 🔵 **중앙 메타데이터 서버** — 현재 로컬 SQLite → 동기화 백엔드

**운영 / 지원**
- [ ] 🟠 **SLA·지원 채널** — 엔터프라이즈는 보장된 응답시간 요구
- [ ] 🟠 **버전 고정/롤백** — 조직이 특정 버전 유지
- [ ] 🟡 **온프레미스 라이선스 서버** — 인터넷 격리 환경(에어갭) 대응
- [ ] 🟡 **사용 분석(옵트인)** — 조직 관리자용 사용 리포트

---

## 우선순위 한눈에

1. **지금 (개인 유료 출시)**: §2 노타라이즈 + 결제 → §3 하드닝 → §5 CI
2. **그다음 (제품 완성도)**: §1 Photos 내보내기·검색 → §3 크래시리포팅 → §4 a11y/l10n
3. **엔터프라이즈 전환 시**: §6 (MDM·SSO·샌드박스·라이선싱·컴플라이언스) — 이건 **별도 사업 결정**이 필요한 큰 트랙
