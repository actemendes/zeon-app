# Скрипты сборки ZEON

Все команды запускаются из корня репозитория. Для Windows и Android используйте
PowerShell; для iOS и macOS — терминал на Mac.

Требования и приёмка: [docs/testing](../docs/testing/README.md). Скрипт является
инструментом, а не источником критериев PASS; runtime-проверки выполняются отдельным
заданием. Новое evidence и вспомогательные бинарники размещать в `Temp` вне репозитория.

## Ubuntu

`build_linux_deb.sh` собирает `.deb` и запускается внутри Linux на самой старой
поддерживаемой системе (Ubuntu 22.04): интерфейс требует glibc не старше сборочной.
Нужны Go и Flutter версий из `go.mod` и `pubspec.yaml` и пакеты:

```bash
sudo apt-get install -y build-essential clang cmake ninja-build pkg-config patchelf imagemagick \
  libgtk-3-dev liblzma-dev libsecret-1-dev libayatana-appindicator3-dev libcurl4-openssl-dev libsqlite3-dev
./scripts/build_linux_deb.sh
```

Результат: `out/installers/linux/`. Из рабочей копии без `.git` передайте `--revision <sha>`.
Ядро `zeon-core` собирается без cgo из `hiddify-core/platform/linux`; права
`cap_net_admin,cap_net_raw,cap_net_bind_service` ему назначает `postinst` пакета.
Запуск распакованной сборки без пакета возможен, но режим VPN в ней недоступен.

## Два входа во все сборки

- `build.ps1` — Windows и Android.
- `build.sh` — iOS и macOS.

Для обновления уже установленного debug APK с сохранением данных можно задать
`ZEON_DEBUG_KEYSTORE` — абсолютный путь к исходному Android debug.keystore.
Применяется только к signingConfigs.debug; стандартные alias/password debug-key
сохраняются. Сам ключ хранится вне Git. Перед `adb install -r` сверяйте сертификат
APK с установленным приложением; не удаляйте приложение при несовпадении подписи.

Это публичные точки входа для человека, ИИ-агента, локальных Make-обёрток и новых сценариев.
Специализированные `build_*`, `package_windows_installers.ps1` и `apple/build.sh`
остаются внутренней реализацией. Если сборка сломалась, исправляется этот маршрут и его
тест — обходная ручная команда не становится новой инструкцией.

Все готовые к установке или передаче артефакты публикуются только в:

```text
out/installers/
├── android/
├── win/
├── ios/
└── macos/
```

### Безоконный Windows runtime harness

Отдельный тестовый runtime собирается только из чистого зафиксированного commit и
не заменяет обычную Windows-сборку или runtime-приёмку:

```powershell
.\scripts\build.ps1 -Action windows-runtime -Mode release
```

Команда использует `tool/windows_recovery_runtime.dart`, portable-режим, compile-time
guard и Flutter из `pubspec.yaml`. ZIP и manifest создаются в `out/installers/win`.
Manifest фиксирует version/build number, source SHA, время и тип сборки, Flutter,
SHA-256 ZIP, EXE и native core. Повторная сборка с уже записанным build number
отклоняется; перед новой компиляцией увеличьте `+N` в единственном источнике версии —
`pubspec.yaml`.

Прямая лаборатория `ZEON-W10-LAB` — это фактически Windows Server 2022, а не
Windows 10. Controller использует только key-only SSH/SCP и отдельную Scheduled
Task `\ZEON-LAB\ZEON-LAB Runtime Validation` от выделенного локального пользователя
`ZEONRuntime`. Пользователю разрешён batch logon, запрещены локальный интерактивный
и RDP logon; watchdog остаётся под `SYSTEM`. Пароль генерируется только при первом
provisioning и при обновлении harness не сбрасывается, чтобы не инвалидировать
CurrentUser DPAPI. Выделенное roaming-состояние ZEON очищается на границах run.
Сначала локально
проверьте controller, затем неизменяемо опубликуйте артефакт и установите harness:

```powershell
.\scripts\windows_runtime_lab.ps1 `
  -ValidateOnly `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>'
.\scripts\windows_runtime_lab.ps1 `
  -PublishArtifact `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>'
.\scripts\windows_runtime_lab.ps1 `
  -DeployHarness -ApplyNoOpRecovery `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>'
```

