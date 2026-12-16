# PhotoRain · Cài đặt để test trên Windows

Để chạy bản thử nghiệm qua HTTPS trên Render Free bằng Docker, xem [hướng dẫn triển khai Render](docs/RENDER.md).

Người test cần Git và XAMPP với PHP 8.2 có bật cURL. Bạn có thể dùng dự án Supabase thử nghiệm được cấp sẵn hoặc tự cài trên dự án mới. Để thử thanh toán, cần thêm thông tin VNPay Sandbox.

## Cài cơ sở dữ liệu trên Supabase riêng

Nếu dùng chung dự án Supabase đã cấu hình, bỏ qua phần này.

### Tải SQL từ GitHub và chạy trên Supabase

1. Trên GitHub, mở **[database/install.sql](database/install.sql)** rồi chọn **Download raw file**. Nếu đã tải mã nguồn, dùng ngay tệp trong thư mục `database`.
2. Trong **dự án Supabase mới**, mở **SQL Editor → New query**. Mở tệp vừa tải bằng trình soạn thảo văn bản, sao chép toàn bộ nội dung vào truy vấn rồi bấm **Run** một lần.
3. Kiểm tra kết quả có dòng **DEMO | K02**. Tệp đã bao gồm cấu trúc bảng, phân quyền, dữ liệu mẫu và các migration 001–016. Không chạy thêm migration hay tệp rollback trên bản cài mới.

### Tạo tài khoản chủ đầu tiên cho dự án mới

Trong **Authentication → Users**, tạo và xác nhận tài khoản test của bạn. Sao chép **User UID**, thay `UID_CUA_BAN` trong truy vấn dưới đây rồi chạy riêng trong SQL Editor của cùng dự án.

```sql
with account as (
    insert into public.employee_accounts (user_id)
    values ('UID_CUA_BAN'::uuid)
    returning user_id
)
insert into public.branch_memberships (user_id, branch_id, role, photo_support)
select account.user_id, b.id, 'owner', true
from account cross join public.branches b
where b.code = 'DEMO'
returning role;
```

Khi kết quả là `owner`, tiếp tục bước 1 với thông tin Supabase của dự án vừa tạo. Ở bước 2, đăng nhập trang quản lý bằng tài khoản này.

### Cập nhật dự án đã cài PhotoRain

Nếu cơ sở dữ liệu đã có PhotoRain, chỉ áp dụng các tệp còn thiếu trong [database/migrations](database/migrations/) theo thứ tự số. Cập nhật mã PHP cùng lúc với các migration sau.

| Đã áp dụng đến | Các tệp cần chạy theo thứ tự |
| --- | --- |
| 011 | [012_revenue_controls.sql](database/migrations/012_revenue_controls.sql), [013_close_paid_transactions.sql](database/migrations/013_close_paid_transactions.sql), [014_payment_and_account_audit.sql](database/migrations/014_payment_and_account_audit.sql), [015_social_photo_consent.sql](database/migrations/015_social_photo_consent.sql), [016_media_photo_folders.sql](database/migrations/016_media_photo_folders.sql) |
| 012_revenue_controls | [013_close_paid_transactions.sql](database/migrations/013_close_paid_transactions.sql), [014_payment_and_account_audit.sql](database/migrations/014_payment_and_account_audit.sql), [015_social_photo_consent.sql](database/migrations/015_social_photo_consent.sql), [016_media_photo_folders.sql](database/migrations/016_media_photo_folders.sql) |
| 013 | [014_payment_and_account_audit.sql](database/migrations/014_payment_and_account_audit.sql), [015_social_photo_consent.sql](database/migrations/015_social_photo_consent.sql), [016_media_photo_folders.sql](database/migrations/016_media_photo_folders.sql) |
| 014 | [015_social_photo_consent.sql](database/migrations/015_social_photo_consent.sql), [016_media_photo_folders.sql](database/migrations/016_media_photo_folders.sql) |
| 015 | [016_media_photo_folders.sql](database/migrations/016_media_photo_folders.sql) |

Tệp `012_resume_print.sql` của bản cũ khác với `012_revenue_controls.sql`. Nếu đã cài hàm in thủ công cũ và chưa gỡ, chạy [rollback_resume_print.sql](database/rollback_resume_print.sql) rồi áp dụng các migration còn thiếu ở trên.

### Đối soát và chốt ca

Trong **Đối soát & chốt ca**, nhân viên mở **Ca đã kết thúc của tôi** và chọn ca làm. Hệ thống cộng các giao dịch thanh toán thành công trong khoảng đã chọn, tính từ giờ bắt đầu đến ngay trước giờ kết thúc. Kiểm tra số liệu rồi nhấn **Xác nhận chốt ca**. Nhân viên không cần nhập tiền hoặc giải trình khi chốt. Cảnh báo giao dịch bất thường vẫn hiển thị để theo dõi. Nếu tổng tiền hoặc số giao dịch thay đổi, hệ thống từ chối lưu và tải lại báo cáo để bạn kiểm tra trước khi chốt lại.

