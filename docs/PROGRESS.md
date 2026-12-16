# Tiến độ PhotoRain

Cập nhật ngày **11/12/2026** (nhánh `phase5`).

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
| **Phase 5 – Migration DB (`004_phase5_operations.sql`, `005_phase5_hardening.sql`) & Phân quyền vận hành** | Đã triển khai (đạt PGlite, chờ chạy trên Supabase thật) | `004` bổ sung `booth_devices`, `device_maintenance_logs`, `branch_inventories`, `accessory_units`, `media_folders`, `operational_audit_logs`, trigger bảo vệ `stock_movements` bất biến, `booth_incidents` (UC04), `print_jobs`, `pending_sha256` & 27 RPC. `005` bổ sung tách `upsert_inventory_item` (`owner`) khỏi `upsert_branch_inventory_config`, ràng buộc dấu `stock_movements` + chặn `staff` `stocktake`, `supply_kind`/quy đổi/idempotency `load_booth_supplies`, `print_jobs` `partial`/`failed` + điều kiện in lại, `_evaluate_booth_readiness()` đồng nhất và `storage_cleanup_jobs` xóa Media 2 pha. |
| **Phase 5 – Cơ sở, Phòng/Thiết bị, Sự cố UC04, Kho vật tư, In ấn & Khắc phục upload đồng thời Phase 4** | Đã triển khai & Đã kiểm thử HTTP mock, Unit, Playwright và PGlite sau `005` | `AccessController`, `access.php`, `KioskApiController` kiểm tra sẵn sàng máy/giấy/mực/thiết bị trọng yếu đồng nhất khi tạo đơn, retry chưa thanh toán, IPN & mở lại `ready`; UC04 khóa trùng; nhập/xuất/hỏng/nạp máy khóa `FOR UPDATE` + idempotency theo cơ sở; xác nhận in `printed`/`partial`/`failed` trừ giấy 1 lần; `SupabaseStorageClient::uploadObject()` mặc định `x-upsert: false` + `PhotoSyncController` giữ nguyên object cũ khi `409`. |
| **Phase 5 – Kho tư liệu Media riêng (`media-library` private)** | Đã triển khai & Đã kiểm thử HTTP mock (chờ nghiệm thu bucket Storage thật) | `MediaAssetValidator`, `SupabaseStorageClient::forMediaLibrary()`, `MediaAssetController`, `public/api/media/download.php`, `.htaccess`: tách hẳn `media-library` khỏi `customer-photos`; upload kiểm tra DB trước & rollback khi lỗi DB; xóa 2 pha (`deleting` + `storage_cleanup_jobs`) & chặn tải khi đang chờ xóa; chặn `media` khỏi ảnh khách và chặn `technician`/`staff` khỏi kho Media. |
| **Phase 6 – Nhân sự** | Đã triển khai, kiểm thử cục bộ | Migration 006, trang Ca làm & tiền lương. Đã kiểm tra trùng ca hai cơ sở, vào/ra ca, tính giờ, quyền duyệt và bảo vệ lương đã duyệt. |
| **Phase 7 – Tài chính** | Đã triển khai, kiểm thử cục bộ | Migration 007, trang Đối soát & chốt ca. Đã kiểm tra tổng doanh thu với lần thanh toán thành công/thất bại, giải trình sai lệch và chặn chốt trùng. |
| **Phase 8 – Tích hợp và bàn giao** | Đạt 16/16 bộ cục bộ. Chờ nghiệm thu tại hai cơ sở. | [Phụ lục PTTKHT và QLDA, kết quả tải, hướng dẫn bàn giao](PHASE8.md) |

Các bài kiểm thử dùng PGlite tuần tự và PHP HTTP với Supabase giả lập. Hai màn hình mới đã trả nội dung cho phiên Staff trong bài HTTP. Bộ hồi quy Phase 5 DB và HTTP đạt sau khi sửa kỳ vọng đọc metadata lượt chụp đúng cơ sở và kiểm tra từ chối ngoài cơ sở. Chờ áp dụng 006–007 trên Supabase và nghiệm thu thao tác đồng thời bằng nhiều phiên thực.

---

## 2. Hồ sơ Migration