Remote request принимает `preflight`, `connect`, однократный S02, фазовый S06,
`manual-proxy`, `auto-proxy`, совмещённый P03/R17 и P04 в режимах `system-proxy`,
`tun` и `local-proxy`. P04 дополнительно требует один из четырёх `-IPv6Mode`:
`ipv4_only`, `prefer_ipv4`, `prefer_ipv6` или `ipv6_only`. Он проверяет Smart Active,
capability gating concrete leaf и HTTPS-трафик через выбранный transport. Для
P03/R17 контроллер передаёт временный источник
подписки из локального DPAPI vault; remote harness хранит его только под DPAPI
выделенного тестового пользователя и редактирует URI из evidence.
Параметры передаются валидируемым immutable JSON v2, а не аргументами Scheduled
Task. После queue SSH-сессия закрывается; `-Detach`, `-Status`, `-ListRuns` и
`-CollectOnly` используют новые конечные сессии. Watchdog применяет delta-recovery
только по одноразовому manifest конкретного `run_id`; явный `-Recover` использует
тот же ограниченный contract. Автоматический reboot запрещён.

`preflight` не требует профиля. Источник разрешённого fixture один раз вводится
интерактивно через `-EnrollFixture` и хранится только под CurrentUser DPAPI в
`Z:\Zeon-Envelope\Temp\ZEON-W10-LAB\fixture-vault`. Для обычных прогонов команда
содержит лишь непрозрачный `-FixtureId`; controller получает свежий профиль в памяти,
передаёт короткоживущий файл, а remote host сразу шифрует его LocalMachine DPAPI вне
evidence. Plaintext удаляется после secret-scan. URI и содержимое не выводятся:

```powershell
.\scripts\windows_runtime_lab.ps1 `
  -EnrollFixture -FixtureId 'zeon-authorized'
.\scripts\windows_runtime_lab.ps1 `
  -FixtureSelfTest -FixtureId 'zeon-authorized'
.\scripts\windows_runtime_lab.ps1 `
  -Scenario preflight -RunId '<unique-preflight-id>' `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>'
.\scripts\windows_runtime_lab.ps1 `
  -Scenario connect -NetworkMode system-proxy -RunId '<unique-connect-id>' `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>' `
  -FixtureId 'zeon-authorized' -Detach
.\scripts\windows_runtime_lab.ps1 `
  -Scenario p04 -NetworkMode tun -IPv6Mode prefer_ipv6 -RunId '<unique-p04-id>' `
  -ArtifactPath '<out/installers/win/ZEON-1.5.0+N-...zip>' `
  -FixtureId 'zeon-authorized' -Detach
.\scripts\windows_runtime_lab.ps1 -Status -RunId '<unique-connect-id>'
.\scripts\windows_runtime_lab.ps1 -CollectOnly -RunId '<unique-connect-id>'
```

Remote evidence находится в `C:\ZEON-LAB\evidence\runs\<run_id>`, локальная
проверенная копия — в `Z:\Zeon-Envelope\Temp\zeon-app-testing\<run_id>\evidence`.
Повторный сбор после обрыва controller: `.\scripts\windows_runtime_lab.ps1
-CollectOnly -RunId '<run-id>'`. System Proxy проверяется клиентом без явного proxy
override в WinINet-профиле именно `ZEONRuntime`. Это не доказывает интерактивный
профиль Administrator и не является доказательством Windows 10 compatibility.

Каталоги Flutter/Gradle/Xcode `build`, `dist` и временная рабочая копия — только
промежуточные данные. Их путь нельзя передавать как итог сборки.

### Windows и Android

```powershell
# Показать все действия, ничего не собирать
.\scripts\build.ps1 -List

# Android: изолированный UI-free lifecycle harness + androidTest для физического стенда
.\scripts\build.ps1 -Action android-runtime

# Windows: распакованная папка приложения
.\scripts\build.ps1 -Action windows-folder

# Windows: portable ZIP
.\scripts\build.ps1 -Action windows-portable

# Windows: подписанный EXE-установщик
.\scripts\build.ps1 -Action windows-exe

# Windows: неподписанный EXE-установщик для локальной проверки
.\scripts\build.ps1 -Action windows-exe-unsigned

# Windows: MSIX
.\scripts\build.ps1 -Action windows-msix

# Android: универсальный release APK
.\scripts\build.ps1 -Action android-apk

# Android: универсальный и отдельные ABI APK
.\scripts\build.ps1 -Action android-apks

# Google Play: подписанный release AAB без GitHub-проверки обновлений и её UI
.\scripts\build.ps1 -Action android-google-play

# Google Play: тот же AAB и APK для установки и проверки магазинного варианта
.\scripts\build.ps1 -Action android-google-play -IncludeInstallApk

# Android: debug APK, установка на единственный подключённый телефон и запуск
.\scripts\build.ps1 -Action android-debug-install -CleanInstall -Launch
```

