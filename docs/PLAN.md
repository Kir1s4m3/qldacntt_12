# PhotoRain — Kế hoạch tổng thể 8 Phase và các quyết định đã thống nhất

## Lộ trình tổng thể 8 Phase

| Phase | Tên giai đoạn | Phạm vi chính |
|---|---|---|
| **Phase 1** | Nền tảng | Chuẩn hóa kiến trúc MVC PHP thuần, tách Controller/Model/View/Service, thiết kế schema ban đầu (21 bảng nghiệp vụ), bảo vệ thư mục XAMPP qua `.htaccess`, `.env.example`, `AGENTS.md` và bộ kiểm thử giao diện cục bộ. |
| **Phase 2** | Database, Authentication và Authorization | Kết nối Supabase PostgreSQL & Auth, `SupabaseClient` (publishable key + JWT), PHP Session phía máy chủ, làm mới access token, CSRF, RBAC 5 vai trò (`owner`, `manager`, `staff`, `technician`, `media`) theo phạm vi cơ sở, khóa quyền cơ sở/toàn hệ thống, RLS và các RPC quản trị tài khoản. |
| **Phase 3** | Dịch vụ và thanh toán | Danh mục sắc ảnh, gói khung ảnh và bảng giá hiệu lực từ backend; snapshot giá và lựa chọn vào đơn; định danh Kiosk bằng token SHA-256 + cookie `HttpOnly` và kiểm tra trạng thái máy; tích hợp VNPay Sandbox (tạo URL HMAC-SHA512 múi giờ GMT+7, IPN xác nhận phía máy chủ, Return URL chỉ đọc, chống xử lý trùng, ghi nhận bất thường đối soát); cấp đúng 1 lượt chụp (`photo_sessions`) cùng 1 bộ ảnh (`photo_collections`) và các vị trí `media_files` nguyên tử; tích hợp giao diện Kiosk và Admin/Staff chế độ `auth`. |
| **Phase 4** | Photobooth và Storage | Chụp ảnh thật, lưu tạm IndexedDB, upload lên bucket private `customer-photos` trên Supabase Storage, kiểm tra đối chiếu tệp và phục hồi khi mất mạng (UC02), tra cứu và cấp lại QR/Signed URL ngắn hạn có audit (UC03). |
| **Phase 5** | Quản lý vận hành | Kết nối backend cho quản lý cơ sở, phòng chụp, thiết bị, tồn kho vật tư/phụ kiện (`inventory_items`, `stock_movements`), ngưỡng tồn/hư hỏng và kho tư liệu Media (`media_assets`). |
| **Phase 6** | Quản lý nhân sự | Phân ca làm việc (`staff_shifts`), chống trùng ca toàn hệ thống, chấm công (`attendance`), chính sách lương/KPI và duyệt bảng lương (`payroll_entries`). |
| **Phase 7** | Quản lý tài chính | Chốt ca theo giao dịch đã thanh toán, chống chốt trùng và yêu cầu giải trình khi có bất thường. Quản lý hoặc chủ cơ sở đối soát VNPay riêng với số đã chốt và giải trình khoản lệch. |
| **Phase 8** | Hoàn thiện | Tích hợp đầu cuối, kiểm thử bảo mật và tải thực tế, rà soát UI/UX, cập nhật hoàn chỉnh tài liệu PTTKHT/QLDA cuối kỳ và bàn giao. |

### Triển khai Phase 6 và 7

Migration 006 bổ sung hồ sơ, lịch sử phân công từ thời điểm nâng cấp, phân ca, chấm công, chính sách lương/KPI theo nhân viên và xét duyệt lương. Quản lý gửi duyệt, chủ cửa hàng duyệt hoặc trả lại kèm lý do. Nhân viên xem lương cá nhân đã duyệt. Kiểm tra trùng ca theo nhân viên trên mọi cơ sở.

Khi phân ca, chủ cửa hàng hoặc quản lý chọn nhân viên, ngày làm và ca sáng (08:00–14:00) hoặc ca chiều (14:00–22:00) theo giờ Việt Nam. Ứng dụng lấy giờ từ `ShiftSchedule::SLOTS` và gửi hai mốc thời gian cho `schedule_shift`. Hai ca liền nhau được phép. Giờ chấm công thực tế vẫn ghi riêng.