| Tệp migration | Nội dung chính | Đã kiểm thử cục bộ (PGlite) | Đã chạy trên Supabase thật |
|---|---|---|---|
| `database/schema.sql`, `rls.sql`, `seed.sql` | 21 bảng nền tảng, bucket private `customer-photos`, RLS & seed mẫu | Đạt (`tests/foundation-db.cjs`) | Đã chạy bởi chủ dự án (Phase 2) |
| `database/migrations/001_phase3_services_payments.sql` | Bảng & cột Phase 3, seed `classic/mono/film`, `STRIP_4/GRID_4` (70k/100k/+20k), ẩn `DEMO_*`, RBAC/RLS & 9 RPC Kiosk/VNPay | Đạt (`tests/phase3-db.cjs`) | Đã áp dụng và kiểm thử thanh toán thực tế bởi chủ dự án |
| `database/migrations/002_phase4_photo_storage.sql` | Trạng thái `syncing`, `deliver_shots` cho `allocate_collection()`, `photo_support`, `audit_logs` mở rộng, 10 RPC Storage/Gallery/Cleanup & 6 RPC hỗ trợ ảnh RBAC | Đạt (`tests/phase4-db.cjs`) | **Chưa** — chờ chủ dự án chạy trên Supabase SQL Editor |
| `database/migrations/003_phase4_hardening.sql` | Khóa serialize cleanup/upload (`for update`), chặn upload/confirm/handoff/phục hồi sau hết hạn hoặc đã cleanup, chống ghi đè ảnh đã `stored`, kiểm tra SHA-256 khi khôi phục ảnh thiếu, phục hồi QR mất phản hồi `finalize` & trả `sha256` cho đối chiếu Storage | Đạt (`tests/phase4-db.cjs`) | **Chưa** — chạy nối tiếp ngay sau `002` (không reset DB) |
| `database/migrations/004_phase5_operations.sql` | Mở rộng Phase 5: `booth_devices`, `device_maintenance_logs`, `branch_inventories`, `accessory_units`, `media_folders`, `operational_audit_logs`, trigger chống sửa/xóa `stock_movements`, UC04 trên `booth_incidents`, trừ giấy in 1 lần trên `print_jobs`, `pending_sha256` chống ghi đè đồng thời Phase 4, bucket `media-library`, 27 RPC vận hành RBAC | Đạt trước khi vá `005` (`tests/phase5-db.cjs`) | **Chưa** — chạy nối tiếp sau `003` (không reset DB) |
| `database/migrations/005_phase5_hardening.sql` | Siết Phase 5 sau review: tách danh mục kho chung (`owner`) và cấu hình cơ sở (`owner`/`manager`), ràng buộc dấu `stock_movements` & chặn `staff` `stocktake`, `supply_kind`/quy đổi/idempotency `load_booth_supplies`, `print_jobs` `partial`/`failed` & điều kiện in lại, `_evaluate_booth_readiness()` đồng nhất và xóa Media 2 pha (`storage_cleanup_jobs`) | Đã viết & cập nhật test; chạy lại sau khi giải phóng commit memory Windows | **Chưa** — chạy nối tiếp sau `004` (không reset DB) |

---

## 3. Kết quả kiểm thử sau lần chỉnh sửa cuối (Phase 5 & Hồi quy Phase 1–4)

| Bộ kiểm thử | Phạm vi & Môi trường | Kết quả quan sát |
|---|---|---|
| Cú pháp PHP (`php -l`) | **63** tệp `.php` trong `app/`, `config/`, `core/`, `public/`, `scripts/`, `tests/` | **PASS** (0 lỗi) |
| `tests/phase5-unit.php` | Unit test PHP (`php`): `MediaAssetValidator` (MIME thật `finfo`, chữ ký nhị phân JPG/PNG/WebP/PDF/MP4, chặn giả mạo phần mở rộng, giới hạn 25 MiB, chuẩn hóa tên tệp), `SupabaseStorageClient::forMediaLibrary()`, `validateMediaObjectPath()`, mặc định `x-upsert: false` | **PASS** |
| `tests/phase5-db.cjs` | PGlite 0.6.3 (PostgreSQL in-memory **tuần tự**, nối tiếp `001`+`002`+`003`+`004`+`005`): đã bổ sung các ca siết `005` (RBAC danh mục dùng chung vs cơ sở, dấu biến động, `load_booth_supplies` quy đổi/idempotency, `partial`/`failed` & in lại, `_evaluate_booth_readiness`, xóa Media 2 pha) | **Bị chặn bộ nhớ máy trạm** khi chạy sau sửa đổi cuối (`WebAssembly.Memory` / V8 `Fatal process out of memory: Zone` khi `FreeVirtualMemory` ~668 MB) — cần chạy lại khi giải phóng RAM |
| `tests/phase5-http.cjs` | HTTP mock với **2 worker `php -S` chạy song song** dùng chung session path & file lock `flock` (`phase5-router.php`): tranh chấp xuất kho đồng thời, `load_booth_supplies` song song cùng/khác `idempotency_key`, chặn Manager sửa danh mục dùng chung (`403`) & chặn Staff `stocktake` (`403`), tranh chấp upload đồng thời Phase 4 (`x-upsert: false` / `409`), UC04, rollback/xóa 2 pha `media-library`, RBAC & khóa tài khoản | **PASS** |
| `tests/phase5-browser.cjs` | Playwright trên Microsoft Edge headless (`phase5-router.php`): Owner thao tác CRUD cơ sở/phòng/thiết bị/kho/nạp máy/UC04/Media upload & download, cô lập vai trò `Media`, responsive 390px | **Chờ chạy lại sau sửa đổi cuối** (đạt trước bản vá `005`; bản chạy lại sau `005` bị treo do máy trạm thiếu commit memory ~668 MB để khởi chạy Edge headless) |
| Hồi quy Unit & HTTP Phase 2–4 (`foundation-client.php`, `phase3-vnpay-unit.php`, `phase4-storage-unit.php`, `auth-session.cjs`, `phase3-http.cjs`, `phase4-http.cjs`) | Unit test PHP & HTTP mock sau chỉnh sửa cuối `005` | **PASS** |
| Hồi quy PGlite & Playwright Phase 2–4 (`foundation-db.cjs`, `phase3-db.cjs`, `phase4-db.cjs`, `phase3-kiosk-ux.cjs`, `phase4-browser.cjs`, `ui-smoke.cjs`, `staff-smoke.cjs`) | Chạy sau sửa đổi cuối `005` | **Bỏ qua / bị chặn** do giới hạn commit memory Windows hiện tại (cần chạy lại trên máy trạm khi giải phóng RAM) |
| Supabase PostgreSQL thật & Storage (`customer-photos`, `media-library`) | Chưa chạy kiểm thử tương tranh đa kết nối thật và Storage thật cho Phase 4–5 (chờ áp dụng `002`→`005`, tạo bucket private `media-library` và nghiệm thu trực tiếp) | **Chờ nghiệm thu thật** (Phase 3 VNPay Sandbox thật đã đạt trước đó) |