При нескольких Android-устройствах укажите `-DeviceId SERIAL`. Действие
`windows-exe-unsigned` публикует отдельный файл с суффиксом `-unsigned`. Он допускается
только для локальной проверки и не должен распространяться как подписанный релиз.
При подготовке временной копии для EXE и MSIX скрипт исключает корневую папку
`.claude`, чтобы не копировать вложенные рабочие деревья и их артефакты сборки.
Параметр `windows-exe -AllowUnsignedExe` сохранён для совместимости и даёт тот же результат.
Перед упаковкой Windows установщика скрипт сверяет встроенный Git tree native DLL
с текущими исходниками `hiddify-core` и повторяет проверку после Flutter build.
Если core устарел, сначала выполните `rebuild_hiddify_core.ps1 -Platform windows`
из чистого checkout; один `flutter build windows` DLL не пересобирает.
Для debug/profile APK можно передать `-Mode debug` или `-Mode profile`.
`android-google-play` всегда собирает release AAB с жёстко заданным
`release=google-play`, публикует `ZEON-<version>-google-play.aab` и не создаёт
локальный ключ: до запуска должны существовать корректные `android/key.properties`
и настроенный upload keystore. В этой сборке автоматический GitHub checker и ручная
кнопка «Проверить обновления» отключены; магазинный `UpgradeAlert` остаётся
Google Play-механизмом обновления.
Опция `-IncludeInstallApk` дополнительно собирает универсальный
`ZEON-<version>-google-play.apk` с теми же target, `release=google-play`,
версией и настроенным release/upload ключом. По умолчанию действие по-прежнему
выпускает только AAB; обычные `android-apk`/`android-apks` не меняются.
APK предназначен для прямой установки и проверки поведения магазинного варианта;
он не является артефактом, переподписанным Google Play App Signing. Загрузка в
Play Console и установка на устройство остаются отдельными действиями.

Для отдельного Android TV-трека Play Console используйте
`.\scripts\build.ps1 -Action android-google-play -AndroidTvOnly` (при необходимости
добавьте `-IncludeInstallApk`). Артефакты называются
`ZEON-<version>-google-play-tv.aab` / `ZEON-<version>-google-play-tv.apk`.
В них `android.software.leanback` обязателен (`required=true`); обычная сборка
сохраняет `required=false` для телефонов и TV. Флаг передаётся Gradle на конкретный
запуск через `--android-project-arg=zeonTvOnly=true`, без изменения общего manifest
или переменных окружения. Package ID, upload key и `release=google-play` сохраняются.
Номер `versionCode` должен быть новым для каждого загружаемого артефакта в приложении,
включая разные треки. Перед загрузкой проверяйте именно манифест готового AAB:
required leanback, optional touchscreen/camera, TV launcher и banner.
Принятие артефакта Play Console и TV quality review подтверждаются отдельно.
Entrypoint проверяет версию Flutter из `pubspec.yaml`; если общий SDK новее, закреплённая
версия автоматически готовится в `Z:\Zeon-Envelope\Caches\Flutter` из локального Git tag.
Переопределить SDK можно переменной `ZEON_FLUTTER_ROOT`.

### Ресурсы Android TV

`python scripts/generate_android_tv_branding.py` обновляет растровые TV-баннеры 16:9
(включая 320x180 px для xhdpi, 640x360 px для 4K и другие плотности)
из `assets/images/2x/big-logo-dark.png` на тёмном фирменном градиенте, а также
полноразмерные иконки 512x512 px в `drawable-xhdpi`, требуемые Google Play TV Review.
Проверка актуальности без записи: та же команда с `--check`. Растровые PNG хранятся в Git.
`MainActivity` в манифесте явно указывает `android:banner="@drawable/ic_tv_banner"`
и `android:icon="@mipmap/ic_launcher"`. Устанавливаемый APK собирается через `build.ps1`.

### iOS и macOS

```bash
./scripts/build.sh doctor
./scripts/build.sh macos-app
./scripts/build.sh macos-artifacts
./scripts/build.sh ios-ipa
./scripts/build.sh ios-device
```

Entrypoint хранится в Git с executable-битом; проверка запуска без сборки:
`bash scripts/tests/apple_entrypoint_test.sh`.

