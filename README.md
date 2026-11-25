# Router Monitor for macOS (Apple Silicon)

Natywny port [RouterMonitor](https://github.com/pokjump/RouterMonitor) dla macOS (Apple Silicon / M2), napisany w **Swift 6 + SwiftUI + AppKit** bez żadnych zewnętrznych runtime'ów (.NET nie jest wymagany).

Monitoruje router **ADB VV5822** (panel „epicentro”, firmware `VV5822_NETIA_7.6.0.0010`), działa w pasku menu macOS (menu bar), wysyła natywne powiadomienia macOS, obsługuje limity prędkości QoS i priorytet urządzenia oraz udostępnia ten sam mobilny panel WWW dla telefonu w sieci LAN.

## Funkcje

- **Natywna aplikacja macOS (arm64)** — ikona w pasku menu (`Pokaż`, `Odśwież teraz`, `Ustawienia...`, `Zakończ`), startuje schowana w pasku menu, zamknięcie okna chowa aplikację z powrotem do paska menu.
- **Pulpit** — model/firmware, czas pracy, WAN IP/brama, DNS, pobieranie/wysyłanie, pasma Wi-Fi oraz lista urządzeń w sieci.
- **Limity i priorytet (QoS)** — limity prędkości per urządzenie (`RM-<mac>-dl|ul`) oraz tryb priorytetu (`RM-prio-<mac>-dl|ul`) zapisywane w routerze, z automatycznym przenoszeniem reguł przy zmianie IP urządzenia.
- **Zarządzanie** — restart routera, masowe usuwanie nieaktywnych urządzeń, przełącznik autostartu macOS (`LaunchAgent`), dostęp z telefonu (adres + PIN).
- **Wbudowany serwer WWW** — natywny serwer HTTP (`Network.framework`) na porcie `1234` (konfigurowalny) z autoryzacją PIN, ochroną przed brute-force i mobilnym interfejsem.
- **Powiadomienia i historia** — natywne powiadomienia macOS przy podłączeniu/rozłączeniu urządzenia, lokalna baza SQLite (`history.db`) i rotowane logi (`logs/app-YYYYMMDD.log`, retencja 7 dni) w `~/Library/Application Support/RouterMonitor/`.
- **Narzędzie CLI (`routermonitor-cli`)** — jednorazowy odczyt routera w terminalu (obsługuje `ROUTER_BASEURL`, `ROUTER_USERNAME`, `ROUTER_PASSWORD`, `--dump`).

## Budowanie i uruchamianie

### Wymagania
- macOS 14+ (Apple Silicon / M2)
- Xcode lub Command Line Tools (`swift`)

### Zbudowanie `.app` i CLI

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

Po zbudowaniu:
- Aplikacja: `build/RouterMonitor.app` (możesz ją uruchomić przez `open build/RouterMonitor.app` albo skopiować do `/Applications`)
- CLI: `./build/routermonitor-cli` (opcjonalnie z `--dump`)

### Testy jednostkowe

```bash
swift test
```

## Konfiguracja

Przy pierwszym uruchomieniu tworzony jest plik:
`~/Library/Application Support/RouterMonitor/settings.json`

Możesz go edytować ręcznie albo bezpośrednio w aplikacji klikając **Ustawienia** w pasku statusu lub w menu paska górnego.
