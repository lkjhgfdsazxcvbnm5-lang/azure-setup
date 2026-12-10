@description('Azure region for Key Vault.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Key Vault.')
param tags object

@description('Principal ID granted Key Vault Secrets User role.')
param managedIdentityPrincipalId string

@description('PostgreSQL administrator password to store as secret.')
@secure()
param postgresAdminPassword string

@description('Existing Redis cache name to read primary key.')
param redisName string

@description('Existing Storage account name to read primary key.')
param storageAccountName string

var keyVaultName = take('kv-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 24)
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

resource redis 'Microsoft.Cache/redis@2024-11-01' existing = {
  name: redisName
}

resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: storageAccountName
}

resource keyVault 'Microsoft.KeyVault/vaults@2026-05-15' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
    }
  }
}

resource kvSecretsUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, managedIdentityPrincipalId, kvSecretsUserRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource dbPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'db-password'
  properties: {
    value: postgresAdminPassword
  }
}

resource redisPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'redis-password'
  properties: {
    value: redis.listKeys().primaryKey
  }
}

resource storageKeySecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'storage-key'
  properties: {
    value: storageAccount.listKeys().keys[0].value
  }
}

output id string = keyVault.id
output name string = keyVault.name
output vaultUri string = keyVault.properties.vaultUri
output dbCredSecretUri string = dbPasswordSecret.properties.secretUri
output redisCredSecretUri string = redisPasswordSecret.properties.secretUri
output storageCredSecretUri string = storageKeySecret.properties.secretUri
