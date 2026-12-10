import {
    store,
    branchName,
    profile,
    now,
    todayShift,
    working,
    guard,
    scope,
    shiftRows,
    panel,
} from './context.js';
import { newId } from '../admin/store.js';
import {
    root,
    e,
    money,
    heading,
    stats,
    table,
    action,
    onAction,
    openForm,
    statusBadge,
    transactionTable,
} from '../admin/ui.js';
export function renderService(render) {
    const shift = todayShift();
    const rows = shift ? shiftRows(shift).filter((x) => x.time <= now()) : [];
    root.innerHTML =
        heading(
            'Phục vụ trong ca',
            'Khách chọn máy → khung ảnh → số bản in → thanh toán QR → hệ thống mở lượt → chụp ảnh.'
        ) +
        `<div class="notice">Thanh toán thành công được tự động cấp lượt. Nhân viên tra cứu và ghi nhận trường hợp lỗi để xử lý; không xác nhận tiền thủ công.</div>` +
        panel(
            'Máy chụp tại cơ sở',
            table(
                ['Máy chụp', 'Trạng thái', 'Giấy / mực'],
                store.data.equipment
                    .filter((x) => x.branch === scope())
                    .map((x) => [e(x.name), statusBadge(x.status), `${x.paper} tờ / ${x.ink}%`])
            )
        ) +
        panel(
            'Giao dịch trong ca của tôi',
            `<div class="table-toolbar"><label class="field">Tra cứu mã giao dịch<input id="staff-search" type="search" placeholder="Ví dụ: PR1006"></label></div><div id="staff-transactions"></div>`
        ) +
        panel(
            'Yêu cầu đã ghi nhận',
            table(
                ['Mã giao dịch', 'Nội dung', 'Phụ trách', 'Trạng thái', 'Kết quả'],
                store.data.serviceRequests
                    .filter((x) => x.accountId === profile().id)
                    .map((x) => [
                        e(x.transactionId),
                        e(x.note),
                        e(x.owner),
                        statusBadge(x.status),
                        e(x.resolution || 'Đang chờ xử lý'),
                    ])
            )
        );
    function draw(query = '') {
        document.querySelector('#staff-transactions').innerHTML = table(
            ['Giao dịch', 'Máy / thời gian', 'Số tiền', 'Thanh toán', 'Lượt chụp', 'Hỗ trợ'],
            rows
                .filter((x) => x.id.toLowerCase().includes(query.toLowerCase()))
                .map((x) => [
                    e(x.id),
                    `${e(x.booth)}<small>${e(x.time.slice(11))}</small>`,
                    money(x.amount),
                    statusBadge(x.status),
                    e(
                        store.data.captureSessions.find((y) => y.transactionId === x.id)?.status ||
                            'Chưa cấp lượt'
                    ),
                    action('Ghi nhận sự cố', 'request', `data-id="${e(x.id)}"`),
                ])
        );
        onAction('request', (id) =>
            openForm(
                'Ghi nhận yêu cầu hỗ trợ',
                [
                    {
                        type: 'note',
                        label: `Giao dịch ${id}. Không thay đổi trạng thái thanh toán.`,
                    },
                    {
                        name: 'owner',
                        label: 'Chuyển cho',
                        type: 'select',
                        options: ['Quản lý', 'Kỹ thuật viên'],
                    },
                    { name: 'note', label: 'Mô tả sự cố' },
                ],
                (values) => {
                    const active = working('Nhân viên trực ca');
                    const tx = shiftRows(active).find((x) => x.id === id && x.time <= now());
                    if (!tx) throw new Error('Giao dịch không thuộc ca của bạn.');
                    if (
                        store.data.serviceRequests.some(
                            (x) => x.transactionId === id && x.status !== 'Đã xử lý'
                        )
                    )
                        throw new Error('Giao dịch đã có yêu cầu đang xử lý.');
                    store.data.serviceRequests.push({
                        ...values,
                        id: newId('YC'),
                        transactionId: id,
                        booth: tx.booth,
                        branch: tx.branch,
                        shiftId: active.id,
                        accountId: profile().id,
                        name: profile().name,
                        time: now(),
                        status: 'Chờ xử lý',
                    });
                    render();
                },
                'Ghi nhận yêu cầu'
            )
        );
    }
    draw();
    document.querySelector('#staff-search').oninput = (event) => draw(event.target.value);
}
export function renderClosing(render, navigate) {
    const shift = todayShift();
    root.innerHTML = heading(
        'Đối chiếu và chốt ca',
        'Kiểm tra giao dịch, báo sai lệch cho quản lý, sau đó xác nhận kết quả ca của mình.'
    );
    if (!shift) {
        root.innerHTML += '<div class="empty-state">Không có ca trong ngày đã chọn.</div>';
        return;
    }
    const rows = shiftRows(shift),
        success = rows.filter((x) => x.status === 'Thành công'),
        amount = success.reduce((sum, x) => sum + x.amount, 0);
    const closed = store.data.closings.some(
        (x) =>
            x.branch === shift.branch &&
            x.date === shift.date &&
            x.start < shift.end &&
            x.end > shift.start
    );
    const pending = store.data.serviceRequests.filter(
        (x) => x.shiftId === shift.id && x.status !== 'Đã xử lý'
    );
    root.innerHTML +=
        stats([
            ['Ca làm', `${shift.start} – ${shift.end}`, branchName(shift.branch)],
            ['Thành công', success.length + ' giao dịch', 'Không tính giao dịch chưa thanh toán'],
            ['Tổng tiền', money(amount), 'Tự tổng hợp từ giao dịch'],
            ['Yêu cầu đang chờ', String(pending.length), 'Cần xử lý trước khi chốt'],
        ]) +
        panel('Đối chiếu giao dịch', transactionTable(rows)) +
        `<div class="staff-closing"><p>${closed ? 'Khoảng thời gian này đã được chốt.' : 'Kiểm tra danh sách và tổng tiền trước khi xác nhận. Khi có sai lệch, ghi nhận yêu cầu tại mục Phục vụ trong ca.'}</p>${!closed ? action('Xác nhận chốt ca', 'staff-close') : statusBadge('Đã chốt') + action('Tiếp tục kết thúc ca', 'finish-after-closing')}</div>`;
    onAction('finish-after-closing', () => navigate('workday'));
    onAction('staff-close', () =>
        openForm(
            'Xác nhận kết quả ca',
            [
                {
                    type: 'note',
                    label: `${shift.date} · ${shift.start}–${shift.end}: ${success.length} giao dịch thành công, tổng ${money(amount)}.`,
                },
            ],
            () => {
                guard('Nhân viên trực ca');
                if (
                    !shift.checkin ||
                    shift.name !== profile().name ||
                    now() < `${shift.date}T${shift.end}`
                )
                    throw new Error('Chỉ chốt sau khi kết thúc ca đã chấm công vào.');
                if (
                    store.data.serviceRequests.some(
                        (x) => x.shiftId === shift.id && x.status !== 'Đã xử lý'
                    )
                )
                    throw new Error(
                        'Còn yêu cầu cần xử lý. Hãy kiểm tra với quản lý/kỹ thuật viên.'
                    );
                if (
                    store.data.closings.some(
                        (x) =>
                            x.branch === shift.branch &&
                            x.date === shift.date &&
                            x.start < shift.end &&
                            x.end > shift.start
                    )
                )
                    throw new Error('Ca này đã được chốt.');
                store.data.closings.push({
                    id: newId('CHOT'),
                    shiftId: shift.id,
                    branch: shift.branch,
                    date: shift.date,
                    start: shift.start,
                    end: shift.end,
                    name: profile().name,
                    count: success.length,
                    amount,
                });
                render();
            },
            'Đã đối chiếu, chốt ca'
        )
    );
}
