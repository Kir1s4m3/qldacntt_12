
# PhotoRain — kế hoạch tích hợp xử lý thiếu ảnh và cấp lại QR

## Giai đoạn 2 · Database, Authentication và Authorization

Áp dụng schema, RLS và dữ liệu thử nghiệm trên project riêng. Supabase Auth quản lý danh tính và mật khẩu. PHP quản lý phiên phía máy chủ. Quyền được kiểm tra theo phân công tại cơ sở cho từng yêu cầu. Chủ quản lý phân công và khóa tài khoản. Quản lý xem dữ liệu cơ sở. Nhân viên xem ca cá nhân, kỹ thuật viên xem sự cố, Media xem tư liệu của cơ sở. Phân quyền ảnh khách tiếp tục theo UC03. Nghiệm thu cục bộ và nghiệm thu trên project thật được ghi riêng trong PROGRESS.md.

## 1. Quy tắc bàn giao ảnh

- Giữ tám Use Case hiện có. Bổ sung **lỗi lưu và đồng bộ** vào UC02, **tra cứu, xử lý QR lỗi và cấp lại liên kết** vào UC03. Dùng màn hình Staff/Admin hiện có theo quyền.
- Mặc định cho gói hiện tại là **5 tệp khách được nhận** gồm 4 ảnh chụp lẻ và 1 ảnh ghép. Số bản **in** không làm thay đổi số tệp điện tử. Bốn ảnh lẻ là ảnh khách đang được phép tải trên Gallery, không mặc định thu thêm ảnh webcam thô.
- Khi tạo lượt, backend chốt danh sách ảnh được nhận theo gói. Nếu sau này có gói chỉ giao ảnh ghép, bộ ảnh đó hoàn tất ở **1/1**. Bản chụp trung gian của gói này chỉ giữ tạm để ghép và phục hồi.
- Giữ các tệp khách được nhận trong bucket private `customer-photos` **7 ngày kể từ lúc bộ ảnh lần đầu đủ tệp**. Cấp lại QR không gia hạn. Bộ ảnh chưa hoàn tất được đưa vào danh sách cần xử lý, không tự đánh dấu đã giao.

## 2. UC02 — gián đoạn lúc chụp hoặc upload

1. Khi backend cấp lượt, tạo hoặc lấy lại đúng một `photo_collection` cho `photo_session`. Dùng `media_files` để ghi trước các vị trí cần giao, ví dụ `shot_1` đến `shot_4` và `final`. Mỗi cặp **bộ ảnh–vị trí** là duy nhất. Nhờ vậy backend biết thiếu `shot_3` kể cả khi kiosk chưa từng upload được tệp đó.
2. Sau mỗi lần chụp, kiosk ghi ảnh dạng Blob vào **IndexedDB** cùng mã lượt, vị trí và dữ liệu cần để tiếp tục ghép. Chỉ báo đã giữ được ảnh khi giao dịch ghi cục bộ hoàn tất. Nếu hết dung lượng hoặc không ghi được, dừng bước tiếp theo và báo nhân viên ngay. Dùng hồ sơ trình duyệt riêng cho kiosk, giới hạn truy cập máy và bật mã hóa ổ đĩa khi triển khai tại cửa hàng.
3. Mỗi tệp upload theo vị trí cố định. Backend kiểm tra quyền của kiosk, loại, dung lượng và nội dung tệp, rồi xác nhận object đã lưu trước khi đánh dấu vị trí `stored`. Nếu Storage đã nhận ảnh nhưng kiosk mất phản hồi, lần thử lại đối chiếu object và metadata hiện có. Retry không tạo thêm ảnh, bộ ảnh, lượt chụp hoặc lệnh in.
4. Khi tải lại trang hoặc mở lại ứng dụng, **chính kiosk đã chụp** đối chiếu hàng đợi cục bộ với backend rồi tiếp tục từ vị trí còn thiếu. Giữ cả những ảnh nguồn còn cần để dựng lại ảnh ghép. Chỉ dọn bản tạm sau khi backend xác nhận đủ bộ và kiosk không còn cần ảnh nguồn. Khách tiếp theo không được xem hoặc tiếp quản phiên khôi phục của khách trước.
5. Nhân viên nhìn thấy trạng thái như **“Đã lưu 4/5 · thiếu ảnh ghép · chờ kiosk K02 đồng bộ”**. Kiosk K02 có thể thử lại ngay khi có mạng. Máy quản lý có thể xem tình trạng nhưng không thể phục hồi tệp chỉ tồn tại trên K02. Nếu ổ đĩa hỏng hoặc dữ liệu trình duyệt đã bị xóa trước upload, ghi rõ **“không còn bản tạm để phục hồi”** và chuyển xử lý sự cố hiện có.

## 3. UC03 — khách không quét được QR hoặc Gallery thiếu ảnh

