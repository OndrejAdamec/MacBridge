# MacBridge – sdílení klávesnice a myši mezi dvěma Macy přes Bluetooth LE

**[Stáhnout MacBridge v0.1.1 pro Intel a Apple Silicon](https://raw.githubusercontent.com/OndrejAdamec/MacBridge/main/downloads/MacBridge-v0.1.1.zip)**

Verze 0.1.1 upravuje výšku nabídky po párování. Vyžaduje macOS 14 nebo novější. Aplikace má lokální podpis ad hoc a není notarizovaná. Po aktualizaci může být potřeba znovu udělit oprávnění.

MacBridge je nativní menu bar aplikace (SwiftUI, Swift Package Manager), která umožní
ovládat druhý Mac klávesnicí a myší prvního Macu. Spojení je **přímé přes Bluetooth LE
(CoreBluetooth)** – nezávislé na Wi‑Fi, Ethernetu, IP adresách i VPN.

Cílová sestava:

| Role | Mac | Vstup |
|---|---|---|
| **Ovladač** | Mac Pro 2019 (Intel), macOS Tahoe | mechanická klávesnice + Logitech MX Master 3 |
| **Přijímač** | Mac mini M2 Pro („Golden Gate“) | – |

Aplikace je **univerzální binárka** (x86_64 + arm64), takže stejný `MacBridge.app` běží na obou.

> Stav: **první funkční prototyp**. Logika je pokrytá testy, aplikace se sestaví a podepíše
> ad‑hoc. Skutečné zachytávání vstupu a spojení dvou Maců je třeba ověřit ručně podle
> postupu níže (nebylo spouštěno při vývoji – záměrně se nesahalo na oprávnění ani na vstup).

---

## Co umí

- **Bezpečné párování** – jen na výslovný pokyn: přijímač otevře 2minutové okno, ovladač
  zvolí „Spárovat“, oba Macy ukážou **6místný kód**, uživatel potvrdí shodu na obou stranách.
  Protokol commit → odpověď → odhalení brání útočníkovi uprostřed „vyladit“ shodný kód.
  **Důvěra se uloží až po potvrzení na obou Macích** (v libovolném pořadí); potvrzení
  protějšku je autentizované (HMAC klíčem z párování), takže ho nelze podvrhnout. Odmítnutí,
  vypršení (2 min), odpojení nebo neplatné potvrzení rozpracované párování zahodí – nic se neuloží.
- **Jen důvěryhodný protějšek** – každá relace je ověřena podpisem Ed25519 a whitelistem
  spárovaných klíčů, šifrována ChaCha20‑Poly1305 s klíči z efemérního X25519 (dopředná
  bezpečnost), s ochranou proti přehrání (striktně rostoucí čítač).
- **Sdílení zapíná uživatel** – po spuštění je sdílení (ovladač) i přijímání (přijímač) vždy vypnuté.
- **Zachytávání vstupu** (CGEventTap) – pohyb, tlačítka (vč. bočních tlačítek MX Master),
  kliky s počtem kliků (dvojklik), tažení, scroll (řádkový i plynulý), klávesy, autorepeat
  a modifikátory. **Přehrávání** na přijímači přes CGEvent.
- **Přechod hranou obrazovky a návrat** – kurzor přejede přes zvolenou hranu na přijímač
  a stejnou hranou se vrací. Ovladač posílá absolutní pozici, takže ztráta jednoho pohybu nic nerozhodí.
- **Uspořádání za běhu** – vlevo / vpravo / nahoře / dole + posun podél hrany, graficky
  přetažením (s přichycením k hraně) nebo přepínačem a posuvníkem; ukládá se a platí okamžitě.
- **Bezpečnost vstupu:**
  - nouzová zkratka **⌃⌥⌘ Esc** (Control+Option+Command+Escape) – vždy okamžitě vrátí
    vstup na ovladač a vypne sdílení; vyhodnocuje se dřív, než se cokoliv odešle,
  - **automatický failback**: když přijímač 1,5 s nepotvrdí heartbeat, nebo spadne BLE
    spojení, ovladač se sám vrátí na lokální vstup,
  - **uvolnění držených kláves**: přijímač uvolní všechny držené klávesy, modifikátory
    a tlačítka při odchodu kurzoru, při odpojení, po 1 s ticha i při vypnutí přijímání,
  - systémové vypnutí event tapu (timeout) → okamžitý návrat na lokální vstup,
  - **nepřechází se s drženým tlačítkem myši ani modifikátorem** (⇧ ⌃ ⌥ ⌘ fn; Caps Lock nevadí),
  - **tažení na přijímači**: dokud je tam držené tlačítko myši nebo modifikátor, kurzor se
    u hrany jen zastaví a nevrátí se na ovladač – tažení se tak nikdy „neutrhne“,
  - **každý návrat** (hranou, nouzovou zkratkou, výpadkem, vypnutím sdílení, ukončením)
    jde jedinou cestou: přijímači odejde `leave` (uvolní držené), kurzor se znovu připojí
    k myši a přesune, UI se přepne – vždy právě jednou a pod zámkem (bez souběhů s event tapem),
  - **omezené BLE fronty** (ovladač 256, přijímač 128 paketů): při přeplnění nebo když
    nejstarší paket čeká > 1 s se nic tiše nezahazuje – spojení se uzavře (fail closed),
    ovladač se vrátí lokálně, přijímač uvolní držený vstup a zastaralé vstupy se nedoručí,
  - nová relace (např. po restartu ovladače) nejdřív uvolní vše držené ze staré,
  - ukončení signálem (SIGTERM/SIGINT/SIGHUP) i běžné ukončení vždy znovu připojí kurzor k myši,
  - **žádné logování vstupu** – události se jen převedou na zprávu a odešlou; nic se neukládá.

Odloženo: Thunderbolt Bridge, schránka, přetahování souborů.

---

## Struktura projektu

```
Package.swift
Sources/MacBridgeCore/        čistá logika (bez UI a systémového vstupu) – testovaná
  Geometry.swift              umístění, přichycení, EdgeRouter (přechod hranou a návrat)
  Wire.swift                  binární formát zpráv
  Framing.swift               fragmentace pro BLE MTU
  Security.swift              identita, párování (SAS), relace, šifrovaný kanál
  Safety.swift                držené klávesy, nouzová zkratka, watchdog, časové limity
  Engines.swift               protokol ovladače a přijímače (nezávislý na BLE)
  Settings.swift              trvalé nastavení a důvěryhodná zařízení
Sources/MacBridge/            menu bar aplikace
  BLE/BLETransport.swift      CoreBluetooth: přijímač = peripheral, ovladač = central
  Input/InputCapture.swift    CGEventTap (ovladač)
  Input/InputInjector.swift   CGEvent přehrávání (přijímač)
  Input/SystemSupport.swift   displeje, oprávnění
  Services/LinkServices.swift propojení BLE + protokol + vstup
  AppModel.swift, MacBridgeApp.swift, Views/…   české UI
Tests/MacBridgeCoreTests/     testy (swift-testing)
Resources/Info.plist          šablona Info.plist (LSUIElement, popis použití Bluetooth)
scripts/build-app.sh          testy + univerzální .app + podpis + zip
```

---

## Sestavení

Požadavky: macOS 14+ a Swift 6 toolchain (stačí Command Line Tools; Xcode není nutný).

```bash
scripts/build-app.sh
```

Skript spustí testy, sestaví release pro **arm64 + x86_64**, ověří, že binárka je univerzální,
složí `dist/MacBridge.app`, podepíše ji a vytvoří `dist/MacBridge.zip` pro přenos na druhý Mac.

Jen testy: `swift test`

### Podpis a oprávnění

Výchozí je **ad‑hoc podpis**. macOS váže udělená oprávnění (Zpřístupnění, Sledování vstupu)
na podpis – po každém novém sestavení s ad‑hoc podpisem je proto potřeba oprávnění
v Nastavení systému **odebrat (–) a znovu přidat**. Máte‑li vývojářský certifikát, použijte
stabilní podpis:

```bash
SIGN_IDENTITY="Apple Development: Jméno (TEAMID)" scripts/build-app.sh
```

---

## Instalace a nastavení na obou Macích

1. Zkopírujte `dist/MacBridge.zip` na oba Macy (AirDrop, USB…), rozbalte a přesuňte
   `MacBridge.app` do `/Applications`.
2. První spuštění: pravé tlačítko → **Otevřít** (aplikace není notarizovaná). Pokud macOS
   spuštění blokuje, povolte ji v Nastavení systému → Soukromí a zabezpečení → „Přesto otevřít“.
3. V menu baru se objeví ikona klávesnice. **Nastavení… → Obecné → Role tohoto Macu**:
   - Mac Pro: **Ovladač**
   - Mac mini (Golden Gate): **Přijímač**
4. Bluetooth: při prvním spuštění se macOS zeptá na přístup k Bluetooth – povolte.
5. Oprávnění (Nastavení… → **Oprávnění**, tlačítka „Požádat“ / „Otevřít Nastavení“):
   - **Ovladač:** *Zpřístupnění* + *Sledování vstupu* (Soukromí a zabezpečení).
   - **Přijímač:** *Zpřístupnění*.
   - Po udělení případně MacBridge ukončete a spusťte znovu.

### Spárování

1. Na **přijímači** v menu: **Povolit párování na 2 minuty**.
2. Na **ovladači** v menu (sekce „Nalezené přijímače“) u Golden Gate: **Spárovat**.
3. Oba Macy ukážou 6místný kód. **Porovnejte je.** Shodují‑li se, klikněte na obou
   **Kód se shoduje**. Pokud ne, klikněte **Neshoduje se** – nic se neuloží.
4. Po potvrzení na obou stranách se automaticky naváže šifrovaná relace (stav „Spojeno a ověřeno“,
   ikona zámku). Spárovaná zařízení najdete v Nastavení → **Zařízení** (s otiskem klíče),
   kde je lze i odebrat.

### Uspořádání

Nastavení → **Uspořádání** (na ovladači): přetáhněte zelený obdélník přijímače k požadované
straně modrého (tento Mac), nebo zvolte stranu a posun posuvníkem. Změna platí ihned, i během
ovládání, a uloží se.

### Používání

1. Přijímač: zapněte **Přijímat vstup z ovladače**.
2. Ovladač: zapněte **Sdílet klávesnici a myš**.
3. Přejeďte myší přes nastavenou hranu – kurzor se objeví na přijímači. Zpět stejnou hranou.
4. **Kdykoliv: ⌃⌥⌘ Esc** – okamžitý návrat a vypnutí sdílení. Také tlačítko
   „Vrátit vstup na tento Mac“ v menu.

---

## Ověření na dvou skutečných Macích (checklist)

Proveďte na Mac Pro (ovladač) + Mac mini (přijímač). Doporučení: mějte u Mac mini po ruce
jeho vlastní myš/klávesnici nebo trackpad pro případ potíží.

**A. Sestavení a instalace**
- [ ] `scripts/build-app.sh` projde (testy zelené, „architektury: x86_64 arm64“).
- [ ] Aplikace se spustí na Intel Mac Pro i na M2 Pro Mac mini (Activity Monitor → sloupec Druh: Intel / Apple).

**B. Párování a důvěra**
- [ ] Bez otevřeného okna na přijímači skončí „Spárovat“ hláškou „Na přijímači není povoleno párování.“
- [ ] S otevřeným oknem se na obou Macích zobrazí **stejný** kód.
- [ ] „Neshoduje se“ na kterékoli straně → nic se neuloží (Nastavení → Zařízení je prázdné).
- [ ] Potvrďte jen na jedné straně a 2 minuty počkejte → párování vyprší, na **žádné** straně se nic neuloží.
- [ ] Potvrďte na jedné straně a pak vypněte Bluetooth druhého Macu → párování se zruší, nic se neuloží.
- [ ] Pořadí potvrzení: zkuste jednou nejdřív ovladač, podruhé nejdřív přijímač – obojí vede ke spojení.
- [ ] Po potvrzení na obou stranách: stav „Spojeno a ověřeno“ do několika sekund.
- [ ] Vypnutí Wi‑Fi i Ethernetu na obou Macích (nebo odpojení VPN) spojení **nepřeruší**.

**C. Přechod a vstup** (sdílení i přijímání zapnuto)
- [ ] Přechod hranou na přijímač a zpět funguje pro vlevo/vpravo/nahoře/dole (změna za běhu).
- [ ] Posun hrany: přechod jen v části hrany, kde se obrazovky překrývají; mimo ni kurzor zůstane.
- [ ] Levý/pravý klik, dvojklik, trojklik, tažení okna na přijímači.
- [ ] MX Master 3: kolečko (ratchet i free‑spin), horizontální kolečko, boční tlačítka (zpět/vpřed v Safari).
- [ ] Psaní česky (diakritika podle rozložení **přijímače**), ⌘C/⌘V, ⌘Tab, Shift+šipky, držení klávesy (autorepeat).
- [ ] S drženým ⌘/⇧/⌥/⌃ ani s drženým tlačítkem myši kurzor na přijímač **nepřejde**.
- [ ] Na přijímači chyťte okno a táhněte k hraně ovladače → kurzor u hrany zůstane; po puštění tlačítka projde zpět.
- [ ] Po návratu hranou se lokální kurzor hýbe normálně (je znovu připojen k myši) a ikona v menu ukazuje lokální režim.
- [ ] Držte na přijímači klávesu (např. „a“) a vraťte se hranou → přijímač ji okamžitě uvolní (žádný autorepeat).

**D. Bezpečnost a failback**
- [ ] ⌃⌥⌘ Esc během ovládání přijímače → okamžitě lokální kurzor, sdílení vypnuto.
- [ ] Držte klávesu na přijímači a ukončete MacBridge na ovladači → do ~1 s přijímač klávesu uvolní (žádný nekonečný autorepeat).
- [ ] Vypněte Bluetooth na přijímači během ovládání → ovladač se do ~1,5 s vrátí na lokální vstup.
- [ ] Vypněte „Přijímat vstup“ na přijímači během ovládání → ovladač se vrátí lokálně.
- [ ] Odeberte zařízení v Nastavení → Zařízení → spojení se ukončí a znovu se nenaváže.
- [ ] Odhad latence: pohyb kurzoru působí plynule (typicky 15–30 ms přes BLE).
- [ ] Během ovládání ukončete MacBridge na ovladači z Terminálu (`killall MacBridge`, tj. SIGTERM) → lokální myš ihned funguje.
- [ ] *(Volitelné, s rezervou)* `killall -9 MacBridge` během ovládání: ověřte, zda macOS obnoví pohyb kurzoru. Klávesnice
      funguje vždy (event tap zaniká s procesem); kdyby kurzor nereagoval, spusťte MacBridge znovu a vypněte sdílení,
      nebo se odhlaste klávesnicí (⇧⌘Q).

---

## Omezení prototypu

- **Latence a propustnost BLE**: macOS volí interval spojení (typicky 15–30 ms). Pohyb se
  slučuje (posílá se poslední pozice, ~125 Hz max.), takže je plynulý, ale ne tak okamžitý
  jako kabel. Hry a přesná grafika nejsou cílem.
- **Kurzor na ovladači** během ovládání přijímače zůstává viditelný „zaparkovaný“ u hrany
  (je odpojen od pohybu myši; skrývání kurzoru na pozadí není ve veřejném API spolehlivé).
- **Více displejů**: hranice se počítá z ohraničujícího obdélníku všech displejů každého
  Macu. U nepravidelného uspořádání (např. displeje různé výšky) funguje přechod jen tam,
  kde displej skutečně sahá k vnější hraně.
- **Rozdílné rozlišení / škálování**: mapování je 1:1 v bodech (points) podél hrany s posunem.
- **Speciální klávesy** (hlasitost, jas, Mission Control přes F‑klávesy médií – `NX_SYSDEFINED`)
  se nepřenáší. Systémové zkratky, které macOS zachytí před event tapem (např. Secure Input
  při zadávání hesla, ⌥⌘Esc), se na přijímač nedostanou.
- **Secure Input**: když má na ovladači fokus pole pro heslo, macOS event tapu klávesy nedoručí.
- **Rozložení klávesnice**: posílají se virtuální kódy kláves; znaky určuje rozložení zvolené
  na přijímači.
- **Jedno spojení**: přijímač obsluhuje vždy jednoho ovladače; ovladač se automaticky
  připojí k prvnímu nalezenému přijímači a nedůvěryhodné na 60 s ignoruje.
- **Identita** je uložena v `~/Library/Application Support/MacBridge/identity.key` (práva 0600),
  ne v Klíčence (ad‑hoc podepsaná aplikace by po každém sestavení vyvolávala dotazy).
  Smazáním souboru vznikne nová identita a je nutné znovu spárovat.
- **BLE vrstva** je bez systémového bondingu – bezpečnost zajišťuje aplikační kryptografie
  (viz výše); metadata (že spolu dva Macy komunikují, objem a časování) jsou viditelná v okolí.
- **Tvrdý pád aplikace na ovladači** (SIGKILL, SIGSEGV): event tap zaniká s procesem, takže
  klávesnice i kliky fungují lokálně. Zda WindowServer obnoví i vazbu kurzoru na myš
  (`CGAssociateMouseAndMouseCursorPosition`), není ověřeno – viz volitelný krok v checklistu.
  Běžné ukončení a SIGTERM/SIGINT/SIGHUP kurzor připojí vždy.
- **Logitech Options+** a jiné nástroje s vlastním event tapem mohou ovlivnit pořadí událostí
  (např. přemapovaná tlačítka se přenesou až ve výsledné podobě).
- Thunderbolt, schránka a soubory jsou odloženy.

---

## Testy

`swift test` (swift-testing, 51 testů v 9 sadách):

- regresní testy revize: úplný úklid při návratu hranou (připojení kurzoru, warp, `leave`, UI)
  a idempotence dalších návratů, integrovaný test návrat hranou → přijímač uvolní drženou
  klávesu, blokace přechodu s modifikátorem/tlačítkem, blokace návratu při tažení,
  uvolnění při nahrazení relace, důvěra až po oboustranném potvrzení v obou pořadích,
  zrušení / vypršení / odpojení / podvržené potvrzení, omezená fronta a detekce zaseknutí,

- geometrie: přechod a návrat pro všechny 4 strany, posun, nenulový počátek displejů,
  ořez mimo překryv, změna uspořádání za běhu, přichycení při tažení,
- přenosový formát: round‑trip všech zpráv, poškozená data, fragmentace a skládání,
- bezpečnost: shodný kód obou stran, nesoulad commitmentu, MITM vede k rozdílným kódům,
  odmítnutí nedůvěryhodné strany (obousměrně), podvržený podpis, replay, poškozený šifrový text,
  práva souboru identity,
- protokol: kompletní párování + relace přes simulovaný BLE s fragmentací, odmítnutí bez
  párovacího okna, vstup jen při povoleném přijímání, uvolnění držených kláves při tichu,
  odchodu i vypnutí přijímání, failback ovladače, vypršení párovacího okna,
- bezpečnostní pomůcky: filtrování neznámých uvolnění, Caps Lock, nouzová zkratka, watchdog,
  ukládání nastavení.
