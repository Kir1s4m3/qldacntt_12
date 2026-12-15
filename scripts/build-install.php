<?php
declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}

$dir = dirname(__DIR__) . '/database';
$files = ['schema.sql', 'rls.sql', 'seed.sql'];
$migrations = glob($dir . '/migrations/*.sql');
if (!$migrations) {
    throw new RuntimeException('Không tìm thấy migration.');
}
foreach ($migrations as $i => $path) {
    $name = basename($path);
    if (!str_starts_with($name, sprintf('%03d_', $i + 1))) {
        throw new RuntimeException("Kiểm tra thứ tự migration tại $name");
    }
    $files[] = 'migrations/' . $name;
}

$sql = <<<'SQL'
-- PhotoRain | Chỉ chạy một lần trên dự án Supabase mới.
-- Tệp do scripts/build-install.php tạo. Sửa trong tệp nguồn rồi tạo lại.
begin;
do $install$
begin
    if to_regclass('public.branches') is not null then
        raise exception 'PhotoRain đã được cài. Chỉ chạy các migration còn thiếu.';
    end if;
end
$install$;
SQL;

foreach ($files as $file) {
    $source = file_get_contents("$dir/$file");
    if ($source === false) {
        throw new RuntimeException("Không đọc được $file");
    }
    $source = str_replace("\r\n", "\n", $source);
    // Giữ nguyên các khối BEGIN bên trong hàm, chỉ bỏ giao dịch bao ngoài.
    if (!preg_match('/\A((?:--[^\n]*\n|\s)*?)begin;\s*(.*)\ncommit;\s*\z/is', $source, $parts)
        || preg_match('/^(?:begin|commit|rollback);/im', $parts[2])) {
        throw new RuntimeException("Kiểm tra giao dịch trong $file");
    }
    $sql .= "\n\n-- ===== $file =====\n" . $parts[1] . $parts[2];
}
$sql .= <<<'SQL'


commit;

-- Kiểm tra cơ sở và máy mẫu sau khi cài đặt.
select b.code as co_so, k.code as may
from public.branches b join public.booths k on k.branch_id = b.id
where b.code = 'DEMO' and k.code = 'K02';

SQL;
if (file_put_contents("$dir/install.sql", $sql) !== strlen($sql)) {
    throw new RuntimeException('Không ghi được database/install.sql');
}
echo "Đã tạo database/install.sql từ " . count($files) . " tệp.\n";
