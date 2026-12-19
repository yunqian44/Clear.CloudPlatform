'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { HttpRequest } = require('@azure/functions');
const { TableClient } = require('@azure/data-tables');
const { queryHandler, tools, models } = require('../lib/query');

const release = {
    partitionKey: 'arinspect', rowKey: '0000000014-android', IsPublished: true,
    Id: '893011e7-acaa-4dde-bb15-84ab529b655b', ToolName: 'ARInspect', Version: '1.9', Platform: 'Android',
    FileName: 'ARInspect-1.9-14.apk', FileSize: 44795105, BuildNumber: 14,
    BlobName: 'arinspect/1.9/14/android/ARInspect-1.9-14.apk', IsSigned: true, SHA256: 'a'.repeat(64),
    ReleaseNotes: '更新说明', PublishedAt: '2026-12-18T17:49:26+08:00', GitCommit: 'private', GitHubRunId: 'private'
};

function model(path = '产线 A/定位夹具.glb') {
    return {
        partitionKey: 'model', rowKey: createHash('sha256').update(path).digest('hex'),
        ModelName: '定位夹具', BlobName: path, BlobETag: '"original"', Other: 'private'
    };
}

function request(query = '', headers = {}) {
    return new HttpRequest({ method: 'GET', url: 'https://example.invalid/api/v1/tools' + query, headers });
}

test('Azure SDK reads both pages, projects only public fields and converts integer, GUID and date types', async () => {
    const requests = [];
    const httpClient = {
        async sendRequest(req) {
            const url = new URL(req.url);
            requests.push(url);
            const first = !url.searchParams.has('NextRowKey');
            const headers = new Headers({ 'content-type': 'application/json;odata=minimalmetadata' });
            headers.toJSON = () => Object.fromEntries(headers);
            if (first) {
                headers.set('x-ms-continuation-NextPartitionKey', 'arinspect');
                headers.set('x-ms-continuation-NextRowKey', 'next');
            }
            const { partitionKey, rowKey, ...data } = release;
            const row = { ...data, PartitionKey: partitionKey, RowKey: first ? rowKey : 'next' };
            if (!first) Object.assign(row, {
                FileSize: '4294967297', 'FileSize@odata.type': 'Edm.Int64',
                'Id@odata.type': 'Edm.Guid', 'PublishedAt@odata.type': 'Edm.DateTime'
            });
            return { request: req, status: 200, headers, bodyAsText: JSON.stringify({ value: [row] }) };
        }
    };
    const client = new TableClient('https://offline.invalid', 'ToolReleases', { httpClient });
    const result = await queryHandler(() => client, tools)(request(), console);
    assert.equal(result.status, 200);
    assert.equal(result.headers['cache-control'], 'no-store');
    assert.equal(requests.length, 2);
    assert.equal(requests[1].searchParams.get('NextRowKey'), 'next');
    for (const url of requests) {
        assert.equal(url.searchParams.get('$filter'), 'IsPublished eq true');
        assert.doesNotMatch(url.searchParams.get('$select'), /GitCommit|GitHubRunId/);
    }
    const expected = {
        id: release.Id, toolKey: 'arinspect', rowKey: release.rowKey, name: 'ARInspect', version: '1.9',
        platform: 'Android', buildNumber: 14, fileName: release.FileName, sizeBytes: 44795105,
        blobName: release.BlobName, releaseNotes: release.ReleaseNotes, sha256: release.SHA256, isSigned: true,
        publishedAt: '2026-12-18T09:49:26.000Z'
    };
    assert.deepEqual(result.jsonBody, { items: [expected, { ...expected, rowKey: 'next', sizeBytes: 4294967297 }] });
    assert.doesNotThrow(() => JSON.stringify(result.jsonBody));
});