---

## 4. Thay đổi nghiệp vụ & CSDL cần cập nhật vào PTTKHT và QLDA cuối kỳ

### Phân ca cố định

Ứng dụng chính và bản demo dùng chung hai khung giờ theo Hình 32 của PTTKHT, ca sáng 08:00–14:00 và ca chiều 14:00–22:00. Máy chủ PHP xác định hai mốc giờ theo ngày và mã ca. Không sửa lịch cũ, cấu trúc bảng hay hàm PostgreSQL. Đã kiểm tra trên Edge với dịch vụ giả lập và PGlite, gồm ca trùng, ca liền nhau, chấm công, lương và đối soát.

| Vị trí trong PTTKHT | Nội dung đề nghị cập nhật |
| --- | --- |
| 2.1.11, Bảng 13, HĐ3–HĐ4 | Chọn nhân viên, ngày làm và ca cố định. Nếu trùng lịch tại một trong hai cơ sở, chọn lại ngày hoặc ca. |
| 2.2.11, Hình 11 | Đổi bước đầu của quản lý thành “Chọn nhân viên, ngày làm và ca cố định”. |
| 2.3.5, Bảng 18 | Thay nhập hai mốc giờ bằng chọn ngày và ca. Hệ thống xác định giờ theo ca, từ chối ngày hoặc mã ca không hợp lệ và kiểm tra trùng lịch. |

Hình 32 đã minh họa đúng hai khung giờ. Bảng 56 vẫn lưu `starts_at` và `ends_at`. QLDA mục 2.5.2 và 5.1.1 vẫn bao quát chức năng chia ca. Hai tệp Word gốc được giữ nguyên.

### Các thay đổi trước đó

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
6. **Vận hành phòng/thiết bị, sự cố UC04, kho vật tư & kho tư liệu Media (`004_phase5_operations.sql` & `005_phase5_hardening.sql`):**
   - Ánh xạ `shootingRooms` + `devices` trong PTTKHT sang `booths` + `booth_devices` + `device_maintenance_logs` (gắn trạng thái sẵn sàng, thiết bị trọng yếu và giấy/mực nạp sẵn trên máy, tách biệt với tồn kho tại cơ sở; máy mới mặc định `maintenance` cho tới khi đủ camera/máy in `ready` qua `_evaluate_booth_readiness()`).
   - Chuẩn hóa vòng đời UC04 trên `booth_incidents` (`open` → `in_progress`/`escalated` → `resolved`), chặn tạo trùng phiếu đang mở trên cùng máy/thiết bị, bắt buộc `resolution_note`, hỗ trợ gắn `order_id`, không tự mở lại thiết bị `retired`, và bảo toàn toàn bộ đơn hàng/lượt chụp/ảnh của khách đang chụp khi máy chuyển trạng thái hoặc gặp sự cố sau khi đã thanh toán.
   - Phân tách danh mục kho chung (`upsert_inventory_item` chỉ dành cho `owner` với `supply_kind` và `booth_units_per_stock_unit`) với cấu hình tồn cơ sở (`upsert_branch_inventory_config` cho `owner`/`manager`) và `accessory_units`. Siết dấu `stock_movements` theo loại giao dịch, chặn `staff` khỏi `stocktake`/`receipt`/`adjustment`, bảo vệ `stock_movements` bất biến bằng trigger chặn `UPDATE`/`DELETE`, khóa idempotency key theo `(branch_id, idempotency_key)` + `request_fingerprint` + `pg_advisory_xact_lock`, và kiểm tra loại vật tư/quy đổi khi `load_booth_supplies()`.
   - Liên kết in ấn qua `print_jobs`: không tự trừ giấy khi khách thanh toán; phân biệt `printed` (đủ số bản), `partial` (in thiếu kèm lý do) và `failed` (`0` bản + mô tả lỗi), mỗi lệnh chỉ trừ giấy trên máy tối đa **1 lần** (`supplies_deducted`, `printed_copies`, `wasted_copies`); lệnh in lại (`create_reprint_job`) yêu cầu lượt chụp hợp lệ đã thanh toán còn ảnh `final` ở trạng thái `stored`. Chưa tự động trừ mực theo định mức cứng khi chưa có máy in thực tế.
   - Tách riêng kho tư liệu Media qua `media_folders`, `media_assets`, `storage_cleanup_jobs` và bucket private `media-library` (`public/api/media/download.php`), xác thực DB trước upload và xóa 2 pha (`deleting` → Storage → xóa DB), cô lập vai trò `Media` khỏi `customer-photos`.
   - Xử lý tồn đọng Phase 4: mặc định `x-upsert: false` trên `SupabaseStorageClient::uploadObject()` và khóa `pending_sha256` trên `media_files` để hai upload đồng thời không ghi đè object Storage khác nội dung.

---

## 5. Việc cần thực hiện để nghiệm thu Phase 4–5 trên dịch vụ thật

