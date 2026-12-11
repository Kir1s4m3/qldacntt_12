# PhotoRain · Cài đặt để test trên Windows

Để chạy bản thử nghiệm qua HTTPS trên Render Free bằng Docker, xem [hướng dẫn triển khai Render](docs/RENDER.md).

Bản test dùng chung dự án Supabase và merchant VNPay Sandbox của chủ dự án. Người test cần Git, XAMPP với PHP 8.2 có bật cURL, đường dẫn Git và thông tin cấu hình chủ dự án gửi riêng.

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
