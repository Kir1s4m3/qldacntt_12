<?php
declare(strict_types=1);

/** Validates operational media-library uploads before writing to private `media-library` bucket. */
final class MediaAssetValidator
{
    public const MIN_BYTES = 16;
    public const MAX_BYTES = 26214400; // 25 MiB

    private const ALLOWED_MIMES = [
        'image/jpeg' => 'jpg',
        'image/png' => 'png',
        'image/webp' => 'webp',
        'application/pdf' => 'pdf',
        'video/mp4' => 'mp4',
    ];

    /** @return array{file_name:string, mime_type:string, extension:string, byte_size:int, sha256:string} */
    public static function validate(string $binary, string $originalName): array
    {
        $size = strlen($binary);
        if ($size < self::MIN_BYTES) {
            throw new InvalidArgumentException('Tệp tư liệu quá nhỏ hoặc trống.');
        }
        if ($size > self::MAX_BYTES) {
            throw new InvalidArgumentException('Tệp tư liệu vượt quá giới hạn 25 MB.');
        }

        $safeName = self::sanitizeFileName($originalName);

        if (!class_exists('finfo')) {
            throw new RuntimeException('PHP fileinfo extension is required.');
        }
        $finfo = new finfo(FILEINFO_MIME_TYPE);
        $mime = strtolower(trim(explode(';', (string) $finfo->buffer($binary), 2)[0]));
        if (!isset(self::ALLOWED_MIMES[$mime])) {
            throw new InvalidArgumentException('Định dạng tệp tư liệu không được hỗ trợ (chỉ nhận JPG, PNG, WebP, PDF, MP4).');
        }

        if (str_starts_with($mime, 'image/')) {
            $info = @getimagesizefromstring($binary);
            if (!is_array($info) || empty($info[0]) || empty($info[1]) || strtolower((string) ($info['mime'] ?? '')) !== $mime) {
                throw new InvalidArgumentException('Nội dung ảnh tư liệu không hợp lệ hoặc không khớp định dạng MIME.');
            }
        } elseif ($mime === 'application/pdf') {
            if (!str_starts_with(ltrim($binary), '%PDF-')) {
                throw new InvalidArgumentException('Nội dung tệp PDF không hợp lệ.');
            }
        } elseif ($mime === 'video/mp4') {
            if (strlen($binary) < 12 || substr($binary, 4, 4) !== 'ftyp') {
                throw new InvalidArgumentException('Nội dung tệp MP4 không hợp lệ.');
            }
        }

        $ext = self::ALLOWED_MIMES[$mime];
        $claimedExt = strtolower(pathinfo($safeName, PATHINFO_EXTENSION));
        if ($claimedExt !== '' && $claimedExt !== $ext && !($ext === 'jpg' && $claimedExt === 'jpeg')) {
            throw new InvalidArgumentException('Đuôi tệp không khớp với định dạng nội dung thực tế.');
        }
        if ($claimedExt === '') {
            $safeName .= '.' . $ext;
        }

        return [
            'file_name' => $safeName,
            'mime_type' => $mime,
            'extension' => $ext,
            'byte_size' => $size,
            'sha256' => hash('sha256', $binary),
        ];
    }

    public static function sanitizeFileName(string $rawName): string
    {
        $clean = str_replace("\0", '', trim($rawName));
        $base = basename(str_replace('\\', '/', $clean));
        if ($base === '' || $base === '.' || $base === '..' || str_contains($base, '..')) {
            throw new InvalidArgumentException('Tên tệp không hợp lệ.');
        }
        if (preg_match('/\.(php\d?|phtml|html?|svg|js|exe|bat|cmd|sh)$/iD', $base)) {
            throw new InvalidArgumentException('Đuôi tệp không được phép tải lên.');
        }
        $normalized = preg_replace('/[^A-Za-z0-9._-]+/', '-', $base) ?: '';
        $normalized = trim($normalized, '.-');
        if ($normalized === '') {
            throw new InvalidArgumentException('Tên tệp không hợp lệ.');
        }
        return substr($normalized, 0, 120);
    }
}
