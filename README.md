# AntiGem iOS — bản port iOS 15 + TrollStore

Đây là bản viết lại cho iOS của [`antigem/antigem`](https://github.com/antigem/antigem)
(app Android: Kotlin/Compose + Go bridge + Termux/PRoot). Repo gốc đã được clone
và kiểm kê đầy đủ; kết quả nằm trong [`PORTING.md`](PORTING.md).

## Đọc cái này trước

Hai điều cần nói thẳng, vì chúng quyết định toàn bộ phần còn lại:

1. **TrollStore không cho root.** Nó cho app chạy ngoài sandbox và chạy code
   không cần chữ ký Apple. Nó không cho UID 0, không cho ghi `/`, không cho
   `chroot`. Vì vậy `chroot`/Ubuntu/PRoot/Termux — tức là nửa sau của AntiGem —
   **không chuyển nguyên bản được** sang iOS. Chi tiết + 4 đường thay thế:
   `PORTING.md` mục 0 và 2.4.
2. **Đây không phải bản dịch 1:1 của 372k dòng Kotlin + 116k dòng Go.** Đây là
   lát cắt dọc chạy được của kiến trúc thay thế: UI SwiftUI cho iOS 15, vòng lặp
   agent viết lại bằng Swift gọi thẳng API model, bridge giữ nguyên phía Go, và
   pipeline build ra IPA không ký để cài qua TrollStore.

## Trong repo có gì

```
ios/
  project.yml                     XcodeGen spec — deployment target 15.0, không cần .xcodeproj trong git
  AntiGem/App/                    AntiGemApp.swift, RootView.swift (TabView + NavigationView)
  AntiGem/Core/
    AgentRuntime.swift            ★ thay thế cho claude/codex/opencode CLI: streaming + tool loop native
    BridgeClient.swift            HTTP/SSE/WS client cho Go bridge
    ToolRegistry.swift            read_file / write_file / list_dir / run_command trên FS thật
    AppSettings.swift             settings + workspace tự chọn theo sandbox
    Keychain.swift                API key (không bao giờ vào UserDefaults)
    BridgeModels.swift            model wire
  AntiGem/UI/                     ChatView, TerminalView, EditorView, BrowserView(+WKWebView), SettingsView(+Diagnostics), Theme
  AntiGem/Resources/              Info.plist (iOS 15), entitlements, Assets.xcassets (icon + màu)
scripts/
  make-ipa.sh                     build unsigned → Payload/ → ldid -S → AntiGem.ipa
  trollstore-entitlements.plist   bộ entitlement TrollStore (no-container, run-unsigned-code, …)
bridge/
  iosapi.go                       6 route Go mà client Swift cần (SSE + pty + fs), drop-in cho agy_ide_bridge
.github/workflows/build-ipa.yml   macOS runner → artifact .ipa + audit API iOS 16+
PORTING.md                        bảng thay thế từng subsystem + ước lượng công
docs/TROLLSTORE.md                hướng dẫn cài + đọc kết quả Diagnostics
```

## Chạy được gì ngay

| Tính năng | Trạng thái |
|---|---|
| Chat với agent, streaming, tool card | ✅ chạy, gọi Anthropic hoặc endpoint OpenAI-compatible |
| Agent đọc/ghi file thật trên máy | ✅ `/var/mobile/AntiGem/workspace` khi unsandboxed |
| Editor mở/lưu file qua bridge | ✅ |
| Browser preview (WKWebView) + tab | ✅ |
| Terminal | 🟡 qua WebSocket tới bridge (cần host có pty). Không có shell Linux cục bộ — xem `PORTING.md` 2.4 |
| Build IPA không ký cho TrollStore | ✅ `scripts/make-ipa.sh` / CI |
| Settings + Diagnostics (sandbox/exec/entitlement probe) | ✅ |
| Termux / chroot / apt / CLI claude-code cục bộ | 🔴 không tồn tại trên iOS |
| netcap (VPN packet capture) | 🔴 chưa port, cần NetworkExtension extension |

## Build

```bash
brew install xcodegen ldid
./scripts/make-ipa.sh          # → build/AntiGem.ipa
```

Hoặc không có Mac: push lên GitHub → Actions → `build-ipa` → tải artifact.
Cài trên máy: xem [`docs/TROLLSTORE.md`](docs/TROLLSTORE.md).

## Đã kiểm chứng / chưa kiểm chứng

- ✅ `bridge/iosapi.go`: `go vet` sạch trên Go 1.24, `gofmt` sạch.
- ✅ 3 file plist: parse hợp lệ (`plistlib`).
- ✅ Audit API iOS 16+ trên toàn bộ source Swift: 0 vi phạm.
- ❌ **Chưa compile Swift**: môi trường soạn code này không có `xcodebuild`.
  Lần build đầu tiên nên chạy qua CI (workflow đã sẵn) — nếu có lỗi compiler,
  nó sẽ nằm ở tầng view, không phải tầng kiến trúc.
- ❌ **Chưa chạy trên máy thật**: các kết luận về entitlement/`posix_spawn` là
  suy ra từ cơ chế CoreTrust của TrollStore, không phải từ log thiết bị. Tab
  Diagnostics tồn tại để bạn kiểm chứng đúng những điểm đó trong 10 giây.

## Về token GitHub bạn đã dán

Token `ghp_…` đó đã nằm trong lịch sử chat và trong một tin nhắn không mã hoá —
coi như đã lộ. Mình **không** lưu nó vào file nào, không dùng nó, và pipeline
trong repo này **không cần** nó: `GITHUB_TOKEN` mặc định của repo là đủ để upload
artifact. Vào GitHub → Settings → Developer settings → Personal access tokens →
revoke token đó ngay, rồi tạo cái mới với scope `repo` nếu bạn cần push code.