Migration 007 tổng hợp các lần thanh toán thành công theo thời điểm trả tiền trong khoảng từ đầu ca đến trước cuối ca. Khi chốt, lưu từng giao dịch, số thực thu, người xác nhận và giải trình chênh lệch. Khoản thu ghi nhận muộn được hiển thị khi xem lại báo cáo. Nhân viên trực ca chỉ chốt đúng ca của mình. Chủ và quản lý chốt trong cơ sở được phân công.

## Nguyên tắc kiến trúc và bảo mật xuyên suốt

- Giữ nguyên stack PHP thuần (MVC), HTML/CSS/JS ES Modules, Supabase PostgreSQL/Auth/Storage, VNPay Sandbox và XAMPP.
- Không đọc, in, ghi log hoặc commit tệp `.env` thật hay khóa bí mật.
- Sử dụng `SUPABASE_PUBLISHABLE_KEY` + user JWT cho toàn bộ luồng Auth/RBAC nhân viên; chỉ dùng `SUPABASE_SECRET_KEY` trong `SupabaseServiceClient` giới hạn allowlist RPC cho luồng Kiosk và VNPay IPN (không dùng `service_role` cho mọi request).
- Mọi thay đổi CSDL từ Phase 3 trở đi dùng migration SQL tăng dần trong `database/migrations/`, không `DROP` hoặc chạy lại `schema.sql` trên DB đang hoạt động.
- Các phân hệ chưa nối backend không được hiển thị dữ liệu giả gây hiểu nhầm là đã hoạt động thật.

---

## Giai đoạn 2 · Database, Authentication và Authorization (đã chốt)

Áp dụng schema, RLS và dữ liệu thử nghiệm trên project riêng. Supabase Auth quản lý danh tính và mật khẩu. PHP quản lý phiên phía máy chủ. Quyền được kiểm tra theo phân công tại cơ sở cho từng yêu cầu. Chủ quản lý phân công và khóa tài khoản. Quản lý xem dữ liệu cơ sở. Nhân viên xem ca cá nhân, kỹ thuật viên xem sự cố, Media xem tư liệu của cơ sở. Phân quyền ảnh khách tiếp tục theo UC03. Nghiệm thu cục bộ và nghiệm thu trên project thật được ghi riêng trong `docs/PROGRESS.md`.

## Giai đoạn 3 · Dịch vụ, Định danh Kiosk và Thanh toán VNPay Sandbox

1. **Danh mục & Giá (`camera_filters`, `packages`, `package_prices`):**
   - Sắc ảnh: `classic`, `mono`, `film`.
   - Gói tiêu chuẩn: `STRIP_4` (**Khung nhỏ**, 80.000 đ sau migration 008, gồm 2 bản in) và `GRID_4` (**Khung lớn**, 100.000 đ, gồm 2 bản in); thêm mỗi bản in 20.000 đ, tối đa 8 bản, khung nhỏ chụp 4 ảnh, khung lớn chụp 5 ảnh sau migration 009. Các gói mẫu cũ (`DEMO_STANDARD`, `DEMO_FINAL`) được giữ nguyên bản ghi và chuyển `is_active = false`.
   - Backend là nguồn xác định giá duy nhất; `service_orders` lưu snapshot gói, bộ lọc và giá tại thời điểm tạo đơn.
2. **Định danh Kiosk (`kiosk_tokens`, `booths.operational_status`):**
   - Chủ/Quản lý cấp mã kích hoạt một lần từ Admin; CSDL chỉ lưu SHA-256 (`kiosk_tokens`), trình duyệt Kiosk lưu token trong cookie `HttpOnly` (`photorain_kiosk`). Không tin `booth_id` do frontend gửi.
   - Chặn tạo đơn khi máy ở trạng thái `maintenance`/`disabled` hoặc đang có `photo_sessions` ở trạng thái `granted`/`capturing`. Cô lập dữ liệu đơn/lượt theo từng máy.