`ios-device` требует подключённый и разблокированный iPhone; при необходимости
передайте `DEVICE_ID=<CoreDevice-UUID>`. App Store upload остаётся явным действием:
`ios-upload`, `macos-app-store-upload` или `apple-upload`.

### iOS test lab

Сборка только canonical entrypoint (ничего не устанавливает и не загружает в Store):

```bash
./scripts/build.sh ios-test-simulator
./scripts/build.sh ios-test-runner --simulator
```

Каждая команда печатает immutable каталог
`out/installers/ios/lab/<source-sha>/<kind>-<hash>/` с `manifest.json`.
`--development` допускает dirty источник только для разработки, не TARGETED acceptance.
Устанавливаемая Simulator app находится внутри каталога в `Runner.app`.

Одна команда запуска выбранного набора с готовым артефактом:

```bash
./scripts/ios_lab.sh --suite simulator --artifact /absolute/path/to/simulator-artifact
```

По умолчанию iOS 18.6; `--runtime` выбирает установленную версию. Контроллер сам
создаёт и удаляет только собственный Simulator, не стирает чужие устройства.
Отчёт: `$HOME/Library/Logs/ZEON/ios-lab/<run-id>/report.json` и `report.md`, абсолютный
путь печатается в конце. `--evidence` задаёт новый каталог вне Git.

Device preflight и выбранный сценарий (до runner signing завершается BLOCKED):

```bash
./scripts/ios_lab.sh --suite device --device "$DEVICE_ID" --case connect \
  --artifact "$IOS_RUNNER_ARTIFACT" --target-artifact "$IOS_DIAGNOSTIC_ARTIFACT" \
  --fixture "$IOS_LAB_FIXTURE"
```

Device artifacts собираются `ios-test-runner` и `ios-test-diagnostic`. Нужны уже
существующие `ZEON_LAB_RUNNER_BUNDLE_ID`, `ZEON_LAB_RUNNER_PROFILE`,
`ZEON_LAB_DEVELOPMENT_TEAM`; generated runner App ID имеет suffix `.xctrunner`.
Ключ — Apple Development, не distribution. Значения не хранить в Git/отчётах.
`allowProvisioningUpdates`, новая регистрация App ID и App Store Connect API
не используются. Продуктовые signing/entitlements не меняются. Контроллер не
устанавливает диагностическую ZEON поверх пользовательской: сначала отдельно
решается безопасная установка; XCTest проверяет source SHA и armed lease в
accessibility установленного target, иначе пропускает запуск с BLOCKED.

Для обычной development-сборки без диагностического lease используется
`./scripts/build.sh ios-test-functional`: тот же Profile/main.dart и существующий
signing, без automatic provisioning и без установки. Артефакт `functional-*`
не допускается в unattended diagnostic suite. Это путь безопасной сборки для
согласованного возврата обычного приложения, не functional acceptance.

Fixture — локальный JSON вне Git, только выделенные тестовые endpoints/labels:

```json
{
  "appBundleId": "app.zeon.ios",
  "mode": "diagnostic",
  "targets": [
    {"url": "https://control-a.example.invalid/echo", "marker": "zeon-lab-a"},
    {"url": "https://control-b.example.invalid/echo", "marker": "zeon-lab-b"}
  ],
  "directEgress": "discover",
  "serverAEgress": "expected-a-egress",
  "serverBEgress": "expected-b-egress",
  "serverPicker": "zeon.server-picker",
  "homeTab": "Home",
  "serverA": "test-server-a-core-tag",
  "serverB": "test-server-b-core-tag",
  "unavailableURL": "https://failure.example.invalid/unavailable"
}
```

