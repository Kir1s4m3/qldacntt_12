import { store, branchName } from '../admin/store.js';
export { store, branchName };
export const roles = ['Nhân viên trực ca', 'Kỹ thuật viên', 'Media'];
export const profile = () =>
    store.data.accounts.find((x) => x.id === document.querySelector('#staff-profile').value);
export const now = () => document.querySelector('#staff-clock').value;
export const myShifts = () => store.data.shifts.filter((x) => x.name === profile()?.name);
export const todayShift = () =>
    myShifts().find(
        (x) =>
            x.date === now().slice(0, 10) &&
            now() <= `${x.date}T${x.end}` &&
            now() >= `${x.date}T${x.start}`
    ) || myShifts().find((x) => x.date === now().slice(0, 10));
export function guard(role) {
    if (!profile() || profile().status !== 'Hoạt động')
        throw new Error('Tài khoản không hoạt động.');
    if (role && profile().role !== role) throw new Error('Công việc không thuộc vai trò này.');
    if (!now()) throw new Error('Hãy chọn thời điểm mô phỏng hợp lệ.');
}
export function working(role) {
    guard(role);
    const shift = todayShift();
    if (
        !shift?.checkin ||
        shift.checkout ||
        now() < `${shift.date}T${shift.start}` ||
        now() > `${shift.date}T${shift.end}`
    )
        throw new Error('Bạn cần vào ca và thực hiện trong giờ làm được phân công.');
    return shift;
}
export const scope = () => todayShift()?.branch || profile()?.branch;
export const shiftRows = (shift) =>
    store.data.transactions.filter(
        (x) =>
            x.branch === shift.branch &&
            x.time >= `${shift.date}T${shift.start}` &&
            x.time < `${shift.date}T${shift.end}`
    );
export const panel = (title, body) =>
    `<section class="panel"><div class="panel-heading"><h2>${title}</h2></div>${body}</section>`;