Chủ cửa hàng và quản lý có thể chọn phạm vi **Toàn cửa hàng** rồi nhấn **Xem báo cáo**. Tổng chỉ bao gồm các cơ sở tài khoản đang được phép quản lý. Nhấn tên cơ sở để xem chi tiết trong cùng khoảng thời gian.

Chủ cơ sở hoặc quản lý mở **Ca đã chốt**, nhập tổng tiền từ báo cáo VNPay cùng cơ sở và khoảng thời gian. Nếu số tiền khác doanh thu đã chốt, cần giải trình trước khi xác nhận đối soát. Mỗi ca lưu một kết quả đối soát riêng. Các khoản ghi nhận sau khi chốt được hiển thị riêng. Ứng dụng chưa tự tải báo cáo từ VNPay.

### Ảnh khách đồng ý cho đăng lên mạng xã hội

Trong chế độ có xác thực, khách có thể tích ô đồng ý dưới lời nhắn khi xem trước ảnh ghép. Ô này mặc định bỏ trống cho mỗi lượt. Khách vẫn nhận ảnh và in như bình thường nếu bỏ qua. Hệ thống ghi nhận lựa chọn lần đầu hoàn tất đồng bộ. Ảnh cũ vẫn riêng tư.

Trong **Kho tư liệu Media**, chọn thư mục trong khung **Upload tệp tư liệu mới** rồi bấm **Upload lên Media Library**. Tích các ảnh ghép trong cửa sổ và bấm **Chọn**. Chỉ ảnh được khách đồng ý tại cơ sở đang chọn mới hiện ở đây. Có thể thêm cùng ảnh vào nhiều thư mục. **Bỏ khỏi thư mục** chỉ gỡ liên kết. Hệ thống không tự đăng bài hay sao chép ảnh gốc. Để tải tư liệu thiết kế từ máy, chọn tệp thiết kế và nhập tên như trước.

Khách mở QR nhận ảnh và bấm **Rút lại đồng ý** để chặn các lần xem và tải tiếp theo qua mục Media. Quyền truy cập cũng hết hạn cùng bộ ảnh sau 7 ngày. Trước khi đăng, hãy kiểm tra lại quyền sử dụng. Tệp đã tải và bài đăng bên ngoài cần được xử lý riêng khi khách yêu cầu gỡ.

### Xuất bảng lương theo tháng

Chủ cửa hàng hoặc quản lý vào **Ca làm & tiền lương** tại cơ sở cần xuất. Trong mục **Bảng lương**, chọn tháng kết thúc kỳ lương rồi nhấn **Xuất bảng lương đã duyệt (CSV)**. Tệp UTF-8 chỉ chứa các kỳ đã duyệt có ngày kết thúc thuộc tháng đó. Nếu Excel không tự tách cột, nhập tệp CSV với dấu phẩy làm dấu phân cách.

### Nhật ký tài khoản

Chủ cửa hàng vào **Quản lý tài khoản nhân viên** để xem 100 thay đổi gần nhất tại cơ sở. Từ migration 014, mỗi lần khóa hoặc mở khóa toàn hệ thống được ghi tại các cơ sở của nhân viên. Việc bật hoặc tắt quyền hỗ trợ ảnh được ghi tại cơ sở thay đổi. Nhật ký lưu người thực hiện, nhân viên, thời điểm và thay đổi quyền. Gửi lại cùng trạng thái không tạo dòng trùng.

### Thanh toán khi máy chuyển sang bảo trì

Nếu máy không còn sẵn sàng khi VNPay xác nhận thanh toán, hệ thống ghi nhận khoản thu và đánh dấu đơn cần đối soát. Kiosk hiển thị mã đơn để khách liên hệ nhân viên. Không tạo lượt chụp hay yêu cầu khách thanh toán lần nữa. Nhân viên kiểm tra đơn và giao dịch bất thường trước khi xử lý. Giao dịch này không tự hoàn tiền hoặc tự cấp lượt khi máy hoạt động lại.

### In ảnh tự động trong môi trường thử nghiệm

Sau khi thanh toán và lưu đủ ảnh, kiosk tự mô phỏng in. Không có lệnh gửi ra máy in vật lý. Dữ liệu vật tư của máy trong Supabase **sẽ thay đổi** theo số bản và định mức. Mực tính theo phần trăm, làm tròn theo lệnh. Định mức mực bằng 0 thì chỉ trừ giấy. Bản demo chạy riêng trên trình duyệt không cập nhật kho máy chủ.

