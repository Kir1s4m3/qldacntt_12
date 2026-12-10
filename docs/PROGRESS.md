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
| **Phase 4 – Migration DB (`002_phase4_photo_storage.sql`, `003_phase4_hardening.sql`) & Phân quyền hỗ trợ ảnh** | Đã triển khai & Đã kiểm thử PGlite (chờ chạy trên Supabase thật) | Bổ sung trạng thái `syncing` cho `photo_sessions`, `branch_memberships.photo_support`, mở rộng `photo_collections`/`audit_logs`, 10 RPC `service_role` và 6 RPC `authenticated` cho tra cứu/cấp lại QR; hardening `003` bổ sung khóa chống upload/phục hồi sau hết hạn hoặc cleanup, chống ghi đè ảnh đã bàn giao, kiểm tra SHA-256 khi khôi phục ảnh thiếu và phục hồi QR khi mất phản hồi `finalize`. |
| **Phase 4 – Chụp ảnh thật, IndexedDB, Storage (`customer-photos`) & Đồng bộ UC02** | Đã triển khai & Đã kiểm thử cục bộ (chờ nghiệm thu Storage thật) | `PhotoValidator` (khớp chặt MIME `finfo`), `SupabaseStorageClient` (`apikey: sb_secret_*`, `verifyObjectIntegrity()` đối chiếu tồn tại/MIME/kích thước/SHA-256 thật), `PhotoSyncController`, `kiosk-idb.js` và `kiosk.js` (`auth` dùng webcam thật, kiểm tra `response.ok` trước khi giải phóng `#handoff-sync-btn`, phục hồi QR khi mất phản hồi `finalize`, chặn `PHOTORAIN_MODE=demo` qua Ngrok). |
| **Phase 4 – QR, Gallery điện thoại, Tra cứu ảnh, Cấp lại QR (UC03) & Dọn ảnh hết hạn** | Đã triển khai & Đã kiểm thử cục bộ (chờ nghiệm thu Storage & Ngrok thật) | `GalleryController`, `GalleryApiController`, `gallery.php`, `gallery.js` (token hash, Signed URL ngắn hạn, giao diện 390px, báo lỗi thực không dùng ảnh mẫu); `AccessController`/`access.php` thêm tab Tra cứu ảnh khách + đối soát thanh toán + cấp lại QR giữ hạn 7 ngày + ghi `audit_logs`; `scripts/cleanup-expired-photos.php` hỗ trợ `--dry-run`/`--execute`. |
| **Phase 5–7 – Vận hành vật tư, Nhân sự/Ca/Lương, Chốt ca/Tài chính** | Chưa triển khai đầy đủ | Trong chế độ `auth`, chỉ đọc dữ liệu cơ bản từ Phase 2 (`staff_shifts`, `media_assets`, `booth_incidents`) và gắn nhãn rõ chưa kết nối backend đầy đủ. |

---

## 2. Hồ sơ Migration

| Tệp migration | Nội dung chính | Đã kiểm thử cục bộ (PGlite) | Đã chạy trên Supabase thật |
|---|---|---|---|
| `database/schema.sql`, `rls.sql`, `seed.sql` | 21 bảng nền tảng, bucket private `customer-photos`, RLS & seed mẫu | Đạt (`tests/foundation-db.cjs`) | Đã chạy bởi chủ dự án (Phase 2) |
| `database/migrations/001_phase3_services_payments.sql` | Bảng & cột Phase 3, seed `classic/mono/film`, `STRIP_4/GRID_4` (70k/100k/+20k), ẩn `DEMO_*`, RBAC/RLS & 9 RPC Kiosk/VNPay | Đạt (`tests/phase3-db.cjs`) | Đã áp dụng và kiểm thử thanh toán thực tế bởi chủ dự án |
| `database/migrations/002_phase4_photo_storage.sql` | Trạng thái `syncing`, `deliver_shots` cho `allocate_collection()`, `photo_support`, `audit_logs` mở rộng, 10 RPC Storage/Gallery/Cleanup & 6 RPC hỗ trợ ảnh RBAC | Đạt (`tests/phase4-db.cjs`) | **Chưa** — chờ chủ dự án chạy trên Supabase SQL Editor |
| `database/migrations/003_phase4_hardening.sql` | Khóa serialize cleanup/upload (`for update`), chặn upload/confirm/handoff/phục hồi sau hết hạn hoặc đã cleanup, chống ghi đè ảnh đã `stored`, kiểm tra SHA-256 khi khôi phục ảnh thiếu, phục hồi QR mất phản hồi `finalize` & trả `sha256` cho đối chiếu Storage | Đạt (`tests/phase4-db.cjs`) | **Chưa** — chạy nối tiếp ngay sau `002` (không reset DB) |

---

## 3. Kết quả kiểm thử sau lần chỉnh sửa cuối (Phase 4 & Hardening)

