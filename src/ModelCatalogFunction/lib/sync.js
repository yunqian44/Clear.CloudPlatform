'use strict';

const { createHash } = require('node:crypto');

const MODEL_EXTENSIONS = new Set([
    'arpkg', 'glb', 'gltf', 'obj', 'stl', 'fbx', 'ply', '3mf', '3ds', 'dae',
    'usd', 'usda', 'usdc', 'usdz', 'blend', 'skp', '3dm', 'x3d', 'wrl',
    'step', 'stp', 'iges', 'igs', 'ifc', 'dwg', 'dxf', 'dgn', 'rvt', 'rfa',
    'sldprt', 'sldasm', 'ipt', 'iam', 'prt', 'asm', 'catpart', 'catproduct',
    'jt', 'x_t', 'x_b', 'sat', 'zip', '7z', 'rar'
]);

function modelStem(path) {
    if (/[\p{Cc}\p{Cs}\p{Bidi_Control}\\:%?#]/u.test(path)) return null;
    const parts = path.split('/');
    if (parts[0].toLowerCase() === 'catalog' || parts.some(part =>
        !part || part.trim() !== part || /^[.~]|[.~]$/.test(part) ||
        /^(?:__MACOSX|tmp|temp)$/i.test(part))) return null;
    const file = parts.at(-1);
    const dot = file.lastIndexOf('.');
    if (dot < 1 || !MODEL_EXTENSIONS.has(file.slice(dot + 1).toLowerCase())) return null;
    const stem = file.slice(0, dot).trim();
    return /[.~]$|\.(tmp|temp|part|partial|crdownload)$/i.test(stem) ? null : stem;
}

function validETag(etag) {
    return typeof etag === 'string' && etag.trim() !== '' && etag.length <= 256 &&
        !/[\p{Cc}\p{Cs}]/u.test(etag);
}

function modelItems(blobs) {
    if (!Array.isArray(blobs)) throw new Error('Missing blob listing');
    const items = [];
    const paths = new Set();
    const counts = new Map();
    for (const blob of blobs) {
        const path = blob?.name;
        if (typeof path !== 'string' || !path || path.length > 1024 || paths.has(path))
            throw new Error('Invalid or duplicate blob in listing');
        paths.add(path);
        const name = modelStem(path);
        if (!name) continue;
        if (!validETag(blob.etag)) throw new Error('Missing or invalid model ETag');
        items.push({ name, blobName: path, etag: blob.etag });
        counts.set(name, (counts.get(name) ?? 0) + 1);
    }
    // Only show the full relative path for ambiguous file names.
    for (const item of items) {
        if (counts.get(item.name) > 1) item.name = item.blobName;
    }
    return items.sort((a, b) => a.blobName < b.blobName ? -1 : a.blobName > b.blobName ? 1 : 0);
}

async function reconcile(store) {
    // The adapter must enumerate every page or throw. No writes until both lists are complete.
    const items = modelItems(await store.listBlobs());
    const rows = await store.listRows();
    if (!Array.isArray(rows)) throw new Error('Missing model rows');
    const existing = new Map();
    for (const row of rows) {
        if (typeof row?.rowKey !== 'string' || !row.rowKey || existing.has(row.rowKey))
            throw new Error('Invalid or duplicate model row');
        existing.set(row.rowKey, row);
    }
    const changes = [];
    for (const { name, blobName, etag } of items) {
        const rowKey = createHash('sha256').update(blobName).digest('hex');
        const row = existing.get(rowKey);
        if (!row || row.ModelName !== name || row.BlobName !== blobName || row.BlobETag !== etag) {
            changes.push({ partitionKey: 'model', rowKey, ModelName: name, BlobName: blobName, BlobETag: etag });
        }
        existing.delete(rowKey);
    }

    // Upsert before removing obsolete keys. A retry reconciles only the outstanding changes.
    if (changes.length) await store.upsertRows(changes);
    if (existing.size) await store.deleteRows([...existing.keys()]);
    return { items: items.length, upserted: changes.length, deleted: existing.size };
}

module.exports = { reconcile };