test('tool rows must be published and have safe paths and valid types', () => {
    for (const change of [
        { IsPublished: false }, { IsPublished: 'true' }, { IsPublished: undefined }, { Id: 'x' }, { ToolName: ' ' },
        { rowKey: 'a/b' }, { partitionKey: 'other' }, { FileName: 'different.apk' },
        { BlobName: 'arinspect/../' + release.FileName }, { BlobName: 'arinspect/%2F/' + release.FileName },
        { BlobName: 'arinspect/a?token=b/' + release.FileName }, { BlobName: 'arinspect/\\x/' + release.FileName },
        { FileSize: -1 }, { FileSize: 0n }, { FileSize: true }, { FileSize: '1.0' },
        { FileSize: 9007199254740993n }, { BuildNumber: 2147483648 }, { BuildNumber: false }
    ]) assert.equal(tools.project({ ...release, ...change }), null);
    assert.equal(tools.project({ ...release, FileSize: '4294967297' }).sizeBytes, 4294967297);
    const legacy = tools.project({ ...release, BuildNumber: undefined, IsSigned: undefined, PublishedAt: 'invalid' });
    assert.equal(legacy.buildNumber, 0);
    assert.equal(legacy.isSigned, undefined);
    assert.equal(legacy.publishedAt, undefined);
});

test('model API re-queries the model partition on every request, including replacements and deletions', async () => {
    const filters = [];
    const row = model();
    let rows = [row];
    const handler = queryHandler(() => ({
        listEntities({ queryOptions }) {
            filters.push(queryOptions.filter);
            return rows;
        }
    }), models);
    const first = await handler(request(), console);
    assert.equal(first.status, 200);
    assert.equal(first.headers['cache-control'], 'no-store');
    assert.deepEqual(first.jsonBody, { items: [{
        id: row.rowKey, name: row.ModelName, blobName: row.BlobName,
        revision: createHash('sha256').update(row.BlobETag).digest('hex').slice(0, 16)
    }] });
    row.BlobETag = '"replacement"';
    const second = await handler(request(), console);
    assert.notEqual(second.jsonBody.items[0].revision, first.jsonBody.items[0].revision);
    rows = [];
    const empty = await handler(request(), console);
    assert.equal(empty.status, 200);
    assert.deepEqual(empty.jsonBody, { items: [] });
    assert.deepEqual(filters, Array(3).fill("PartitionKey eq 'model'"));
});

test('models require matching UTF-8 path hashes and reject private or unsafe entries', () => {
    for (const change of [
        { partitionKey: 'other' }, { rowKey: 'a'.repeat(64) }, { BlobETag: ' ' }, { ModelName: 'a\nb' }
    ]) assert.equal(models.project({ ...model(), ...change }), null);
    for (const path of ['../a.glb', '/a.glb', 'a//b.glb', 'x\\a.glb', 'x/.hidden/a.glb',
        'catalog/v1.json', 'CATALOG/a.glb', 'x?key=y', 'x#a', 'a%2fb.glb', 'https://other.invalid/b.glb'])
        assert.equal(models.project(model(path)), null);
});

test('a failed continuation returns no private data or partial rows; a later request can recover', async () => {
    let failed = true;
    const errors = [];
    const handler = queryHandler(() => ({
        async *listEntities() {
            yield release;
            if (failed) throw Object.assign(new Error('private data'), { statusCode: 403 });
        }
    }), tools);
    const context = { error: message => errors.push(message) };
    const response = await handler(request(), context);
    assert.equal(response.status, 503);
    assert.equal(response.headers['cache-control'], 'no-store');
    assert.equal(response.jsonBody.items, undefined);
    assert.doesNotMatch(JSON.stringify({ errors, response }), /private|ARInspect/);
    failed = false;
    assert.equal((await handler(request(), context)).jsonBody.items.length, 1);
});

test('no client parameters or credentials reach the table service', async () => {
    let reads = 0;
    const handler = queryHandler(() => { reads++; }, tools);
    for (const req of [request('?$filter=other'), request('?table=Secret'), request('?code=123'),
        request('', { authorization: 'Bearer 123' }), request('', { 'x-functions-key': '123' })]) {
        const result = await handler(req, console);
        assert.equal(result.status, 400);
        assert.equal(result.headers['cache-control'], 'no-store');
    }
    assert.equal(reads, 0);
});
