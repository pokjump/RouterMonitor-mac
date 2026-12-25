# Router Monitor for macOS (Apple Silicon)

Natywny port [RouterMonitor](https://github.com/pokjump/RouterMonitor) dla macOS (Apple Silicon / M2), napisany w **Swift 6 + SwiftUI + AppKit** bez żadnych zewnętrznych runtime'ów (.NET nie jest wymagany).

Obsługuje dwa routery i sam wykrywa, który jest w sieci:
- **Netia ADB VV5822** (panel „epicentro”, firmware `VV5822_NETIA_7.6.0.0010`),
- **TP-Link Archer** z panelem „tpos” (sprawdzone na Archerze C6 v4, firmware 1.15.0, w trybie punktu dostępu).

Działa w pasku menu macOS (menu bar), wysyła natywne powiadomienia macOS, obsługuje blokady, limity prędkości QoS i priorytet urządzenia oraz udostępnia ten sam mobilny panel WWW dla telefonu w sieci LAN.

## Funkcje

- **Natywna aplikacja macOS (arm64)** — ikona w pasku menu (`Pokaż`, `Odśwież teraz`, `Ustawienia...`, `Zakończ`), startuje schowana w pasku menu, zamknięcie okna chowa aplikację z powrotem do paska menu.
- **Pulpit** — model/firmware, czas pracy, WAN IP/brama, DNS, pobieranie/wysyłanie, pasma Wi-Fi oraz lista urządzeń w sieci.
- **Limity i priorytet (QoS)** — limity prędkości per urządzenie (`RM-<mac>-dl|ul`) oraz tryb priorytetu (`RM-prio-<mac>-dl|ul`) zapisywane w routerze, z automatycznym przenoszeniem reguł przy zmianie IP urządzenia.
- **Automatyczny priorytet** — włącza się, gdy wybrane urządzenie (nazwa i IP) pojawi się w sieci, i wyłącza po jego zniknięciu (Netia ADB).
- **Zarządzanie** — restart routera, włączanie i wyłączanie Wi-Fi, ukrywanie wybranych urządzeń na liście nieaktywnych, masowe usuwanie nieaktywnych urządzeń, przełącznik autostartu macOS (`LaunchAgent`), dostęp z telefonu (adres + PIN).
- **Wbudowany serwer WWW** — natywny serwer HTTP (`Network.framework`) na porcie `1234` (konfigurowalny) z autoryzacją PIN, ochroną przed brute-force i mobilnym interfejsem.
- **Powiadomienia i historia** — natywne powiadomienia macOS przy podłączeniu/rozłączeniu urządzenia, lokalna baza SQLite (`history.db`) i rotowane logi (`logs/app-YYYYMMDD.log`, retencja 7 dni) w `~/Library/Application Support/RouterMonitor/`.
- **Narzędzie CLI (`routermonitor-cli`)** — jednorazowy odczyt routera w terminalu (obsługuje `ROUTER_BASEURL`, `ROUTER_USERNAME`, `ROUTER_PASSWORD`, `--dump`).

### Co działa z którym routerem

| | Netia ADB | TP-Link Archer |
|---|---|---|
| Podgląd, urządzenia, prędkość urządzeń | tak | tak |
| Blokowanie | internetu | dostępu do całej sieci |
| Wi-Fi, restart | tak | tak (także sieci gościnne) |
| Limity prędkości | tak | tylko gdy TP-Link pracuje jako router lub WISP |
| Priorytet urządzenia | tak | nie |
| Zmiana nazwy urządzenia | nie | tak |
| Usuwanie nieaktywnych z listy routera | tak | nie |

Aplikacja pokazuje tylko te działania, które obsługuje podłączony router.

Panel TP-Linka wpuszcza jedną osobę naraz. Gdy ktoś zaloguje się w przeglądarce, aplikacja robi przerwę (domyślnie 5 minut), a po złym haśle przestaje próbować, żeby router nie zablokował logowania. Przycisk „Panel routera” wylogowuje aplikację na 10 minut; „Odśwież” kończy przerwę.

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

Możesz go edytować ręcznie albo bezpośrednio w aplikacji klikając **Ustawienia** (zmiany działają od razu). Hasło do TP-Linka nie trafia do pliku – jest w Pęku kluczy macOS.

macOS przy pierwszym uruchomieniu pyta o dostęp do **sieci lokalnej** – bez zgody aplikacja nie połączy się z routerem (Ustawienia systemowe → Prywatność i ochrona → Sieć lokalna).

`build-app.sh` podpisuje aplikację certyfikatem „Apple Development”, jeśli jest w Pęku kluczy, dzięki czemu te zgody zostają po każdym przebudowaniu. Bez niego używa podpisu ad-hoc.

### Diagnostyka

```bash
build/RouterMonitor.app/Contents/MacOS/RouterMonitor --diagnose-tplink
```

Loguje się do TP-Linka z ustawieniami aplikacji i wypisuje, co router zwraca; niczego nie zmienia. `RM_DUMP_DIR=<folder>` zapisuje też surowe odpowiedzi bez haseł, a `RM_DATA_DIR=<folder>` uruchamia aplikację z osobnym katalogiem danych.
