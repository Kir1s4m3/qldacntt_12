<?php
declare(strict_types=1);

final class PayrollCsv
{
    // Escape text controlled by users before opening the CSV in spreadsheet software.
    private static function text(string $value): string
    {
        $value = trim(str_replace(["\r", "\n", "\t"], ' ', $value));
        return preg_match('/^[\p{Z}\p{C}]*[=+@-]/u', $value) ? "'" . $value : $value;
    }

    public static function download(array $workforce, string $branch, string $month): void
    {
        if (!preg_match('/^\d{4}-(0[1-9]|1[0-2])$/D', $month)) {
            throw new InvalidArgumentException('Hãy chọn tháng kết thúc kỳ lương.');
        }
        $approved = array_filter($workforce['payroll'] ?? [], static fn(array $row): bool =>
            $row['status'] === 'approved' && substr($row['period_end'], 0, 7) === $month
        );
        if (!$approved) {
            throw new InvalidArgumentException('Tháng đã chọn chưa có bảng lương được duyệt.');
        }
        $employees = array_column($workforce['employees'] ?? [], null, 'id');
        header('Content-Type: text/csv; charset=UTF-8');
        header('Content-Disposition: attachment; filename="bang-luong-' . $month . '.csv"');
        $out = fopen('php://output', 'wb');
        fwrite($out, "\xEF\xBB\xBF");
        fputcsv($out, ['Cơ sở','Mã nhân viên','Nhân viên','Từ ngày','Đến ngày','Giờ công',
            'Lương cơ bản (đ)','Đơn giá giờ (đ)','Thưởng KPI (đ)','Tổng lương (đ)','Trạng thái'], ',', '"', '');
        foreach ($approved as $row) {
            $employee = $employees[$row['user_id']] ?? [];
            $total = $row['base_vnd'] + $row['hours'] * $row['hourly_vnd'] + $row['bonus_vnd'];
            fputcsv($out, [self::text($branch), self::text($employee['code'] ?? $row['user_id']),
                self::text($employee['name'] ?? $employee['email'] ?? $row['user_id']),
                $row['period_start'], $row['period_end'], $row['hours'], $row['base_vnd'],
                $row['hourly_vnd'], $row['bonus_vnd'], round($total), 'Đã duyệt'], ',', '"', '');
        }
        fclose($out);
    }
}