Nếu đơn mới vẫn **Đang chờ in** sau khi lưu đủ ảnh, kiểm tra hàm mô phỏng in trong SQL Editor của đúng dự án Supabase.

```sql
select to_regprocedure('public._simulate_print(uuid)') as migration_010;
```

Giá trị NULL cho biết hàm đang thiếu. Kiểm tra và áp dụng các migration còn thiếu theo thứ tự, gồm [010_simulated_printing.sql](database/migrations/010_simulated_printing.sql) cho tự động in. Không chạy lại install.sql trên dữ liệu hiện có.

Kiosk đang mở đọc lại lệnh chờ mỗi 5 giây. Bảng lịch sử in cập nhật mỗi 10 giây khi đang xem và không mở hộp thoại.

Trong **Đơn, thanh toán & in**, chỉ dùng **Báo lỗi** khi kết quả khác với số bản yêu cầu. Nhập số bản đạt, số tờ hỏng và nguyên nhân. Ví dụ, nếu yêu cầu 3 bản, nhận 1 bản đạt và 1 tờ hỏng thì hệ thống tính vật tư cho 2 bản. Khi đã xử lý sự cố, chọn **In lại**, nhập số bản cần bù và lý do. Mỗi lệnh in lại thành công tiêu hao vật tư riêng.

Khi thêm migration, người bảo trì chạy `C:\xampp\php\php.exe scripts/build-install.php` từ thư mục gốc rồi đưa cả migration mới và `database/install.sql` lên GitHub.

## 1. Clone và tạo tệp cấu hình

Mở PowerShell trong thư mục muốn lưu mã nguồn. Dán đường dẫn Git khi được hỏi.

```powershell
$repoUrl = Read-Host 'Đường dẫn Git do chủ dự án gửi'
git clone "$repoUrl" photobooth
cd photobooth
Copy-Item .env.example .env
notepad .env
```

Trong `.env`, thay **5 giá trị bắt đầu bằng `NHAP_`** bằng thông tin tương ứng, rồi lưu tệp.

| Biến | Giá trị nhận từ chủ dự án |
|---|---|
| `SUPABASE_URL` | URL project Supabase |
| `SUPABASE_PUBLISHABLE_KEY` | Publishable key của project |
| `SUPABASE_SECRET_KEY` | Secret key phía máy chủ của cùng project |
| `VNPAY_TMN_CODE` | Mã merchant Sandbox |
| `VNPAY_HASH_SECRET` | Khóa ký của merchant Sandbox |

Giữ `.env` cạnh `README.md`. Git đã bỏ qua tệp này. Nếu dùng dự án chung, đăng nhập bằng tài khoản PhotoRain do chủ dự án cấp.

## 2. Chạy và kiểm tra đăng nhập

Từ thư mục vừa clone, chạy lệnh sau. Nếu XAMPP cài ở vị trí khác, thay đường dẫn đến `php.exe`.

```powershell
& 'C:\xampp\php\php.exe' -S 127.0.0.1:8088 -t public scripts/local-router.php
```

Giữ cửa sổ PowerShell mở. Vào [trang quản lý](http://127.0.0.1:8088/admin) hoặc [trang nhân viên](http://127.0.0.1:8088/staff) theo tài khoản được cấp. **Cài đặt đạt bước đầu khi đăng nhập thành công và thấy đúng cơ sở được phân công.** Nhấn Ctrl+C trong PowerShell để dừng máy chủ sau khi test.

## 3. Khi được giao test kiosk và thanh toán

1. Mở [Kiosk](http://127.0.0.1:8088/). Nếu trình duyệt yêu cầu ghép máy, nhập mã kích hoạt do chủ dự án cấp cho máy test. Owner hoặc Manager lấy mã tại **Phòng & máy chụp → Cấp mã Kiosk**.
2. Để thử thanh toán và quét QR trên điện thoại, dùng địa chỉ HTTPS công khai mà chủ dự án đã trỏ tới máy chủ test. Trong `.env`, đặt `APP_URL` thành địa chỉ đó, `VNPAY_RETURN_URL` thành địa chỉ đó nối với `/payment-return`, và `VNPAY_IPN_URL` thành địa chỉ đó nối với `/api/payment/vnpay-ipn.php`. Chủ dự án cấu hình cùng IPN URL trên merchant Sandbox.
3. Tạo đơn trên máy test và thanh toán qua VNPay Sandbox. Kiểm tra kiosk tự chuyển sang bước chụp sau khi nhận xác nhận thanh toán. Báo lại bước đã đến và lỗi hiển thị nếu có. Giữ các khóa trong tệp cấu hình riêng trên máy.

Bộ kiểm thử tự động và tiêu chí nghiệm thu đầy đủ nằm trong [hồ sơ Phase 8](docs/PHASE8.md).
