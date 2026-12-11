# Unitec OS App

App Flutter de Ordens de Serviço (Android / iOS), integrado à API `/api/v1/unitec-os` do Unitec ERP.

## Telas

- Login (pairing do aparelho + empresa)
- Minhas OS
- Detalhe da OS
- Nova OS

## Executar

```bash
cd C:\Projetos\unitec-os-app
flutter pub get
flutter run
```

## Versão

Controle em `pubspec.yaml` (`version: X.Y.Z+N`) e espelho em `lib/config/app_version.dart`
(`kAppVersion` / `kAppBuild`). O número após o `+` é o `versionCode` Android.

## Atualização (canal próprio)

Mesmo padrão do Força de Vendas, **repositório separado**:

- Canal: [GitHub Releases `unitec-os-app`](https://github.com/unitecnologia/unitec-os-app/releases)
- Consulta automática ao abrir (máx. 1×/24 h) + botão **Atualizar** no login
- Download do APK com progresso, validação SHA-256 e instalação pelo instalador Android
- Draft / prerelease **não** liberam
- Atualização por cima preserva prefs, SQLite, vínculo do aparelho e OS pendentes

Não usa o canal do Força de Vendas.

## Gerar APK (DEV / instalação no telefone)

```powershell
powershell -File ci/build_release_apk.ps1
```

Saída típica: `dist/Unitec-OS-<versão>.apk` (assinado com `ci/unitecos-release.p12`).

Para liberar atualização futura: publique Release no GitHub com o APK + `.sha256` e
nas notas `versionCode N` (mesmo N do `pubspec`).
