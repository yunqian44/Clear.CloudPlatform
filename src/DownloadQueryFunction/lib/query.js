'use strict';

const { createHash } = require('node:crypto');

const headers = {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff'
};

const tools = {
    queryOptions: {
        filter: 'IsPublished eq true',
        select: ['PartitionKey', 'RowKey', 'IsPublished', 'Id', 'ToolName', 'Version', 'Platform',
            'BuildNumber', 'FileName', 'FileSize', 'BlobName', 'ReleaseNotes', 'SHA256', 'PublishedAt', 'IsSigned']
    },
    project: publicTool
};

const models = {
    queryOptions: {
        filter: "PartitionKey eq 'model'",
        select: ['PartitionKey', 'RowKey', 'ModelName', 'BlobName', 'BlobETag']
    },
    project: publicModel
};

function queryHandler(getClient, { queryOptions, project }) {
    return async (request, context) => {
        if (request.query.size || request.headers.has('authorization') || request.headers.has('x-functions-key')) {
            return { status: 400, headers, jsonBody: { error: 'Unexpected request parameters' } };
        }
        try {
            // The SDK follows continuation tokens. Never serve an incomplete list if a later page fails.
            const items = [];
            const rows = getClient().listEntities({ queryOptions, abortSignal: AbortSignal.timeout(20000) });
            for await (const row of rows) {
                const item = project(row);
                if (item) items.push(item);
            }
            return { status: 200, headers, jsonBody: { items } };
        } catch (error) {
            // SDK errors may contain private data, URLs and request details.
            const status = Number.isInteger(error?.statusCode) ? error.statusCode : 'unknown';
            context.error('Download query failed, status ' + status);
            return { status: 503, headers, jsonBody: { error: 'Download list unavailable' } };
        }
    };
}

function publicText(value) {
    return typeof value === 'string' && value.trim().length > 0 && !/[\p{Cc}\p{Cs}\p{Bidi_Control}]/u.test(value);
}

function safeBlob(path) {
    if (!publicText(path) || path.length > 1024 || /[\\:%?#]/u.test(path)) return false;
    return path.split('/').every(part => part && part.trim() === part && !part.startsWith('.'));
}

function key(value) {
    return typeof value === 'string' && /^[a-zA-Z0-9_-]{1,128}$/.test(value);
}

function readInteger(value) {
    // Edm.Int32 is a number. Edm.Int64 arrives as bigint or decimal text.
    if (typeof value === 'bigint' || (typeof value === 'string' && /^\d+$/.test(value))) value = Number(value);
    return Number.isSafeInteger(value) ? value : -1;
}

function publicTool(row) {
    if (row.IsPublished !== true || !key(row.partitionKey) || !key(row.rowKey)) return null;
    const id = row.Id?.type === 'Guid' ? row.Id.value : row.Id;
    if (typeof id !== 'string' || !/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id) ||
        ![row.ToolName, row.Version, row.Platform, row.FileName].every(publicText) || !safeBlob(row.BlobName))
        return null;
    const parts = row.BlobName.split('/');
    if (parts.length < 2 || parts[0] !== row.partitionKey || parts.at(-1) !== row.FileName) return null;
    const sizeBytes = readInteger(row.FileSize);
    const buildNumber = readInteger(row.BuildNumber ?? 0);
    if (sizeBytes <= 0 || buildNumber < 0 || buildNumber > 2147483647) return null;

    // Do not return the Table entity: additional columns may contain private release metadata.
    const item = {
        id, toolKey: row.partitionKey, rowKey: row.rowKey, name: row.ToolName, version: row.Version,
        platform: row.Platform, buildNumber, fileName: row.FileName, sizeBytes, blobName: row.BlobName
    };
    if (typeof row.ReleaseNotes === 'string') item.releaseNotes = row.ReleaseNotes;
    if (typeof row.SHA256 === 'string' && /^[a-f0-9]{64}$/i.test(row.SHA256)) item.sha256 = row.SHA256;
    if (typeof row.IsSigned === 'boolean') item.isSigned = row.IsSigned;
    const date = typeof row.PublishedAt === 'string' ? new Date(row.PublishedAt) : row.PublishedAt;
    if (date instanceof Date && Number.isFinite(date.getTime())) item.publishedAt = date.toISOString();
    return item;
}

function hash(text) {
    return createHash('sha256').update(text, 'utf8').digest('hex');
}

function publicModel(row) {
    if (row.partitionKey !== 'model' || !publicText(row.ModelName) || !publicText(row.BlobETag) ||
        !safeBlob(row.BlobName) || /^catalog\//i.test(row.BlobName) || row.rowKey !== hash(row.BlobName))
        return null;
    return {
        id: row.rowKey, name: row.ModelName, blobName: row.BlobName,
        revision: hash(row.BlobETag).slice(0, 16)
    };
}

module.exports = { queryHandler, tools, models };