3. **Thanh toán VNPay Sandbox & Cấp lượt nguyên tử (`process_vnpay_ipn`):**
   - Tạo URL thanh toán chuẩn VNPay 2.1.0 (HMAC-SHA512, múi giờ `Asia/Ho_Chi_Minh`, bắt buộc có `vnp_ExpireDate`). QR bước 4 là QR dẫn tới trang thanh toán VNPay Sandbox (không gắn nhãn VietQR chuyển khoản trực tiếp).
   - **IPN (`public/api/payment/vnpay-ipn.php`)** là nguồn xác nhận phía máy chủ duy nhất; **Return URL (`public/payment-return.php`)** chỉ đọc trạng thái để hiển thị kết quả trên điện thoại khách.
   - RPC `process_vnpay_ipn` khóa `payment_attempts` và `service_orders` (`FOR UPDATE`), xử lý idempotent (`02`), từ chối sai số tiền (`04`), từ chối sai chữ ký/TMN (`97`), chống ghi đè giao dịch đã `paid` bằng callback lỗi đến muộn, ghi nhận `payment_anomalies` để đối soát (kể cả thanh toán muộn sau hết hạn hoặc hai lần thử cùng thành công trên một đơn), không tự động hoàn tiền và bảo đảm tối đa một `photo_session` cho mỗi đơn.

---

## Giai đoạn 4 · Kế hoạch tích hợp xử lý thiếu ảnh và cấp lại QR (giữ nguyên cho Phase 4)

### 1. Quy tắc bàn giao ảnh

- Giữ tám Use Case hiện có. Bổ sung **lỗi lưu và đồng bộ** vào UC02, **tra cứu, xử lý QR lỗi và cấp lại liên kết** vào UC03. Dùng màn hình Staff/Admin hiện có theo quyền.
- Khách nhận 1 ảnh ghép và 4 ảnh lẻ với khung nhỏ hoặc 5 ảnh lẻ với khung lớn. Số bản **in** không làm thay đổi số tệp điện tử. Các ảnh lẻ là ảnh khách đang được phép tải trên Gallery, không mặc định thu thêm ảnh webcam thô.
- Khi tạo lượt, backend chốt danh sách ảnh được nhận theo gói. Nếu sau này có gói chỉ giao ảnh ghép, bộ ảnh đó hoàn tất ở **1/1**. Bản chụp trung gian của gói này chỉ giữ tạm để ghép và phục hồi.
- Giữ các tệp khách được nhận trong bucket private `customer-photos` **7 ngày kể từ lúc bộ ảnh lần đầu đủ tệp**. Cấp lại QR không gia hạn. Bộ ảnh chưa hoàn tất được đưa vào danh sách cần xử lý, không tự đánh dấu đã giao.

### 2. UC02 — gián đoạn lúc chụp hoặc upload

1. Khi backend cấp lượt, tạo hoặc lấy lại đúng một `photo_collection` cho `photo_session`. Dùng `media_files` để ghi trước các vị trí cần giao, ví dụ `shot_1` đến `shot_4` và `final`. Mỗi cặp **bộ ảnh–vị trí** là duy nhất. Nhờ vậy backend biết thiếu `shot_3` kể cả khi kiosk chưa từng upload được tệp đó.
2. Sau mỗi lần chụp, kiosk ghi ảnh dạng Blob vào **IndexedDB** cùng mã lượt, vị trí và dữ liệu cần để tiếp tục ghép. Chỉ báo đã giữ được ảnh khi giao dịch ghi cục bộ hoàn tất. Nếu hết dung lượng hoặc không ghi được, dừng bước tiếp theo và báo nhân viên ngay. Dùng hồ sơ trình duyệt riêng cho kiosk, giới hạn truy cập máy và bật mã hóa ổ đĩa khi triển khai tại cửa hàng.
3. Mỗi tệp upload theo vị trí cố định. Backend kiểm tra quyền của kiosk, loại, dung lượng và nội dung tệp, rồi xác nhận object đã lưu trước khi đánh dấu vị trí `stored`. Nếu Storage đã nhận ảnh nhưng kiosk mất phản hồi, lần thử lại đối chiếu object và metadata hiện có. Retry không tạo thêm ảnh, bộ ảnh, lượt chụp hoặc lệnh in.
4. Khi tải lại trang hoặc mở lại ứng dụng, **chính kiosk đã chụp** đối chiếu hàng đợi cục bộ với backend rồi tiếp tục từ vị trí còn thiếu. Giữ cả những ảnh nguồn còn cần để dựng lại ảnh ghép. Chỉ dọn bản tạm sau khi backend xác nhận đủ bộ và kiosk không còn cần ảnh nguồn. Khách tiếp theo không được xem hoặc tiếp quản phiên khôi phục của khách trước.
5. Nhân viên nhìn thấy trạng thái như **“Đã lưu 4/5 · thiếu ảnh ghép · chờ kiosk K02 đồng bộ”**. Kiosk K02 có thể thử lại ngay khi có mạng. Máy quản lý có thể xem tình trạng nhưng không thể phục hồi tệp chỉ tồn tại trên K02. Nếu ổ đĩa hỏng hoặc dữ liệu trình duyệt đã bị xóa trước upload, ghi rõ **“không còn bản tạm để phục hồi”** và chuyển xử lý sự cố hiện có.

