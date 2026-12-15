# PhotoRain · Hồ sơ bàn giao kỹ thuật ngày 11/12/2026

## Phụ lục PTTKHT

| Quy trình trong thiết kế | Cách hệ thống thực hiện | Bằng chứng cục bộ |
|---|---|---|
| Chọn dịch vụ và thanh toán, hình 3–6 | Kiosk đã ghép máy tạo đơn theo giá phía máy chủ. QR đưa khách tới VNPay. IPN hợp lệ cấp một lượt chụp. | Phase 3 DB, HTTP và trình duyệt kiểm tra giá, IPN lặp, cô lập máy và chuyển sang chụp. |
| Chụp, trang trí và nhận ảnh, hình 7–12 | Kiosk giữ ảnh trong IndexedDB. Backend đối chiếu từng vị trí trong Storage rồi cấp QR Gallery. Nhân viên xác minh khách trước khi cấp lại. | Phase 4 kiểm tra tải lại giữa lượt, mất phản hồi khi cấp QR, bộ 5/5 và 1/1, tệp sai nội dung và liên kết hết hạn. |
| Phòng chụp, vật tư và bảo trì, hình 1, 17–18 và 21 | Điều kiện sẵn sàng của máy chi phối việc tạo đơn. Nhân viên xác nhận kết quả in để trừ giấy. Kỹ thuật viên xử lý phiếu sự cố. | Phase 5 DB, HTTP và trình duyệt kiểm tra phiếu trùng, biến động kho, quyền xem tư liệu và tiêu hao giấy. |
| Phân công, nhân sự và duyệt lương, hình 13, 16, 19–20 và 22 | Phân công gắn với cơ sở. Lịch ca chống chồng giờ giữa hai cơ sở. Công thực tế và chính sách lương là đầu vào bảng lương do chủ duyệt. | Auth/session và Phase 6/7 DB kiểm tra quyền theo vai trò, ca trùng, vào/ra ca và khóa kỳ lương đã duyệt. |
| Chốt ca và báo cáo, hình 2, 14–15 | Chốt ca lưu các giao dịch đã trả tiền và giải trình bất thường. Quản lý hoặc chủ cơ sở đối soát riêng với báo cáo VNPay. | Phase 6/7 DB kiểm tra tổng tiền, giải trình theo tình huống, chống chốt và đối soát trùng, phân quyền và lịch sử cũ. |

Đã trích văn bản và nội dung ô bảng theo thứ tự thân tài liệu, đối chiếu chú thích với 26 ảnh nhúng của PTTKHT và 14 ảnh của QLDA. Hồ sơ QLDA gồm sơ đồ WBS, PDM và ảnh tiến độ ProjectLibre. Chữ nhỏ trong hình tiến độ chưa được xác minh theo từng đầu việc. Phụ lục dùng từ điển WBS trong phần văn bản để xác định phạm vi bàn giao.

## Phụ lục QLDA và kết quả kiểm thử

Ngày 11/12/2026, 16/16 bộ kiểm thử trong `tests/phase8.cjs` đạt trên Windows với PHP XAMPP, PGlite và Edge headless. Ba bài trình duyệt kiểm tra chuyển bước sau thanh toán, phục hồi lượt với webcam giả lập và thao tác Owner/Media. Gallery và trang quản trị được kiểm tra ở chiều rộng 390 px. Các bài HTTP và DB bao phủ CSRF, xoay phiên, giới hạn cơ sở, chữ ký thanh toán và quyền truy cập ảnh.

Tám máy khách mô phỏng cùng đọc trạng thái một đơn đã thanh toán, mỗi máy gửi 10 yêu cầu liên tiếp. Máy chủ PHP cục bộ trả đúng mã lượt 80/80 lần, p95 là 46,2 ms và thông lượng là 174,3 yêu cầu/giây. Phép đo dùng dữ liệu giả lập và chỉ đo API đọc trạng thái. Mục tiêu dưới 3 giây cho tạo mã và ghi nhận thanh toán trong khảo sát PTTKHT cần đo riêng tại cơ sở.

### Chạy lại

Từ thư mục gốc, dùng Node có hỗ trợ fetch, FormData và Blob. Cài PGlite, Playwright và trình duyệt Edge. Đặt `PGLITE_MODULE` và `PLAYWRIGHT_MODULE` theo hướng dẫn kiểm thử trong README nếu các gói nằm ngoài đường dẫn module của Node.

```powershell
$env:PHP_BIN = 'C:\xampp\php\php.exe'
node tests/phase8.cjs
```

Bộ chạy khởi tạo các máy chủ giả lập trên loopback và cơ sở dữ liệu trong bộ nhớ. Dòng cuối tổng hợp số bộ đạt. Mã thoát khác 0 cho biết có bộ thất bại.

### Bàn giao theo WBS 6.1–6.5

| Hạng mục | Người thực hiện theo QLDA | Điều kiện để ký nghiệm thu tại cơ sở |
|---|---|---|
| 6.1 Môi trường | Fullstack Developer | Ghi phiên bản đã triển khai và migration đã áp dụng. Sao lưu trước nâng cấp, thử phục hồi bản sao trên môi trường riêng. |
| 6.2 Máy chụp | Fullstack Developer | Ghép kiosk tại từng cơ sở, kiểm tra webcam, in thực tế và đồng bộ lại sau mất mạng. Đối chiếu số bản in với lượng giấy trừ. |
| 6.3 Ứng dụng | Fullstack Developer | Chạy một đơn xuyên suốt từ QR thanh toán đến Gallery trên điện thoại và chốt ca. Ghi thời gian tạo QR, xác nhận thanh toán và lỗi khi hai cơ sở cùng hoạt động. |
| 6.4 Đào tạo | PM và BA | Cho nhân viên thao tác chấm công, xác minh khách để cấp lại QR, báo sự cố và chốt ca có chênh lệch. Cho chủ duyệt lương và kiểm tra khóa tài khoản đang mở ở trình duyệt thứ hai. |
| 6.5 Bàn giao | PM | Đính kèm phiên bản mã nguồn, README vận hành, thứ tự migration, kết quả kiểm thử và biên bản có ngày, cơ sở, người kiểm tra, sai lệch và quyết định của chủ cửa hàng. |

Hồ sơ hiện tại ghi nhận nghiệm thu kỹ thuật cục bộ. Việc triển khai tại hai cơ sở, xác nhận thiết bị, tải mạng thực tế và chữ ký bàn giao còn chờ bằng chứng từ cửa hàng.
