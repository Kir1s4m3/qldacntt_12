# Photo Rain — Hệ thống quản lý cửa hàng Photobooth

PhotoRain quản lý kiosk chụp ảnh, thanh toán, giao ảnh, vận hành cửa hàng, nhân sự và chốt ca. Để **test cài đặt trên Windows**, làm theo ba bước dưới đây. Bản demo và bộ kiểm thử dùng dữ liệu mẫu. Bạn có thể hoàn tất cả ba bước trên máy mới mà không cần tài khoản cửa hàng, tệp `.env`, webcam hay máy in.

## 1. Chuẩn bị máy kiểm thử

Cài XAMPP có PHP CLI, Node.js kèm npm và Microsoft Edge. Máy đã nghiệm thu dùng PHP **8.2.12** và Node.js **26.15.0**. Giải nén hoặc clone mã nguồn, mở PowerShell tại thư mục chứa `start-local.ps1`. Ví dụ dưới đây dùng đường dẫn XAMPP mặc định. Nếu cài ở nơi khác, thay đường dẫn ở hai dòng đầu.

```powershell
Set-Location 'C:\xampp\htdocs\photobooth'
$env:PHP_BIN = 'C:\xampp\php\php.exe'
& $env:PHP_BIN -v
node --version
npm.cmd --version
```

Khi cả ba lệnh in được phiên bản, tiếp tục bước 2. Nếu PowerShell chưa nhận `node` hoặc `npm.cmd`, mở lại PowerShell sau khi cài Node.js.

## 2. Mở thử ứng dụng

Trong cùng cửa sổ, chạy PHP với thư mục web là `public/`. Lệnh này tự mở máy chủ cục bộ, nên có thể để Apache và MySQL trong XAMPP ở trạng thái tắt.

```powershell
$env:PHOTORAIN_MODE = 'demo'
& $env:PHP_BIN -S 127.0.0.1:8088 -t public
```

Giữ cửa sổ đó mở rồi kiểm tra trong trình duyệt:

