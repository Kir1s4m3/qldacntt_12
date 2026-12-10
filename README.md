# Photo Rain — giao diện hệ thống Photobooth

Bản UI bằng **PHP thuần + HTML/CSS + JavaScript ES Modules**, chưa dùng cơ sở dữ liệu. Gồm giao diện máy Photobooth, trang nhận ảnh và website quản lý hai cơ sở.

## Kích hoạt Database và Auth trên project PhotoRain mới

1. Trong Dashboard, chọn project phát triển PhotoRain → SQL Editor → New query. Chạy toàn bộ `database/schema.sql` một lần trên DB mới. Sau khi thành công, chạy `database/rls.sql` rồi `database/seed.sql` trong hai truy vấn riêng. Seed tạo cơ sở DEMO dùng cho nghiệm thu. Nếu có lỗi, dừng tại tệp đó và ghi lại mã lỗi.
2. Trong Authentication, bật phương thức Email/password và tắt **Allow new users to sign up** cho hệ thống nội bộ. Vào Users → Add user → Create new user để tạo tài khoản chủ thử nghiệm có email đã xác nhận. Sao chép User UID của tài khoản.
3. Trong SQL Editor, thay placeholder bên dưới bằng UID vừa tạo và chạy. Kết quả phải trả về đúng một dòng.

~~~sql
insert into public.branch_memberships(user_id,branch_id,role)
select 'THAY_BANG_USER_UID'::uuid,id,'owner' from public.branches where code='DEMO'
returning branch_id,role;
~~~

4. Tại thư mục gốc PhotoRain, sao chép `.env.example` thành `.env`. Tự điền `SUPABASE_URL` bằng Project URL ở Connect và `SUPABASE_PUBLISHABLE_KEY` bằng publishable key trong Settings → API Keys. Giữ `PHOTORAIN_MODE=auth`. PHP ưu tiên biến môi trường của tiến trình trước giá trị trong tệp. Trên XAMPP cần PHP cURL và CA bundle tin cậy. Dùng HTTPS khi truy cập ngoài localhost.
5. Mở `/photobooth/public/admin.php`, đăng nhập bằng tài khoản chủ và chọn cơ sở. Tạo danh tính nhân viên trong Authentication → Users tương tự bước 2, rồi nhập email và chọn vai trò trong **Quản lý tài khoản nhân viên**. Mỗi cơ sở có phân công riêng. Người có quyền chủ ở tất cả cơ sở của nhân viên có thể khóa toàn hệ thống. Muốn đồng thời cấm đăng nhập ở nhà cung cấp Auth, dùng chức năng ban trong Dashboard.
6. Nghiệm thu bằng hai trình duyệt. Đăng nhập Staff ở trình duyệt thứ hai, xác nhận bị từ chối khi mở Admin hoặc chọn cơ sở chưa được phân công. Tại trình duyệt chủ, khóa nhân viên rồi tải lại phiên Staff đang mở. Xác nhận mất quyền, mở khóa và kiểm tra lại. Đăng xuất và mở lại URL nội bộ để xác nhận quay về đăng nhập. Chỉ chia sẻ kết quả hoặc mã lỗi.

