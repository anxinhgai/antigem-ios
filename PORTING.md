# PORTING.md — Bản đồ chuyển AntiGem từ Android sang iOS 15 + TrollStore

Tài liệu này là bản kiểm kê thật của repo `antigem/antigem` (commit tại thời điểm
clone) và cách từng hệ con chuyển sang iOS. Đọc mục **0** trước: có một giả định
trong yêu cầu ban đầu cần chỉnh lại, vì toàn bộ kiến trúc phía sau phụ thuộc vào nó.

---

## 0. Chỉnh lại một điểm: TrollStore không phải root

TrollStore cấp cho app:

| Có | Không có |
|---|---|
| Chạy ngoài sandbox (`no-container`), đọc/ghi khắp `/var` | UID 0 — tiến trình vẫn chạy dưới user `mobile` |
| Nạp & chạy Mach-O không cần Apple ký (`run-unsigned-code`, `can-execute-cdhash`) | Ghi được vào `/` (rootfs là seal, read-only) |
| JIT / dynamic codesigning trên iOS 15 | `chroot(2)`, `mount(2)`, sửa kernel, cài tweak |
| `platform-application`: framework private, bỏ launch check | `ptrace` tuỳ ý (chỉ debugger được cấp phép) |

Hệ quả trực tiếp, và đây là chỗ quyết định toàn bộ bản port:

- **`chroot` của module `data/local/chroot` không dùng được.** `chroot(2)` cần
  `CAP_SYS_CHROOT`, tức là root thật. TrollStore không có.
- **PRoot cũng không dùng được.** PRoot không cần root, nó chặn syscall bằng
  `ptrace`. iOS khoá `PT_ATTACH` với tiến trình không phải platform binary, nên
  PRoot chết ở bước đầu. Đây là lý do Termux sống được trên Android mà không có
  bản iOS tương đương.
- **Không `exec` được ELF Linux.** iOS chỉ `exec` Mach-O. File `glibc-min-arm64.tar.xz`
  trong repo, `apt`, `claude`, `codex`, `opencode`, `node`, `python` — tất cả là
  ELF arm64 Linux. Không có lớp nào trên iOS chạy được chúng mà không phải viết
  một trình giả lập syscall.

Nên: **"chuyển toàn bộ sang iOS" theo nghĩa 1:1 là không tồn tại.** Cái chuyển
được là *chức năng*, không phải *cơ chế*. Phần còn lại của tài liệu là bảng thay
thế cụ thể cho từng subsystem — cái nào thay được bằng thứ tương đương, cái nào
phải đổi kiến trúc, cái nào bỏ.

---

## 1. Quy mô thật của repo

| Thành phần | Số liệu | Ghi chú |
|---|---|---|
| Kotlin | 372.519 dòng / 1.287 file | `app` + 5 module |
| Jetpack Compose | 490 file import `material3`/`foundation` | 592 file UI trong `ui/` |
| Go (`agy_ide_bridge`) | 116.010 dòng / 399 file | 38 package, HTTP + WS + pty |
| Native/asset | `glibc-min-{arm64,x86_64}.tar.xz`, Termux bootstrap | ELF — xem mục 0 |
| Tổng file tracked | 2.297 | 58 MB |

Một bản port 1:1 là công việc nhiều người-năm. Bản trong repo này là **lát cắt
dọc chạy được** của kiến trúc thay thế, không phải bản dịch từng dòng.

---

## 2. Bảng thay thế — từng subsystem

Ký hiệu: ✅ làm được ngay · 🟡 làm được nhưng phải đổi cách · 🔴 chặn, cần đổi kiến trúc

### 2.1 UI — Compose → SwiftUI

