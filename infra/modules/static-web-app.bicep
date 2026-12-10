@description('Azure region for Static Web Apps (japaneast is not supported; use eastasia, westus2, etc.).')
param location string = 'eastasia'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to the Static Web App.')
param tags object

resource staticWebApp 'Microsoft.Web/staticSites@2025-03-01' = {
  name: 'stapp-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Standard'
  }
  properties: {}
}

output id string = staticWebApp.id
output name string = staticWebApp.name
output defaultHostname string = staticWebApp.properties.defaultHostname
