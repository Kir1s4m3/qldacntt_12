<?php
declare(strict_types=1);

final class ShiftSchedule
{
    public const SLOTS = [
        'morning' => ['label' => 'Ca sáng', 'start' => '08:00', 'end' => '14:00'],
        'afternoon' => ['label' => 'Ca chiều', 'start' => '14:00', 'end' => '22:00'],
    ];

    public static function times(string $day, string $slot): array
    {
        $period = self::SLOTS[$slot] ?? null;
        if (!$period) {
            throw new InvalidArgumentException('Vui lòng chọn ca làm hợp lệ.');
        }
        $date = DateTimeImmutable::createFromFormat('!Y-m-d', $day, new DateTimeZone('Asia/Ho_Chi_Minh'));
        if (!$date || $date->format('Y-m-d') !== $day) {
            throw new InvalidArgumentException('Ngày làm không hợp lệ.');
        }
        return [
            'starts' => $date->modify($period['start'])->format(DATE_ATOM),
            'ends' => $date->modify($period['end'])->format(DATE_ATOM),
        ];
    }
}
