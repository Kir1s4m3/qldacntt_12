# Tiến độ PhotoRain

Ngày 11/12/2026. **Đã hoàn thành giai đoạn nền tảng và kiểm thử cục bộ.** Kế hoạch được duyệt nằm trong [PLAN.md](PLAN.md). Supabase và VNPay thật chưa được kết nối. Chưa triển khai đăng nhập, thanh toán, upload hoặc cấp lại QR.

## Công việc và quyết định kỹ thuật

| Hạng mục | Kết quả |
|---|---|
| XAMPP | Bốn URL PHP cũ tiếp tục hoạt động. Tại thư mục dự án bên dưới htdocs, .htaccess giới hạn đường dẫn công khai và tắt liệt kê thư mục. Máy chủ PHP riêng tiếp tục dùng public làm document root. |
| MVC | Điểm vào nạp bootstrap và gọi controller. Bootstrap nạp lớp theo danh sách cố định. Staff và Admin dùng chung DemoRepository. Kiosk chỉ đưa bốn nhóm cấu hình cần dùng vào JSON cho JavaScript. |
| Supabase | Lớp PHP đọc URL HTTPS và publishable key từ môi trường của tiến trình khi được gọi. Kết nối chỉ hỗ trợ đọc PostgREST, có timeout, không theo redirect. Token phiên tùy chọn được chuyển qua Authorization. Bản demo không khởi tạo kết nối. .env.example là mẫu biến, ứng dụng chưa tự nạp tệp .env. |
| Cấu hình và quy ước | .gitignore loại trừ các biến thể .env và tệp khóa. AGENTS.md ghi quy ước dự án và bảo toàn các hướng dẫn xử lý DOCX. Kế hoạch được sao chép nguyên bản, hai tệp DOCX sẵn có giữ nguyên. |

## Thiết kế dữ liệu

| Nhóm | Quan hệ và quy tắc |
|---|---|
| Cơ sở và nhân sự | branches → booths. branch_memberships liên kết auth.users với vai trò tại từng cơ sở. photo_support chỉ có thể được gán cho chủ, quản lý hoặc nhân viên trực ca. Danh mục media_assets của nhân viên tách khỏi bucket ảnh khách. |
| Đơn và thanh toán | service_orders liên kết cơ sở, máy và gói, chốt số tiền VND và số bản in. Mỗi đơn có nhiều payment_attempts. Mã tham chiếu của từng lần thử và mã giao dịch phía nhà cung cấp có ràng buộc duy nhất. photo_sessions giới hạn một lượt cho mỗi đơn. Thời điểm bắt đầu chụp độc lập với thời điểm cấp lượt và trả tiền, có chỉ mục theo cơ sở, máy. |
| Bộ ảnh | Tạo lượt đồng thời tạo một photo_collection và các vị trí media_files. Vị trí 0 là ảnh ghép. Gói tiêu chuẩn thêm bốn vị trí ảnh lẻ. Gói chỉ giao ảnh ghép có một vị trí. Chỉnh gói về sau không làm thay đổi số vị trí đã tạo. Đường dẫn object được suy ra từ bộ ảnh và vị trí. |
| Tiến độ, lưu giữ | collection_progress tính số đã lưu, số cần giao và danh sách vị trí thiếu. Trạng thái stored đòi hỏi MIME, kích thước, SHA-256 và thời điểm xác minh. Backend upload sau này chịu trách nhiệm xác minh object thật. Khi đủ lần đầu, trigger chốt hạn sau 168 giờ. Object mất có thể chuyển về missing. Phục hồi giữ nguyên hạn đầu. |
| Gallery và in | download_links chỉ giữ hash và tham chiếu đúng hạn gốc, tối đa một link chưa thu hồi mỗi bộ. audit_logs lưu người thao tác, cơ sở, bộ ảnh, mã lý do và cách xác minh. print_jobs giới hạn một lệnh in ban đầu mỗi lượt. |
| Vận hành | inventory_items và stock_movements theo dõi vật tư theo cơ sở. staff_shifts, attendance, payroll_entries và shift_closures liên kết ca, chấm công, lương và chốt ca. booth_incidents lưu sự cố của máy. |
| Quyền dữ liệu | Bật RLS cho toàn bộ bảng nghiệp vụ ngay trong transaction tạo schema. Người dùng đã đăng nhập chỉ được đọc phân công của mình và danh mục cơ sở, máy tương ứng. Các vai trò trình duyệt không được đọc trực tiếp bộ ảnh hoặc hash liên kết. Bucket customer-photos là private, với policy hạn chế cả khi có policy Storage cho phép rộng hơn. |

