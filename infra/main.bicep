targetScope = 'subscription'

@description('Azure region for the resource group and regional resources.')
param location string = 'japaneast'

@description('Azure region for Static Web Apps (japaneast is not supported).')
param staticWebAppLocation string = 'eastasia'

@description('Deployment environment name.')
@allowed([
  'dev'
  'stg'
  'prod'
])
param environmentName string = 'prod'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string = 'azsetup'

@description('PostgreSQL administrator login name.')
param postgresAdminLogin string = 'pgadmin'

@description('PostgreSQL administrator password.')
@secure()
param postgresAdminPassword string

var tags = {
  project: 'azure-setup'
  env: environmentName
  managedBy: 'bicep'
}

resource rg 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: 'rg-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

module identity 'modules/identity.bicep' = {
  name: 'id-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

module logAnalytics 'modules/log-analytics.bicep' = {
  name: 'log-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

module network 'modules/network.bicep' = {
  name: 'network-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module storagePrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-blob-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-blob-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: storage.outputs.id
    groupIds: [
      'blob'
    ]
    privateDnsZoneName: 'privatelink.blob.${environment().suffixes.storage}'
    tags: tags
  }
}

module acr 'modules/acr.bicep' = {
  name: 'acr-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

module staticWebApp 'modules/static-web-app.bicep' = {
  name: 'stapp-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: staticWebAppLocation
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

module postgresql 'modules/postgresql.bicep' = {
  name: 'psql-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    vnetId: network.outputs.vnetId
    postgresSubnetId: network.outputs.postgresSubnetId
    administratorLogin: postgresAdminLogin
    administratorPassword: postgresAdminPassword
  }
}

module redis 'modules/redis.bicep' = {
  name: 'redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

module redisPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-redis-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: redis.outputs.id
    groupIds: [
      'redisCache'
    ]
    privateDnsZoneName: 'privatelink.redis.cache.windows.net'
    tags: tags
  }
}

module keyVault 'modules/key-vault.bicep' = {
  name: 'kv-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
    postgresAdminPassword: postgresAdminPassword
    redisName: redis.outputs.name
    storageAccountName: storage.outputs.name
  }
}

module keyVaultPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-kv-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-kv-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: keyVault.outputs.id
    groupIds: [
      'vault'
    ]
    privateDnsZoneName: 'privatelink.vaultcore.azure.net'
    tags: tags
  }
}

module containerApps 'modules/container-apps.bicep' = {
  name: 'aca-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    infrastructureSubnetId: network.outputs.containerAppsSubnetId
    logAnalyticsWorkspaceName: logAnalytics.outputs.name
    managedIdentityId: identity.outputs.id
    managedIdentityClientId: identity.outputs.clientId
    acrLoginServer: acr.outputs.loginServer
    postgresHost: postgresql.outputs.fqdn
    postgresDatabase: postgresql.outputs.databaseName
    postgresAdminLogin: postgresAdminLogin
    dbPasswordSecretUri: keyVault.outputs.dbCredSecretUri
    redisHost: redis.outputs.hostName
    redisPort: redis.outputs.sslPort
    redisPasswordSecretUri: keyVault.outputs.redisCredSecretUri
    storageAccountName: storage.outputs.name
    blobEndpoint: storage.outputs.blobEndpoint
    blobContainerName: storage.outputs.containerName
    storageKeySecretUri: keyVault.outputs.storageCredSecretUri
  }
  dependsOn: [
    storagePrivateEndpoint
    redisPrivateEndpoint
    keyVaultPrivateEndpoint
  ]
}

module appGateway 'modules/app-gateway.bicep' = {
  name: 'agw-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    appGatewaySubnetId: network.outputs.appGatewaySubnetId
    backendFqdn: containerApps.outputs.fqdn
    logAnalyticsWorkspaceId: logAnalytics.outputs.id
  }
}

output resourceGroupName string = rg.name
output managedIdentityName string = identity.outputs.name
output logAnalyticsWorkspaceName string = logAnalytics.outputs.name
output keyVaultName string = keyVault.outputs.name
output acrName string = acr.outputs.name
output acrLoginServer string = acr.outputs.loginServer
output storageAccountName string = storage.outputs.name
output storageBlobEndpoint string = storage.outputs.blobEndpoint
output storageContainerName string = storage.outputs.containerName
output staticWebAppName string = staticWebApp.outputs.name
output staticWebAppHostname string = staticWebApp.outputs.defaultHostname
output postgresServerName string = postgresql.outputs.name
output postgresFqdn string = postgresql.outputs.fqdn
output postgresDatabaseName string = postgresql.outputs.databaseName
output redisName string = redis.outputs.name
output redisHostName string = redis.outputs.hostName
output redisSslPort int = redis.outputs.sslPort
output containerAppName string = containerApps.outputs.appName
output containerAppFqdn string = containerApps.outputs.fqdn
output appGatewayPublicIp string = appGateway.outputs.publicIpAddress