1. **Áp dụng lần lượt các migration còn thiếu trên Supabase SQL Editor:**
   - Mở Supabase Dashboard → **SQL Editor**, chạy theo đúng thứ tự những tệp chưa áp dụng: `002_phase4_photo_storage.sql` (nếu chưa chạy) → `003_phase4_hardening.sql` (nếu chưa chạy) → `004_phase5_operations.sql` (nếu chưa chạy) → `005_phase5_hardening.sql` (tuyệt đối không chạy lại `schema.sql` hay `001_phase3_services_payments.sql`).
2. **Kiểm tra & tạo Bucket Storage Private:**
   - Trong Supabase Dashboard → **Storage**, xác nhận bucket `customer-photos` vẫn đang ở chế độ **Private** (tuyệt đối không bật Public).
   - Tạo bucket mới tên chính xác `media-library` và đặt chế độ **Private** (tắt Public bucket).
3. **Kiểm tra `.env` cục bộ:** Đảm bảo `PHOTORAIN_MODE=auth`, `SUPABASE_SECRET_KEY=sb_secret_...`, và `APP_URL=https://<domain-ngrok-hoac-tunnel-hien-tai>` khớp URL công khai đang trỏ vào `public/`.
4. **Nghiệm thu thực tế Phase 4 & Phase 5:**
   - **Phase 4 (Kiosk & Gallery):** Thanh toán VNPay Sandbox → chụp 4 ảnh, ghép khung, kiểm tra upload `5/5`, quét QR mở `gallery.php?token=...` qua Ngrok, kiểm tra rút mạng & tải lại trang phục hồi từ IndexedDB, kiểm tra tab Tra cứu ảnh & cấp lại QR trên `admin.php`/`staff.php`, chạy thử `& C:\xampp\php\php.exe scripts/cleanup-expired-photos.php --dry-run`.
   - **Phase 5 (Vận hành, UC04, Kho & Media):** Trên `admin.php`/`staff.php` với các vai trò Owner/Manager/Staff/Technician/Media thật: thêm/sửa thiết bị phòng, chuyển máy sang `maintenance` và xác nhận Kiosk bị chặn tạo đơn mới (`409`); tạo phiếu sự cố UC04, thử tạo phiếu trùng (bị chặn), cho Technician tiếp nhận và đóng phiếu; nhập/xuất kho, nạp giấy vào máy, thử xuất vượt tồn (bị chặn), xác nhận kết quả in thực tế và kiểm tra giấy trên máy chỉ trừ 1 lần; upload và tải tư liệu trong `media-library` bằng tài khoản Media và xác nhận tài khoản Media bị từ chối khi vào tab Tra cứu ảnh khách.
5. **Tồn đọng từ Phase 2 (giữ nguyên nhắc nhở):** Hoàn tất biên bản kiểm thử khóa tài khoản và truy cập trái quyền giữa 2 trình duyệt trên project thật khi nghiệm thu chung.
6. Nghiệm thu Phase 6–7 trên project phát triển và hoàn tất các mục tại cơ sở trong hồ sơ Phase 8.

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

## Chuẩn bị bản thử nghiệm trên Render Free bằng Docker

- Đã bổ sung Dockerfile PHP 8.2/Apache, Blueprint Free, health check và [hướng dẫn triển khai](RENDER.md). Render phục vụ từ `public/`, dùng Supabase hiện có và VNPay Sandbox.
- Đã kiểm thử Apache/PHP cục bộ với cấu hình giả cho trang kiosk, quản lý, nhân viên, Gallery, Return URL, cookie Secure và chuyển hướng giữ query. Ba bộ unit test Phase 3–5 đã đạt.
- Chờ xác nhận build image và nghiệm thu Supabase/VNPay qua HTTPS trên tên miền Render được cấp.

## Kiểm tra chuyển máy từ Bảo trì sang Sẵn sàng

- Thẻ máy hiển thị lý do PostgreSQL từ chối mở máy theo điều kiện Phase 5. Khi lưu trạng thái thiết bị con, giao diện hướng dẫn bước mở lại phòng.
- Kiểm thử PGlite gọi cùng RPC với nút Lưu kiểm tra và đọc lại danh sách máy. Thiếu giấy thì máy vẫn ở Bảo trì, đủ điều kiện thì lưu được Sẵn sàng. Bộ kiểm thử HTTP Phase 5 cũng đạt.

## Kiosk · Chọn khung theo ảnh tham chiếu

- Đối chiếu [ảnh máy thực tế](Frame.png), bổ sung ba màn trong bước Khung ảnh gồm chọn kích thước, bố cục và mẫu. Giá lấy từ gói tại cơ sở. Mẫu đánh số thể hiện các vị trí dùng lại cùng ảnh khi số ô lớn hơn số lần chụp.
- Bản xem trước và PNG dùng chung cách ghép ảnh. Kiosk lưu bố cục và mẫu trong IndexedDB theo lượt để phục hồi sau khi tải lại.
- Đã chạy kiểm thử trình duyệt cho bản demo và kiosk dùng dịch vụ giả lập, gồm quay lại chọn khung, khôi phục giữa lượt chụp và xuất ảnh ngang.

## Kiosk · Kích thước, mẫu trắng và giá khung