- **Tra cứu.** Thêm chức năng “Tra cứu bộ ảnh khách” trong giao diện nhân viên. Cho tìm chính xác theo mã đơn, mã giao dịch của từng lần thanh toán hoặc mã lượt chụp. Khi khách không có mã, cho lọc theo cơ sở, máy, ngày và khoảng **thời gian chụp** theo giờ cửa hàng. Dùng thời điểm chụp của `photo_sessions`, tách biệt với thời điểm trả tiền và upload.
- **Phân quyền.** Chủ cửa hàng, quản lý và nhân viên trực ca được giao quyền hỗ trợ ảnh trong phạm vi cơ sở. Kiểm tra tại backend cho cả tra cứu, xem chi tiết và cấp lại. Quyền dùng kho Media hoặc sửa máy không tự cấp quyền xem ảnh khách. Kết quả tìm kiếm ban đầu chỉ hiện mã, máy, thời gian, số tệp và trạng thái.
- **Xác minh khách.** Cơ sở, máy và thời gian giúp **tìm ứng viên**, chưa đủ để giao ảnh. Trước khi cấp lại, nhân viên phải đối chiếu chứng từ do khách xuất trình, chẳng hạn chi tiết thanh toán trên điện thoại khớp mã giao dịch, số tiền và đơn. Không yêu cầu khách có tài khoản. Nếu chưa phân biệt được hai đơn, dừng cấp lại và chuyển quản lý xác minh.
- **Phân biệt lỗi QR và lỗi ảnh.** Nếu bộ ảnh đủ nhưng camera điện thoại không đọc QR, nhân viên có thể hiển thị QR mới hoặc cung cấp đường dẫn tương ứng. Nếu bộ ảnh thiếu, mở luồng khôi phục UC02. Việc tạo QR khác không làm tăng số ảnh đã lưu. Nếu phát hiện object mất sau khi từng xác nhận đủ, cập nhật trạng thái thiếu và thử phục hồi khi còn nguồn.
- **Cấp lại có truy vết.** Trong cùng transaction, backend thu hồi liên kết Gallery cũ, tạo token ngẫu nhiên mới, lưu hash vào `download_links` và ghi `audit_logs` với nhân viên, cơ sở, bộ ảnh, lý do, cách xác minh và thời điểm. Nhật ký không chứa token, Signed URL hay ảnh chụp chứng từ. Liên kết mới giữ hạn gốc. Signed URL đã phát trước khi thu hồi có thể còn hiệu lực đến hết TTL ngắn của nó.
- **Gallery trên điện thoại.** Backend kiểm tra token, hạn, trạng thái thu hồi và quyền nhận từng tệp trước khi cấp Signed URL. Gallery chỉ hiển thị ảnh thuộc bộ đó. Khi có lỗi, hiển thị trạng thái thực cùng hướng dẫn liên hệ cửa hàng. Loại bỏ cơ chế lấy ảnh mẫu thay thế trong luồng khách hàng.

## 4. Dữ liệu, API và phạm vi thay đổi

| Thành phần hiện có trong thiết kế | Phần bổ sung |
|---|---|
| `photo_sessions` và `service_orders` | Dùng quan hệ lượt → đơn → cơ sở/máy và đơn → các lần thanh toán để tra cứu. Index thời điểm chụp theo cơ sở/máy và mã tham chiếu thanh toán. |
| `photo_collections` | Theo dõi đang đồng bộ, đủ ảnh hoặc cần xử lý, thời điểm đủ ảnh lần đầu và hạn nhận. |
| `media_files` | Mỗi vị trí có loại ảnh, thứ tự, trạng thái lưu, bucket/path và thông tin kiểm tra tệp. Tính **đã lưu/cần giao** từ các vị trí thuộc quyền nhận của khách. |
| `download_links` và `audit_logs` đã có trong kế hoạch | Lưu hash, hạn, thời điểm thu hồi và sự kiện cấp lại. |
| API kiosk, Staff và Gallery | Bổ sung đọc tiến độ, upload lại từng vị trí, tra cứu có phân trang, xem chi tiết và cấp lại liên kết. Giữ riêng quyền của kiosk, quyền hỗ trợ của nhân viên và token của khách. |
| Phần còn lại của PhotoRain | Giữ lộ trình bảo vệ XAMPP → schema/RLS → Auth/RBAC → VNPay → chụp và nhận ảnh → quản trị → tích hợp và bàn giao. Triển khai thay đổi này trong giai đoạn Photo/Storage sau khi có định danh kiosk và lượt hợp lệ. |

## 5. Tiêu chí nghiệm thu bổ sung

| Tình huống tại cửa hàng | Kết quả phải quan sát được |
|---|---|
| Kiosk tải lại sau ảnh thứ hai | Khôi phục đúng hai ảnh đã ghi cục bộ, tiếp tục đúng lượt và không yêu cầu trả tiền lại. |
| Trong gói 5 tệp, một ảnh upload lỗi | Staff thấy đúng **4/5** và vị trí thiếu. Sau retry chuyển **5/5**; DB và Storage chỉ có một tệp hợp lệ cho mỗi vị trí. |
| Storage nhận tệp nhưng kiosk mất phản hồi, hoặc nhân viên nhấn thử lại hai lần | Hội tụ về cùng một bộ ảnh hoàn tất và tối đa một lệnh in ban đầu. |
| Hai khách chụp gần nhau trên cùng máy | Tìm theo thời gian trả về hai ứng viên. Nhân viên đối chiếu chứng từ trước khi cấp lại đúng bộ. Nhân viên ngoài cơ sở bị từ chối cả khi biết mã lượt. |
| QR hỏng nhưng bộ ảnh đủ | Khách nhận đường dẫn mới, mở trên điện thoại khác và tải đúng các ảnh được hưởng. Token Gallery cũ bị thu hồi, hạn gốc được giữ và nhật ký xác định được người cấp lại. |
| Bộ ảnh hết hạn, mất object hoặc mất hẳn bản tạm | Hệ thống phân biệt được ba tình huống, không báo đủ ảnh sai và không dùng ảnh mẫu để lấp chỗ thiếu. |
| Gói chỉ giao ảnh ghép | Gallery hoàn tất ở **1/1**. Khách không thể lấy bốn ảnh trung gian bằng cách gọi API trực tiếp. |

