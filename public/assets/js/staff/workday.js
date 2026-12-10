import { store, branchName, profile, now, myShifts, todayShift, guard, panel } from './context.js';
import { root, e, money, table, action, onAction, openForm, statusBadge } from '../admin/ui.js';
export function renderWorkday(render, navigate) {
    const person = profile(),
        shift = todayShift();
    root.innerHTML =
        `<section class="staff-hero"><span class="eyebrow">CA LÀM CỦA TÔI</span><h1>Xin chào, ${e(person.name)}</h1><p>${e(person.role)} · ${e(branchName(shift?.branch || person.branch))}</p><div class="staff-shift"><strong>${shift ? `${e(shift.date)} · ${e(shift.start)} – ${e(shift.end)}` : 'Không có ca được phân công trong ngày'}</strong><span>${shift ? (shift.checkout ? 'Đã kết thúc ca lúc ' + e(shift.checkout) : shift.checkin ? 'Đã vào ca lúc ' + e(shift.checkin) : 'Chưa vào ca') : 'Xem lịch làm bên dưới.'}</span></div><div class="heading-actions">${shift && !shift.checkin ? action('Vào ca', 'clock-in') : ''}${shift?.checkin && !shift.checkout ? action('Kết thúc ca', 'clock-out') : ''}</div></section>` +
        panel(
            'Lịch làm và chấm công của tôi',
            table(
                ['Ngày', 'Cơ sở', 'Ca được xếp', 'Vào ca', 'Kết thúc ca'],
                myShifts().map((x) => [
                    e(x.date),
                    e(branchName(x.branch)),
                    `${e(x.start)} – ${e(x.end)}`,
                    e(x.checkin || 'Chưa vào'),
                    e(x.checkout || 'Chưa kết thúc'),
                ])
            )
        ) +
        panel(
            'Lương của tôi',
            `<p class="staff-note">Chỉ hiển thị bảng lương đã được duyệt. Việc xếp ca, điều chỉnh công và duyệt lương do quản lý/chủ cửa hàng thực hiện.</p>` +
                table(
                    [
                        'Tháng',
                        'Lương cố định',
                        'Giờ công × đơn giá',
                        'Thưởng / KPI',
                        'Tổng lương',
                        'Trạng thái',
                    ],
                    store.data.payroll
                        .filter((x) => x.name === person.name && x.status === 'Đã duyệt')
                        .map((x) => [
                            e(x.month),
                            money(x.base),
                            `${x.hours} giờ × ${money(x.rate)}`,
                            money(x.bonus),
                            money(x.base + x.hours * x.rate + x.bonus),
                            statusBadge(x.status),
                        ])
                )
        );
    for (const [event, field] of [
        ['clock-in', 'checkin'],
        ['clock-out', 'checkout'],
    ])
        onAction(event, () => {
            const needsClosing =
                field === 'checkout' &&
                person.role === 'Nhân viên trực ca' &&
                !store.data.closings.some(
                    (x) =>
                        x.shiftId === shift.id ||
                        (x.branch === shift.branch &&
                            x.date === shift.date &&
                            x.start <= shift.start &&
                            x.end >= shift.end)
                );
            if (needsClosing) {
                openForm(
                    'Chốt ca trước khi kết thúc',
                    [
                        {
                            type: 'note',
                            label: 'Bạn chưa đối chiếu doanh thu của ca này. Hãy kiểm tra giao dịch và xác nhận chốt ca, sau đó ghi nhận giờ kết thúc ca.',
                        },
                    ],
                    () => {},
                    'Đi đến chốt ca'
                );
                document.querySelector('#edit-form').onsubmit = (event) => {
                    event.preventDefault();
                    document.querySelector('#edit-dialog').close();
                    navigate('closing');
                };
                return;
            }
            openForm(
                field === 'checkin' ? 'Xác nhận vào ca' : 'Xác nhận kết thúc ca',
                [{ type: 'note', label: `Ghi nhận lúc ${now().replace('T', ' ')} cho chính bạn.` }],
                () => {
                    guard();
                    const current = todayShift();
                    if (!current || current.id !== shift.id || current.date !== now().slice(0, 10))
                        throw new Error('Ca làm không còn phù hợp.');
                    const time = now().slice(11, 16);
                    if (
                        field === 'checkin' &&
                        (current.checkin || time < current.start || time >= current.end)
                    )
                        throw new Error('Chỉ vào ca một lần trong giờ được phân công.');
                    if (
                        field === 'checkout' &&
                        (!current.checkin || current.checkout || time < current.checkin)
                    )
                        throw new Error('Thời gian kết thúc ca không hợp lệ.');
                    if (
                        field === 'checkout' &&
                        person.role === 'Nhân viên trực ca' &&
                        !store.data.closings.some(
                            (x) =>
                                x.shiftId === current.id ||
                                (x.branch === current.branch &&
                                    x.date === current.date &&
                                    x.start <= current.start &&
                                    x.end >= current.end)
                        )
                    )
                        throw new Error('Hãy đối chiếu và chốt ca trước khi kết thúc ca.');
                    current[field] = time;
                    render();
                },
                'Xác nhận'
            );
        });
}
