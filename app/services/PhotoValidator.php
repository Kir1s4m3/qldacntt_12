<?php
declare(strict_types=1);

/** Validates uploaded customer image binaries before storing to Supabase Storage. */
final class PhotoValidator
{
    public const MIN_BYTES = 64;
    public const MAX_BYTES = 10485760; // 10 MiB
    public const ALLOWED_MIMES = ['image/jpeg', 'image/png', 'image/webp'];

    public static function validate(string $binary): array
    {
        $size = strlen($binary);
        if ($size < self::MIN_BYTES) {
            throw new InvalidArgumentException('Tệp ảnh quá nhỏ hoặc trống.');
        }
        if ($size > self::MAX_BYTES) {
            throw new InvalidArgumentException('Tệp ảnh vượt quá giới hạn 10 MB.');
        }

        $info = @getimagesizefromstring($binary);
        if (!is_array($info) || empty($info[0]) || empty($info[1])) {
            throw new InvalidArgumentException('Nội dung tệp không phải hình ảnh hợp lệ.');
        }

        $mime = (string) ($info['mime'] ?? '');
        if (!in_array($mime, self::ALLOWED_MIMES, true)) {
            throw new InvalidArgumentException('Chỉ chấp nhận định dạng JPEG, PNG hoặc WebP.');
        }

        if (class_exists('finfo')) {
            $finfo = new finfo(FILEINFO_MIME_TYPE);
            $detected = (string) $finfo->buffer($binary);
            if (!in_array($detected, self::ALLOWED_MIMES, true)) {
                throw new InvalidArgumentException('Định dạng MIME thực tế không hợp lệ.');
            }
        }

        return [
            'mime_type' => $mime,
            'byte_size' => $size,
            'width' => (int) $info[0],
            'height' => (int) $info[1],
            'sha256' => hash('sha256', $binary),
        ];
    }
}
