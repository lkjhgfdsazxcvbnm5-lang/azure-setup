targetScope = 'subscription'

@description('Azure region for the resource group and resources.')
param location string = 'japaneast'

@description('Deployment environment name.')
@allowed([
  'dev'
  'stg'
  'prod'
])
param environmentName string = 'dev'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string = 'azsetup'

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

module storage 'modules/storage.bicep' = {
  name: 'storage-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    tags: tags
  }
}

output resourceGroupName string = rg.name
output storageAccountName string = storage.outputs.name
