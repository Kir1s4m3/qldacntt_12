<?php
declare(strict_types=1);

final class ServerSettings
{
    public static function load(string $path): array
    {
        $values = [];
        if (is_file($path)) {
            $values = @parse_ini_file($path, false, INI_SCANNER_RAW);
            if (!is_array($values)) {
                throw new RuntimeException('Cấu hình máy chủ không hợp lệ.');
            }
        }
        $settings = [];
        foreach (['SUPABASE_URL', 'SUPABASE_PUBLISHABLE_KEY', 'PHOTORAIN_MODE'] as $name) {
            $value = getenv($name);
            $settings[$name] = $value === false ? ($values[$name] ?? '') : $value;
        }
        return $settings;
    }
}