| Android | iOS | Trạng thái |
|---|---|---|
| `ui/chat` (LazyColumn, tool card, model picker) | `UI/ChatView.swift` | ✅ đã port |
| `ui/ide` editor | `UI/EditorView.swift` (TextEditor) | 🟡 thiếu highlight/tree — thêm `Highlightr`/`Runestone` sau |
| `termux-terminal-emulator` (xterm-256) | `UI/TerminalView.swift` (socket terminal) | 🟡 renderer đơn giản; thay bằng SwiftTerm (iOS 15 OK) khi cần full VT100 |
| `ui/browser` (WebView + automation) | `UI/BrowserView.swift` (WKWebView) | ✅ đã port |
| `theme/` (Material3, dynamic color) | `UI/Theme.swift` | ✅ đã port |
| `ui/settings` + onboarding | `UI/SettingsView.swift` | ✅ đã port |
| `ui/drawer`, `navigation` | `TabView` + `NavigationView` | ✅ |
| `ui/agents`, `ui/claude`, `ui/codex`, `ui/opencode`, `ui/dsh` | gộp vào `AgentRuntime` + 1 chat | 🟡 mỗi CLI thành một `LLMProvider` thay vì một màn riêng |
| `ui/jarvis`, `ui/voice` | `AVAudioEngine` + `SFSpeechRecognizer` | 🟡 chưa viết |
| `ui/teams`, `ui/attention`, `ui/checkpoint`, `ui/notes`, `ui/files` | SwiftUI thuần | 🟡 port cơ học, không vướng |
| `ui/vscreen`, `ui/privatespace`, `ui/miniapps`, `ui/pet-engine` | SwiftUI + WebView | 🟡 |
| `ui/netcap` | xem 2.5 | 🔴 một phần |
| `ui/updater`, `ui/donate`, `ui/cloud`, `ui/pc` | bỏ hoặc TrollStore | ✅ bỏ |

Chú ý kỹ thuật: toàn bộ source dùng API iOS 15. Không `NavigationStack`, không
`Grid`, không `TextField(axis:)`, không `.presentationDetents` — job `ios15-audit`
trong CI chặn các API này ở mức grep để không lọt vào build.

### 2.2 Agent — CLI → gọi API trực tiếp (thay thế quan trọng nhất)

Android chạy `claude`, `codex`, `opencode`, `agy` như **tiến trình con trong
Termux**, đọc ANSI từ pty. iOS không `fork/exec` được chúng (mục 0).

Thay thế: dựng lại vòng lặp agent bằng Swift, gọi thẳng API của model, và tự
thực thi tool. Đây không phải "giả lập CLI", đây là cùng một sản phẩm với đường
ống khác: model trả `tool_use` có cấu trúc, app chạy tool, đẩy `tool_result` về.

Đã có trong `Core/AgentRuntime.swift`:

- `LLMClient` stream cả hai format: Anthropic Messages và OpenAI chat-completions
  (DeepSeek, OpenCode, endpoint tự host đều nói format thứ hai).
- `TurnAccumulator` gộp delta SSE, ghép `partial_json` của tool call rồi parse một lần.
- `ToolRegistry`: `read_file`, `write_file`, `list_dir`, `run_command` — chạy trên
  filesystem thật của máy, không qua container.
- Vòng lặp tối đa 12 lượt tool, mỗi lượt sinh một `AgentStep` hiện thành tool card
  giống `chat_agent_working` bên Android.

Cái mất so với CLI: quyền truy cập "toàn bộ hệ điều hành Linux", `pip`/`npm`,
`git` bản Linux, các MCP server viết bằng Node/Python. Bù lại: không cần Termux,
không cần bootstrap 300 MB, khởi động tức thì.

### 2.3 Go bridge — chạy trên máy hay chạy trong app

`agy_ide_bridge` không có gì đặc thù Android ở tầng HTTP/WS: `pty_unix.go` đã có
nhánh non-Windows, `main.go` chỉ dùng `net/http`, `os/exec`, `syscall`. Ba đường:

1. **Chạy trên host khác** (Linux/macOS/Android cũ), app iOS trỏ `bridgeURL` vào
   đó. Đây là đường ít rủi ro nhất và **chạy được ngay hôm nay**.