Цель возвращает HTTP 200 JSON `nonce` (эхо query), `marker`, `egress` (наблюдаемый
сервером IP-адрес выхода). Два независимых host, доверенный TLS, без redirect,
auth, credentials или URL query. Примеры `.invalid` не являются рабочими целями.
Профили A/B подготавливаются отдельно, fixture не содержит subscription secrets.
Сверять A/B с актуальным профилем после его штатного обновления: старый backup
может содержать уже отсутствующие tags/адреса. Ожидаемый выход нельзя подменять
наблюдаемым значением неудачного теста. Во время device run телефон принадлежит
тестовому исполнителю; ручной выбор сервера/подключение нарушает исходные условия.
Если следующий run не видит disconnected baseline, он BLOCKED и не останавливает
соединение, которым не владеет. После явной передачи устройства владелец восстанавливает
исходное состояние, затем запускается новый run; старый результат не переписывается.
`directEgress` принимает ожидаемый IP или `discover`: до Start, в disconnected-состоянии,
runner получает согласованный прямой IP от обеих целей, отличный от A/B. Это значение
хранится только в памяти и фиксируется до конца case; после disconnect оно не
переобучается. Адрес Mac нельзя автоматически считать прямым адресом iPhone.
`homeTab` — видимая подпись главной вкладки в локали устройства; драйвер возвращается
на неё после выбора сервера, включая аварийный cleanup. A/B — точные core tags,
не локализованные подписи: accessibility ID строки равен `zeon.proxy.` + SHA256
UTF-8 tag. Сам tag не попадает в evidence/accessibility ID. Каждый connect явно
выбирает A через UI и проверяет selected перед проверкой выхода; default профиля
не доказывает текущий выбор, поскольку core может восстановить cached/Auto selection.
При несовпадении выхода сохраняется только `direct/server_a/server_b/other`, не IP.
`unavailableURL` принадлежит тестовой среде и возвращает 503 либо недоступен.

Для разрешённой серверной площадки есть `scripts/apple/ios_lab_echo.py`: временный
TLS listener `/echo` и `/unavailable`, только на отдельном nonprivileged порту.
Он загружает существующий сертификат, сбрасывает root до UID/GID 65534, не читает
production data, не проксирует запросы и не пишет access logs. Требуются внешние
systemd-ограничения `MemoryMax=64M`, `CPUQuota=5%`, `TasksMax=2`, `NoNewPrivileges=yes`,
`ProtectSystem=strict`, `ProtectHome=yes`, `PrivateTmp=yes`, `RuntimeMaxSec=3600`.
Не включать автозапуск. До запуска проверить свободный порт и production health;
после остановки проверить отсутствие listener и неизменную production health.
Не менять Nginx, firewall, DNS или сертификаты ради endpoint. Две цели должны
работать на разных хостах. Публичный адрес клиента используется только в HTTPS
ответе; в evidence сохраняется факт совпадения, а не сам адрес.

Выбор `--case`: `connect`, `cancel`, `server-ab`, `unavailable`, `close-return`,
`lease-expiry`. Одна команда выполняет один case; другие получают NOT_RUN.
Diagnostic lease ограничена 180с (cancel/server-ab: 300с), абсолютный максимум 600с.
Бюджеты: boot Simulator 180с, UI suite 420с, device XCTest 570с; connect 45с,
stop 15с, HTTPS resource 12с. Превышение не увеличивать ради PASS.

Проверки самого контроллера: `python3 -m unittest discover -s scripts/tests -p ios_lab_test.py`.
Чистая native-проверка HTTPS evidence и verdict без iPhone/сети:
`bash scripts/tests/ios_lab_native_test.sh`. FAIL сохраняет только допустимую категорию
ошибки и номер цели, не response body, URL, адреса или описание системной ошибки.
Требования/непокрытое: [docs/testing/README.md](../docs/testing/README.md),
[Apple matrix](../docs/testing/MATRIX.md). Успех диагностического runner не заменяет
ordinary-build functional и physical controller-loss приёмку.

## Точный Android-тест переключения в Auto

`verify_android_exact_auto.py` проверяет последовательность: выбран ручной сервер
при включённом VPN → выключить VPN → включить VPN → выбрать «Автовыбор» →
проверить Telegram. Нужны физическое ADB-устройство, русская локализация,
подключённый VPN validation-сборки, её `androidTest` APK с
`VerificationTrafficService` и установленный Telegram.

```powershell
$testRunDir = Join-Path 'Z:\Zeon-Envelope\Temp\zeon-app-testing' ('exact-auto-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $testRunDir | Out-Null
$snapshotExe = Join-Path $testRunDir 'runtime_core_snapshot.exe'
dart compile exe tool/runtime_core_snapshot.dart -o $snapshotExe
python scripts/verify_android_exact_auto.py --serial DEVICE_SERIAL --manual-label 'MANUAL_SERVER_LABEL' --snapshot-exe $snapshotExe --evidence-dir $testRunDir
```

Если ADB отсутствует в `PATH`, передайте `--adb` с путём к нему. Название ручного
сервера передаётся без флага и должно присутствовать в текущем списке.
Скрипт сначала выводит validation-приложение на передний план и готовит ручной
выбор; затем выполняет указанные нажатия. Проверки требуют конкретный сервер
от native core, отсутствие индикатора подключения Telegram и подтверждённые
HTTPS/MTProto-ответы через VPN из отдельного Android UID. Каждому запуску
присваивается уникальный идентификатор; старые записи logcat не засчитываются.
Полные UI-деревья и содержимое чатов не сохраняются. После теста приложение
остаётся в Auto, Telegram — на переднем плане. Результат этого сценария не
подтверждает доступность API ZEON: она проверяется отдельно.

