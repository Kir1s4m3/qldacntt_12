# Triển khai PhotoRain lên Render Free

Blueprint ở gốc repo tạo một Web Service chạy PHP 8.2 và Apache. Thư mục web là `public/`. Dữ liệu nghiệp vụ và ảnh dùng project Supabase của PhotoRain.

## Tạo bản thử nghiệm

1. Đẩy nhánh chứa `Dockerfile` và `render.yaml` lên Git. Trong Render Dashboard chọn **New → Blueprint**, kết nối repo và chọn nhánh đó. Kiểm tra dịch vụ `photorain` có runtime Docker và plan Free.
2. Nhập các biến trong bảng bên dưới khi Render yêu cầu, rồi chọn **Deploy Blueprint**. Khóa được nhập trực tiếp trên Dashboard. Blueprint đặt sẵn `PHOTORAIN_MODE=auth`. [Render Blueprints](https://render.com/docs/infrastructure-as-code)
3. Sau khi dịch vụ được cấp tên miền, đối chiếu `APP_URL` với URL HTTPS thực tế trên Dashboard. Nếu tên miền được cấp khác dự kiến, sửa biến trong **Environment** và triển khai lại trước khi thử Gallery hoặc VNPay.

| Biến | Giá trị |
|---|---|
| `APP_URL` | URL gốc HTTPS, ví dụ `https://ten-dich-vu.onrender.com`, bỏ dấu `/` cuối. |
| `SUPABASE_URL` | URL của project đã có schema, RLS và các migration nghiệp vụ đến 007. |
| `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SECRET_KEY` | Cặp khóa tương ứng của cùng project. Hai bucket `customer-photos` và `media-library` dùng chế độ private. |
| `VNPAY_TMN_CODE`, `VNPAY_HASH_SECRET` | Mã và khóa ký của merchant VNPay Sandbox. |

PhotoRain mặc định tạo Return URL bằng `APP_URL` + `/payment-return`. Đăng ký IPN với VNPay Sandbox tại `https://<ten-mien>/api/payment/vnpay-ipn.php`. Khi đổi miền, cập nhật cả cấu hình merchant và các URL callback đã đặt riêng. Web Service dùng cổng từ biến `PORT`, mặc định 10000. [Render Web Services](https://render.com/docs/web-services)

## Kiểm tra

Từ máy có Docker, có thể kiểm tra image bằng PowerShell trước khi đưa lên Render. Lệnh sau chỉ mở cổng loopback và cho Apache chạy trên cổng 8080 trong container.

```powershell
docker build -t photorain .
docker run --rm -p 127.0.0.1:8080:8080 -e PORT=8080 -e APP_URL=http://127.0.0.1:8080 photorain
```

Trong cửa sổ khác chạy `curl.exe -i http://127.0.0.1:8080/healthz.php`. Kết quả mong đợi là HTTP 200 và nội dung `ok`. Trên Render, mở cùng đường dẫn qua HTTPS. Health check này xác nhận Apache chạy được PHP. Để nghiệm thu tích hợp, mở `/admin` hoặc `/staff`, đăng nhập bằng tài khoản thử và kiểm tra đúng cơ sở. Khi thử một đơn Sandbox, xác nhận IPN cập nhật đơn và QR Gallery mở trên đúng tên miền.

## Giới hạn khi thử tại kiosk

Render Free ngủ sau 15 phút không có lưu lượng vào. Lần gọi kế tiếp có thể mất khoảng một phút để đánh thức dịch vụ, kể cả khi request đến từ VNPay. Mở kiosk trước lượt thử và kiểm tra trạng thái đơn sau callback. Tệp cục bộ mất khi dịch vụ ngủ, khởi động lại hoặc triển khai lại, nên phiên đăng nhập PHP của nhân viên có thể cần tạo lại. Ảnh đã đồng bộ nằm trên Supabase Storage. [Giới hạn Render Free](https://render.com/docs/free)