### 3. UC03 — khách không quét được QR hoặc Gallery thiếu ảnh

- **Tra cứu.** Thêm chức năng “Tra cứu bộ ảnh khách” trong giao diện nhân viên. Cho tìm chính xác theo mã đơn, mã giao dịch của từng lần thanh toán hoặc mã lượt chụp. Khi khách không có mã, cho lọc theo cơ sở, máy, ngày và khoảng **thời gian chụp** theo giờ cửa hàng. Dùng thời điểm chụp của `photo_sessions`, tách biệt với thời điểm trả tiền và upload.
- **Phân quyền.** Chủ cửa hàng, quản lý và nhân viên trực ca được giao quyền hỗ trợ ảnh trong phạm vi cơ sở. Kiểm tra tại backend cho cả tra cứu, xem chi tiết và cấp lại. Quyền dùng kho Media hoặc sửa máy không tự cấp quyền xem ảnh khách. Kết quả tìm kiếm ban đầu chỉ hiện mã, máy, thời gian, số tệp và trạng thái.
- **Xác minh khách.** Cơ sở, máy và thời gian giúp **tìm ứng viên**, chưa đủ để giao ảnh. Trước khi cấp lại, nhân viên phải đối chiếu chứng từ do khách xuất trình, chẳng hạn chi tiết thanh toán trên điện thoại khớp mã giao dịch, số tiền và đơn. Không yêu cầu khách có tài khoản. Nếu chưa phân biệt được hai đơn, dừng cấp lại và chuyển quản lý xác minh.
- **Phân biệt lỗi QR và lỗi ảnh.** Nếu bộ ảnh đủ nhưng camera điện thoại không đọc QR, nhân viên có thể hiển thị QR mới hoặc cung cấp đường dẫn tương ứng. Nếu bộ ảnh thiếu, mở luồng khôi phục UC02. Việc tạo QR khác không làm tăng số ảnh đã lưu. Nếu phát hiện object mất sau khi từng xác nhận đủ, cập nhật trạng thái thiếu và thử phục hồi khi còn nguồn.
- **Cấp lại có truy vết.** Trong cùng transaction, backend thu hồi liên kết Gallery cũ, tạo token ngẫu nhiên mới, lưu hash vào `download_links` và ghi `audit_logs` với nhân viên, cơ sở, bộ ảnh, lý do, cách xác minh và thời điểm. Nhật ký không chứa token, Signed URL hay ảnh chụp chứng từ. Liên kết mới giữ hạn gốc. Signed URL đã phát trước khi thu hồi có thể còn hiệu lực đến hết TTL ngắn của nó.
- **Gallery trên điện thoại.** Backend kiểm tra token, hạn, trạng thái thu hồi và quyền nhận từng tệp trước khi cấp Signed URL. Gallery chỉ hiển thị ảnh thuộc bộ đó. Khi có lỗi, hiển thị trạng thái thực cùng hướng dẫn liên hệ cửa hàng. Loại bỏ cơ chế lấy ảnh mẫu thay thế trong luồng khách hàng.

### 4. Dữ liệu, API và phạm vi thay đổi (Phase 4)