## Kết quả kiểm thử

| Kiểm tra | Kết quả đã quan sát |
|---|---|
| PHP | Cả 24 tệp qua kiểm tra cú pháp. tests/foundation-client.php xác nhận từ chối URL, khóa, tên bảng và định dạng token sai trước khi gửi yêu cầu mạng. |
| PostgreSQL cục bộ | tests/foundation-db.cjs chạy trên PGlite 0.6.3 trong bộ nhớ với auth/storage giả lập. Chạy schema trên DB rỗng, chạy lại RLS và seed hai lần. Tất cả bảng nghiệp vụ đều bật RLS. |
| Quy tắc ảnh | Đạt các trường hợp 4/5 thiếu final, 5/5 hoàn tất, gói 1/1, mất object được biểu diễn bằng trạng thái missing, khôi phục giữ hạn 7 ngày. DB từ chối link thứ hai còn hiệu lực, hạn link sai và lệnh in ban đầu trùng. |
| Phân quyền | Nhân viên chỉ thấy cơ sở và máy được phân công, không thể tự cấp quyền hỗ trợ ảnh. anon và authenticated bị từ chối đọc media_files, download_links và ghi ảnh khách vào Storage trực tiếp. |
| HTTP trên XAMPP | URL gốc trả 302, trang public và JavaScript trả 200, trang quản trị không hợp lệ trả 404. Yêu cầu đến .env.example, config/config.php, docs/PLAN.md và database/schema.sql trả 403. |
| Giao diện | tests/ui-smoke.cjs và tests/staff-smoke.cjs đều trả mã 0. Bao phủ luồng chụp, Gallery mẫu, vận hành, phân vai mô phỏng và bố cục di động. Không ghi nhận lỗi trình duyệt trong hai bộ test. |
| Kho mã | Hash SHA-256 của PLAN.md khớp bản được duyệt. git diff --check đạt với quy ước CRLF hiện có. Không commit hoặc push. |

Để chạy lại kiểm thử DB trên máy phát triển, cài `@electric-sql/pglite@0.6.3` trong thư mục công cụ tạm, đặt `PGLITE_MODULE` trỏ tới gói đó rồi chạy `node tests/foundation-db.cjs`. Kiểm thử lớp PHP bằng `php tests/foundation-client.php`. Hướng dẫn hai bộ kiểm thử trình duyệt nằm trong README.md.

## Phần còn mở và thao tác của chủ dự án

- Hiện tại chỉ cần xem lại kế hoạch và kết quả. Không cần tạo tài khoản dịch vụ, nhập khóa hay chạy SQL trên dịch vụ thật.
- Khi được duyệt tích hợp, dùng một dự án Supabase phát triển riêng với PostgreSQL 15 trở lên và schema Auth/Storage chuẩn. Thứ tự áp dụng là schema.sql một lần trên DB mới, tiếp theo rls.sql, rồi seed.sql nếu cần dữ liệu mẫu. Giá seed là giả định kiểm thử.
- Trước khi dùng dữ liệu thật, xác nhận ma trận quyền theo cơ sở, việc phân ca đang hiệu lực, định danh kiosk và giá gói. Admin/Staff hiện vẫn là giao diện demo dùng dữ liệu trình duyệt. Các quy tắc vận hành như chống trùng ca và chốt ca đồng thời cần kiểm tra phía máy chủ khi xây API quản trị.
- Kiểm thử hiện tại chưa bao phủ Supabase Auth/PostgREST qua mạng, ký URL trên Storage thật, hai kết nối PostgreSQL chạy đồng thời hoặc callback VNPay. Cần kiểm thử tích hợp trên môi trường phát triển ở giai đoạn tương ứng.
- Theo kế hoạch, giai đoạn Photo/Storage sẽ thực hiện hàng đợi IndexedDB, đối chiếu object, dọn ảnh hết hạn, xác minh chứng từ và thu hồi/cấp lại token cùng audit trong một transaction. Gallery hiện vẫn dùng ảnh minh họa trong demo. Các tiêu chí bàn giao ảnh thật của UC02/UC03 còn chờ giai đoạn này.
