<?php
// Bổ sung nhân sự và trạng thái lượt chụp cho bản UI theo vai trò.
return [
    'accounts' => [
        ['id'=>'TK06', 'branch'=>'hd', 'name'=>'Vũ Khánh Linh', 'email'=>'khanhlinh@example.com', 'role'=>'Media', 'status'=>'Hoạt động'],
    ],
    'shifts' => [
        ['id'=>'CA05', 'branch'=>'cg', 'name'=>'Phạm Gia Bảo', 'date'=>'2026-10-07', 'start'=>'14:00', 'end'=>'22:00', 'checkin'=>'14:00', 'checkout'=>''],
        ['id'=>'CA06', 'branch'=>'hd', 'name'=>'Vũ Khánh Linh', 'date'=>'2026-10-07', 'start'=>'14:00', 'end'=>'22:00', 'checkin'=>'', 'checkout'=>''],
        ['id'=>'CA07', 'branch'=>'cg', 'name'=>'Trần Hoàng Nam', 'date'=>'2026-10-08', 'start'=>'14:00', 'end'=>'22:00', 'checkin'=>'', 'checkout'=>''],
    ],
    'payroll' => [
        ['id'=>'L04', 'branch'=>'cg', 'name'=>'Phạm Gia Bảo', 'month'=>'2026-09', 'hours'=>0, 'rate'=>0, 'base'=>8000000, 'bonus'=>500000, 'status'=>'Đã duyệt'],
        ['id'=>'L05', 'branch'=>'hd', 'name'=>'Vũ Khánh Linh', 'month'=>'2026-09', 'hours'=>0, 'rate'=>0, 'base'=>7000000, 'bonus'=>400000, 'status'=>'Đã duyệt'],
    ],
    'captureSessions' => [
        ['id'=>'LC08', 'transactionId'=>'PR1008', 'status'=>'Hoàn tất'],
        ['id'=>'LC06', 'transactionId'=>'PR1006', 'status'=>'Chưa mở lượt'],
        ['id'=>'LC04', 'transactionId'=>'PR1004', 'status'=>'Hoàn tất'],
        ['id'=>'LC02', 'transactionId'=>'PR1002', 'status'=>'Hoàn tất'],
        ['id'=>'LC07', 'transactionId'=>'PR1007', 'status'=>'Hoàn tất'],
        ['id'=>'LC03', 'transactionId'=>'PR1003', 'status'=>'Hoàn tất'],
        ['id'=>'LC01', 'transactionId'=>'PR1001', 'status'=>'Hoàn tất'],
    ],
    // Chỉ các tư liệu có trong danh sách này mới xuất hiện trên giao diện Media.
    'mediaAccess' => [
        ['id'=>'Q01', 'accountId'=>'TK06', 'mediaId'=>'A04'],
        ['id'=>'Q02', 'accountId'=>'TK05', 'mediaId'=>'A03'],
    ],
    'serviceRequests' => [],
    'maintenanceLog' => [],
];