| Trang | Kết quả cần thấy |
|---|---|
| [Kiosk](http://127.0.0.1:8088/) | Giao diện khách mở được và có thể bắt đầu chọn dịch vụ. |
| [Quản lý](http://127.0.0.1:8088/admin.php) | Mở được mục Tổng quan và chuyển sang mục khác trong thanh điều hướng. |
| [Nhân viên](http://127.0.0.1:8088/staff.php) | Hiển thị giao diện nhân viên với dữ liệu mẫu. |

Nếu cổng 8088 đang bận, đổi sang 8089 trong cả lệnh và ba địa chỉ trên. Sau khi kiểm tra, nhấn **Ctrl+C** để dừng máy chủ rồi chạy lệnh sau trong cùng cửa sổ:

```powershell
Remove-Item Env:PHOTORAIN_MODE
```

## 3. Chạy bộ kiểm thử cài đặt

Tiếp tục trong cửa sổ PowerShell của bước 1 để giữ `PHP_BIN`. Chạy khối sau để cài đúng phiên bản thư viện đã dùng khi nghiệm thu vào thư mục tạm của người dùng. Lần cài thư viện cần kết nối Internet.

```powershell
$testTools = Join-Path $env:TEMP 'photorain-test-tools'
npm.cmd install --prefix "$testTools" --no-save --package-lock=false '@electric-sql/pglite@0.6.3' 'playwright@1.65.2'
if ($LASTEXITCODE -ne 0) { throw 'Cài thư viện kiểm thử thất bại.' }
$env:PGLITE_MODULE = Join-Path $testTools 'node_modules\@electric-sql\pglite'
$env:PLAYWRIGHT_MODULE = Join-Path $testTools 'node_modules\playwright'
$env:BROWSER_CHANNEL = 'msedge'
node tests/phase8.cjs
$LASTEXITCODE
```

**Đạt khi** dòng tổng kết là `Passed 16/16` và mã thoát là `0`. Bộ chạy tự khởi động các máy chủ PHP giả lập, dùng PGlite trong bộ nhớ và mở Edge ở chế độ headless. Nếu có lỗi, lấy tên bài ở dòng `Failed:`, tìm thông báo lỗi đầu tiên của bài đó rồi chạy lại riêng bài trong cùng cửa sổ. Ví dụ: `node tests/phase4-browser.cjs`. Nếu lỗi đề cập `msedge`, kiểm tra Microsoft Edge đã cài và tài khoản chạy test có quyền mở trình duyệt.

### Nội dung có thể sao chép để giao việc

> Hãy test cài đặt PhotoRain theo bước 1–3 trong README trên Windows. Báo lại phiên bản PHP và Node.js, kết quả mở từng trang Kiosk/Quản lý/Nhân viên, dòng Passed và mã thoát. Nếu lỗi, ghi bước gặp lỗi, tên bài và thông báo liên quan. Dùng dữ liệu giả lập cho lần test này.

Quy trình nghiệm thu có thiết bị và tài khoản thật được ghi trong [hồ sơ bàn giao Phase 8](docs/PHASE8.md). Các mục bên dưới dành cho người cấu hình Supabase, VNPay Sandbox hoặc cần kiểm tra riêng từng phân hệ.

## Trạng thái các giai đoạn

- **Phase 1:** Kiến trúc MVC, bảo vệ `.htaccess`, UI mẫu (`PHOTORAIN_MODE=demo`, chỉ cho phép truy cập localhost trực tiếp).
- **Phase 2:** Supabase Auth, PHP Session, CSRF, RBAC 5 vai trò theo cơ sở, RLS và khóa tài khoản.
- **Phase 3:** Danh mục dịch vụ & giá từ backend, snapshot đơn hàng, định danh Kiosk bằng token `HttpOnly`, thanh toán VNPay Sandbox (HMAC-SHA512, IPN, Return URL chỉ đọc) và cấp lượt chụp nguyên tử.
- **Phase 4:** Chụp ảnh webcam thật trên Kiosk (`auth`), lưu tạm IndexedDB và đồng bộ phục hồi từng vị trí (`5/5` hoặc `1/1`) lên bucket private `customer-photos`, tạo link Gallery token hash + Signed URL ngắn hạn (hạn 7 ngày), màn hình Tra cứu ảnh khách & cấp lại QR có `audit_logs` trong Admin/Staff và script CLI dọn ảnh hết hạn.
- **Phase 5:** Quản lý cơ sở/phòng/thiết bị (`booth_devices`, `device_maintenance_logs`), kiểm tra sẵn sàng đồng nhất (`_evaluate_booth_readiness`), quy trình sự cố UC04 (`booth_incidents`), phân tách danh mục kho chung (`owner`) và tồn cơ sở (`branch_inventories`, `stock_movements` bất biến + ràng buộc dấu/idempotency theo cơ sở, `accessory_units`), xác nhận in `printed`/`partial`/`failed` & trừ giấy một lần (`print_jobs`), kho tư liệu private `media-library` với xóa 2 pha (`storage_cleanup_jobs`, `MediaAssetController`, `public/api/media/download.php`), khóa upload đồng thời Phase 4 (`x-upsert: false` + `pending_sha256`).
- **Phase 6** bổ sung phân ca, hồ sơ nhân viên, vào/ra ca và xét duyệt lương/KPI.
- **Phase 7** bổ sung báo cáo giao dịch đã thanh toán, đối chiếu thực thu và chốt ca theo cơ sở.

### Nâng cấp cơ sở dữ liệu đã chạy Phase 5

Trên project phát triển đã chạy đến migration 005, mở SQL Editor. Chạy toàn bộ [006_phase6_workforce.sql](database/migrations/006_phase6_workforce.sql) một lần, sau đó chạy [007_phase7_finance.sql](database/migrations/007_phase7_finance.sql) một lần. Mỗi migration chạy trong một transaction.

Đăng nhập Admin/Staff ở chế độ auth. Trong **Ca làm & tiền lương**, quản lý phân ca và gán chính sách hiệu lực cho nhân viên. Nhân viên vào/ra ca bằng phiên cá nhân. Hệ thống tính giờ công theo ca có ngày bắt đầu trong kỳ, làm tròn đến 0,01 giờ. Mỗi kỳ nhận một khoản cố định, cộng giờ thực tế nhân đơn giá và tiền thưởng nếu đạt tiêu chí. Chọn kỳ đã kết thúc và nằm trong cùng một chính sách. Chủ cửa hàng duyệt hoặc trả lại để quản lý tính lại.

Trong **Đối soát & chốt ca**, chọn cơ sở và khoảng giờ Việt Nam, xem tổng theo máy, đối chiếu các giao dịch rồi nhập thực thu. Khi có chênh lệch, nhập lý do trước khi xác nhận. Nhân viên trực ca chọn đúng mốc bắt đầu và kết thúc của ca đã được phân. Báo cáo tính toàn bộ giao dịch trong khoảng đã chọn, danh sách chi tiết hiển thị tối đa 100 giao dịch mới nhất.

Xem chi tiết tại [docs/PLAN.md](docs/PLAN.md) và [docs/PROGRESS.md](docs/PROGRESS.md).

---

## Cài đặt & Áp dụng Phase 3 trên Supabase đang hoạt động

> **Quan trọng:** Không chạy lại `database/schema.sql` trên cơ sở dữ liệu đã khởi tạo ở Phase 2.

1. **Chạy Migration Phase 3 trên Supabase:**
   - Mở Supabase Dashboard → **SQL Editor → New query**.
   - Dán và chạy toàn bộ tệp `database/migrations/001_phase3_services_payments.sql`.
   - Tệp này bổ sung `camera_filters`, `package_prices`, `kiosk_tokens`, `payment_anomalies`, mở rộng `booths`, `packages`, `service_orders`, `payment_attempts`, `photo_sessions`, và thiết lập RLS/RPC mới mà không xóa tài khoản hay dữ liệu hiện có.

2. **Cập nhật `.env` cục bộ (tham khảo `.env.example`):**
   - Mở Supabase → **Settings → API Keys**, sao chép **Secret key (`sb_secret_...`)** và điền vào `SUPABASE_SECRET_KEY=` trong `.env`.
   - Khóa này chỉ được sử dụng phía máy chủ PHP trong `SupabaseServiceClient` cho các RPC Kiosk và VNPay IPN; không gửi tới trình duyệt và không dùng cho luồng đăng nhập nhân viên.
   - Đảm bảo `PHOTORAIN_MODE=auth` khi vận hành/kiểm thử kết nối thật. (Trên `localhost`, có thể đặt tạm `PHOTORAIN_MODE=demo` nếu chỉ muốn xem lại dữ liệu mẫu Phase 1.)

3. **Ghép đôi Kiosk (`public/index.php`):**
   - Đăng nhập `admin.php` bằng tài khoản Owner (hoặc Manager).
   - Vào mục **Phòng & máy chụp** → nhấn **Cấp mã Kiosk** cho máy cần dùng (ví dụ `Máy chụp K02`).
   - Sao chép mã 64 ký tự hiển thị một lần, mở `public/index.php`, dán mã để kích hoạt. Hệ thống lưu token trong cookie `HttpOnly` (`photorain_kiosk`) và chỉ lưu bản băm SHA-256 trên DB.

---

## Cài đặt & Áp dụng Phase 4 trên Supabase đang hoạt động

> **Quan trọng:** Không chạy lại `database/schema.sql` hay `001_phase3_services_payments.sql` trên cơ sở dữ liệu đã hoạt động.

1. **Chạy Migration Phase 4 trên Supabase:**
   - Mở Supabase Dashboard → **SQL Editor → New query**.
   - Dán và chạy toàn bộ tệp `database/migrations/002_phase4_photo_storage.sql`, sau đó chạy tiếp tệp `database/migrations/003_phase4_hardening.sql` *(không cần reset database nếu đã chạy `002`)*.
   - Hai migration giữ nguyên tài khoản Auth, đơn hàng và dữ liệu hiện có; bổ sung trạng thái `syncing`, `photo_support`, `audit_logs` mở rộng, các RPC Storage/Gallery/Tra cứu ảnh/Cleanup và bộ khóa bảo vệ chống upload đè ảnh đã bàn giao / chống upload sau hết hạn / phục hồi QR mất phản hồi.

2. **Kiểm tra Bucket `customer-photos` trên Supabase Storage:**
   - Mở Supabase Dashboard → **Storage**, đảm bảo bucket `customer-photos` đang ở chế độ **Private**. Mọi ảnh đều đi qua Signed URL ngắn hạn do backend tạo từ `SUPABASE_SECRET_KEY`.

3. **Kiểm tra `APP_URL` và an toàn Tunnel (Ngrok / Cloudflare):**
   - Khai báo `APP_URL=https://<domain-tunnel-cua-ban>` trong `.env` (không hardcode domain vào mã nguồn) để QR Gallery trỏ đúng tới điện thoại.
   - Chế độ `PHOTORAIN_MODE=demo` tự động bị chặn khi request đi qua reverse proxy hoặc Ngrok (`ServerSettings::isDirectLocalRequest()`).

4. **Dọn ảnh hết hạn (> 7 ngày) bằng CLI an toàn:**
   ```powershell
   # Xem danh sách hết hạn (mặc định --dry-run, không xóa dữ liệu)
   & C:\xampp\php\php.exe scripts/cleanup-expired-photos.php --dry-run

   # Thực thi xóa object hết hạn trong Storage và đánh dấu DB
   & C:\xampp\php\php.exe scripts/cleanup-expired-photos.php --execute
   ```

### Lên lịch dọn ảnh hết hạn tự động

> **Cảnh báo an toàn:** Hệ thống **chưa tự kích hoạt** tác vụ xóa ảnh thật. Luôn chạy thử `--dry-run` và kiểm tra log trước khi bật `--execute` trên dữ liệu thật.

1. **Môi trường phát triển Windows (Task Scheduler trên XAMPP):**
   - Cách nhanh qua PowerShell (mở quyền Administrator để tạo tác vụ chạy hàng ngày lúc `03:00` với `--dry-run` trước):
     ```powershell
     schtasks /Create /TN "PhotoRain_Cleanup_Expired_Photos" /TR "C:\xampp\php\php.exe C:\xampp\htdocs\photobooth\scripts\cleanup-expired-photos.php --dry-run" /SC DAILY /ST 03:00 /F
     ```
   - Hoặc cấu hình qua giao diện **Task Scheduler → Create Basic Task**:
     - **Trigger:** Daily, `03:00` (giờ thấp điểm cửa hàng).
     - **Program/script:** `C:\xampp\php\php.exe`
     - **Add arguments:** `C:\xampp\htdocs\photobooth\scripts\cleanup-expired-photos.php --dry-run`
     - **Start in:** `C:\xampp\htdocs\photobooth`
   - Khi sẵn sàng dọn ảnh hết hạn thật ở môi trường vận hành, đổi `--dry-run` thành `--execute`.

2. **Môi trường deploy Linux (Cron):**
   - Mở `crontab -e`, dùng `flock` chống chạy chồng chéo và ghi log ra ngoài thư mục `public/`:
     ```cron
     # Chạy thử mỗi ngày lúc 03:15; khi vận hành thật đổi --dry-run thành --execute
     15 3 * * * /usr/bin/flock -n /var/lock/photorain-cleanup.lock /usr/bin/php /var/www/photobooth/scripts/cleanup-expired-photos.php --dry-run >> /var/log/photorain-cleanup.log 2>&1
     ```

---

## Cài đặt & Áp dụng Phase 5 trên Supabase đang hoạt động

> **Quan trọng:** Không chạy lại `database/schema.sql`, `001`, `002` hoặc `003` trên cơ sở dữ liệu đã hoạt động.

1. **Chạy Migration Phase 5 trên Supabase:**
   - Mở Supabase Dashboard → **SQL Editor → New query**.
   - Dán và chạy toàn bộ tệp `database/migrations/004_phase5_operations.sql` (nếu chưa chạy), sau đó chạy tiếp tệp `database/migrations/005_phase5_hardening.sql` *(chạy nối tiếp trên DB đã áp dụng `004`, không reset database)*.
   - Hai migration này bổ sung `booth_devices`, `device_maintenance_logs`, `branch_inventories`, `accessory_units`, `media_folders`, `storage_cleanup_jobs`, `operational_audit_logs`, trigger bảo vệ `stock_movements` bất biến, cập nhật UC04 trên `booth_incidents`, kiểm soát dấu/idempotency kho, tách quyền danh mục dùng chung (`owner`) khỏi cấu hình cơ sở (`owner`/`manager`), xác nhận in `printed`/`partial`/`failed` trừ giấy một lần trên `print_jobs`, kiểm tra sẵn sàng đồng nhất `_evaluate_booth_readiness()`, khóa `pending_sha256` chống ghi đè đồng thời Phase 4 và các RPC vận hành RBAC.

2. **Tạo & kiểm tra Bucket `media-library` trên Supabase Storage:**
   - Mở Supabase Dashboard → **Storage → New bucket**.
   - Tạo bucket tên chính xác `media-library` với chế độ **Private** (tắt Public bucket; không trộn vào `customer-photos`).
   - Migration `004_phase5_operations.sql` cũng đồng thời đảm bảo bản ghi bucket private và policy hạn chế truy cập trực tiếp.

3. **Kiểm tra `.htaccess` và điểm cuối tải tư liệu:**
   - Toàn bộ tải xuống tư liệu Media đi qua `public/api/media/download.php` (đã mở trong `.htaccess`), kiểm tra phiên PHP + quyền cơ sở và tạo Signed URL ngắn hạn phía máy chủ.

---

## Cấu hình VNPay Sandbox & Public Endpoint an toàn

### 1. Đăng ký và lấy thông tin VNPay Sandbox
1. Đăng ký tài khoản **Merchant Sandbox** trên cổng phát triển VNPay.
2. Lấy `vnp_TmnCode` và `vnp_HashSecret` từ email hoặc trang quản trị Sandbox.
3. Điền vào `.env` (không đưa lên Git, không chia sẻ vào khung chat):
   ```env
   APP_URL=https://<domain-tunnel-cua-ban>
   VNPAY_TMN_CODE=<ma_tmn_sandbox>
   VNPAY_HASH_SECRET=<chuoi_bi_mat_sandbox>
   VNPAY_PAY_URL=https://sandbox.vnpayment.vn/paymentv2/vpcpay.html
   VNPAY_RETURN_URL=https://<domain-tunnel-cua-ban>/payment-return.php
   VNPAY_IPN_URL=https://<domain-tunnel-cua-ban>/api/payment/vnpay-ipn.php
   VNPAY_EXPIRE_MINUTES=15
   ```
4. Trong cấu hình **IPN URL** trên cổng VNPay Sandbox, khai báo đúng:
   `https://<domain-tunnel-cua-ban>/api/payment/vnpay-ipn.php`

### 2. Công khai localhost bằng Cloudflare Tunnel (chỉ mở `public/`)
> **Tuyệt đối không** public cổng 80 của XAMPP để tránh lộ `phpMyAdmin` hoặc các thư mục khác trong `htdocs`.

1. Chạy máy chủ PHP riêng chỉ trỏ document root vào `public/`:
   ```powershell
   & C:\xampp\php\php.exe -S 127.0.0.1:8088 -t public
   ```
   (Hoặc chạy `.\start-local.ps1`).
2. Khi sẵn sàng kiểm thử VNPay Sandbox, chạy Cloudflare Quick Tunnel trỏ duy nhất vào cổng `8088`:
   ```powershell
   cloudflared tunnel --url http://127.0.0.1:8088
   ```
3. Lấy URL `https://*.trycloudflare.com` gắn vào `APP_URL`, `VNPAY_RETURN_URL`, `VNPAY_IPN_URL` trong `.env` và cập nhật lại IPN URL trên cổng VNPay Sandbox. `ServerSettings::isHttpsRequest()` đã hỗ trợ `X-Forwarded-Proto: https` từ loopback proxy để bảo vệ cookie phiên.

---

## Chạy với XAMPP cục bộ

- Máy Photobooth: [http://localhost/photobooth/public/](http://localhost/photobooth/public/)
- Trang nhận ảnh: [http://localhost/photobooth/public/gallery.php](http://localhost/photobooth/public/gallery.php)
- Quản lý: [http://localhost/photobooth/public/admin.php](http://localhost/photobooth/public/admin.php)
- Nhân viên: [http://localhost/photobooth/public/staff.php](http://localhost/photobooth/public/staff.php)

`.htaccess` ở thư mục gốc chặn truy cập trực tiếp vào `.env*`, `app/`, `config/`, `database/`, `docs/`, `scripts/`, `tests/` (trả `403`) và chỉ mở các trang `public/*.php`, `public/api/kiosk/*.php`, `public/api/gallery/*.php`, `public/api/media/download.php`, `public/api/payment/vnpay-ipn.php` và `public/assets/*`.

---

## Kiểm thử tự động (Cục bộ — Không kết nối dịch vụ thật)

### Kiểm thử Phase 5
```powershell
# 1. Unit test MediaAssetValidator, SupabaseStorageClient (x-upsert: false & media-library)
& C:\xampp\php\php.exe tests/phase5-unit.php

# 2. Kiểm thử Database migration 004 (PGlite 0.6.3 tuần tự, kế thừa 001 + 002 + 003)
$env:PGLITE_MODULE = "$env:TEMP\photorain-pglite\node_modules\@electric-sql\pglite"
node tests/phase5-db.cjs

# 3. Kiểm thử HTTP mô phỏng 2 PHP worker song song (khóa xuất kho đồng thời, xung đột upload Phase 4, UC04, Media, RBAC)
$env:PHP_BIN = 'C:\xampp\php\php.exe'
node tests/phase5-http.cjs

# 4. Kiểm thử E2E Playwright (Owner quản lý máy/kho/UC04/Media, cô lập vai trò Media, responsive 390px)
$env:PHP_BIN = 'C:\xampp\php\php.exe'
$env:PLAYWRIGHT_MODULE = 'đường-dẫn-tới-node_modules\playwright'
node tests/phase5-browser.cjs
```

### Kiểm thử Phase 4
```powershell
# 1. Unit test PhotoValidator, SupabaseStorageClient, Ngrok demo guard, APP_URL, CLI cleanup
& C:\xampp\php\php.exe tests/phase4-storage-unit.php

# 2. Kiểm thử HTTP mô phỏng Storage upload/verify, 5/5 & 1/1, Gallery Signed URL
$env:PHP_BIN = 'C:\xampp\php\php.exe'
node tests/phase4-http.cjs

# 3. Kiểm thử Database migration 002 + 003 (PGlite 0.6.3)
$env:PGLITE_MODULE = "$env:TEMP\photorain-pglite\node_modules\@electric-sql\pglite"
node tests/phase4-db.cjs

# 4. Kiểm thử E2E Playwright (fake webcam, IndexedDB reload, offline sync, Gallery 390px)
$env:PHP_BIN = 'C:\xampp\php\php.exe'
$env:PLAYWRIGHT_MODULE = 'đường-dẫn-tới-node_modules\playwright'
node tests/phase4-browser.cjs
```

### Kiểm thử Phase 3
```powershell
# 1. Unit test VNPay HMAC-SHA512, múi giờ GMT+7, SupabaseServiceClient, KioskAuth
& C:\xampp\php\php.exe tests/phase3-vnpay-unit.php

# 2. Kiểm thử HTTP mô phỏng toàn bộ API Kiosk + VNPay IPN + Return URL
$env:PHP_BIN = 'C:\xampp\php\php.exe'
node tests/phase3-http.cjs

# 3. Kiểm thử Database (PGlite 0.6.3 cài ở thư mục tạm ngoài dự án)
$env:PGLITE_MODULE = "$env:TEMP\photorain-pglite\node_modules\@electric-sql\pglite"
node tests/phase3-db.cjs
```

### Kiểm thử hồi quy Phase 2 & UI Phase 1
```powershell
& C:\xampp\php\php.exe tests/foundation-client.php
$env:PHP_BIN = 'C:\xampp\php\php.exe'
node tests/auth-session.cjs
node tests/foundation-db.cjs

# Tùy chọn nếu đã cài Playwright:
# $env:PLAYWRIGHT_MODULE = 'đường-dẫn-tới-node_modules\playwright'
# $env:TEST_BASE_URL = 'http://localhost/photobooth/public'
# node tests/ui-smoke.cjs
# node tests/staff-smoke.cjs
```

## Nghiệm thu Phase 8

Chạy `node tests/phase8.cjs` để kiểm tra tích hợp, phân quyền, giao diện và tải cục bộ. Điều kiện môi trường, số liệu đo và nội dung bàn giao nằm trong [hồ sơ Phase 8](docs/PHASE8.md).