- Luồng theo Frame.png gồm “Chọn khung” → “Chọn 1 khung” → “Chọn 1 frame”. Chạm kích thước để mở ngay hai mẫu trắng viền mảnh. Giá theo khung hiển thị dưới hai tiêu đề sau.
- Khung nhỏ 80.000 ₫ có 2×1 và 3×1. Khách chọn 2 hoặc 3 ảnh trong 4 ảnh đã chụp ở bước trang trí. Khung lớn 100.000 ₫ có 2×2 và 3×3. Mẫu 3×3 lặp lại 4 ảnh theo số trên mẫu.
- Cập nhật giá demo. Với cơ sở dữ liệu đã triển khai, chạy database/migrations/008_frame_prices.sql sau các migration trước để đổi bảng giá hiện hành, giữ lịch sử giá và số tiền đơn cũ.
- Đã kiểm tra tỷ lệ mẫu ở chiều rộng 390 và 1280 px, luồng thanh toán giả lập, chọn ảnh in, khôi phục phiên, xuất ảnh và chạy migration hai lần trên PGlite. Chưa áp dụng vào dịch vụ thật.

## Cài đặt Supabase bằng một tệp

- Tạo database/install.sql bằng scripts/build-install.php từ schema, RLS, seed và migration 001–008. Cài mới trong một giao dịch, chặn chạy lại nếu đã có bảng public.branches. Giữ các migration riêng để nâng cấp theo PLAN.md.
- Đã chạy tệp gộp trên PGlite với Auth và Storage mô phỏng, kiểm tra bảng nhân sự, đối soát, giá hai gói và chặn cài lại. Chưa chạy trên Supabase thật.

## Kiosk · Xác nhận kích thước và khung ngang 5 ảnh

- Chạm khung chỉ đánh dấu lựa chọn. Nhấn “Tiếp tục” để xem hai mẫu trắng. Khung lớn → 2×2 → “1 ảnh lớn + 4 ảnh nhỏ” dùng ảnh đầu bên trái và bốn ảnh tiếp theo bên phải.
- Migration 009 và database/install.sql cập nhật gói GRID_4 lên 5 lần chụp cho đơn mới. Giá giữ nguyên 100.000 ₫. Mẫu 2×2 dọc chọn 4 trong 5 ảnh, mẫu 3×3 lặp lại ảnh theo số trên ô.
- Kiểm thử Edge giả lập hai kích thước, vị trí 5 ô và quy trình chụp. PGlite xác nhận đơn khung lớn có 6 tệp gồm 5 ảnh lẻ và ảnh ghép, cài đặt mới bằng một tệp thành công. Chưa cập nhật Supabase thật.

- Màn “Chọn 1 frame” ẩn tên dưới mẫu, giữ hướng dẫn số ảnh, giá khung và nhãn cho trình đọc màn hình. Khung lớn 3×3 chỉ còn hai mẫu dọc. Mẫu ngang 1 lớn + 4 nhỏ vẫn có ở 2×2. Đã kiểm tra chuyển mẫu và quay lại trên Edge với dịch vụ giả lập.

## Phase 5 · Phòng & máy chụp

- Căn nút Lọc máy và Lọc thiết bị với các ô cùng hàng. Kiểm thử Edge xác nhận các ô và nút cao bằng nhau, thẳng hàng ở 1440 px và xếp dọc cùng chiều rộng ở 390 px.

## Phase 5 · Lệnh in ảnh

- Căn phải nút xác nhận và in lại, rút gọn tiêu đề cột. Ô số tờ đạt và hỏng bo oval, nền xanh lá và đỏ nhạt. Chọn trạng thái cạnh nút xác nhận ở dòng chưa đối chiếu. Giữ nguyên xử lý lệnh in và vật tư.
- Kiểm tra bảng in với dữ liệu mô phỏng tại 1440, 1024 và 390 px trên Edge, không gửi lệnh in thật.

## Phase 5 · Mô phỏng in tự động và xử lý ngoại lệ

- Migration 010 thay bước xác nhận từng lệnh. Đơn đã thanh toán và lưu đủ ảnh được mô phỏng in tự động khi hoàn tất lượt. Máy lỗi hoặc thiếu vật tư không chặn cấp QR. Giữ nguyên lịch sử cũ khi nâng cấp.
- Trang đơn hàng hiển thị lịch sử in, nút Báo lỗi và In lại. Các biểu mẫu chỉ mở khi cần. Báo lỗi lưu người báo và lý do, hoàn định mức cho bản chưa in, vẫn tính tờ hỏng. In lại có mã chống gửi trùng.
- Đã thử PGlite, cài mới bằng database/install.sql, Edge giả lập thanh toán, phục hồi QR, báo lỗi và in lại ở giao diện quản lý. Không chạy migration trên Supabase thật. Chưa tích hợp máy in vật lý.

## Nhận ảnh và tra cứu

- Bỏ nút tải PNG cục bộ ở màn QR kiosk, giữ tải ảnh trong Gallery. Căn lại bộ lọc Tra cứu ảnh khách, bo tròn ô chọn dùng chung và danh sách mở trên trình duyệt hỗ trợ base-select.
- Kiểm thử Edge với dữ liệu giả lập cho kiosk, QR, Gallery và quản lý. Kiểm tra bộ lọc ở 390, 1024 và 1440 px.

- Phase 7 · Đổi nhãn nhập thực thu thành “Thực thu trong ca”, bỏ ký hiệu tiền tệ trên nhãn.

## Phase 7 · Chốt ca tự động tính doanh thu và đối soát VNPay

