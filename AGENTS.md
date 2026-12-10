# PhotoRain

- Chạy ứng dụng từ `public/`. Controller điều phối, model cung cấp dữ liệu, view hiển thị. Chỉ truyền cấu hình giao diện vào view.
- Giữ thông tin xác thực trong môi trường máy chủ. Không đọc, in, ghi log hoặc commit bí mật. Không kết nối dịch vụ thật khi kiểm thử nền tảng.
- Đối chiếu thay đổi với docs/PLAN.md và cập nhật docs/PROGRESS.md khi hoàn tất từng giai đoạn.

## Xử lý DOCX

- Dùng python-docx để trích xuất toàn bộ văn bản, tiêu đề, danh sách và bảng theo thứ tự tài liệu.
- Dùng Python zipfile trích xuất ảnh nhúng trong word/media. Duy trì liên hệ giữa ảnh và văn bản xung quanh.
- Kiểm tra ảnh liên quan, phân tích ảnh chụp màn hình, sơ đồ, biểu đồ, BPMN, UML và chữ trong ảnh. Không bỏ qua ảnh mà không ghi rõ.
- Báo cáo giới hạn trích xuất. Không suy đoán nội dung thiếu hoặc không đọc được. Bảo toàn tiếng Việt bằng UTF-8.
- Chỉ sửa tài liệu gốc khi có yêu cầu rõ ràng.
