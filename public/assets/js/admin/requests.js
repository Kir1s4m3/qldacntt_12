// Shared handoff queue between employees and the responsible manager/technician.
import { store } from './store.js';
import { root, e, table, action, onAction, openForm, statusBadge } from './ui.js';
export function renderRequests({
    branch = store.branch,
    owner = 'Quản lý',
    validate = () => {},
    render,
}) {
    const rows = store.data.serviceRequests.filter(
        (x) => (branch === 'all' || x.branch === branch) && x.owner === owner
    );
    root.insertAdjacentHTML(
        'beforeend',
        `<section class="panel"><div class="panel-heading"><h2>Yêu cầu từ nhân viên · ${e(owner)}</h2></div>${table(
            ['Giao dịch / máy', 'Nhân viên', 'Nội dung', 'Trạng thái', 'Kết quả'],
            rows.map((x) => [
                `${e(x.transactionId)}<small>${e(x.booth)}</small>`,
                e(x.name),
                e(x.note),
                statusBadge(x.status),
                x.status === 'Đã xử lý'
                    ? e(x.resolution)
                    : action('Ghi kết quả xử lý', 'resolve-request', `data-id="${e(x.id)}"`),
            ])
        )}</section>`
    );
    onAction('resolve-request', (id) =>
        openForm(
            'Ghi kết quả xử lý',
            [
                {
                    type: 'note',
                    label: 'Chỉ ghi kết quả đã kiểm tra. Thao tác này không xác nhận thanh toán hay tạo lại lượt chụp.',
                },
                { name: 'resolution', label: 'Kết quả và hướng xử lý' },
            ],
            (values) => {
                validate();
                const row = rows.find((x) => x.id === id);
                if (!row || row.status === 'Đã xử lý')
                    throw new Error('Yêu cầu không còn chờ xử lý.');
                row.resolution = values.resolution;
                row.status = 'Đã xử lý';
                render();
            },
            'Xác nhận đã xử lý'
        )
    );
}
