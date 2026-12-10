const DB_NAME = 'photorain_kiosk_v1';
const DB_VERSION = 1;

function openDb() {
    return new Promise((resolve, reject) => {
        if (!('indexedDB' in window)) {
            reject(new Error('Trình duyệt không hỗ trợ IndexedDB.'));
            return;
        }
        const request = indexedDB.open(DB_NAME, DB_VERSION);
        request.onupgradeneeded = () => {
            const db = request.result;
            if (!db.objectStoreNames.contains('sessions')) {
                db.createObjectStore('sessions', { keyPath: 'session_code' });
            }
            if (!db.objectStoreNames.contains('blobs')) {
                const store = db.createObjectStore('blobs', { keyPath: 'key' });
                store.createIndex('by_session', 'session_code', { unique: false });
            }
        };
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error || new Error('Không mở được IndexedDB.'));
    });
}

function runTx(storeNames, mode, fn) {
    return openDb().then(
        (db) =>
            new Promise((resolve, reject) => {
                const tx = db.transaction(storeNames, mode);
                let txDone = false;
                let fnDone = false;
                let result;
                let settled = false;

                const maybeResolve = () => {
                    if (!settled && txDone && fnDone) {
                        settled = true;
                        db.close();
                        resolve(result);
                    }
                };
                const fail = (err) => {
                    if (!settled) {
                        settled = true;
                        try {
                            db.close();
                        } catch {}
                        reject(err);
                    }
                };

                tx.oncomplete = () => {
                    txDone = true;
                    maybeResolve();
                };
                tx.onerror = () => fail(tx.error || new Error('Lỗi ghi IndexedDB.'));
                tx.onabort = () => fail(tx.error || new Error('Giao dịch IndexedDB bị hủy.'));

                Promise.resolve(fn(tx))
                    .then((value) => {
                        result = value;
                        fnDone = true;
                        maybeResolve();
                    })
                    .catch((err) => {
                        try {
                            tx.abort();
                        } catch {}
                        fail(err);
                    });
            })
    );
}

function reqPromise(req) {
    return new Promise((resolve, reject) => {
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(req.error || new Error('Lỗi truy vấn IndexedDB.'));
    });
}

export function saveSessionMeta(meta) {
    return runTx(['sessions'], 'readwrite', (tx) =>
        reqPromise(
            tx.objectStore('sessions').put({
                ...meta,
                updated_at: Date.now(),
            })
        )
    );
}

export function getSessionMeta(sessionCode) {
    return runTx(['sessions'], 'readonly', (tx) =>
        reqPromise(tx.objectStore('sessions').get(sessionCode))
    );
}

export function listSessions() {
    return runTx(['sessions'], 'readonly', (tx) =>
        reqPromise(tx.objectStore('sessions').getAll()).then((rows) => rows || [])
    );
}

export function listBackgroundSessions() {
    return listSessions().then((rows) => rows.filter((row) => Boolean(row.background_recovery)));
}

export function saveShotBlob(sessionCode, slot, blob, mimeType) {
    return runTx(['blobs'], 'readwrite', (tx) =>
        reqPromise(
            tx.objectStore('blobs').put({
                key: `${sessionCode}:${slot}`,
                session_code: sessionCode,
                slot,
                blob,
                mime_type: mimeType || blob.type || 'image/jpeg',
                uploaded: false,
                updated_at: Date.now(),
            })
        )
    );
}

export function getSessionBlobs(sessionCode) {
    return runTx(['blobs'], 'readonly', (tx) =>
        reqPromise(tx.objectStore('blobs').index('by_session').getAll(sessionCode)).then((rows) => {
            const map = {};
            for (const row of rows || []) {
                map[row.slot] = row;
            }
            return map;
        })
    );
}

export function markBlobUploaded(sessionCode, slot) {
    return runTx(['blobs'], 'readwrite', async (tx) => {
        const store = tx.objectStore('blobs');
        const key = `${sessionCode}:${slot}`;
        const existing = await reqPromise(store.get(key));
        if (existing) {
            existing.uploaded = true;
            existing.updated_at = Date.now();
            await reqPromise(store.put(existing));
        }
    });
}

export function deleteSession(sessionCode) {
    return runTx(['sessions', 'blobs'], 'readwrite', async (tx) => {
        await reqPromise(tx.objectStore('sessions').delete(sessionCode));
        const blobStore = tx.objectStore('blobs');
        const rows = await reqPromise(blobStore.index('by_session').getAllKeys(sessionCode));
        for (const key of rows || []) {
            await reqPromise(blobStore.delete(key));
        }
    });
}