| Bộ kiểm thử | Phạm vi & Môi trường | Kết quả quan sát |
|---|---|---|
| Cú pháp PHP (`php -l`) | **58** tệp `.php` trong `app/`, `config/`, `core/`, `public/`, `scripts/`, `tests/` | **PASS** (0 lỗi) |
| `tests/phase4-storage-unit.php` | Unit test PHP (`php`): `PhotoValidator` (MIME thực tế khớp `getimagesizefromstring`), `SupabaseStorageClient` (`sb_secret_*`, chặn path traversal, `extractObjectMetadata()`, `verifyObjectIntegrity()` kiểm tra MIME/byte size/SHA-256 giả mạo cùng kích thước), allowlist RPC, `ServerSettings::isDirectLocalRequest()`, `APP_URL`, `scripts/cleanup-expired-photos.php` (`--dry-run` & `--execute` với mock) | **PASS** |
| `tests/phase4-db.cjs` | PGlite 0.6.3 (PostgreSQL in-memory, fixture `auth`/`storage`/`service_role`): migration `002` + `003`, gói `5/5` & `1/1`, khóa chống upload/phục hồi sau hết hạn/cleanup, chống ghi đè ảnh đã `stored`, khớp SHA-256 khi khôi phục ảnh thiếu, phục hồi QR giới hạn sau mất phản hồi `finalize`, trạng thái Gallery, cấp lại QR giữ hạn gốc + `audit_logs`, RBAC & cleanup | **PASS** |
| `tests/phase4-http.cjs` | HTTP mock (`php -S` + `phase4-router.php` mock Storage & Supabase): đối chiếu checksum SHA-256 thật của object bị sửa 1 byte cùng kích thước/MIME, chống ghi đè slot đã lưu (`409 slot_already_stored`), chặn khôi phục sai SHA-256 (`409 slot_checksum_mismatch`), phục hồi QR sau `finalize` rớt phản hồi (`503` -> retry `200`), chặn thao tác trên bộ ảnh hết hạn/đã cleanup (`410`), `5/5` & `1/1`, Gallery & cô lập chéo Kiosk | **PASS** |
| `tests/phase4-browser.cjs` | Playwright trên Microsoft Edge headless (fake webcam, `phase4-router.php`): IDB mid-capture reload, bảo vệ `#handoff-sync-btn` không reset Kiosk khi API `handoff-recovery.php` trả `503` và chỉ reset khi `200`, phục hồi QR tự động sau khi `finalize-session.php` rớt phản hồi `503`, `5/5` Storage QR, 390px mobile Gallery không ảnh mẫu (0 lỗi JS & HTTP ngoài các ca lỗi giả lập chủ đích) | **PASS** |
| Hồi quy Phase 2 & Phase 3 (`foundation-client.php`, `phase3-vnpay-unit.php`, `foundation-db.cjs`, `phase3-db.cjs`, `auth-session.cjs`, `phase3-http.cjs`, `phase3-kiosk-ux.cjs`) | Unit test PHP, PGlite 0.6.3, HTTP mock & Playwright UX 5 giây sau thanh toán | **PASS** |
| Hồi quy giao diện mẫu (`tests/ui-smoke.cjs`, `tests/staff-smoke.cjs`) | Playwright trên Microsoft Edge headless (`PHOTORAIN_MODE=demo`, `php -S 127.0.0.1:8091 -t public`, tách khỏi cổng `8088` đang chạy chế độ `auth`): Kiosk demo, Admin, Staff, responsive 390px, 0 lỗi JS/HTTP | **PASS** |
| Supabase Storage thật & Ngrok trên điện thoại | Chưa kiểm thử dịch vụ thật cho Phase 4 (chờ áp dụng `002` + `003`, kiểm tra bucket private `customer-photos` và chạy thử luồng Kiosk → Storage → QR trên điện thoại) | **Chờ nghiệm thu thật** (Phase 3 VNPay Sandbox thật đã đạt trước đó) |

---

## 4. Thay đổi nghiệp vụ & CSDL cần cập nhật vào PTTKHT và QLDA cuối kỳ

Không sửa trực tiếp hai tệp DOCX trong Phase 4; bổ sung các điểm cần cập nhật vào tài liệu cuối kỳ:

