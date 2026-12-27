![MacBridge – jedna klávesnice a myš pro dva Macy](docs/MacBridge-cover.png)

# MacBridge – sdílení klávesnice a myši mezi dvěma Macy přes Bluetooth LE

**[Stáhnout nejnovější MacBridge pro Intel a Apple Silicon](https://github.com/OndrejAdamec/MacBridge/releases/latest)**

[Soukromí](PRIVACY.md) · [Bezpečnost](SECURITY.md) · [Licence MIT](LICENSE) · [Licence Sparkle](Resources/Sparkle-LICENSE.txt)

Vyžaduje macOS 14 nebo novější. Aplikace má vlastní podpis a není notarizovaná. Po aktualizaci může být potřeba znovu udělit oprávnění.

**Novinky v 0.1.6** – Oprava: při ovládání přijímače se už nehýbe i kurzor na ovladači. Režim Bluetooth klávesnice a myši umí boční tlačítka a vodorovný posun (MX Master 3); **MacBridge HID** kvůli tomu na přijímači jednou odeberte a připojte znovu. Volitelná zkratka pro přepnutí mezi Macy, zřetelnější ikona a krátké oznámení po přepnutí.

**Novinky v 0.1.5** – Nový režim **Bluetooth klávesnice a myš**: přijímač na macOS 27.3+ už nepotřebuje System & App Protection Override. Zapíná se na přijímači v Nastavení → Obecné. Aktualizujte oba Macy.

**Novinky v 0.1.4** – Kurzor už po stisku šipek a F‑kláves neuvízne na přijímači. Mrtvé Bluetooth spojení se samo obnoví a navazování má časový limit. Klávesa držená při přechodu hranou se nezačne psát na druhém Macu. Neověřené zařízení neblokuje přijímač. Tlačítko „Požádat“ na macOS 27.3+ otevře správný panel a aplikace ukáže postup. Aktualizujte oba Macy.

**Novinky v 0.1.3** – Přijímač kontroluje pouze odesílání událostí a Bluetooth. Při ztrátě potřebného oprávnění se sdílení nebo přijímání vypne. Rozsah oprávnění pro odesílání událostí určuje macOS. Verze 0.1.1 předchází Sparkle; přechod z ní je nová instalace, nikoli ověřená aktualizace.

MacBridge je nativní menu bar aplikace (SwiftUI, Swift Package Manager), která umožní
ovládat druhý Mac klávesnicí a myší prvního Macu. Spojení je **přímé přes Bluetooth LE
(CoreBluetooth)** – nezávislé na Wi‑Fi, Ethernetu, IP adresách i VPN.

Cílová sestava:

| Role | Mac | Vstup |
|---|---|---|
| **Ovladač** | Mac Pro 2019 (Intel), macOS Tahoe | mechanická klávesnice + Logitech MX Master 3 |
| **Přijímač** | Mac mini M2 Pro („Golden Gate“) | – |

Aplikace je **univerzální binárka** (x86_64 + arm64), takže stejný `MacBridge.app` běží na obou.

> Stav: **první funkční prototyp**. Logika je pokrytá testy, veřejný balíček používá vlastní podpis bez notarizace. Skutečné zachytávání vstupu a spojení dvou Maců je třeba ověřit ručně podle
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
- **Zkratka pro přepnutí** (volitelná, výchozí stav vypnuto) – Nastavení → Obecné na ovladači, na výběr
  ⌃⌥⌘ M / Mezerník / Enter. Na přijímač se přejde po puštění všech kláves zkratky, zpět okamžitě a s uvolněním
  všeho drženého. Po přepnutí se na ovladači krátce ukáže, který Mac ovládáte (lze vypnout).
- **Ikona v menu baru** – klávesnice = vypnuto, klávesnice s tečkami = čeká na druhý Mac, šipky v rámečku = připraveno,
  plná šipka ke straně přijímače = právě ovládáte přijímač.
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
  - **fronta Bluetooth klávesnice a myši** (128 reportů, nejvýš 1 s) navazující pohyby slučuje; při přeplnění nebo
    zaseknutí se zahodí, vstup se vrátí na ovladač, na přijímač odejde jen uvolnění všeho drženého a znovu
    na něj lze přejít až po vyprázdnění fronty,
  - zápisy od jiného než aktivního ovladače přijímač odmítne,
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
  Updates.swift               verze, kontrola GitHub API, stav aktualizací, kontrola konfigurace
                              Sparkle, pravidla bezpečného restartu
Sources/MacBridge/            menu bar aplikace
  BLE/BLETransport.swift      CoreBluetooth: přijímač = peripheral, ovladač = central
  Input/InputCapture.swift    CGEventTap (ovladač)
  Input/InputInjector.swift   CGEvent přehrávání (přijímač)
  Input/SystemSupport.swift   displeje, oprávnění
  Services/LinkServices.swift propojení BLE + protokol + vstup
  Services/UpdateController.swift  plánování kontrol, Sparkle 2, odklad restartu
  AppModel.swift, MacBridgeApp.swift, Views/…   české UI
Tests/MacBridgeCoreTests/     testy (swift-testing), Fixtures/ = vzorové odpovědi GitHub API
Resources/Info.plist          šablona Info.plist (LSUIElement, Bluetooth, kanál a klíč Sparkle)
scripts/build-app.sh          testy + univerzální .app + Sparkle.framework + podpis + zip
scripts/sign-release.sh       podepsaný ZIP + podepsaný appcast.xml pro vydání (nic nepublikuje)
```

---

## Sestavení

Požadavky: macOS 14+ a Swift 6 toolchain (stačí Command Line Tools; Xcode není nutný).

```bash
scripts/build-app.sh
```

Skript spustí testy, sestaví release pro **arm64 + x86_64**, ověří, že binárka je univerzální,
složí `dist/MacBridge.app`, vloží do ní `Sparkle.framework` (ověří, že je univerzální a má platný
podpis), upraví rpath, zkontroluje připnutý veřejný klíč a kanál v Info.plist (jinak skončí chybou),
podepíše aplikaci, ověří ji `codesign --verify --deep --strict` a vytvoří `dist/MacBridge.zip`
pro přenos na druhý Mac. Výchozí verze je 0.1.6 (`VERSION=… scripts/build-app.sh` ji změní).

Sparkle **2.10.1** je připnutý v `Package.swift` jako binární balíček SwiftPM (URL + kontrolní
součet SHA‑256); při prvním sestavení se stáhne z GitHubu projektu Sparkle.

Jen testy: `swift test`

### Podpis a oprávnění

Skript použije nejprve proměnnou `SIGN_IDENTITY`, potom nastavení `macbridge.signIdentity` v místní konfiguraci Gitu. Bez obou voleb sestaví aplikaci s podpisem ad hoc. Pokud vybraný klíč chybí, podepsání skončí chybou.

Pro opakované sestavení se stejnou identitou zadejte jednou otisk certifikátu z Klíčenky (40 hexadecimálních znaků):

```bash
security find-identity -p codesigning
git config --local macbridge.signIdentity "OTISK_CERTIFIKATU"
scripts/build-app.sh
```

Soukromý klíč uchovávejte mimo repozitář. Vlastní certifikát nenahrazuje Developer ID ani notarizaci. Při změně podpisu může být potřeba znovu povolit Zpřístupnění a Sledování vstupu. Přenos aplikace na druhý Mac nevyžaduje kopírování soukromého klíče.

---

## Aktualizace

### Kontrola (výchozí: zapnutá)

- Jednou denně (při spuštění, pokud je kontrola na řadě, a pak průběžně za běhu) se aplikace
  zeptá veřejného GitHub API na poslední vydání `OndrejAdamec/MacBridge`. Uznává jen stabilní
  vydání (ne koncept, ne předběžné) se značkou přesně ve tvaru `vX.Y.Z` a porovná ji s vlastní verzí.
- Výsledek veřejného API je výslovně jen **neověřené oznámení**. Adresy vydání a archivů z odpovědi
  se neukládají ani neotevírají a oznámení nezpřístupní stažení nebo instalaci.
- Tečka v řádku nabídek a všechny instalační ovládací prvky se zobrazí teprve pro aktualizaci,
  kterou Sparkle přijal z podepsaného kanálu. Chybějící, nepodepsaný nebo odmítnutý kanál
  neponechá žádnou náhradní akci přes stránku vydání.
- **Zkontrolovat aktualizace…** v nabídce funguje vždy, i když je automatická kontrola vypnutá,
  a ukáže výsledek nebo chybu česky. Automatické kontroly selhávají potichu (např. offline).
- Vypnutí: Nastavení → Obecné → Aktualizace → *Automaticky kontrolovat aktualizace*.
- Kontrola nikdy neblokuje BLE ani vstup, neotevírá okna a nekrade fokus.

### Instalace (Sparkle 2, výchozí: VYPNUTÁ)

- Instalaci zajišťuje zavedený framework **Sparkle 2** – žádný vlastní instalátor a žádné
  obcházení Gatekeeperu. Sparkle čte kanál
  `https://github.com/OndrejAdamec/MacBridge/releases/latest/download/appcast.xml`.
- Kanál i archiv musí být podepsané klíčem **EdDSA (Ed25519)**; veřejný klíč je připnutý
  v Info.plist (`SUPublicEDKey`), podepsaný kanál je vyžadován (`SURequireSignedFeed`) a podpis
  archivu se ověřuje před rozbalením. Nepodepsaná nebo pozměněná aktualizace se odmítne.
- Pokud konfigurace v aplikaci chybí nebo je neplatná, instalace se vypne (fail closed)
  a Nastavení ukáže důvod; neověřené oznámení z API zůstane pouze neaktivní informací.
- **Automatickou instalaci** zapnete výslovně v Nastavení → Obecné → Aktualizace. Pak Sparkle
  aktualizaci denně na pozadí stáhne, ověří a nainstaluje **při ukončení aplikace**. Bez ní
  nabídne položka „Nainstalovat verzi X…“ standardní dialog Sparkle.
- **Žádný rušivý restart**: dokud je zapnuté sdílení, přijímání vstupu nebo probíhá ovládání,
  restart se odloží (v nabídce je oranžová poznámka). Jakmile je bezpečno, MacBridge nejprve
  vrátí vstup na místní Mac, uvolní držené klávesy, zastaví BLE služby a teprve pak se restartuje.
  Připravenou aktualizaci lze kdykoliv nainstalovat i běžným ukončením aplikace.

### Oprávnění macOS po aktualizaci – riziko

Aplikace není podepsaná certifikátem Developer ID ani notarizovaná. macOS váže oprávnění
(na ovladači Zpřístupnění a Sledování vstupu, na přijímači odesílání událostí) na podpis aplikace. Po aktualizaci proto může být nutné
v Nastavení systému → Soukromí a zabezpečení MacBridge **odebrat (–) a znovu přidat**; do té doby
ovladač nesdílí vstup a přijímač vstup nepřehrává. Proto je automatická instalace ve výchozím
stavu vypnutá – aktualizujte, až budete mít přístup k myši/klávesnici obou Maců. Stabilní
vlastní identita (`macbridge.signIdentity`, viz výše) riziko snižuje, ale neodstraňuje.

### Soukromí

Kontrola nevyžaduje přihlášení. Aplikace posílá
požadavek na GitHub API (bez cookies, s hlavičkou `User-Agent: MacBridge-UpdateCheck/<verze>`),
Sparkle stahuje `appcast.xml` a archiv z GitHub Releases; profilování systému Sparkle je vypnuté.
GitHub vidí IP adresu jako u každého stažení. Lokálně se ukládá jen čas poslední kontroly,
nalezená verze a volby (UserDefaults `MacBridge.updates.v1`).

### Vydání nové verze (správce)

1. Zvyšte verzi: `VERSION=0.1.7 scripts/build-app.sh` (nebo upravte výchozí hodnotu ve skriptu).
2. `scripts/sign-release.sh` – vytvoří `dist/release/MacBridge-vX.Y.Z.zip` a `dist/release/appcast.xml`,
   oba podepíše klíčem EdDSA z Klíčenky (účet `MacBridge-OndrejAdamec-updates`) a podpisy ověří.
   Nic nepublikuje. Pokud klíč v Klíčence není nebo neodpovídá připnutému klíči, skončí chybou.
3. Vytvořte na GitHubu stabilní vydání se značkou `vX.Y.Z` a nahrajte **oba** soubory.
   `appcast.xml` musí být v každém novém vydání (kanál vede na `releases/latest/download/`).

Soukromý klíč nikdy neexportujte ani necommitujte. Bez něj nelze vydat aktualizaci, kterou
nainstalované kopie přijmou; při ztrátě je nutné vydat novou verzi s novým klíčem ručně.
Před zveřejněním spusťte `python3 scripts/check-release.py dist/release/*.zip`. Kontrola rozpoznává vybrané vzory a nenahrazuje ruční kontrolu změn.

---

## Instalace a nastavení na obou Macích

Následující postup slouží k prvotní instalaci lokálně sestaveného `dist/MacBridge.zip`.
Není náhradní aktualizační cestou pro běžící verze se Sparkle.

1. Zkopírujte `dist/MacBridge.zip` na oba Macy (AirDrop, USB…), rozbalte a přesuňte
   `MacBridge.app` do `/Applications`.
2. První spuštění: pravé tlačítko → **Otevřít** (aplikace není notarizovaná). Pokud macOS
   spuštění blokuje, povolte ji v Nastavení systému → Soukromí a zabezpečení → „Přesto otevřít“.
3. V menu baru se objeví ikona klávesnice. **Nastavení… → Obecné → Role tohoto Macu**:
   - Mac Pro: **Ovladač**
   - Mac mini (Golden Gate): **Přijímač**
4. Bluetooth: při prvním spuštění se macOS zeptá na přístup k Bluetooth – povolte.
5. Oprávnění (Nastavení… → **Oprávnění**, tlačítka „Požádat“ / „Otevřít Nastavení“):
   - **Ovladač:** *Zpřístupnění* (pro všechny aplikace) + *Sledování vstupu* (Soukromí a zabezpečení).
   - **Přijímač:** jen *odesílání událostí* (ovládání tohoto Macu) a Bluetooth. Přijímač se na
     Zpřístupnění ani Sledování vstupu neptá, ani je nekontroluje – v Nastavení → Oprávnění má
     jediný řádek. „Požádat“ zavolá pouze systémový dotaz `CGRequestPostEventAccess`,
     „Otevřít Nastavení“ otevře Soukromí a zabezpečení (postup pro macOS 27.3+ je níže).
   - Plný přístup k disku (Full Disk Access) MacBridge nepotřebuje.
   - Po udělení případně MacBridge ukončete a spusťte znovu.
   - Když oprávnění později odeberete, MacBridge do ~2 s vypne přijímání (přijímač) nebo sdílení
     (ovladač) a uvolní vstup; znovu ho zapnete ručně.

#### macOS 27.3 a novější

Apple v macOS 27.3 rozdělil dřívější oprávnění na **Zpřístupnění** a **System & App Protection
Override** (viz [support.apple.com/149699](https://support.apple.com/en-us/149699) a
[oznámení pro vývojáře](https://developer.apple.com/news/?id=oqng0zjk)). U některých aplikací
systém nabízí povolit ovládání jen **vybraných aplikací** a volbu „Ptát se vždy / Kdykoliv“.

- macOS na žádost o odesílání událostí **neukáže žádné okno** a aplikaci sám do seznamu nepřidá.
  „Požádat“ proto otevře **System & App Protection Override**: klikněte na **+**, přidejte MacBridge
  (může být pod „Recently Requested“), zvolte **Override System Protections** a MacBridge restartujte.
  Je to velmi široké oprávnění – udělte ho, jen pokud dané kopii aplikace důvěřujete.
- Omezené povolení pro vybrané aplikace **nemusí** stačit pro globální přehrávání kláves a myši
  (CGEvent). MacBridge to nezaručuje: rozhoduje výsledek systémové kontroly
  `CGPreflightPostEventAccess` – dokud je záporný, přijímání nejde zapnout.
- Volbu „Ptát se vždy“ nedoporučujeme – dotaz by přerušoval ovládání.
- Ovladač od 27.3 ověřuje Zpřístupnění **pro všechny aplikace** (`AXIsProcessTrusted` by vrátil
  „ano“ i při povolení jen pro jednu aplikaci). Omezené povolení se ukáže jako chybějící.
- Udělujte jen to, co odpovídá vašemu záměru. MacBridge žádné ochrany neobchází a oprávnění sám nemění.

### Režim Bluetooth klávesnice a myš (bez Override)

Ovladač se přijímači hlásí jako běžná Bluetooth klávesnice a myš (HID over GATT). Přijímač pak
nepotřebuje žádné oprávnění kromě Bluetooth. Ovladač dál potřebuje Zpřístupnění a Sledování vstupu.

1. Oba Macy musí mít verzi 0.1.5 nebo novější a být spárované v MacBridge.
2. Na přijímači: Nastavení → Obecné → **Bluetooth klávesnice a myš** a zapněte **Přijímat vstup z ovladače**.
3. Na přijímači otevřete Nastavení systému → Bluetooth a připojte **MacBridge HID**.
4. Při prvním připojení se kurzor na přijímači asi dvě sekundy sám pohybuje. Ovladač tím ověřuje, že
   klávesnici připojil opravdu spárovaný Mac. Bez úspěšného ověření mu žádný vstup nepošle.

MacBridge na přijímači hlásí polohu kurzoru (kvůli návratu přes okraj) a při přejezdu ho umístí ke správné hraně.

Přenáší se pět tlačítek myši (vč. bočních zpět/vpřed u MX Master 3) a svislý i vodorovný posun.

**Po aktualizaci z 0.1.5**: macOS si popis zařízení pamatuje. Na přijímači proto v Nastavení systému → Bluetooth
u **MacBridge HID** zvolte „Zapomenout toto zařízení“ a připojte ho znovu, jinak boční tlačítka a vodorovný posun nemusí fungovat.

Omezení: bez gest (vč. tlačítka gest MX Master), šesté a další tlačítko myši, klávesa fn/🌐 a mediální klávesy se
nepřenášejí. Posun jde po celých krocích, není tak jemný jako na trackpadu. Rychlost ukazatele a rozložení kláves určuje přijímač (násobek rychlosti lze změnit na ovladači).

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
- [ ] Totéž v režimu Bluetooth klávesnice a myši (po novém připojení „MacBridge HID“): směr vodorovného posunu
      souhlasí s ovladačem, i se zapnutým a vypnutým „přirozeným posouváním“ na každém z Maců.
- [ ] Zkratka pro přepnutí: tam i zpět, po návratu nezůstane stisknuté ⌃⌥⌘ ani na jednom Macu.
- [ ] Rychlé kroužení myší a hned kliknutí: klikne se tam, kde kurzor skutečně je, pohyb se nedobíhá.
- [ ] Psaní česky (diakritika podle rozložení **přijímače**), ⌘C/⌘V, ⌘Tab, Shift+šipky, držení klávesy (autorepeat).
- [ ] S drženým ⌘/⇧/⌥/⌃ ani s drženým tlačítkem myši kurzor na přijímač **nepřejde**.
- [ ] Na přijímači chyťte okno a táhněte k hraně ovladače → kurzor u hrany zůstane; po puštění tlačítka projde zpět.
- [ ] Po návratu hranou se lokální kurzor hýbe normálně (je znovu připojen k myši) a ikona v menu ukazuje lokální režim.
- [ ] Držte na přijímači klávesu (např. „a“) a vraťte se hranou → přijímač ji okamžitě uvolní (žádný autorepeat).

- [ ] Na přijímači stiskněte šipku nebo F‑klávesu a hned přejeďte zpět → kurzor se vrátí bez dalšího stisku.
- [ ] Držte na ovladači písmeno a přejeďte na přijímač → na přijímači se nic nepíše.

**D. Bezpečnost a failback**
- [ ] Ukončete a znovu spusťte MacBridge na přijímači → ovladač se do ~20 s sám připojí a ověří.
- [ ] Uspěte a probuďte přijímač → spojení se samo obnoví.
- [ ] ⌃⌥⌘ Esc během ovládání přijímače → okamžitě lokální kurzor, sdílení vypnuto.
- [ ] Držte klávesu na přijímači a ukončete MacBridge na ovladači → do ~1 s přijímač klávesu uvolní (žádný nekonečný autorepeat).
- [ ] Vypněte Bluetooth na přijímači během ovládání → ovladač se do ~1,5 s vrátí na lokální vstup.
- [ ] Vypněte „Přijímat vstup“ na přijímači během ovládání → ovladač se vrátí lokálně.
- [ ] Odeberte zařízení v Nastavení → Zařízení → spojení se ukončí a znovu se nenaváže.
- [ ] Odhad latence: pohyb kurzoru působí plynule (typicky 15–30 ms přes BLE).
- [ ] Během ovládání ukončete MacBridge na ovladači z Terminálu (`killall MacBridge`, tj. SIGTERM) → lokální myš ihned funguje.
- [ ] Během ovládání přijímače stojí kurzor na ovladači na místě, i když je v popředí jiná aplikace; vyzkoušejte i dlouhé tažení.
- [ ] *(Volitelné)* `killall -9 MacBridge` během ovládání: kurzor na ovladači se má do 5 s zase začít hýbat.

---

## Omezení prototypu

- **Latence a propustnost BLE**: macOS volí interval spojení (typicky 15–30 ms). Pohyb se
  slučuje (posílá se poslední pozice, ~125 Hz max.), takže je plynulý, ale ne tak okamžitý
  jako kabel. Hry a přesná grafika nejsou cílem.
- **Kurzor na ovladači** během ovládání přijímače zůstává viditelný „zaparkovaný“ u hrany
  (je odpojen od pohybu myši; při tažení delším než asi 4 s se může pohnout, po puštění se vrátí; skrývání kurzoru na pozadí není ve veřejném API spolehlivé).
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
  klávesnice i kliky fungují lokálně. Odpojení kurzoru od myši má samo vypršet do 5 s
  (na skutečném pádu neověřeno, viz volitelný krok v checklistu).
  Běžné ukončení a SIGTERM/SIGINT/SIGHUP kurzor připojí vždy.
- **Logitech Options+** a jiné nástroje s vlastním event tapem mohou ovlivnit pořadí událostí
  (např. přemapovaná tlačítka se přenesou až ve výsledné podobě).
- Thunderbolt, schránka a soubory jsou odloženy.
- **Aktualizace**: pokud není dostupný podepsaný `appcast.xml`, veřejné GitHub API poskytne
  jen neověřené oznámení bez odkazu nebo instalační akce. Verze 0.1.1 předchází Sparkle;
  přechod z ní vyžaduje novou instalaci z důvěryhodně získaného nebo lokálně sestaveného zdroje.
  Starý klient neumí archiv ověřit připnutým aktualizačním klíčem.
  Instalace přes Sparkle s podpisem ad hoc / vlastním certifikátem nebyla ověřena na živém systému;
  aplikace není notarizovaná a Gatekeeper ji při prvním spuštění může blokovat.

---

## Testy

`swift test` (swift-testing, 145 testů ve 27 sadách):

- Bluetooth klávesnice a myš: délky reportů podle report mapy, boční tlačítka, vodorovný posun, slučování pohybu
  bez posunutí kliknutí, přeplnění a zaseknutí fronty, zápis jen od aktivního ovladače,
- zkratka pro přepnutí: přechod až po puštění kláves, okamžitý návrat s uvolněním, zrušení nouzovým únikem
  nebo výpadkem, odmítnutí bez připraveného přijímače, stavy ikony,

- držení místního kurzoru: návrat na místo po posunu, včasné obnovení odpojení, omezení četnosti oprav,

- oprávnění podle role: přijímač se ptá jen na odesílání událostí (nahrávací náhrada ověřuje,
  že nevolá AX ani Sledování vstupu), Zpřístupnění samo přijímač „nepřipraví“, žádosti jen pro
  oprávnění role, přepnutí role, výchozí stav „nepovoleno“, vypnutí přijímání/sdílení po odebrání,
  české zprávy přijímače bez zmínky o Zpřístupnění,

- aktualizace: parsování a porovnání verzí, vyhodnocení odpovědí GitHub API z fixtur (novější,
  stejná, starší, předběžná, koncept, přípona, pokus o cestu v tagu, bez `v`, chybějící pole,
  ne‑JSON), ignorování `html_url` ze serveru, HTTP chyby a offline, plán denní kontroly,
  ukládání stavu, požadavek bez tokenu a cookies, kontrola konfigurace Sparkle (připnutý klíč,
  kanál, podepsaný kanál) i přímo nad `Resources/Info.plist`, odklad restartu během sdílení
  a jediné spuštění úklidu před restartem,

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
