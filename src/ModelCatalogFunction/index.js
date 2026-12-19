'use strict';

const { app } = require('@azure/functions');
const { ManagedIdentityCredential } = require('@azure/identity');
const { ContainerClient } = require('@azure/storage-blob');
const { TableClient } = require('@azure/data-tables');
const { makeStore } = require('./lib/store');
const { reconcile } = require('./lib/sync');

let clients;
function createClients() {
    if (!process.env.AZURE_CLIENT_ID) throw new Error('Missing managed identity client ID');
    const credential = new ManagedIdentityCredential({ clientId: process.env.AZURE_CLIENT_ID });
    return {
        container: new ContainerClient('https://toolsdownloadsa.blob.core.windows.net/models', credential),
        table: new TableClient('https://toolsdownloadsa.table.core.windows.net', 'ModelDownloads', credential)
    };
}

app.timer('SyncModelCatalog', {
    schedule: '0 * * * * *',
    useMonitor: true,
    retry: { strategy: 'fixedDelay', delayInterval: 10000, maxRetryCount: 2 },
    async handler(_timer, context) {
        try {
            clients ??= createClients();
            const counts = await reconcile(makeStore(clients.container, clients.table));
            context.log('ModelDownloads table synchronized', counts);
        } catch (error) {
            // SDK errors can contain file names and request information. Rethrow only the status.
            const status = Number.isInteger(error?.statusCode) ? error.statusCode : 'failed';
            throw new Error('ModelDownloads table synchronization failed (status ' + status + ')');
        }
    }
});
