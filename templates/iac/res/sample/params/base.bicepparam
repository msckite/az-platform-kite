using none

// Values shared with the platform configuration
var globalConfig = loadJsonContent('../../../../config/global-config.jsonc')

// BASE PARAMETERS //
// string() lets this file compile while these values are still empty; main.bicep requires them at deployment
param uniqueId = string(globalConfig.uniqueId)
param serviceShort = string(globalConfig.serviceShort)
param location = globalConfig.location
param tags = {
  service: serviceShort
  region: location
  role: 'demo'
  owner: 'platform-engineers'
}
param enableTelemetry = false
