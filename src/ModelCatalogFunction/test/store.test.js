'use strict';

const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const test = require('node:test');
const { makeStore } = require('../lib/store');
const { reconcile } = require('../lib/sync');

function fixture() {
    const client = {
        blobs: [],
        entities: [],
        batches: [],
        // The container exposes listing only. Reconciliation cannot open, change or delete blobs.
        async *listBlobsFlat() { yield* this.blobs; },
        async *listEntities({ queryOptions }) {
            assert.equal(queryOptions.filter, "PartitionKey eq 'model'");
            yield* this.entities;
        },
        async submitTransaction(batch) {
            this.batches.push(batch);
            return { subResponses: batch.map(() => ({ status: 204 })) };
        }
    };
    return { client, store: makeStore(client, client) };
}

function managedRow(BlobName) {
    return { partitionKey: 'model', BlobName, rowKey: createHash('sha256').update(BlobName).digest('hex') };
}

test('sync only complete nonempty models using blob metadata alone', async () => {
    const { client, store } = fixture();
    client.blobs = [
        { name: '夹具.glb', properties: { contentLength: 100, etag: '"1"' } },
        { name: 'empty.zip', properties: { contentLength: 0, etag: '"2"' } },
        { name: 'copy.glb', properties: { contentLength: 35, copyStatus: 'pending', etag: '"3"' } },
        { name: 'catalog/old.glb', properties: { contentLength: 100, etag: '"4"' } },
        { name: 'catalog/v1.json', properties: { contentLength: 10_000_000, etag: '"5"' } }
    ];
    await reconcile(store);
    assert.deepEqual(client.batches, [[['upsert', {
        ...managedRow('夹具.glb'), ModelName: '夹具', BlobETag: '"1"'
    }, 'Replace']]]);
});

test('a failed continuation in either listing prevents all writes', async () => {
    for (const listing of ['listBlobsFlat', 'listEntities']) {
        const { client, store } = fixture();
        client.blobs = [{ name: 'new.zip', properties: { contentLength: 2, etag: '"2"' } }];
        client.entities = [managedRow('old.glb')];
        const firstPage = client[listing].bind(client);
        client[listing] = async function* (...args) {
            yield* firstPage(...args);
            throw new Error('Next page failed');
        };
        await assert.rejects(reconcile(store), /Next page failed/);
        assert.deepEqual(client.batches, []);
    }
});

test('respect manual rows, other partitions, unrelated SHA keys and transaction boundaries', async () => {
    const { client, store } = fixture();
    const owned = Array.from({ length: 101 }, (_, i) => managedRow(i + '.glb'));
    client.entities = [
        ...owned,
        { ...managedRow('different.glb'), partitionKey: 'manual' },
        { ...managedRow('manual.glb'), rowKey: 'user' },
        { ...managedRow('keep.glb'), rowKey: '9'.repeat(64) }
    ];
    await reconcile(store);
    assert.deepEqual(client.batches.map(batch => batch.length), [100, 1]);
    assert.deepEqual(client.batches.flat(),
        owned.map(({ partitionKey, rowKey }) => ['delete', { partitionKey, rowKey }]));
    await assert.rejects(store.deleteRows(['user']), /unmanaged/);
    await assert.rejects(store.deleteRows(['9'.repeat(64)]), /unmanaged/);
    await assert.rejects(store.upsertRows([{ ...managedRow('x'), partitionKey: 'manual' }]), /unmanaged/);
});

test('incomplete upserts abort before deletion and ambiguous blob metadata fails closed', async () => {
    const { client, store } = fixture();
    client.entities = [managedRow('old.glb')];
    client.blobs = [{ name: 'new.zip', properties: { contentLength: 2, etag: '"2"' } }];
    client.submitTransaction = async batch => {
        client.batches.push(batch);
        return { subResponses: [{ status: 409 }] };
    };
    await assert.rejects(reconcile(store), /transaction/);
    client.blobs = [{ name: 'x.zip', properties: {} }];
    await assert.rejects(reconcile(store), /length/);
    assert.deepEqual(client.batches.flat().map(action => action[0]), ['upsert']);
});