2. **Nhúng vào app dưới dạng `c-archive`** — Go hỗ trợ `GOOS=ios GOARCH=arm64`
   với `-buildmode=c-archive`; server HTTP chạy trong tiến trình app. Không cần
   `posix_spawn` cho server, nhưng mọi `os/exec` bên trong bridge vẫn chết vì lý
   do ở mục 0. Phù hợp với các route không cần spawn: health, conversations,
   filesystem, MCP qua HTTP.
3. **Bundle binary + `posix_spawn`** — dùng `run-unsigned-code`. Khả thi về
   entitlement, nhưng đây là đường mình **chưa kiểm chứng trên máy thật**; coi nó
   là thí nghiệm, không phải tính năng.

`bridge/iosapi.go` là 6 route mà client Swift cần, viết sẵn để nhúng vào bridge
hiện có: `/api/ios/chat/stream`, `/api/ios/fs/{read,write,list}`, `/api/ios/exec`,
`/api/ios/term` (pty thật qua `creack/pty` + `gorilla/websocket`, cùng bộ thư viện
bridge đang dùng). Đã `go vet` sạch trên Go 1.24.

Đăng ký trong `main.go`, cạnh các route khác:

```go
iosapi.Register(mux, iosapi.Deps{
    Workspace: h.cfg.WorkspaceDir(),
    Shell:     iosapi.DefaultShell(),
    Token:     h.cfg.AuthToken(),
    Turn:      nil, // iOS gọi model từ Swift, không cần runner phía Go
})
```

### 2.4 Terminal & exec — cái đau nhất

| Cách | Nội dung | Đánh giá |
|---|---|---|
| A. Remote shell | WS `/api/ios/term` → pty trên host Linux | ✅ chạy được, đúng nhu cầu "terminal thật" |
| B. Shell native bundle trong app | `dash`/`bash` build cho iOS arm64 + coreutils, kiểu `a-Shell`/`ios_system` | 🟡 đúng hướng, cần build toolchain; không có `apt`, không có ELF |
| C. Giả lập syscall | viết lớp dịch syscall Linux→Darwin như iSH nhưng cho arm64 | 🔴 tháng-năm công, hiệu năng kém |
| D. Termux/PRoot nguyên bản | — | 🔴 bất khả thi (mục 0) |

`Diagnostics.canSpawnBundledBinary()` trong `SettingsView.swift` là phép thử cho
đường C/3: nó `posix_spawn` một helper trong bundle và báo `exec: allowed/blocked`.
Đó là câu trả lời đầu tiên cần cho mọi bug report trên máy thật.

`chroot`/`UbuntuSetup` (`data/local/chroot/*`): bỏ. Không có đường nào.

### 2.5 Mạng — VpnService → NetworkExtension

`netcap` (Go, 17 file Kotlin + `cmd/netcap`) dùng `VpnService` để bắt gói.
iOS tương đương là `NEPacketTunnelProvider` trong một app extension riêng:

- entitlement `com.apple.developer.networking.networkextension` +
  `packet-tunnel-provider` — đã để sẵn (comment) trong file entitlements;
- extension phải được ký cùng bộ entitlement khi `ldid`;
- đây là mục **duy nhất** trong bản port mà mình khuyến nghị test trên máy thật
  trước khi tin, vì iOS kiểm tra entitlement này chặt hơn phần còn lại.

Trạng thái: 🔴 chưa port, chỉ có phần UI chỗ đứng.

### 2.6 Quyền hệ thống — bảng đối chiếu AndroidManifest

