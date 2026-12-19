'use strict';

const { createHash } = require('node:crypto');

const PARTITION = 'model';

function ownedRow(row) {
    return row.partitionKey === PARTITION && typeof row.BlobName === 'string' && !!row.BlobName &&
        row.rowKey === createHash('sha256').update(row.BlobName).digest('hex');
}

// Each transaction is confined to one partition and at most 100 operations.
async function submitBatches(table, actions) {
    for (let start = 0; start < actions.length; start += 100) {
        const batch = actions.slice(start, start + 100);
        const result = await table.submitTransaction(batch);
        if (result.subResponses.length !== batch.length ||
            result.subResponses.some(response => !(response.status >= 200 && response.status < 300)))
            throw new Error('Incomplete model table transaction');
    }
}

// Create one adapter per reconciliation. Keep the SDK clients across invocations.
function makeStore(container, table) {
    const ownedKeys = new Set();
    const reservedKeys = new Set();
    return {
        async listBlobs() {
            const blobs = [];
            for await (const { name, properties } of container.listBlobsFlat()) {
                const { contentLength, etag, copyStatus } = properties;
                if (!Number.isSafeInteger(contentLength) || contentLength < 0)
                    throw new Error('Unknown model length');
                if (!contentLength || (copyStatus && copyStatus !== 'success')) continue;
                blobs.push({ name, etag });
            }
            return blobs;
        },
        async listRows() {
            const rows = [];
            ownedKeys.clear();
            reservedKeys.clear();
            for await (const row of table.listEntities({
                queryOptions: { filter: "PartitionKey eq 'model'" }
            })) {
                if (row.partitionKey !== PARTITION) continue;
                if (ownedRow(row)) {
                    ownedKeys.add(row.rowKey);
                    rows.push(row);
                } else {
                    reservedKeys.add(row.rowKey);
                }
            }
            return rows;
        },
        async upsertRows(rows) {
            if (rows.some(row => !ownedRow(row) || reservedKeys.has(row.rowKey)))
                throw new Error('Refusing to overwrite an unmanaged row');
            await submitBatches(table, rows.map(row => ['upsert', row, 'Replace']));
        },
        async deleteRows(keys) {
            if (keys.some(key => !ownedKeys.has(key))) throw new Error('Refusing to remove an unmanaged row');
            await submitBatches(table, keys.map(rowKey => ['delete', { partitionKey: PARTITION, rowKey }]));
        }
    };
}

module.exports = { makeStore };
