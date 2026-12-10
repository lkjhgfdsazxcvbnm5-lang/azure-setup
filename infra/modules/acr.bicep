@description('Azure region for Azure Container Registry.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to the container registry.')
param tags object

@description('Enable admin user so Docker can push using registry username/password.')
param adminUserEnabled bool = true

var acrName = take('cr${toLower(namePrefix)}${toLower(environmentName)}${uniqueString(resourceGroup().id)}', 50)

resource acr 'Microsoft.ContainerRegistry/registries@2025-04-01' = {
  name: acrName
  location: location
  tags: tags
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: adminUserEnabled
  }
}

output id string = acr.id
output name string = acr.name
output loginServer string = acr.properties.loginServer