Ở chế độ Auth, hai trang nội bộ phục vụ đăng nhập, chọn cơ sở và quản trị quyền. Để xem lại toàn bộ UI nghiệp vụ mẫu, đặt `PHOTORAIN_MODE=demo` trong môi trường thử nghiệm riêng trên localhost. Kiosk và Gallery tiếp tục dùng luồng nền tảng. [Hướng dẫn khóa API Supabase](https://supabase.com/docs/guides/getting-started/api-keys)

## Chạy với XAMPP

Đặt dự án tại `C:\xampp\htdocs\photobooth` và bật Apache trong XAMPP. Apache trên máy hiện tại nghe cổng 80:

- Máy Photobooth: [http://localhost/photobooth/](http://localhost/photobooth/)
- Trang nhận ảnh: [http://localhost/photobooth/public/gallery.php](http://localhost/photobooth/public/gallery.php)
- Quản lý: [http://localhost/photobooth/public/admin.php](http://localhost/photobooth/public/admin.php)
- Nhân viên: [http://localhost/photobooth/public/staff.php](http://localhost/photobooth/public/staff.php)

`index.php` ở thư mục gốc chuyển sang `public/index.php`.

## Chạy bằng máy chủ PHP riêng

Mở PowerShell trong thư mục `photobooth` và chạy:

```powershell
& C:\xampp\php\php.exe -S 127.0.0.1:8088 -t public
```

Hoặc chạy script hỗ trợ:

```powershell
powershell -ExecutionPolicy Bypass -File .\start-local.ps1
```

Khi chạy lệnh trên, máy chủ PHP riêng mở tại `http://127.0.0.1:8088/`. Các trang phụ dùng đường dẫn `/gallery.php`, `/admin.php` và `/staff.php` trên cùng địa chỉ này.

Giữ terminal chạy máy chủ; nhấn **Ctrl+C** để dừng. Nếu cổng 8088 đã được sử dụng, dùng `-Port 8089` với script hoặc đổi cổng trong lệnh PHP.

Không cần Node.js, npm, Composer hay MySQL để chạy website. PHP 8.0 trở lên có thể chạy bản UI; máy hiện tại đã được kiểm tra với PHP 8.0.30. Bản phát hành thực tế cần dùng phiên bản PHP còn được hỗ trợ tại thời điểm triển khai.

## Cấu trúc và cách đọc mã

```text
photobooth/
├── index.php               Chuyển vào public như dự án grocery
├── app/
│   ├── bootstrap.php        Nạp cấu hình và helper
│   ├── controllers/         Điều phối bốn trang hiện có
│   ├── data/                Dữ liệu demo cho giao diện
│   └── views/               Giao diện và partial dùng chung
├── config/config.php        Thương hiệu, camera, khung và giá mẫu
├── core/helpers.php         Escape HTML, JSON và icon giao diện
├── public/
│   ├── index.php            Máy Photobooth
│   ├── gallery.php          Trang nhận ảnh
│   ├── admin.php            Trang quản lý
│   ├── staff.php            Trang nhân viên
│   └── assets/              CSS, JavaScript, ảnh và thư viện QR
├── tests/                   Kiểm thử trình duyệt tùy chọn
└── start-local.ps1          Chạy máy chủ PHP cục bộ
```

Luồng kiosk đi từ `public/index.php` qua bootstrap và controller tới view. Admin và Staff lấy dữ liệu mẫu qua `app/models/DemoRepository.php`. Cấu hình trong `config/config.php` chỉ dành cho giao diện. PHP đọc cấu hình Supabase riêng từ môi trường máy chủ khi gọi `SupabaseClient::fromEnvironment()`. Bản demo chạy độc lập với dịch vụ ngoài.

Thiết kế PostgreSQL nằm trong `database/`. Xem [kế hoạch](docs/PLAN.md) và [tiến độ, kết quả kiểm thử và thứ tự chạy SQL](docs/PROGRESS.md). Khi triển khai, dùng `public/` làm document root. Với bố cục XAMPP trong htdocs, Apache cần cho phép các chỉ thị Options và FileInfo trong .htaccess và bật mod_rewrite.

## Chức năng của bản đầu

### Máy Photobooth

Chọn camera/sắc ảnh → chọn khung → số bản in → QR thanh toán mẫu → chụp 4 ảnh → đổi màu khung và lời nhắn → xuất ảnh PNG và trang nhận ảnh. Giá cập nhật theo khung và số bản in. Hai bản in đầu đã được tính trong giá mẫu; tối đa tám bản.

- QR thanh toán chỉ chứa chuỗi minh họa, **không phải mã chuyển khoản ngân hàng**.
- Nút “Mô phỏng thành công” mở lượt; nút “Thử lỗi” giữ nguyên màn hình thanh toán.
- Mặc định chụp từ ảnh minh họa; nút “Dùng webcam của tôi” xin quyền camera từ trình duyệt. Webcam chỉ hoạt động trên localhost hoặc HTTPS được trình duyệt cho phép.
- Ghép ảnh bằng canvas và tải PNG là thao tác thật tại trình duyệt. Không gửi ảnh lên máy chủ.
- Chưa tích hợp máy ảnh chuyên dụng, driver máy in, thanh toán thực hoặc lựa chọn/chỉnh sửa từng ảnh nâng cao.
- “Classic / Monochrome / Warm film” là ba sắc ảnh mẫu, chưa ánh xạ thiết bị camera trong video.

### Trang nhận ảnh

Hiển thị ảnh vừa chụp khi mở trong **cùng tab/phiên trình duyệt**. Nếu chưa chụp, hiển thị ảnh mẫu. Có các trạng thái UI sẵn sàng, đang đồng bộ và hết hạn để xem thử. Các trạng thái này chưa gắn với cơ chế hết hạn trên máy chủ.

QR nhận ảnh của bản local trỏ đến trang local; chưa dùng để chuyển bộ ảnh sang điện thoại khác. Muốn khách quét trên thiết bị khác cần backend lưu ảnh và liên kết tải riêng có thời hạn. Bản UI không tự áp đặt thời gian lưu ảnh khách hàng.

### Quản lý nội bộ

- Tổng quan: doanh thu và cảnh báo suy ra từ dữ liệu mẫu ngày 07/10/2026.
- Ảnh và tư liệu: lọc, tìm kiếm, xem và tải ảnh mẫu.
- Phòng/máy: sửa tình trạng hoạt động, giấy và mực còn lại.
- Vật tư/phụ kiện: thêm, sửa danh mục; nhập, xuất; không cho xuất quá tồn; kiểm kê và lịch sử thay đổi trong phiên.
- Ca làm: xếp ca, phát hiện trùng giờ của cùng nhân viên trên cả hai cơ sở; nhập giờ vào/ra mẫu. Chưa hỗ trợ ca qua đêm.
- Lương: chỉnh các thành phần, tính tổng, duyệt, xuất CSV. Công thức mẫu là lương cứng + giờ công × đơn giá + KPI; chưa tự tổng hợp từ chấm công.
- Báo cáo: lọc ngày, cơ sở, máy; chỉ tính giao dịch thành công; xuất CSV; kiểm tra số liệu trước khi chốt ca; ngăn chốt khoảng giờ trùng.
- Tài khoản: thêm, sửa vai trò, mô phỏng khóa/mở khóa; kiểm tra email trùng.

Thay đổi quản lý được giữ trong **sessionStorage**, chưa lưu bền vững. Có nút đặt lại dữ liệu mẫu. Dữ liệu giao dịch quản lý chưa được tạo tự động từ lượt chụp demo. Toàn bộ khu vực quản lý đang ở góc nhìn chủ cửa hàng; chưa có đăng nhập thật hoặc các trang tự phục vụ riêng cho từng nhân viên.

## Hướng mở rộng backend và cơ sở dữ liệu

1. Chốt các màn hình, giá, quy tắc lượt chụp, quy tắc lương và ma trận quyền.
2. Khi tích hợp, bổ sung các repository nghiệp vụ sử dụng lớp kết nối Supabase phía PHP.
3. Thêm controller/endpoint cho từng nghiệp vụ; chuyển thao tác trong các module quản lý sang gọi API. `public/assets/js/admin/store.js` là điểm tiếp nhận dữ liệu UI, không chứa thông tin kết nối DB.
4. Thêm đăng nhập, session máy chủ, CSRF và kiểm tra quyền tại **mọi endpoint**. Các vai trò hiển thị trên UI chưa phải cơ chế bảo mật.
5. Giá và trạng thái thanh toán phải được xác nhận phía máy chủ; callback thanh toán cần chống xử lý trùng, mỗi giao dịch hợp lệ chỉ mở một lượt.
6. Tách dữ liệu lượt chụp, thanh toán, ảnh, máy, cơ sở, vật tư, ca làm, chấm công, bảng lương và tài khoản. Khi lưu giao dịch thật, dùng ID nhân sự thay cho tên để liên kết.
7. Lưu ảnh riêng tư phía máy chủ, tạo liên kết tải theo từng lượt chụp, bổ sung chính sách lưu/xóa ảnh và dịch vụ in.

Các kiểm tra phía JavaScript hiện phục vụ trải nghiệm UI. Khi có backend, phải thực hiện lại kiểm tra ở PHP và thêm ràng buộc dữ liệu tương ứng. Không sử dụng bản demo này như một hệ thống quản lý đã có bảo mật.

## Kiểm thử

Bản đầu đã được kiểm tra cú pháp PHP và chạy luồng end-to-end trên Edge/Chromium. `tests/ui-smoke.cjs` kiểm tra tính giá, chặn chụp trước thanh toán, xuất PNG, trang ảnh, tồn kho, ca trùng, lương, tài khoản, chốt ca, bộ lọc và layout 390px.

Chỉ cần Node.js và Playwright nếu muốn chạy lại kiểm thử tự động (website không cần chúng):

```powershell
$env:PLAYWRIGHT_MODULE = 'đường-dẫn-tới-node_modules\playwright'
$env:TEST_BASE_URL = 'http://localhost/photobooth/public'
node tests/ui-smoke.cjs
node tests/staff-smoke.cjs
```

Apache phải đang chạy tại `http://localhost/photobooth/`. `TEST_BASE_URL` trỏ thẳng vào `public/` vì các bài test ghép thêm `/admin.php`, `/staff.php` và các trang khác. Có thể đặt `BROWSER_CHANNEL` để đổi trình duyệt cho `tests/ui-smoke.cjs`. Ảnh kiểm tra được ghi vào `tests/artifacts/`, không phải dữ liệu ứng dụng.

Mã nguồn sử dụng PHP thuần, không có bước build. CSS/JS/PHP đã được định dạng; không chỉnh thư mục `public/assets/vendor` trừ khi nâng phiên bản thư viện.


## Không gian nhân viên

Mở [http://localhost/photobooth/public/staff.php](http://localhost/photobooth/public/staff.php) hoặc chọn **Nhân viên** ở bộ chuyển giao diện.
Trong **Thiết lập xem thử**, chọn nhân viên và thời điểm mô phỏng (mặc định 07/10/2026 22:00).

- **Trực ca:** xem máy tại cơ sở, tra cứu giao dịch thuộc ca, ghi sự cố cho quản lý/kỹ thuật viên, đối chiếu và chốt ca rồi kết thúc ca. Chỉ giao dịch thành công được tính doanh thu; chặn chốt trùng và chốt khi còn yêu cầu chưa xử lý.
- **Kỹ thuật viên:** kiểm tra trạng thái máy, ghi số giấy/mực thực tế, nhật ký kiểm tra và kết quả xử lý sự cố tại cơ sở được phân công. Đây là ghi nhận thực tế, chưa tự động trừ kho vật tư.
- **Media:** xem/tải ảnh mẫu trong danh sách được cấp quyền, không mở toàn bộ kho ảnh khách.
- **Mỗi nhân viên:** xem lịch/chấm công cá nhân và bảng lương đã duyệt của mình. Không sửa lịch, tiền lương hay quyền tài khoản.
- Quản lý xem yêu cầu tại **Chốt ca & doanh thu**; kỹ thuật viên xem tại **Máy chụp & bảo trì**. Chuyển giao diện trong cùng tab để giữ chung dữ liệu sessionStorage.

PHP dựng trang và dữ liệu mẫu; JS tách trong `public/assets/js/staff/` theo trách nhiệm. `public/assets/js/admin/requests.js` dùng chung cho luồng xử lý sự cố. Chưa có xác thực/phân quyền máy chủ, lưu cơ sở dữ liệu, gửi thông báo thật hoặc điều khiển máy chụp. Việc đóng yêu cầu chỉ ghi kết quả xử lý, không xác nhận thanh toán hay cấp lượt chụp.