- Migration 011 giữ số khai báo cũ, bỏ nhập thực thu khi chốt, tổng hợp các giao dịch đã thanh toán và kiểm tra lịch phân công của nhân viên. Khi có cảnh báo chưa xử lý, hiển thị chi tiết và yêu cầu giải trình.
- Quản lý và chủ cơ sở nhập tổng tiền từ báo cáo VNPay của ca đã chốt. Chỉ yêu cầu lý do nếu số tiền lệch. Kết quả lưu riêng cùng người đối soát và thời điểm, không ghi đè doanh thu đã chốt.
- Đã kiểm tra PGlite gồm nâng cấp dữ liệu cũ, phân quyền, chốt và đối soát trùng, cài mới bằng install.sql. Đã kiểm tra HTTP và Edge với dịch vụ giả lập. Chưa áp dụng trên Supabase thật.

## Theo dõi trạng thái in

- Đã bỏ thao tác chạy thủ công lệnh đang chờ và loại migration 012 khỏi bản cài mới. Có tệp gỡ hàm riêng cho cơ sở dữ liệu đã áp dụng 012. Chưa thay đổi Supabase thật.
- Giữ in tự động, báo lỗi và in lại. Kiosk đọc lại trạng thái mỗi 5 giây khi có lệnh chờ, giữ nguyên QR. Lịch sử in cập nhật mỗi 10 giây.

## Giao diện quản lý và thư viện ảnh cục bộ

- Đã bỏ khối tình trạng kết nối trên trang Tổng quan và nhãn đối chiếu tài liệu trong giao diện, thông báo và chân trang. Giữ số liệu vận hành và ca làm. Đã kiểm tra 11 trang quản lý và các thao tác quản trị bằng Edge với dữ liệu giả lập.

- Căn hàng ô nhập, bộ lọc và nút thao tác. Điều chỉnh thanh chọn cơ sở, cuộn menu khi màn hình thấp và chuyển biểu mẫu sang một cột khi thiếu chiều ngang.
- Màn hình hoàn tất lượt chụp không có nút xuất PNG cục bộ. Trang nhận ảnh vẫn cho tải ảnh ghép và từng ảnh riêng. Kiosk và thư viện tải phiên bản JavaScript theo thời điểm sửa tệp.
- Cân lại thẻ Tổng quan, bộ lọc và thẻ phòng chụp, hai bảng kho và biểu mẫu lương. Bo tròn ô chọn và danh sách mở trên trình duyệt hỗ trợ giao diện chọn tùy chỉnh.
- Theo 5 ảnh chụp ngày 15/12, đã bo viền phần kiểm tra máy, thêm khoảng đệm cho biểu mẫu thiết bị và danh mục kho. Nút gửi phiếu và lưu phân quyền đứng trước ô tích. Màn hình hẹp xếp nút trên ô tích. URL CSS có phiên bản theo thời điểm sửa tệp để hạn chế dùng lại kiểu hiển thị cũ.
- Đã kiểm tra trên Edge với dữ liệu giả lập. Lệnh `node tests/phase5-browser.cjs --layout` kiểm tra 11 trang quản lý ở 1920, 1440, 1280, 1024, 768 và 390 px, gồm vị trí nút, khoảng trống bên phải và độ bo góc ô chọn. Các bài kiểm thử trình duyệt Phase 4 và Phase 5 kiểm tra thư viện ảnh và thao tác quản trị.

## Phase 8 · Đồng bộ tài liệu QLDA theo chuẩn PTTKHT (15/12/2026)

- Đã rà soát đối chiếu với `docs/PLAN.md` và cập nhật `docs/QLDA (đã chỉnh theo PTTKHT).docx` lấy `docs/PTTKHT_Nhom12.docx` làm chuẩn (giữ nguyên `docs/PTTKHT_Nhom12.docx` và giữ nguyên sơ đồ tổ chức Hình 9 theo yêu cầu).
- Xử lý đồng bộ toàn bộ các điểm nhận xét (mục 2–9): tách rõ quyền `photo_support` của nhân viên trực ca khỏi kho tư liệu truyền thông của Media (`frame`, phông nền, sticker; đổi đầu việc `4.3.3` và hạng mục chi phí tương ứng); chuẩn hóa quyền khóa tài khoản thuộc Chủ cửa hàng và thiết lập chính sách lương trên hệ thống thuộc Quản lý (Chủ cửa hàng duyệt bảng lương); loại bỏ cấp lượt chụp thủ công và mốc "3 lần lỗi", đồng bộ luồng IPN và đối soát chốt ca QR (`R08`); làm rõ ngày phỏng vấn `05/09/2026` (nhóm phỏng vấn Uyên, Ngọc, Châu) với kế hoạch tổng hợp/xác nhận yêu cầu `2.1.1` ngày `10–13/10/2026`; bổ sung truy vết `R14–R17`, chỉnh `2.3.2` thành *Xây dựng kịch bản Use Case* và cập nhật phạm vi giao diện Chương 3; hợp nhất nhóm WBS `4.6` vào `4.5` thành 5 nhánh `4.1–4.5` khớp 5 module (`61` đầu việc lá, `77.5` ngày công); chuẩn hóa vai trò *nhân viên trực ca* và tên đề tài.
- Vẽ lại sơ đồ WBS (`image8.png`) theo cấu trúc 5 nhánh `4.1–4.5`, cập nhật nhãn trên ảnh PDM/Gantt (`image9.png`–`image15.png`), chuẩn hóa đánh số `Hình 5` và bật `updateFields` trong `word/settings.xml`.