1. **Định danh Kiosk (`kiosk_tokens` + cookie `HttpOnly`):** Thay cho việc chọn phòng trực tiếp trên giao diện khách, mỗi máy chụp được Owner/Manager cấp mã kích hoạt một lần lưu dạng SHA-256 hash trong `kiosk_tokens` và gắn cookie `HttpOnly` trên trình duyệt Kiosk; máy bảo trì/tạm khóa hoặc đang có lượt `granted`/`capturing` bị từ chối tạo đơn.
2. **Chuẩn hóa danh mục & giá hiệu lực (`camera_filters`, `packages`, `package_prices`):** Tách `camera_filters` (`classic`, `mono`, `film`) và `package_prices` khỏi `packages`; giữ bản ghi cũ `DEMO_STANDARD`/`DEMO_FINAL` ở trạng thái `is_active = false`; bổ sung `STRIP_4` (70.000 đ) và `GRID_4` (100.000 đ), gồm 2 bản in, tối đa 8 bản, thêm 20.000 đ/bản; lưu toàn bộ snapshot lựa chọn và giá vào `service_orders`.
3. **Bất thường thanh toán & đối soát (`payment_anomalies` + `service_orders.reconciliation_required`):** Ghi nhận tường minh các tình huống sai chữ ký, sai TMN, sai số tiền, IPN lỗi đến sau thành công, thanh toán muộn sau khi QR hết hạn và nhiều lần thử cùng thanh toán thành công trên một đơn mà không tự động hoàn tiền hoặc cấp trùng lượt chụp.
4. **Hạ tầng tunnel cho môi trường XAMPP cục bộ:** Đề xuất dùng Cloudflare Tunnel hoặc Ngrok trỏ riêng vào máy chủ PHP `public/` thay vì mở toàn bộ cổng 80 XAMPP/`htdocs`/`phpMyAdmin`; tự động chặn `PHOTORAIN_MODE=demo` khi phát hiện reverse proxy/Ngrok.
5. **Lưu trữ ảnh private, phục hồi UC02 và cấp lại QR UC03 (`002_phase4_photo_storage.sql` & `003_phase4_hardening.sql`):**
   - Bổ sung trạng thái `photo_sessions.status = 'syncing'` và luồng `handoff-recovery` để giải phóng máy khi còn ảnh chờ đồng bộ mà không làm mất quyền phục hồi trên chính kiosk đã chụp.
   - `allocate_collection()` đọc `deliver_shots` trên `service_orders` để tạo đúng `5` vị trí (`shot_1..4`, `final`) hoặc `1` vị trí (`final`).
   - Bổ sung `branch_memberships.photo_support` để kiểm soát quyền xem/cấp lại QR cho `staff` theo từng cơ sở (`owner`/`manager` mặc định có quyền; `media`/`technician` bị chặn).
   - Bổ sung cột truy vết trên `audit_logs` khi cấp lại QR (`actor_user_id`, `branch_id`, `verification_method`, `reason`), giữ nguyên hạn 7 ngày từ lần đủ bộ đầu tiên và không ghi token/Signed URL vào nhật ký.
   - Bổ sung kịch bản CLI `scripts/cleanup-expired-photos.php` (`--dry-run` / `--execute`) kèm hướng dẫn lên lịch Task Scheduler/Cron (chưa tự kích hoạt xóa ảnh thật).
   - Bổ sung cơ chế khóa chống upload/phục hồi sau khi hết hạn hoặc đã cleanup, chống ghi đè ảnh đã bàn giao khác SHA-256, đối chiếu checksum SHA-256 + MIME + kích thước object Storage thật với PostgreSQL và phục hồi QR giới hạn khi rớt phản hồi `finalize`.

---

## 5. Việc cần thực hiện để nghiệm thu Phase 4 trên dịch vụ thật

1. **Áp dụng migration Phase 4 & Hardening:** Mở Supabase Dashboard → **SQL Editor**, chạy lần lượt `database/migrations/002_phase4_photo_storage.sql` (nếu chưa chạy) và `database/migrations/003_phase4_hardening.sql` (không chạy lại `schema.sql` hay `001_phase3_services_payments.sql`).
2. **Kiểm tra bucket private `customer-photos`:** Trong Supabase Dashboard → **Storage**, xác nhận bucket `customer-photos` đang tồn tại và ở trạng thái **Private** (tuyệt đối không bật Public).
3. **Kiểm tra `.env` cục bộ:** Đảm bảo `PHOTORAIN_MODE=auth`, `SUPABASE_SECRET_KEY=sb_secret_...`, và `APP_URL=https://<domain-ngrok-hoac-tunnel-hien-tai>` khớp URL công khai đang trỏ vào `public/`.
4. **Nghiệm thu thực tế trên Kiosk, Admin/Staff & điện thoại:**
   - Thanh toán thành công VNPay Sandbox trên Kiosk (có webcam thật) → chụp 4 ảnh, ghép khung, kiểm tra thanh tiến độ upload `5/5`, quét QR từ điện thoại mở `gallery.php?token=...` qua Ngrok và tải ảnh thật từ Signed URL.
   - Kiểm tra một trường hợp rút mạng giữa chừng, tải lại trang trên cùng kiosk để xác minh phục hồi từ IndexedDB.
   - Vào `admin.php` / `staff.php` mục **Tra cứu ảnh**, xác minh trạng thái `5/5` hoặc `x/5`, kiểm tra Owner bật/tắt quyền hỗ trợ ảnh cho `staff`, cấp lại QR mới (xác nhận QR cũ báo đã thu hồi và `audit_logs` ghi nhận đầy đủ).
   - Chạy thử dọn ảnh hết hạn ở chế độ chỉ đọc: `& C:\xampp\php\php.exe scripts/cleanup-expired-photos.php --dry-run`.
5. **Tồn đọng từ Phase 2 (giữ nguyên nhắc nhở):** Hoàn tất biên bản kiểm thử khóa tài khoản giữa 2 trình duyệt trên project thật khi nghiệm thu chung.
6. **Giai đoạn tiếp theo theo lộ trình:** **Phase 5 – Quản lý vận hành** (chỉ triển khai khi có yêu cầu).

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