| Thành phần hiện có trong thiết kế | Phần bổ sung |
|---|---|
| `photo_sessions` và `service_orders` | Dùng quan hệ lượt → đơn → cơ sở/máy và đơn → các lần thanh toán để tra cứu. Index thời điểm chụp theo cơ sở/máy và mã tham chiếu thanh toán. |
| `photo_collections` | Theo dõi đang đồng bộ, đủ ảnh hoặc cần xử lý, thời điểm đủ ảnh lần đầu và hạn nhận. |
| `media_files` | Mỗi vị trí có loại ảnh, thứ tự, trạng thái lưu, bucket/path và thông tin kiểm tra tệp. Tính **đã lưu/cần giao** từ các vị trí thuộc quyền nhận của khách. |
| `download_links` và `audit_logs` đã có trong kế hoạch | Lưu hash, hạn, thời điểm thu hồi và sự kiện cấp lại. |
| API kiosk, Staff và Gallery | Bổ sung đọc tiến độ, upload lại từng vị trí, tra cứu có phân trang, xem chi tiết và cấp lại liên kết. Giữ riêng quyền của kiosk, quyền hỗ trợ của nhân viên và token của khách. |
| Phần còn lại của PhotoRain | Giữ lộ trình bảo vệ XAMPP → schema/RLS → Auth/RBAC → VNPay → chụp và nhận ảnh → quản trị → tích hợp và bàn giao. Triển khai thay đổi này trong giai đoạn Photo/Storage sau khi có định danh kiosk và lượt hợp lệ. |

### 5. Tiêu chí nghiệm thu bổ sung (Phase 4)

| Tình huống tại cửa hàng | Kết quả phải quan sát được |
|---|---|
| Kiosk tải lại sau ảnh thứ hai | Khôi phục đúng hai ảnh đã ghi cục bộ, tiếp tục đúng lượt và không yêu cầu trả tiền lại. |
| Trong gói 5 tệp, một ảnh upload lỗi | Staff thấy đúng **4/5** và vị trí thiếu. Sau retry chuyển **5/5**; DB và Storage chỉ có một tệp hợp lệ cho mỗi vị trí. |
| Storage nhận tệp nhưng kiosk mất phản hồi, hoặc nhân viên nhấn thử lại hai lần | Hội tụ về cùng một bộ ảnh hoàn tất và tối đa một lệnh in ban đầu. |
| Hai khách chụp gần nhau trên cùng máy | Tìm theo thời gian trả về hai ứng viên. Nhân viên đối chiếu chứng từ trước khi cấp lại đúng bộ. Nhân viên ngoài cơ sở bị từ chối cả khi biết mã lượt. |
| QR hỏng nhưng bộ ảnh đủ | Khách nhận đường dẫn mới, mở trên điện thoại khác và tải đúng các ảnh được hưởng. Token Gallery cũ bị thu hồi, hạn gốc được giữ và nhật ký xác định được người cấp lại. |
| Bộ ảnh hết hạn, mất object hoặc mất hẳn bản tạm | Hệ thống phân biệt được ba tình huống, không báo đủ ảnh sai và không dùng ảnh mẫu để lấp chỗ thiếu. |
| Gói chỉ giao ảnh ghép | Gallery hoàn tất ở **1/1**. Khách không thể lấy bốn ảnh trung gian bằng cách gọi API trực tiếp. |

### 6. Kiến trúc triển khai kỹ thuật Phase 4 (`002_phase4_photo_storage.sql` & `003_phase4_hardening.sql`)

