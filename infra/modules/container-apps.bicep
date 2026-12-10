@description('Azure region for Container Apps.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Container Apps resources.')
param tags object

@description('Delegated subnet ID for the Container Apps environment.')
param infrastructureSubnetId string

@description('Name of the existing Log Analytics workspace.')
param logAnalyticsWorkspaceName string

@description('Container image to deploy.')
param containerImage string = 'mcr.microsoft.com/azuredocs/containerapps-helloworld:latest'

@description('PostgreSQL server FQDN passed as environment config.')
param postgresHost string

@description('PostgreSQL database name passed as environment config.')
param postgresDatabase string

@description('Redis cache hostname passed as environment config.')
param redisHost string

@description('Redis SSL port passed as environment config.')
param redisPort int

@description('Storage account name passed as environment config.')
param storageAccountName string

@description('Blob Storage endpoint URL passed as environment config.')
param blobEndpoint string

@description('Default Blob container name passed as environment config.')
param blobContainerName string

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-02-01' existing = {
  name: logAnalyticsWorkspaceName
}

resource managedEnvironment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: 'cae-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalytics.properties.customerId
        sharedKey: logAnalytics.listKeys().primarySharedKey
      }
    }
    vnetConfiguration: {
      infrastructureSubnetId: infrastructureSubnetId
      internal: true
    }
  }
}

resource containerApp 'Microsoft.App/containerApps@2025-01-01' = {
  name: 'ca-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    managedEnvironmentId: managedEnvironment.id
    configuration: {
      ingress: {
        external: true
        targetPort: 80
        transport: 'http'
        allowInsecure: true
      }
    }
    template: {
      containers: [
        {
          name: 'app'
          image: containerImage
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
          env: [
            {
              name: 'APP_ENV'
              value: environmentName
            }
            {
              name: 'LOG_CHANNEL'
              value: 'stderr'
            }
            {
              name: 'DB_CONNECTION'
              value: 'pgsql'
            }
            {
              name: 'DB_HOST'
              value: postgresHost
            }
            {
              name: 'DB_PORT'
              value: '5432'
            }
            {
              name: 'DB_DATABASE'
              value: postgresDatabase
            }
            {
              name: 'REDIS_HOST'
              value: redisHost
            }
            {
              name: 'REDIS_PORT'
              value: string(redisPort)
            }
            {
              name: 'REDIS_SCHEME'
              value: 'tls'
            }
            {
              name: 'AZURE_STORAGE_NAME'
              value: storageAccountName
            }
            {
              name: 'AZURE_STORAGE_URL'
              value: blobEndpoint
            }
            {
              name: 'AZURE_STORAGE_CONTAINER'
              value: blobContainerName
            }
          ]
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 2
      }
    }
  }
}

output environmentId string = managedEnvironment.id
output environmentName string = managedEnvironment.name
output appId string = containerApp.id
output appName string = containerApp.name
output fqdn string = containerApp.properties.configuration.ingress.fqdn
output principalId string = containerApp.identity.principalId
