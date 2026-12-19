'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { reconcile } = require('../lib/sync');

function memoryStore(...names) {
    const rows = new Map();
    return {
        blobs: names.map(name => ({ name, etag: '"1"' })),
        rows,
        writes: [],
        async listBlobs() { return this.blobs; },
        async listRows() { return [...rows.values()]; },
        async upsertRows(batch) {
            this.writes.push('upsert');
            for (const row of batch) rows.set(row.rowKey, row);
        },
        async deleteRows(batch) {
            this.writes.push('delete');
            for (const key of batch) rows.delete(key);
        }
    };
}

test('initialize empty, upload Unicode file, replace at identical path, delete last file', async () => {
    const store = memoryStore();
    assert.deepEqual(await reconcile(store), { items: 0, upserted: 0, deleted: 0 });
    const blobName = '车间一/六轴 机器人_2.0+底座.GLB';
    const name = '六轴 机器人_2.0+底座';
    store.blobs.push({ name: blobName, etag: '"0x12"' });
    assert.deepEqual(await reconcile(store), { items: 1, upserted: 1, deleted: 0 });
    const [rowKey] = store.rows.keys();
    assert.match(rowKey, /^[a-f0-9]{64}$/);
    assert.deepEqual(store.rows.get(rowKey), {
        partitionKey: 'model', rowKey, ModelName: name, BlobName: blobName, BlobETag: '"0x12"'
    });

    store.blobs[0].etag = '"0x13"';
    await reconcile(store);
    assert.equal(store.rows.size, 1);
    assert.equal(store.rows.get(rowKey).BlobETag, '"0x13"');
    store.blobs = [];
    assert.deepEqual(await reconcile(store), { items: 0, upserted: 0, deleted: 1 });
    assert.equal(store.rows.size, 0);
    assert.deepEqual(store.writes, ['upsert', 'upsert', 'delete']);
});

test('exclude generated, hidden, unsafe, incomplete and non-model files', async () => {
    const accepted = ['A.arpkg', 'B.stp', 'C.STEP', 'D.usdz', 'E.zip', 'F.FBX', 'G.obj', 'H.3mf'];
    const store = memoryStore(
        ...accepted, 'catalog/v1.json', 'catalog/test.glb', 'Catalog/test.glb', '.hidden/model.glb',
        '.DS_Store', 'folder/.a.obj', 'part.part.glb', 'folder/~tmp.glb', 'tmp/A.glb', 'B.glb.tmp',
        'broken/../C.glb', './A.obj', 'a//b.zip', '/D.zip', 'folder/', 'a%2fb.obj', 'a\\b.glb',
        'https://bad.invalid/X.obj', 'X.zip?fake.zip', 'a\u0000.glb', 'a\u202e.glb',
        'a.asp', 'a.glb.html', 'a.xml', 'a.js', 'a.svg', 'a.exe', 'a.json', 'a.txt', 'a'
    );
    await reconcile(store);
    assert.deepEqual([...store.rows.values()].map(row => row.BlobName), accepted);
});

test('disambiguate duplicate stems, remain stable after reordering, clean up rows after rename', async () => {
    const store = memoryStore('B/夹具.glb', 'A/夹具.stp', 'A/夹具.glb', '车间/支架.glb');
    await reconcile(store);
    assert.deepEqual([...store.rows.values()].map(row => row.ModelName), ['A/夹具.glb', 'A/夹具.stp', 'B/夹具.glb', '支架']);
    store.writes = [];
    store.blobs.reverse();
    assert.deepEqual(await reconcile(store), { items: 4, upserted: 0, deleted: 0 });
    assert.deepEqual(store.writes, []);
    store.blobs = [{ name: 'A/夹具.glb', etag: '"1"' }, { name: '支架2.glb', etag: '"1"' }];
    assert.deepEqual(await reconcile(store), { items: 2, upserted: 2, deleted: 3 });
    assert.deepEqual([...store.rows.values()].map(row => row.ModelName), ['夹具', '支架2']);
    assert.deepEqual(store.writes, ['upsert', 'delete']);
});

test('repair a missing or damaged table row on the next run', async () => {
    const store = memoryStore('A.glb');
    await reconcile(store);
    store.rows.clear();
    store.writes = [];
    await reconcile(store);
    assert.deepEqual(store.writes, ['upsert']);
    const [row] = store.rows.values();
    row.ModelName = 'wrong';
    await reconcile(store);
    assert.deepEqual(store.writes, ['upsert', 'upsert']);
    assert.equal(store.rows.get(row.rowKey).ModelName, 'A');
});

test('read failures and malformed listings leave existing rows untouched', async () => {
    for (const fault of [
        { listBlobs: async () => { throw new Error('page failed'); } },
        { listBlobs: async () => null },
        { listBlobs: async () => [{ name: 'A.glb' }] },
        { listBlobs: async () => [null] },
        { listBlobs: async () => [{ name: 'A.glb', etag: '1' }, { name: 'A.glb', etag: '2' }] },
        { listRows: async () => { throw new Error('table error'); } },
        { listRows: async () => [{}] }
    ]) {
        const store = memoryStore('old.glb');
        await reconcile(store);
        store.writes = [];
        store.blobs = [];
        Object.assign(store, fault);
        await assert.rejects(reconcile(store));
        assert.deepEqual(store.writes, []);
        assert.equal(store.rows.size, 1);
    }
});

test('retry after a partial table write converges without redoing successful changes', async () => {
    const store = memoryStore('old.glb');
    await reconcile(store);
    store.blobs = [{ name: 'new.glb', etag: '"2"' }];
    store.writes = [];
    const { deleteRows } = store;
    store.deleteRows = async () => { throw new Error('table write failed'); };
    await assert.rejects(reconcile(store), /table write failed/);
    assert.deepEqual([...store.rows.values()].map(row => row.ModelName), ['old', 'new']);
    store.deleteRows = deleteRows;
    assert.deepEqual(await reconcile(store), { items: 1, upserted: 0, deleted: 1 });
    assert.deepEqual([...store.rows.values()].map(row => row.ModelName), ['new']);
    assert.deepEqual(store.writes, ['upsert', 'delete']);
});

test('sync thousands of model rows beyond the former 4 MiB limit', async () => {
    const store = memoryStore();
    store.blobs = Array.from({ length: 3200 }, (_, i) => ({ name: '型'.repeat(260) + i + '.glb', etag: '1' }));
    assert.deepEqual(await reconcile(store), { items: 3200, upserted: 3200, deleted: 0 });
    assert.equal(store.rows.size, 3200);
    assert.deepEqual(await reconcile(store), { items: 3200, upserted: 0, deleted: 0 });
    assert.deepEqual(store.writes, ['upsert']);
});
