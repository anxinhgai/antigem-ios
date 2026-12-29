# Cài AntiGem iOS qua TrollStore (iOS 15.x)

## 1. Điều kiện

| Hạng mục | Yêu cầu |
|---|---|
| iOS | 15.0 – 15.8 (đúng phạm vi CoreTrust mà TrollStore 2 khai thác ổn định nhất) |
| Thiết bị | arm64, không cần jailbreak |
| TrollStore | 2.x, đã cài và đã bật chế độ ký `ldid` |
| IPA | lấy từ artifact CI (mục 2) hoặc tự build (mục 3) |

Lưu ý: TrollStore cho app **ngoài sandbox**, không cho **root**. Không có `su`,
không ghi được `/`, không `chroot`. Xem `PORTING.md` mục 0 trước khi báo lỗi
"không chạy được apt".

## 2. Lấy IPA từ GitHub Actions (không cần máy Mac)

1. Push thư mục này lên một repo GitHub của bạn.
2. Tab **Actions → build-ipa → Run workflow**.
3. Khoảng 6–10 phút, tải artifact `AntiGem-ipa-<sha>` → giải nén được `AntiGem.ipa`.
4. Chuyển IPA sang iPhone: AirDrop, iCloud Drive, hoặc `scp` qua SSH.

Không cần secret nào. Workflow chỉ dùng `GITHUB_TOKEN` mặc định của repo để upload
artifact — **không dùng PAT**, và không có bước ký nào cần tài khoản Apple.

## 3. Tự build (có máy Mac)

```bash
brew install xcodegen ldid
cd antigem-ios
./scripts/make-ipa.sh
# → build/AntiGem.ipa
```

Script làm 6 bước, dừng ngay nếu bước nào sai:

1. Kiểm tra `xcodebuild`, `xcodegen` (và `ldid` nếu có).
2. `xcodegen generate` sinh `AntiGem.xcodeproj` từ `ios/project.yml`.
3. `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO` — build không ký.
4. `otool -l` đọc `LC_BUILD_VERSION.minos`, **chặn nếu `minos > 15.0`** (IPA build
   cho 16/17 sẽ bị iOS 15 từ chối cài).
5. Gom `Payload/AntiGem.app`, xoá `_CodeSignature`, `ldid -S scripts/trollstore-entitlements.plist`.
6. Zip thành `AntiGem.ipa`.

## 4. Cài trên máy

1. Mở **Files** → chạm `AntiGem.ipa` → **Share** → **TrollStore**.
2. Trong TrollStore, chọn **Install**.
3. Nếu TrollStore hỏi cách ký: chọn **ldid** (đúng với entitlement đã nhúng).
4. Mở app → tab **Setup → Diagnostics**.

## 5. Đọc kết quả Diagnostics

| Dòng | Giá trị đúng | Nếu sai |
|---|---|---|
| `no-container` | `unsandboxed` | IPA bị ký thiếu `trollstore-entitlements.plist`, hoặc TrollStore ký bằng `codesign` thay vì `ldid`. Cài lại, chọn ldid. |
| `home` | `/var/mobile/AntiGem` | vẫn còn `/Containers/Data/Application/<UUID>` → entitlement `no-container` không được áp |
| `exec` | `allowed` | `run-unsigned-code` không có hiệu lực; mọi kế hoạch chạy binary đi kèm (shell native, bridge bundle) phải tính lại |
| `workspace` | `writable` | đường dẫn workspace không tạo được; xoá app cài lại |
| `preboot` | `visible` | bình thường trên một số cấu hình; không ảnh hưởng tính năng |
| `ios` | `15.x` | nếu > 15.8, IPA vẫn chạy nhưng đây không phải phạm vi đã test |

## 6. Lỗi thường gặp

| Triệu chứng | Nguyên nhân | Cách xử lý |
|---|---|---|
| TrollStore báo "App is not signed / not a valid IPA" | `Payload/` bị nén sai tầng, hoặc zip chứa thêm thư mục bao ngoài | Đúng cấu trúc phải là `AntiGem.ipa/Payload/AntiGem.app/...`; dùng `scripts/make-ipa.sh`, đừng nén tay |
| Cài được, mở là văng | build cho deployment target > iOS máy | build lại với `IPHONEOS_DEPLOYMENT_TARGET=15.0`; script đã kiểm tra `minos` |
| Vào app được, ghi file ra `/var/mobile` lỗi | ký thiếu entitlement | xem dòng `no-container` ở mục 5 |
| Terminal trắng, `closed:` | chưa có bridge chạy ở `bridgeURL` | tab Setup → Server → trỏ về máy Linux có `agy_ide_bridge`, bấm Check connection |
| App tự dừng khi chuyển sang app khác | iOS treo app nền; TrollStore không đổi điều này | giữ màn hình sáng khi chạy agent dài, hoặc chạy agent trên host và xem kết quả qua bridge |

## 7. Gỡ / cập nhật

Cài đè IPA mới qua TrollStore (giữ nguyên dữ liệu trong `/var/mobile/AntiGem`).
Gỡ hẳn: xoá app trong TrollStore, sau đó `rm -rf /var/mobile/AntiGem` nếu muốn
sạch workspace.