1. **Migration tăng dần (`002_phase4_photo_storage.sql` + `003_phase4_hardening.sql`):** Bổ sung trạng thái `syncing` cho `photo_sessions`, cột trang trí/tạm lưu trên `photo_collections`, `branch_memberships.photo_support` (`boolean`, `owner`/`manager` có sẵn quyền hỗ trợ ảnh, `staff` chỉ xem khi Owner bật quyền, `media`/`technician` mặc định bị chặn), mở rộng `audit_logs` và index tra cứu UC03. Phần hardening `003` khóa đồng bộ giữa cleanup và upload (`for update`), chặn upload/confirm/phục hồi sau khi hết hạn hoặc đã cleanup, chống ghi đè ảnh đã `stored` khác SHA-256, bắt buộc khớp SHA-256 khi khôi phục ảnh `missing`, và hỗ trợ phục hồi QR có giới hạn khi mất phản hồi `finalize`.
2. **Storage private (`SupabaseStorageClient`, `PhotoValidator`, `PhotoSyncController`):** Bucket `customer-photos` giữ chế độ private tuyệt đối; toàn bộ thao tác upload, `verifyObjectIntegrity` (kiểm tra tồn tại, MIME, kích thước byte và SHA-256 thật của object), `createSignedUrl` và xóa vật thể hết hạn (`scripts/cleanup-expired-photos.php`) đi qua khóa `sb_secret_*` trên header `apikey` ở phía máy chủ PHP, không lộ ra frontend.
3. **Kiosk offline-first (`public/assets/js/kiosk-idb.js`, `kiosk.js`):** Ở chế độ `auth`, Kiosk dùng webcam thật (không fallback ảnh mẫu), lưu Blob từng ảnh vào IndexedDB trước khi tiếp tục, hỗ trợ phục hồi khi tải lại trang hoặc mất mạng, kiểm tra `response.ok` và JSON thành công trước khi giải phóng máy bằng `#handoff-sync-btn`, và phục hồi QR an toàn nếu mất phản hồi `finalize`.
4. **Gallery & bảo vệ Ngrok (`GalleryController`, `GalleryApiController`, `ServerSettings`):** Link Gallery tạo theo `APP_URL`, hiển thị trạng thái thực (`invalid`, `revoked`, `expired`, `incomplete`, `missing_storage`), không dùng ảnh mẫu; `ServerSettings::isDirectLocalRequest()` chặn chế độ `demo` khi đi qua reverse proxy hoặc Ngrok.

---

## Giai đoạn 5 · Kế hoạch triển khai Vận hành, Kho & Tư liệu Media (`004_phase5_operations.sql` & `005_phase5_hardening.sql`)

### 1. Mục tiêu và nguyên tắc kế thừa

- Kế thừa toàn bộ Phase 1–4 trên nhánh `phase5` (PHP thuần MVC, Supabase Auth/PostgreSQL/RLS/Storage, định danh Kiosk `HttpOnly`, RBAC 5 vai trò theo cơ sở).
- Không triển khai trước Phase 6 (phân ca, chấm công, KPI, lương) và Phase 7 (doanh thu, đối soát, chốt ca). Các tab tương ứng trong `access.php` giữ nhãn chưa kết nối backend đầy đủ.
- Không sửa trực tiếp hai tệp DOCX (`PTTKHT`, `QLDA`); mọi điểm khác biệt hoặc tinh giản hợp lý so với PTTKHT được ghi nhận trong mục thay đổi nghiệp vụ của `docs/PROGRESS.md`.

### 2. Kiến trúc triển khai Phase 5

1. **Cơ sở, phòng & thiết bị (`branches`, `booths`, `booth_devices`, `device_maintenance_logs`):**
   - Owner quản lý thêm/cập nhật cơ sở (`branches`); Owner/Manager quản lý phòng chụp/máy (`booths`, máy mới khởi tạo ở `maintenance`), thiết bị gắn phòng (`booth_devices`: `camera`, `printer`, `lighting`, `screen`, `other`, trạng thái `ready`/`maintenance`/`faulty`/`retired`), giấy/mực nạp trên máy (`paper_remaining`, `ink_remaining_percent`, `min_paper_required`, `min_ink_required`) và lịch sử `device_maintenance_logs`.
   - `_evaluate_booth_readiness()` kiểm tra đồng nhất `branches.operating_status = 'active'`, `booths.operational_status = 'ready'`, không có sự cố `high`/`critical` đang mở, có đủ ít nhất một `camera` và một `printer` ở trạng thái `ready` (không thiếu hoặc `retired`) và đủ giấy/mực tối thiểu tại các RPC tạo đơn (`kiosk_create_order`), thanh toán lại đơn chưa trả (`kiosk_retry_payment`), IPN (`process_vnpay_ipn`, luôn bảo toàn đơn/lượt đã trả và gắn cờ đối soát nếu máy gặp sự cố giữa chừng) cũng như chuyển máy về `ready`.
2. **Quy trình sự cố UC04 (`booth_incidents`):**
   - Khớp quy trình `open` (nhân viên báo) → `in_progress`/`escalated` (kỹ thuật viên/quản lý tiếp nhận) → `resolved` (đóng kèm ghi chú kết quả xử lý `resolution_note` và kiểm tra `_evaluate_booth_readiness()`, không tự mở lại thiết bị `retired`).
   - Chặn tạo phiếu trùng trên cùng máy/thiết bị khi đang có phiếu `open`/`in_progress`/`escalated`; phân tách rõ `opened_by`, `assigned_to`, `resolved_by`; hỗ trợ gắn `order_id` nếu ảnh hưởng giao dịch.