`verify_android_r13.py` проверяет recovery от реально неработающего manual
сервера. До запуска при включённом validation VPN вручную выбрать сервер, который
после свежей проверки задержки имеет `✕`, и независимо подтвердить, что новые
HTTP/HTTPS/MTProto-запросы через него завершаются ошибкой: сам значок `✕` не
доказывает отказ data plane. Скрипт повторяет fault-probe, выполняет OFF → ON с
сохранённым manual A, повторно доказывает отсутствие трафика, UI-нажатием выбирает
Auto и требует конкретный новый native leaf плюс HTTP 204 от
`zeon-vps.link/generate_204`, две HTTPS-цели и MTProto DC1/DC2 `resPQ`.

```powershell
python scripts/verify_android_r13.py --serial DEVICE_SERIAL --fault-label 'FAULT_SERVER_LABEL' --snapshot-exe $snapshotExe --evidence-dir $testRunDir
```

Скрипт не изменяет профиль и не сохраняет UI-дерево или секреты; fault endpoint
должен уже присутствовать в validation-подписке. После PASS приложение остаётся
подключённым в Auto, поэтому вызывающий тест обязан выполнить disconnect/cleanup.

## Пересборка core

`rebuild_hiddify_core.ps1` запускает Linux-инструменты через WSL и собирает локальные
нативные библиотеки из исходников `hiddify-core`, включая необходимые Go-зависимости.

Доступные платформы:

```powershell
.\scripts\rebuild_hiddify_core.ps1 -Platform android
.\scripts\rebuild_hiddify_core.ps1 -Platform windows
.\scripts\rebuild_hiddify_core.ps1 -Platform linux
.\scripts\rebuild_hiddify_core.ps1 -Platform android,windows,linux
```

Полезные параметры:

```powershell
# Проверить выбранный маршрут без запуска тяжелой сборки
.\scripts\rebuild_hiddify_core.ps1 -Platform android -DryRun

# Ускорить повторную Android-сборку после уже выполненного gomobile init
.\scripts\rebuild_hiddify_core.ps1 -Platform android -SkipGomobileInit

# Указать конкретный WSL-дистрибутив
.\scripts\rebuild_hiddify_core.ps1 -Platform android -WslDistribution Ubuntu-22.04

# Установить npm-зависимости web-части расширений core, если она изменялась
.\scripts\rebuild_hiddify_core.ps1 -Platform android -InstallWebDependencies
```

## Требования

Для обычной Android-пересборки внутри WSL должны быть доступны `go`, `java`,
Android SDK и NDK `28.2.13676358`. По умолчанию SDK ищется в
`$HOME/Android/Sdk`. Скрипт сам устанавливает закрепленные версии `gomobile` и
`gobind`.

Для Windows core внутри WSL дополнительно нужны `make` и
`x86_64-w64-mingw32-gcc`. Для Linux core нужен `make`; Cronet подготавливается
автоматически.

Для Ubuntu WSL базовые desktop-зависимости можно установить так:

```bash
sudo apt update
sudo apt install -y make git gcc-mingw-w64-x86-64
```

Сборка iOS/macOS core требует macOS и Xcode. На Windows через WSL ее выполнять
нельзя. На Mac используйте штатные цели из корневого `Makefile`:

```bash
make build-ios-libs
make build-macos-libs
```

Если изменялись `.proto`-файлы, перед пересборкой библиотек отдельно выполните
`make protos` в Linux/macOS-окружении с установленными генераторами protobuf.

## Что ещё лежит в папке

- `build/common.ps1` — единая проверка пути и публикация артефактов.
- `build_*`, `package_windows_installers.ps1` и `apple/build.sh` — только реализация
  действий `build.ps1`/`build.sh`; напрямую их не вызывают.
- `rebuild_hiddify_core.ps1` — пересборка native core, а не приложения.
- `verify_android_exact_auto.py`, `verify_android_window_api_refs.ps1`, `diagnostics/`
  и `tests/` — действующие проверки и диагностика.
- `generate_brand_icons.py` — явная ручная регенерация иконок из брендового SVG.
- `bootstrap.ps1`, `bootstrap.sh` и `apple/bootstrap.sh` — подготовка окружения.
