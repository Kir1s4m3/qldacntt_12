# PhotoRain · Cài đặt để test trên Windows

Để chạy bản thử nghiệm qua HTTPS trên Render Free bằng Docker, xem [hướng dẫn triển khai Render](docs/RENDER.md).

Bản test dùng chung dự án Supabase và merchant VNPay Sandbox của chủ dự án. Người test cần Git, XAMPP với PHP 8.2 có bật cURL, đường dẫn Git và thông tin cấu hình chủ dự án gửi riêng.

## Cài cơ sở dữ liệu trên Supabase riêng

Nếu dùng chung dự án Supabase đã cấu hình, bỏ qua phần này.

Với dự án Supabase mới, chỉ cần chạy **[database/install.sql](database/install.sql)** một lần. Mở **SQL Editor** của dự án mới, tạo truy vấn, dán toàn bộ nội dung tệp rồi bấm **Run**. Tệp đã bao gồm cấu trúc bảng, phân quyền, dữ liệu mẫu và toàn bộ migration trong một giao dịch. Không chạy thêm từng tệp SQL sau đó.

Bản cài tạo cơ sở mẫu DEMO và máy K02. Tài khoản quản trị và thông tin kết nối riêng cần được cấu hình riêng cho dự án.

Nếu cơ sở dữ liệu đã có PhotoRain, chỉ áp dụng các tệp còn thiếu trong [database/migrations](database/migrations/) theo thứ tự số. Nếu đã chạy đến 010, chạy [011_shift_reconciliation.sql](database/migrations/011_shift_reconciliation.sql) rồi [012_resume_print.sql](database/migrations/012_resume_print.sql). Cập nhật ứng dụng cùng lúc vì hàm chốt ca đã bỏ tham số thực thu.

### Đối soát và chốt ca

Trong **Đối soát & chốt ca**, nhân viên mở **Ca đã kết thúc của tôi** và chọn ca làm. Hệ thống cộng các giao dịch thanh toán thành công trong khoảng đã chọn, tính từ giờ bắt đầu đến ngay trước giờ kết thúc. Kiểm tra cảnh báo, ghi giải trình nếu có bất thường chưa xử lý rồi chọn **Xác nhận chốt ca**.

Chủ cơ sở hoặc quản lý mở **Ca đã chốt**, nhập tổng tiền từ báo cáo VNPay cùng cơ sở và khoảng thời gian. Nếu số tiền khác doanh thu đã chốt, cần giải trình trước khi xác nhận đối soát. Mỗi ca lưu một kết quả đối soát riêng. Các khoản ghi nhận sau khi chốt được hiển thị riêng. Ứng dụng chưa tự tải báo cáo từ VNPay.

### In ảnh tự động trong môi trường thử nghiệm

Sau khi thanh toán và lưu đủ ảnh, kiosk tự mô phỏng in. Không có lệnh gửi ra máy in vật lý. Dữ liệu vật tư của máy trong Supabase **sẽ thay đổi** theo số bản và định mức. Mực tính theo phần trăm, làm tròn theo lệnh. Định mức mực bằng 0 thì chỉ trừ giấy. Bản demo chạy riêng trên trình duyệt không cập nhật kho máy chủ.

Nếu đơn mới vẫn **Đang chờ in** sau khi lưu đủ ảnh, kiểm tra các hàm trong SQL Editor của đúng dự án Supabase.

```sql
select to_regprocedure('public._simulate_print(uuid)') as migration_010,
       to_regprocedure('public.resume_print_job(uuid,uuid)') as migration_012;
```

Giá trị NULL cho biết hàm tương ứng đang thiếu. Kiểm tra và áp dụng các migration còn thiếu theo thứ tự, gồm [010_simulated_printing.sql](database/migrations/010_simulated_printing.sql) cho tự động in và 012 cho xử lý lệnh cũ. Không chạy lại install.sql trên dữ liệu hiện có.

Với lệnh cũ chưa in, vào **Đơn, thanh toán & in**, tìm đúng mã đơn, chọn **Xử lý lệnh → Mô phỏng in**. Đơn phải đã thanh toán, ảnh đủ và còn hạn. Lệnh thành công chuyển sang **Đã in** và chỉ trừ vật tư một lần. Kiosk đang mở đọc lại lệnh chờ mỗi 5 giây. Bảng lịch sử in cập nhật mỗi 10 giây khi đang xem và không mở hộp thoại.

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

Giữ `.env` cạnh `README.md`. Git đã bỏ qua tệp này. Các bước đăng nhập bên dưới dùng một tài khoản PhotoRain có sẵn do chủ dự án cấp.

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