3. **Kho vật tư & phụ kiện (`inventory_items`, `branch_inventories`, `stock_movements`, `accessory_units`):**
   - Phân biệt danh mục dùng chung toàn hệ thống (`upsert_inventory_item` chỉ dành cho `owner`, gồm `supply_kind` và `booth_units_per_stock_unit`) với cấu hình tồn/định mức tại từng cơ sở (`upsert_branch_inventory_config` cho `owner`/`manager`) và lượng giấy/mực đang nạp trong từng máy (`booths`).
   - Kiểm soát chặt dấu biến động (`receipt > 0`, `usage < 0`, `damaged` trừ tồn sử dụng tương ứng `delta = -damaged_delta`), chỉ cho `staff` ghi nhận `usage`/`damaged` (cấm `stocktake`/`receipt`/`adjustment`), khóa dòng `FOR UPDATE`, bảo vệ `stock_movements` bất biến và gắn `idempotency_key` theo `(branch_id, idempotency_key)` + `pg_advisory_xact_lock` + `request_fingerprint`.
   - `load_booth_supplies()` đối chiếu đúng `supply_kind` (`paper`/`ink`), tỷ lệ quy đổi hợp lý và idempotency key chống nạp trùng khi retry.
4. **Liên kết vật tư in (`print_jobs`):**
   - Từ migration 010, chỉ mô phỏng in khi đơn đã thanh toán và bộ ảnh hoàn tất. Mỗi lượt có tối đa một lệnh đầu tiên. Máy sẵn sàng và đủ vật tư thì ghi `printed` và trừ theo định mức đúng một lần. Nếu máy không sẵn sàng hoặc thiếu vật tư, ghi `failed`, giữ nguyên vật tư và vẫn cấp QR ảnh.
   - Kiosk và lịch sử in tự đọc lại trạng thái. Không chạy lại các lệnh cũ khi nâng cấp.
   - Nhân viên dùng `report_print_issue` để báo in thiếu hoặc hỏng kèm lý do. Chỉ hoàn vật tư cho bản chưa in. `request_reprint` kiểm tra quyền, đơn đã thanh toán và ảnh thành phẩm còn hạn, yêu cầu lý do, chống tạo lệnh lặp bằng mã yêu cầu. Chưa kết nối máy in vật lý.
5. **Kho tư liệu Media riêng (`media_folders`, `media_assets`, `storage_cleanup_jobs`, bucket private `media-library`):**
   - Tách hoàn toàn bucket `media-library` (private) khỏi `customer-photos`.
   - `MediaAssetValidator` kiểm tra MIME thật bằng `finfo`, khớp phần mở rộng và chữ ký nhị phân (JPG/PNG/WebP/PDF/MP4, tối đa 25 MiB). Upload kiểm tra DB trước (`prepare_media_asset_upload`), xóa đồng bộ 2 pha (`begin_delete_media_asset` → `deleting` → Storage delete → `finalize_delete_media_asset`) và ghi `storage_cleanup_jobs` khi hoàn tác/xóa Storage gặp lỗi.
   - Phân quyền chặt: `owner`, `manager`, `media` quản lý thư mục/tư liệu trong cơ sở được phân công; `media` bị chặn tuyệt đối khỏi tra cứu/tải ảnh khách (`customer-photos`); `technician`/`staff` bị chặn khỏi kho tư liệu Media.
6. **Xử lý tồn đọng Phase 4 – upload đồng thời (`004_phase5_operations.sql` + `SupabaseStorageClient` + `PhotoSyncController`):**
   - `SupabaseStorageClient::uploadObject()` mặc định `x-upsert: false` để không ghi đè object khác nội dung khi hai request đồng thời chạy.
   - `media_files` bổ sung `pending_sha256` & `pending_claimed_at` với khóa `FOR UPDATE` trong `kiosk_prepare_upload_slot()`, từ chối `409` nếu slot đang được hash khác giữ chỗ hoặc object Storage đã tồn tại.
