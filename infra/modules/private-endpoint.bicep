@description('Azure region for the private endpoint.')
param location string

@description('Name of the private endpoint resource.')
param name string

@description('Subnet ID dedicated to private endpoints.')
param subnetId string

@description('Virtual network ID to link with the private DNS zone.')
param vnetId string

@description('Target Azure resource ID to connect privately.')
param targetResourceId string

@description('Sub-resource group IDs (e.g. blob, redisCache, vault).')
param groupIds array

@description('Private DNS zone name (e.g. privatelink.blob.core.windows.net).')
param privateDnsZoneName string

@description('Tags applied to private endpoint resources.')
param tags object

resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: privateDnsZoneName
  location: 'global'
  tags: tags
}

resource vnetLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: '${name}-link'
  location: 'global'
  tags: tags
  properties: {
    virtualNetwork: {
      id: vnetId
    }
    registrationEnabled: false
  }
}

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2026-03-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: '${name}-conn'
        properties: {
          privateLinkServiceId: targetResourceId
          groupIds: groupIds
        }
      }
    ]
  }
}

resource dnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2026-03-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'config'
        properties: {
          privateDnsZoneId: privateDnsZone.id
        }
      }
    ]
  }
}

output id string = privateEndpoint.id
output privateDnsZoneId string = privateDnsZone.id
