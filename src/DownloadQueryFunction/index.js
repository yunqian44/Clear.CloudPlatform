'use strict';

const { app } = require('@azure/functions');
const { ManagedIdentityCredential } = require('@azure/identity');
const { TableClient } = require('@azure/data-tables');
const { queryHandler, tools, models } = require('./lib/query');

// Only the SDK clients and the managed identity's token are shared across requests.
let credential;
function clientFor(table) {
    let client;
    return () => {
        const clientId = process.env.AZURE_CLIENT_ID;
        if (!clientId) throw new Error('Missing managed identity client ID');
        credential ??= new ManagedIdentityCredential({ clientId });
        client ??= new TableClient('https://toolsdownloadsa.table.core.windows.net', table, credential);
        return client;
    };
}

app.http('ListTools', {
    methods: ['GET'], authLevel: 'anonymous', route: 'v1/tools',
    handler: queryHandler(clientFor('ToolReleases'), tools)
});
app.http('ListModels', {
    methods: ['GET'], authLevel: 'anonymous', route: 'v1/models',
    handler: queryHandler(clientFor('ModelDownloads'), models)
});
