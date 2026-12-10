# Tiến độ PhotoRain

Cập nhật ngày **11/12/2026** (nhánh `phase3`).

---

## 1. Bảng trạng thái theo hạng mục

| Hạng mục | Trạng thái | Ghi chú chi tiết |
|---|---|---|
| **Phase 1 – Nền tảng MVC, `.htaccess`, giao diện mẫu** | Đã triển khai & Đã kiểm thử cục bộ | Luồng `PHOTORAIN_MODE=demo` giữ nguyên trên localhost để bảo toàn smoke test giao diện. |
| **Phase 2 – Supabase Auth, RBAC, RLS, khóa quyền** | Đã triển khai & Đã kiểm thử trên dịch vụ thật (một phần) | Chủ dự án đã tạo project Supabase thật, chạy `schema.sql`, `rls.sql`, `seed.sql`, tạo tài khoản Owner, cấu hình `.env` và đăng nhập thành công `admin.php`. Các ca khóa tài khoản đang mở phiên và truy cập trái quyền giữa 2 trình duyệt trên project thật chưa có biên bản nghiệm thu đầy đủ. |
| **Phase 3 – Migration DB (`001_phase3_services_payments.sql`)** | Đã triển khai & Đã kiểm thử trên Supabase thật | Thêm `camera_filters`, `package_prices`, `kiosk_tokens`, `payment_anomalies`; mở rộng `booths`, `packages`, `service_orders`, `payment_attempts`, `photo_sessions`; bổ sung RLS & RPC RBAC/service_role. Đã áp dụng trên project Supabase thật. |
| **Phase 3 – Dịch vụ `SupabaseServiceClient`, `VnpayService`, `KioskAuth`, `ServerSettings`** | Đã triển khai & Đã kiểm thử trên dịch vụ thật | `SupabaseServiceClient` dùng `SUPABASE_SECRET_KEY` (`apikey` header, không gửi `Authorization: Bearer`) và chỉ cho phép 9 RPC của Phase 3. `VnpayService` ký/xác minh HMAC-SHA512 chuẩn 2.1.0, múi giờ `Asia/Ho_Chi_Minh`. |
| **Phase 3 – API Kiosk & VNPay (`pair`, `catalog`, `orders`, `retry-payment`, `order-status`, `session-state`, `vnpay-ipn`, `payment-return`)** | Đã triển khai & Đã kiểm thử trên VNPay Sandbox thật | Đã kiểm thử cục bộ (HTTP mock + PGlite) và đã nghiệm thu thực tế trên Supabase Cloud + VNPay Sandbox thật: tạo đơn, xác nhận IPN, cấp `photo_session` và Kiosk nhận kết quả thành công. |
| **Phase 3 – Tích hợp giao diện Kiosk & Admin/Staff Auth** | Đã triển khai & Đã kiểm thử Playwright | `kiosk.js` ở chế độ `auth` dùng catalog backend, ghép đôi Kiosk, tạo đơn thật, QR VNPay Sandbox, polling có giới hạn; khi xác nhận thanh toán thành công thay khu vực QR bằng màn hình thông báo thanh toán thành công (hiển thị số tiền, nút *Bắt đầu chụp ảnh* và tự động chuyển sau 5 giây không hiện bộ đếm). `access.php` hiển thị đơn hàng, giao dịch, bất thường, quản lý máy & bảng giá thật. |
| **Phase 4 – Photobooth Upload Storage, IndexedDB, Gallery Signed URL & cấp lại QR** | Chưa triển khai | Chỉ đảm bảo Phase 3 kích hoạt trigger tạo sẵn `photo_collections` và 5 (hoặc 1) vị trí `media_files` khi cấp lượt. |
| **Phase 5–7 – Vận hành vật tư, Nhân sự/Ca/Lương, Chốt ca/Tài chính** | Chưa triển khai đầy đủ | Trong chế độ `auth`, chỉ đọc dữ liệu cơ bản từ Phase 2 (`staff_shifts`, `media_assets`, `booth_incidents`) và gắn nhãn rõ chưa kết nối backend đầy đủ. |

---

## 2. Hồ sơ Migration