## Phase 8 · Đóng gói SQL cho người thử nghiệm (15/12/2026)

- Tạo lại `database/install.sql` từ schema, RLS, seed và migration 001–011. Sau khi cài, truy vấn trả về DEMO và K02. README hướng dẫn tải tệp từ GitHub, chạy trên Supabase mới và cấp quyền owner cho UID thử nghiệm.
- Đã kiểm tra tạo lại tệp cho cùng SHA-256, chạy `node tests/phase5-db.cjs --install` trên PGlite, kiểm tra kết quả mẫu, câu SQL cấp quyền trong README và chặn cài lặp. Chưa chạy trên Supabase thật.

## Phase 8 · Rà soát bộ kiểm thử PhotoRain (15/12/2026)

- Đối chiếu docs/PLAN.md, mã nguồn 841cc56 và chương 5 của QLDA (cap nhat C5 C7).docx. Bổ sung 87 ca trong Test_case_Photorain_Nhom12-2.xlsx, tổng 237 ca thuộc 13 nhóm.
- Giữ lịch sử 142 Pass và 8 Fail chưa có mô tả kết quả thực tế. 87 ca mới chưa chạy. Đã kiểm tra mã duy nhất, công thức, bộ lọc, danh sách chọn và thử đổi trạng thái trên bản tạm.

## Phase 8 · Kiểm thử cục bộ ngày 15–16/12/2026

- Chạy lại tests/phase8.cjs với PHP XAMPP, Edge, Playwright và PGlite. Đạt 16/16 bộ có sẵn. Trên 87 ca bổ sung, 77 Pass, 4 Fail, 6 Blocked. Kết quả từng ca nằm ở cột J–M của Test_case_Photorain_Nhom12-2.xlsx, lọc đợt ở cột Q. Giữ nguyên 150 trạng thái gốc.
- TC_TT_024 phát sinh phiên granted dù máy bảo trì khi nhận IPN. TC_LUONG_022 thiếu thao tác xuất bảng lương. TC_TK_017 và TC_TK_018 chặn quyền đúng nhưng không tạo nhật ký khi khóa toàn hệ thống và đổi quyền hỗ trợ ảnh.
- Cần kiểm tra thêm hiệu lực URL ký, ghi ca đồng thời trên hai kết nối, tiêu chí đồng ý sử dụng ảnh, ngưỡng hiệu năng báo cáo, nghiệm thu năm vai trò và máy in thực. Chỉ dùng dịch vụ giả lập và dữ liệu thử. Không sửa logic ứng dụng.


### 16/12/2026 – Đối chiếu và kiểm thử lại các ca gốc

- Đối chiếu QLDA (cap nhat C5 C7) và hai bản PTTKHT Nhóm 12. Trong Test_case_Photorain_Nhom12-2_kiem_thu_lai.xlsx đã bỏ 25/150 ca gốc, giữ mã của 125 ca còn lại và giữ nguyên dữ liệu 87 ca bổ sung. File gốc đang bị khóa.
- Bộ phase8.cjs đạt 16/16 trên môi trường cục bộ. Đợt kiểm tra ca gốc dùng thêm PHP, PGlite và Playwright với dịch vụ giả lập. Kết quả 112 Pass, 8 Fail, 5 Blocked. Cột O đánh dấu tiêu chí điều chỉnh. Xem lý do loại và phạm vi ở sheet Giả định & lưu ý.
- Đã ghi nhận thiếu đối chiếu thực thu và thông tin biên bản, nhập kho âm bị đổi thành dương, thiếu tổng doanh thu toàn hệ thống. TC_BC_005 và TC_BC_007 đánh giá theo kỳ vọng bản gốc về trạng thái không có dữ liệu và phạm vi xem ngoài ca.
- Chưa xác minh đủ thông báo khi máy lỗi sau cấp lượt, mất phản hồi lúc chấm công và chốt ca, UAT khách tự phục vụ, sao lưu và phục hồi định kỳ. Không sửa nghiệp vụ ứng dụng.


### 16/12/2026 – Sửa chốt ca, báo cáo và nhập xuất kho

- Theo Phase 5, 7 và 8 trong PLAN.md, cập nhật TC_CHOTCA_006, 013, 015. Chốt ca lưu thực thu, người chốt, thời điểm và số giao dịch. Nếu tổng hoặc số giao dịch thay đổi thì hủy lần lưu và yêu cầu kiểm tra lại. Ghi giải trình khi lệch tiền hoặc có bất thường. Đối soát VNPay vẫn độc lập.
- TC_BC_001, 004, 005 có báo cáo tổng các cơ sở tài khoản được quản lý, bảng chi tiết theo cơ sở và thông báo khi không có giao dịch thành công. Giữ nguyên quyền xem ngoài ca ở TC_BC_007. TC_VT_008 từ chối số lượng không phải số nguyên dương ở máy chủ.
- Đã tạo database/migrations/012_revenue_controls.sql và tạo lại database/install.sql bằng scripts/build-install.php. Cập nhật README cho cài mới và nâng cấp. Không áp dụng lên Supabase thật, không chỉnh Excel.
- Kiểm tra cục bộ đạt 16/16 bộ trong tests/phase8.cjs. Kiểm tra riêng tests/phase5-db.cjs --install thành công. Đã thử cả nâng cấp từ 011, giữ biên bản cũ, hai cơ sở, quyền bị khóa, số liệu thay đổi lúc chốt, nhập kho sai và luồng giao diện bằng Playwright.


