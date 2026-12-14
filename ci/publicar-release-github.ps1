# Publica APK + .sha256 na GitHub Release do canal unitec-os-app.
# Nao publica ERP. Uso: homologacao / atualizacao do app OS.
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $Root

$pubspec = Get-Content (Join-Path $Root 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([^\s]+)') {
  throw 'version nao encontrada em pubspec.yaml'
}
$full = $Matches[1].Trim()
$parts = $full.Split('+')
$versionName = $parts[0]
$versionCode = $parts[1]
if (-not $versionCode) { throw "versionCode ausente em version: $full" }

$apk = Join-Path $Root ("dist\Unitec-OS-{0}.apk" -f $versionName)
if (-not (Test-Path $apk)) {
  throw ("APK ausente: {0}. Rode ci/build_release_apk.ps1 antes." -f $apk)
}

$hash = (Get-FileHash -Algorithm SHA256 -Path $apk).Hash.ToLowerInvariant()
$size = (Get-Item $apk).Length
$shaFile = "$apk.sha256"
$apkFileName = "Unitec-OS-$versionName.apk"
@(
  "$hash  $apkFileName"
  "size=$size"
) | Set-Content -Encoding ascii -Path $shaFile

$tag = "v$versionName"
$notesPath = Join-Path $env:TEMP "unitec-os-release-notes-$versionName.md"
@"
## Unitec OS $versionName

versionCode $versionCode

Homologacao interna (telefone de testes).

### Destaques
- Novo parametro do ERP (Parametros > Ordem de Servico): "Permitir alterar o valor unitario das pecas no App OS" (padrao desabilitado, por empresa)
- Habilitado: preco unitario editavel ao adicionar a peca e na peca ja lancada (icone de lapis); preco manual preservado na sincronizacao e no faturamento; totais e descontos recalculados
- Desabilitado: preco da peca bloqueado, como antes (a API ignora preco diferente do cadastro)
- Requer o ERP DEV atualizado com a API desta versao
- Mantidos da 1.0.23: busca automatica do servidor na rede local e "Reconectar"
- Autenticacao, identificacao do servidor, sessao offline e dados locais inalterados
"@ | Set-Content -Encoding utf8 -Path $notesPath

Write-Host "==> Publicando release $tag"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
gh release view $tag --repo unitecnologia/unitec-os-app 1>$null 2>$null
if ($LASTEXITCODE -eq 0) {
  gh release delete $tag --repo unitecnologia/unitec-os-app --yes
}
$ErrorActionPreference = $prevEap
gh release create $tag $apk $shaFile `
  --repo unitecnologia/unitec-os-app `
  --title "Unitec OS $versionName" `
  --notes-file $notesPath
if ($LASTEXITCODE -ne 0) { throw "gh release create falhou ($LASTEXITCODE)" }

Write-Host "==> Release: https://github.com/unitecnologia/unitec-os-app/releases/tag/$tag"
Write-Host "    APK: $apk"
Write-Host "    SHA256: $hash"
