// Keyless Azure OpenAI in Foundry Models: the five steps from the video, for production.
// 1. Access by role        2. A managed identity for the app   3. No usable keys
// 4. Key access switched off (disableLocalAuth)                 5. Closed network with a private endpoint
// Keys cannot be regenerated from a template. With allowKeys = false from the first deployment, no key ever works.
// On an existing resource, regenerate both keys in the portal first, then deploy this.
targetScope = 'resourceGroup'

@description('Location of the resources.')
param location string = resourceGroup().location

@description('Name of the Foundry resource. Also used as the custom subdomain, so it must be globally unique.')
param accountName string

@description('Name of the user-assigned managed identity that your app runs as.')
param appIdentityName string = 'id-${accountName}-app'

@description('Model to deploy.')
param modelName string = 'gpt-5-mini'

@description('Model version.')
param modelVersion string = '2025-08-07'

@description('Deployment capacity, in thousands of tokens per minute.')
param deploymentCapacity int = 10

@description('Leave false. True re-enables API keys.')
param allowKeys bool = false

@description('Resource ID of the virtual network your app runs in.')
param virtualNetworkId string

@description('Resource ID of the subnet that receives the private endpoint.')
param privateEndpointSubnetId string

// Cognitive Services OpenAI User (built-in role).
var openAiUserRoleId = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'

// A Foundry resource exposes three endpoints. Each needs its own private DNS zone.
var privateDnsZoneNames = [
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
]

resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: appIdentityName
  location: location
}

resource account 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: accountName
  location: location
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: accountName
    disableLocalAuth: !allowKeys
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
    }
  }
}

resource deployment 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: account
  name: modelName
  sku: {
    name: 'GlobalStandard'
    capacity: deploymentCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
  }
}

resource appCanCallModel 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: account
  name: guid(account.id, appIdentity.id, openAiUserRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', openAiUserRoleId)
    principalId: appIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource privateDnsZones 'Microsoft.Network/privateDnsZones@2024-06-01' = [
  for zoneName in privateDnsZoneNames: {
    name: zoneName
    location: 'global'
  }
]

resource privateDnsZoneLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for (zoneName, i) in privateDnsZoneNames: {
    parent: privateDnsZones[i]
    name: 'link-${uniqueString(virtualNetworkId)}'
    location: 'global'
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: virtualNetworkId
      }
    }
  }
]

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: 'pe-${accountName}'
  location: location
  properties: {
    subnet: {
      id: privateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'account'
        properties: {
          privateLinkServiceId: account.id
          groupIds: [
            'account'
          ]
        }
      }
    ]
  }
}

resource privateEndpointDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      for (zoneName, i) in privateDnsZoneNames: {
        name: replace(zoneName, '.', '-')
        properties: {
          privateDnsZoneId: privateDnsZones[i].id
        }
      }
    ]
  }
  dependsOn: [
    privateDnsZoneLinks
  ]
}

@description('Call this endpoint with Microsoft Entra ID. In production code use ManagedIdentityCredential with appIdentityClientId.')
output endpoint string = account.properties.endpoint
output appIdentityClientId string = appIdentity.properties.clientId
output appIdentityResourceId string = appIdentity.id