### 16/12/2026 – Chốt ca bằng một nút

- Theo yêu cầu mới thay cho bước nhập thực thu ở bản 012, nhân viên chọn ca và xác nhận chốt theo các giao dịch đã thanh toán. So với Phase 7 trong PLAN.md, bất thường vẫn hiển thị nhưng không bắt nhân viên giải trình khi chốt. Quản lý vẫn giải trình khi đối soát VNPay có chênh lệch.
- Migration 013_close_paid_transactions.sql giữ lịch sử cũ, kiểm tra lại tổng tiền và số giao dịch, chặn chốt trùng. Đã đóng gói lại database/install.sql và cập nhật README. Chưa áp dụng trên Supabase thật.
- Đã chạy đạt phase67-db.cjs, phase5-db.cjs --install, auth-session.cjs và phase5-browser.cjs. Đã kiểm tra ca 0 đồng, ca có cảnh báo, số liệu thay đổi trước khi chốt và đối soát sau chốt.


### 16/12/2026 – Thanh toán, xuất bảng lương và nhật ký quyền

- Phase 3, TC_TT_024. Khi có IPN hợp lệ, kiểm tra lại điều kiện máy trước khi cấp lượt. Nếu máy chưa sẵn sàng, lưu giao dịch đã trả và bất thường để đối soát. Kiosk hiển thị mã đơn và hướng dẫn liên hệ nhân viên, không tiếp tục thanh toán. Đã thử IPN lặp và yêu cầu thử lại sau khi máy về sẵn sàng.
- Phase 6, TC_LUONG_022. Chủ cửa hàng và quản lý xuất CSV UTF-8 theo cơ sở và tháng kết thúc kỳ, chỉ gồm lương đã duyệt. Đã kiểm tra tải trên trình duyệt, lọc kỳ và trạng thái, đối chiếu 80 giờ nhân 25.000 đ cộng 500.000 đ thành 2.500.000 đ và từ chối nhân viên.
- Phase 2, TC_TK_017 và TC_TK_018. Ghi thay đổi khóa toàn hệ thống và hỗ trợ ảnh vào operational_audit_logs. Chủ cửa hàng xem 100 thay đổi gần nhất theo cơ sở. Đã thử khóa, mở khóa, bật, tắt, thao tác lặp và quyền truy cập khác cơ sở.
- Đã tạo migration 014_payment_and_account_audit.sql, đóng gói lại database/install.sql và cập nhật README. Bộ phase8.cjs đạt 16/16, phase5-db.cjs --install đạt trên PGlite. Chỉ dùng dữ liệu giả lập cục bộ. Chưa chạy SQL trên Supabase thật và không thay đổi file Excel.


### 16/12/2026 – Đồng ý sử dụng ảnh ghép trên mạng xã hội

- Phase 4 và 5. Khách tùy chọn đồng ý tại màn hình trang trí của kiosk có xác thực. Mặc định bỏ trống và đặt lại cho mỗi lượt. Chỉ quyết định ở lần đồng bộ hoàn tất đầu tiên có hiệu lực. Bộ ảnh tồn tại trước migration 015 được giữ riêng tư.
- Tách Tư liệu thiết kế và Ảnh khách đã đồng ý trong Kho tư liệu Media. Chủ cửa hàng, quản lý và Media tại cơ sở có thể đánh dấu ảnh cho nhóm, xem và tải ảnh ghép. Không cấp quyền tra cứu bộ ảnh khách, không cung cấp ảnh lẻ và không sao chép tệp sang media-library.
- Quyền xem ảnh ghép qua Media kết thúc khi bộ ảnh hết hạn hoặc khách rút lại đồng ý qua QR còn hạn. Chặn truy cập mới ở máy chủ. Tệp đã tải và bài viết đã đăng cần xử lý riêng.
- Đã cập nhật README và database/install.sql với 015_social_photo_consent.sql. Bộ phase8.cjs đạt 16/16, phase5-db.cjs --install đạt. Đã kiểm tra lỗi mạng, phục hồi, tính riêng tư mặc định, quyền cơ sở, ảnh hết hạn, chọn và tải, rút quyền và gửi lại yêu cầu trên dữ liệu giả lập. Chưa áp dụng trên Supabase thật.

### 16/12/2026 – Chọn nhiều ảnh ghép vào thư mục Media

- Phase 5. Bỏ tab ảnh riêng. Nút Upload lên Media Library mở hộp chọn nhiều ảnh đã được khách đồng ý tại cơ sở. Nút Chọn thêm liên kết vào thư mục hiện tại. Giữ nguyên bố cục và chức năng tải tệp thiết kế.
- Migration 016 chuyển các ảnh đã đánh dấu trước đây vào nhóm chưa phân thư mục. Chặn thêm trùng, kiểm tra quyền theo cơ sở và hiệu lực đồng ý, cho phép gỡ từng liên kết. Đã cập nhật README và database/install.sql.
- Kiểm thử cục bộ đạt 16/16 bộ trong phase8.cjs và đạt phase5-db.cjs --install. Đã kiểm tra popup ở 390px, chọn nhiều ảnh, hủy, tải lại, tải ảnh và gỡ liên kết. Chưa triển khai trên Supabase thật.
