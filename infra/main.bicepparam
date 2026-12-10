using './main.bicep'

param location = 'japaneast'
param staticWebAppLocation = 'eastasia'
param environmentName = 'prod'
param namePrefix = 'azsetup'
param postgresAdminLogin = 'pgadmin'
param postgresAdminPassword = readEnvironmentVariable('POSTGRES_ADMIN_PASSWORD')
