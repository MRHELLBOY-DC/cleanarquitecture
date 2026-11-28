[CmdletBinding()]
param(
    [string]$EnvFile
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$artifactDirectory = Join-Path $projectRoot 'deploy/artifact'
$jar = Join-Path $artifactDirectory 'demo.jar'
$checksumFile = Join-Path $artifactDirectory 'demo.jar.sha256'

if (!(Test-Path -LiteralPath $jar) -or !(Test-Path -LiteralPath $checksumFile)) {
    throw 'Prepare deploy/artifact/demo.jar and demo.jar.sha256 before deploying.'
}
$expectedHash = ((Get-Content -LiteralPath $checksumFile -Raw).Trim() -split '\s+')[0]
$actualHash = (Get-FileHash -LiteralPath $jar -Algorithm SHA256).Hash
if ($expectedHash -notmatch '^[0-9a-fA-F]{64}$' -or $expectedHash -ne $actualHash) {
    throw 'The JAR does not match its SHA-256 checksum. Deployment cancelled.'
}
Write-Host "Verified JAR SHA-256: $actualHash"

$composeArguments = @('compose', '--project-name', 'cleanarquitecture-deploy',
    '--project-directory', $projectRoot, '-f', (Join-Path $projectRoot 'compose.deploy.yml'))
if ($EnvFile) {
    $resolvedEnvFile = (Resolve-Path -LiteralPath $EnvFile).Path
    $composeArguments += @('--env-file', $resolvedEnvFile)
}

function Invoke-Compose {
    param([string[]]$CommandArguments)
    & docker @composeArguments @CommandArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose failed: $($CommandArguments -join ' ')"
    }
}

& docker info --format '{{.ServerVersion}}'
if ($LASTEXITCODE -ne 0) { throw 'The runner cannot access the Docker engine.' }
# Validate without printing interpolated passwords.
Invoke-Compose -CommandArguments @('config', '--quiet')

# Resolve the effective port, including values supplied through --env-file.
$configurationText = & docker @composeArguments config --format json
if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the Compose configuration.' }
$configuration = ($configurationText -join "`n") | ConvertFrom-Json
$port = $configuration.services.nginx.ports[0].published
$configurationText = $null
$configuration = $null

Invoke-Compose -CommandArguments @('up', '--detach', '--build', '--wait', '--wait-timeout', '240')
$baseUrl = "http://localhost:$port"
$response = Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/api/persons/all" -TimeoutSec 20
if ($response.StatusCode -ne 200) { throw 'The persons GET did not return HTTP 200.' }
$null = $response.Content | ConvertFrom-Json
$apiDocs = Invoke-RestMethod -Uri "$baseUrl/v3/api-docs" -TimeoutSec 20
if ($apiDocs.servers[0].url.TrimEnd('/') -ne $baseUrl) {
    throw 'Swagger advertises the wrong origin. Check the Nginx Host header.'
}
Write-Host "GET $baseUrl/api/persons/all -> HTTP 200"
Write-Host "Swagger: $baseUrl/swagger-ui.html"
Invoke-Compose -CommandArguments @('ps')
