# Photo Rain — Hệ thống quản lý cửa hàng Photobooth

Ứng dụng viết bằng **PHP thuần (MVC) + HTML/CSS/JavaScript ES Modules**, kết nối **Supabase PostgreSQL / Auth** và **VNPay Sandbox** (Phase 3).

## Trạng thái các giai đoạn

- **Phase 1:** Kiến trúc MVC, bảo vệ `.htaccess`, UI mẫu (`PHOTORAIN_MODE=demo`).
- **Phase 2:** Supabase Auth, PHP Session, CSRF, RBAC 5 vai trò theo cơ sở, RLS và khóa tài khoản.
- **Phase 3 (hiện tại):** Danh mục dịch vụ & giá từ backend, snapshot đơn hàng, định danh Kiosk bằng token `HttpOnly`, thanh toán VNPay Sandbox (URL ký HMAC-SHA512, IPN xác nhận máy chủ, Return URL chỉ đọc), cấp lượt chụp nguyên tử và tích hợp giao diện Kiosk + Admin/Staff chế độ `auth`.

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

`.htaccess` ở thư mục gốc chặn truy cập trực tiếp vào `.env*`, `app/`, `config/`, `database/`, `docs/`, `tests/` (trả `403`) và chỉ mở các trang `public/*.php`, `public/api/kiosk/*.php`, `public/api/payment/vnpay-ipn.php` và `public/assets/*`.

---

## Kiểm thử tự động (Cục bộ — Không kết nối dịch vụ thật)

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
