'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { reconcile } = require('../lib/sync');

function memoryStore(...names) {
    const rows = new Map();
    let revision = 0;
    return {
        blobs: names.map(name => ({ name, etag: '"1"' })),
        rows,
        catalog: null,
        writes: [],
        async listBlobs() { return this.blobs; },
        async listRows() { return [...rows.values()]; },
        async readCatalog() { return this.catalog; },
        async upsertRows(batch) {
            this.writes.push('upsert');
            for (const row of batch) rows.set(row.rowKey, row);
        },
        async deleteRows(batch) {
            this.writes.push('delete');
            for (const key of batch) rows.delete(key);
        },
        async writeCatalog(text, expected) {
            assert.equal(expected, this.catalog?.etag ?? null);
            this.writes.push('catalog');
            this.catalog = { text, etag: String(++revision) };
        },
        items() { return JSON.parse(this.catalog.text).items; }
    };
}

test('initialize empty, upload Unicode file, replace at identical path, delete last file', async () => {
    const store = memoryStore();
    assert.deepEqual(await reconcile(store), { items: 0, upserted: 0, deleted: 0, catalogUpdated: true });
    assert.deepEqual(JSON.parse(store.catalog.text), { schema: 1, items: [] });
    const blobName = '车间一/六轴 机器人_2.0+底座.GLB';
    const name = '六轴 机器人_2.0+底座';
    store.blobs.push({ name: blobName, etag: '"0x12"' });
    assert.deepEqual(await reconcile(store), { items: 1, upserted: 1, deleted: 0, catalogUpdated: true });
    const [rowKey] = store.rows.keys();
    assert.match(rowKey, /^[a-f0-9]{64}$/);
    assert.deepEqual(store.rows.get(rowKey), {
        partitionKey: 'model', rowKey, ModelName: name, BlobName: blobName, BlobETag: '"0x12"'
    });
    assert.deepEqual(store.items(), [{ name, blobName, etag: '"0x12"' }]);

    store.blobs[0].etag = '"0x13"';
    await reconcile(store);
    assert.equal(store.rows.size, 1);
    assert.equal(store.rows.get(rowKey).BlobETag, '"0x13"');
    assert.deepEqual(store.items(), [{ name, blobName, etag: '"0x13"' }]);
    store.blobs = [];
    assert.deepEqual(await reconcile(store), { items: 0, upserted: 0, deleted: 1, catalogUpdated: true });
    assert.equal(store.rows.size, 0);
    assert.deepEqual(store.items(), []);
    assert.deepEqual(store.writes, ['catalog', 'upsert', 'catalog', 'upsert', 'catalog', 'delete', 'catalog']);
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
    assert.deepEqual(store.items().map(item => item.blobName), accepted);
    assert.deepEqual([...store.rows.values()].map(row => row.BlobName), accepted);
});

test('disambiguate duplicate stems, remain stable after reordering, clean up rows after rename', async () => {
    const store = memoryStore('B/夹具.glb', 'A/夹具.stp', 'A/夹具.glb', '车间/支架.glb');
    await reconcile(store);
    assert.deepEqual(store.items().map(item => item.name), ['A/夹具.glb', 'A/夹具.stp', 'B/夹具.glb', '支架']);
    store.writes = [];
    store.blobs.reverse();
    assert.deepEqual(await reconcile(store), { items: 4, upserted: 0, deleted: 0, catalogUpdated: false });
    assert.deepEqual(store.writes, []);
    store.blobs = [{ name: 'A/夹具.glb', etag: '"1"' }, { name: '支架2.glb', etag: '"1"' }];
    assert.deepEqual(await reconcile(store), { items: 2, upserted: 2, deleted: 3, catalogUpdated: true });
    assert.deepEqual(store.items().map(item => item.name), ['夹具', '支架2']);
    assert.deepEqual(store.writes, ['upsert', 'delete', 'catalog']);
});

test('repair table and catalog independently if one is missing or damaged', async () => {
    const store = memoryStore('A.glb');
    await reconcile(store);
    store.rows.clear();
    store.writes = [];
    await reconcile(store);
    assert.deepEqual(store.writes, ['upsert']);
    store.catalog.text = '{invalid';
    await reconcile(store);
    assert.deepEqual(store.writes, ['upsert', 'catalog']);
    assert.equal(store.items()[0].name, 'A');
});

test('read failures and malformed listings leave the last successful snapshot untouched', async () => {
    for (const fault of [
        { readCatalog: async () => undefined },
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
        const previous = store.catalog;
        store.writes = [];
        store.blobs = [];
        Object.assign(store, fault);
        await assert.rejects(reconcile(store));
        assert.deepEqual(store.writes, []);
        assert.equal(store.rows.size, 1);
        assert.equal(store.catalog, previous);
    }
});

test('retry after a partial table or catalog write converges without redoing successful changes', async () => {
    const store = memoryStore('old.glb');
    await reconcile(store);
    store.blobs = [{ name: 'new.glb', etag: '"2"' }];
    store.writes = [];
    const { deleteRows, writeCatalog } = store;
    store.deleteRows = async () => { throw new Error('table write failed'); };
    await assert.rejects(reconcile(store), /table write failed/);
    assert.equal(store.items()[0].name, 'old');
    store.deleteRows = deleteRows;
    store.writeCatalog = async () => { throw new Error('ETag conflict'); };
    await assert.rejects(reconcile(store), /ETag conflict/);
    assert.equal(store.items()[0].name, 'old');
    store.writeCatalog = writeCatalog;
    await reconcile(store);
    assert.equal(store.items()[0].name, 'new');
    assert.deepEqual(store.writes, ['upsert', 'delete', 'catalog']);
});

test('limit applies to UTF-8 bytes before any mutation', async () => {
    const store = memoryStore();
    store.blobs = Array.from({ length: 3200 }, (_, i) => ({ name: '型'.repeat(260) + i + '.glb', etag: '1' }));
    await assert.rejects(reconcile(store), /4 MiB/);
    assert.deepEqual(store.writes, []);
});
