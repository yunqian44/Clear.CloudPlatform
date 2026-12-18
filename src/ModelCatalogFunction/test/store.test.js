'use strict';

const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { Readable } = require('node:stream');
const test = require('node:test');
const { makeStore } = require('../lib/store');
const { reconcile } = require('../lib/sync');

function fixture() {
    const client = {
        blobs: [],
        entities: [],
        uploads: [],
        batches: [],
        getBlockBlobClient(path) {
            assert.equal(path, 'catalog/v1.json');
            return this;
        },
        async download() { throw { statusCode: 404, code: 'BlobNotFound' }; },
        async upload(body, length, options) {
            assert.equal(length, body.length);
            this.uploads.push({ text: body.toString('utf8'), ...options });
        },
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

test('list only complete nonempty models, publish JSON conditionally using byte length', async () => {
    const { client, store } = fixture();
    client.blobs = [
        { name: '夹具.glb', properties: { contentLength: 100, etag: '"1"' } },
        { name: 'empty.zip', properties: { contentLength: 0, etag: '"2"' } },
        { name: 'copy.glb', properties: { contentLength: 35, copyStatus: 'pending', etag: '"3"' } }
    ];
    await reconcile(store);
    assert.equal(client.batches.length, 1);
    assert.equal(client.batches[0][0][0], 'upsert');
    assert.equal(client.batches[0][0][2], 'Replace');
    assert.deepEqual(client.uploads, [{
        text: JSON.stringify({ schema: 1, items: [{ name: '夹具', blobName: '夹具.glb', etag: '"1"' }] }),
        conditions: { ifNoneMatch: '*' },
        blobHTTPHeaders: { blobContentType: 'application/json', blobCacheControl: 'no-store' }
    }]);
});

test('carry forward the exact catalog ETag and propagate failed preconditions', async () => {
    const { client, store } = fixture();
    const contents = Buffer.from('{"schema":1,"items":[]}');
    client.download = async () => ({
        readableStreamBody: Readable.from([contents]), etag: '"etag"', contentLength: contents.length
    });
    await reconcile(store);
    assert.equal(client.uploads.length, 0);
    client.blobs.push({ name: 'new.zip', properties: { contentLength: 2, etag: '"2"' } });
    client.upload = async (_body, _size, options) => {
        assert.deepEqual(options.conditions, { ifMatch: '"etag"' });
        throw new Error('Precondition failed');
    };
    await assert.rejects(reconcile(store), /Precondition failed/);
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

test('incomplete batches or ambiguous storage failures do not overwrite a published catalog', async () => {
    const { client, store } = fixture();
    client.entities = [managedRow('old.glb')];
    client.submitTransaction = async () => ({ subResponses: [{ status: 409 }] });
    await assert.rejects(reconcile(store), /transaction/);
    client.blobs = [{ name: 'x.zip', properties: {} }];
    await assert.rejects(reconcile(store), /length/);
    client.download = async () => { throw Object.assign(new Error('no container'), { statusCode: 404 }); };
    await assert.rejects(reconcile(store), /no container/);
    assert.equal(client.uploads.length, 0);
});