| Android | iOS / TrollStore |
|---|---|
| `MANAGE_EXTERNAL_STORAGE`, `READ/WRITE_EXTERNAL_STORAGE` | ✅ `no-container` cho quyền vào `/var`; Files app qua `UIFileSharingEnabled` |
| `INTERNET`, `ACCESS_NETWORK_STATE` | ✅ mặc định |
| `FOREGROUND_SERVICE*`, `WAKE_LOCK`, `RECEIVE_BOOT_COMPLETED` | 🟡 không có service nền thật; dùng `UIBackgroundModes` (`audio`, `processing`) + `BGTaskScheduler`. App bị treo khi vào background là hành vi mặc định, không phải bug |
| `SYSTEM_ALERT_WINDOW` (overlay) | 🟡 `UIWindow` trên `UIWindowScene` riêng — được với `platform-application`, nhưng không có overlay ngoài app |
| `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`, `CAMERA` | ✅ `AVAudioSession` + `NSMicrophoneUsageDescription` |
| `USE_BIOMETRIC` | ✅ `LocalAuthentication` |
| `POST_NOTIFICATIONS` | ✅ `UNUserNotificationCenter` |
| `SCHEDULE_EXACT_ALARM` | 🟡 `UNCalendarNotificationTrigger`, không chính xác đến giây |
| `QUERY_ALL_PACKAGES`, `REQUEST_INSTALL_PACKAGES`, `REQUEST_DELETE_PACKAGES` | 🔴 không tồn tại. "Cài app" trên iOS = đưa IPA cho TrollStore; app không tự cài app khác |
| `WRITE_SECURE_SETTINGS`, Local ADB (`data/androiddev`) | 🔴 không có tương đương |

### 2.7 Phần port thẳng được, không vướng

`i18n-core` → `Localizable.strings` (cơ học, ~30 file JSON). `chat-models`,
`chat-engine`, `pet-engine`, `analytics-core`, `wire-proto` (protobuf → Swift
Protobuf) — toàn bộ là Kotlin thuần logic, dịch sang Swift là việc tay, không
phải việc kiến trúc. `ui/notes`, `ui/files`, `ui/checkpoint`, `ui/miniapps`,
`ui/teams` — SwiftUI thuần.

### 2.8 Thứ mất hẳn

- Build Android APK ngay trên máy (`ui/androiddev`): không có SDK iOS chạy trên iOS.
- `apt`/`pkg` của Termux.
- Chạy MCP server Node/Python tại chỗ (chỉ MCP qua HTTP, hoặc viết lại bằng Swift).
- Chạy `claude`/`codex`/`opencode` bản CLI.

---

## 3. Ước lượng công

| Hạng mục | Ước lượng |
|---|---|
| Lát cắt trong repo này (shell iOS 15, chat, agent loop native, editor, browser, terminal socket, IPA qua CI) | đã xong |
| Port UI còn lại (~490 file Compose → ~60–80 view SwiftUI) | nhiều tháng, 1 người |
| Shell native bundle (đường B, mục 2.4) | 4–8 tuần |
| netcap qua NetworkExtension | 2–4 tuần + test máy thật |
| Giả lập syscall Linux (đường C) | không khuyến nghị |
| Bản 1:1 đầy đủ | không có mốc thời gian thực tế cho 1 người |

Đường nhanh nhất để có AntiGem chạy trên iPhone 15.x: **UI native + agent gọi API
trực tiếp + bridge/terminal trỏ về một máy Linux**. Đó chính là kiến trúc repo này.

---

## 4. Việc cần làm ngay khi có máy thật

1. Cài IPA qua TrollStore, mở tab **Setup → Diagnostics**.
2. `no-container: unsandboxed` + `home: /var/mobile/...` → entitlement đã vào.
   Nếu báo `sandboxed`, IPA bị ký thiếu `scripts/trollstore-entitlements.plist`.
3. `exec: allowed` → `posix_spawn` chạy được binary ngoài dyld cache. Nếu
   `blocked`, đường B/C ở mục 2.4 phải tính lại từ đầu.
4. Nhập API key, gửi một câu, xem tool card có hiện `write_file` và file có thật
   trong `/var/mobile/AntiGem/workspace` không.
5. Trỏ `bridgeURL` vào một máy Linux có `agy_ide_bridge` chạy → tab Terminal phải
   có prompt thật.