| Tệp migration | Nội dung chính | Đã kiểm thử cục bộ (PGlite) | Đã chạy trên Supabase thật |
|---|---|---|---|
| `database/schema.sql`, `rls.sql`, `seed.sql` | 21 bảng nền tảng, bucket private `customer-photos`, RLS & seed mẫu | Đạt (`tests/foundation-db.cjs`) | Đã chạy bởi chủ dự án (Phase 2) |
| `database/migrations/001_phase3_services_payments.sql` | Bảng & cột Phase 3, seed `classic/mono/film`, `STRIP_4/GRID_4` (70k/100k/+20k), ẩn `DEMO_*`, RBAC/RLS & 9 RPC Kiosk/VNPay | Đạt (`tests/phase3-db.cjs`) | Đã áp dụng và kiểm thử thanh toán thực tế bởi chủ dự án |

---

## 3. Kết quả kiểm thử sau lần chỉnh sửa cuối (Phase 3)

| Bộ kiểm thử | Phạm vi & Môi trường | Kết quả quan sát |
|---|---|---|
| Cú pháp PHP (`php -l`) | 45 tệp `.php` trong `app/`, `config/`, `core/`, `public/`, `tests/` | **PASS** (0 lỗi) |
| `tests/phase3-vnpay-unit.php` | Unit test: `SupabaseServiceClient` allowlist/key check, `VnpayService` HMAC-SHA512 & `Asia/Ho_Chi_Minh`, `KioskAuth`, `ServerSettings` proxy HTTPS | **PASS** |
| `tests/phase3-db.cjs` | PGlite 0.6.3 (PostgreSQL in-memory, fixture `auth`/`storage`/`service_role`): migration 001, catalog, giá server, snapshot, kiosk invalid/maintenance/busy, IPN sai tiền/không thấy/thất bại/trùng/lỗi sau paid/2 attempt song song/hết hạn, slot `5` & `1`, cô lập chéo máy, RBAC chặn `staff`/`anon` | **PASS** |
| `tests/phase3-http.cjs` | HTTP mock (`php -S` + `FixtureServiceClient` + `VnpayService` thật): ghép đôi `HttpOnly`, bỏ qua giá giả mạo từ client, Return URL chỉ đọc trước/sau IPN, IPN sai chữ ký/TMN/tiền/trùng/retry, khóa chụp trước thanh toán, cô lập chéo máy | **PASS** |
| `tests/foundation-client.php` | Hồi quy Phase 2: kiểm tra validation của `SupabaseClient` | **PASS** |
| `tests/foundation-db.cjs` | Hồi quy Phase 2 trên PGlite 0.6.3 | **PASS** |
| `tests/auth-session.cjs` | Hồi quy Phase 2 HTTP mock: đăng nhập, CSRF, xoay session, refresh, chặn sai vai trò/cơ sở, đăng xuất | **PASS** |
| `tests/phase3-kiosk-ux.cjs` | Playwright trên Microsoft Edge/Chromium (`phase3-router.php` + `kiosk.js` chế độ `auth`): không mở tab mới, thay QR bằng màn hình thành công khi IPN xác nhận, hiện số tiền, không hiện bộ đếm, nút *Bắt đầu chụp ảnh* & tự chuyển sau 5 giây, dừng polling/timer | **PASS** (`UX=0`) |
| `tests/ui-smoke.cjs` & `tests/staff-smoke.cjs` | Playwright trên Microsoft Edge/Chromium (`PHOTORAIN_MODE=demo`, `php -S 127.0.0.1:8089 -t public`, `PLAYWRIGHT_MODULE` trỏ tới cache `_npx`): luồng Kiosk, Gallery mẫu, Admin/Staff, responsive 390px, 0 lỗi JS/HTTP | **PASS** (`UI=0`, `STAFF=0`) |
| Supabase thật & VNPay Sandbox thật | Nghiệm thu thực tế bởi chủ dự án (migration 001, ghép đôi Kiosk, tạo đơn, thanh toán VNPay Sandbox, IPN & Kiosk nhận kết quả) | **Đạt** (bản cải thiện UX 5s sau thanh toán đã kiểm thử qua Playwright mock, sẵn sàng nghiệm thu lại trên Kiosk thật) |

---

## 4. Thay đổi nghiệp vụ & CSDL cần cập nhật vào PTTKHT và QLDA cuối kỳ

Không sửa trực tiếp hai tệp DOCX trong Phase 3; ghi nhận các điểm cập nhật để đồng bộ vào tài liệu cuối kỳ:

1. **Định danh Kiosk (`kiosk_tokens` + cookie `HttpOnly`):** Thay cho việc chọn phòng trực tiếp trên giao diện khách, mỗi máy chụp được Owner/Manager cấp mã kích hoạt một lần lưu dạng SHA-256 hash trong `kiosk_tokens` và gắn cookie `HttpOnly` trên trình duyệt Kiosk; máy bảo trì/tạm khóa hoặc đang có lượt `granted`/`capturing` bị từ chối tạo đơn.
2. **Chuẩn hóa danh mục & giá hiệu lực (`camera_filters`, `packages`, `package_prices`):** Tách `camera_filters` (`classic`, `mono`, `film`) và `package_prices` khỏi `packages`; giữ bản ghi cũ `DEMO_STANDARD`/`DEMO_FINAL` ở trạng thái `is_active = false`; bổ sung `STRIP_4` (70.000 đ) và `GRID_4` (100.000 đ), gồm 2 bản in, tối đa 8 bản, thêm 20.000 đ/bản; lưu toàn bộ snapshot lựa chọn và giá vào `service_orders`.
3. **Bất thường thanh toán & đối soát (`payment_anomalies` + `service_orders.reconciliation_required`):** Ghi nhận tường minh các tình huống sai chữ ký, sai TMN, sai số tiền, IPN lỗi đến sau thành công, thanh toán muộn sau khi QR hết hạn và nhiều lần thử cùng thanh toán thành công trên một đơn mà không tự động hoàn tiền hoặc cấp trùng lượt chụp.
4. **Hạ tầng VNPay IPN cho môi trường XAMPP cục bộ:** Đề xuất dùng Cloudflare Tunnel trỏ riêng vào máy chủ PHP `public/` thay vì mở toàn bộ cổng 80 XAMPP/`htdocs`/`phpMyAdmin`.

---

## 5. Việc đã hoàn tất trên dịch vụ thật & bước tiếp theo

- Chủ dự án đã hoàn tất áp dụng `001_phase3_services_payments.sql` trên Supabase thật, cấu hình `.env`, ghép đôi Kiosk và kiểm thử thành công thanh toán **VNPay Sandbox thực tế** (Kiosk nhận kết quả thanh toán và cấp lượt chụp).
- Còn mở để kiểm thử thêm khi cần: kiểm tra lại trực quan UX chờ 5 giây / nút *Bắt đầu chụp ảnh* trên phiên VNPay Sandbox thật và hoàn tất biên bản kiểm thử khóa tài khoản giữa 2 trình duyệt từ Phase 2.
- Giai đoạn tiếp theo theo lộ trình: **Phase 4 – Photobooth và Storage** (chỉ triển khai khi có yêu cầu).

---

## 6. Hồ sơ nền tảng đã đối chiếu từ Phase 2 (tham khảo)

Đã đối chiếu 37 quan hệ ở mục 4.2 PTTKHT với 21 bảng nền tảng:

| Quan hệ trong PTTKHT | Ánh xạ hiện tại và phần dành cho migration nghiệp vụ |
|---|---|
| branches, employees, branchAssignments, accounts | `branches`, `employee_accounts`, `branch_memberships` và `auth.users`. Hồ sơ nhân sự, ngày hiệu lực và lịch sử điều chuyển bổ sung ở Phase 6. |
| roles, permissions, accountRoles, rolePermissions | Năm vai trò cố định, một vai trò hiện hành tại mỗi cơ sở. |
| shootingRooms, devices | `booths` (đã mở rộng `display_name`, `operational_status` và `kiosk_tokens` ở Phase 3). Thiết bị con và bảo trì chi tiết thuộc Phase 5. |
| cameraFilters, photoFrames, servicePackages, servicePrices | Đã triển khai ở Phase 3 qua `camera_filters`, `packages`, `package_prices` và snapshot trên `service_orders`. |
| serviceOrders, paymentTransactions, photoSessions, photoCollections, mediaFiles, printJobs, downloadLinks | Đã triển khai luồng tạo đơn, `payment_attempts`, `payment_anomalies` và cấp lượt nguyên tử ở Phase 3; upload Storage và cấp lại QR thuộc Phase 4. |
| materialFolders, materials | `media_assets` hiện quản lý tư liệu theo cơ sở. Cây thư mục và phiên bản thuộc Phase 5. |
| inventoryItems, branchInventories, accessoryUnits, inventoryTransactions | `inventory_items`, `stock_movements`. Ngưỡng tồn, vật tư hỏng và phụ kiện định danh thuộc Phase 5. |
| workShifts, attendanceRecords | `staff_shifts` và `attendance` (Phase 6). |
| salaryPolicies, employeeSalaryPolicies, kpiCriteria, policyKpiCriteria, kpiAssessments, payrolls, payrollEntries | `payroll_entries` (Phase 6). |
| shiftClosings | `shift_closures` (Phase 7). |
