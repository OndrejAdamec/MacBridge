# Bezpečnost MacBridge

Testujte pouze na zařízeních, která smíte ovládat. Ponechte si záložní klávesnici a myš. Pokud máte podezření na nežádoucí ovládání, vypněte přijímání vstupu a odeberte spárované zařízení. Na ovladači slouží k nouzovému návratu Control + Option + Command + Esc.

Bezpečnostní problém hlaste soukromě přes **Security → Report a vulnerability**, pokud je tato volba dostupná. Jinak požádejte v Issues pouze o soukromý kontakt bez podrobností o problému. Veřejně nesdílejte obsah klávesnice, párovací kódy, identitu zařízení, privátní klíče ani citlivé protokoly. Do soukromého hlášení přidejte verzi MacBridge a macOS, roli zařízení a stručný popis dopadu.

Používejte poslední vydání z tohoto repozitáře. Aplikace má vlastní podpis bez notarizace Apple. Aktualizace od verze 0.1.2 ověřuje Sparkle pomocí samostatného veřejného klíče. První ruční instalace vyžaduje důvěru ve zdroj stažení.

V režimu Bluetooth klávesnice a myši dostane vstup jen zařízení, které prokáže, že je spárovaným přijímačem. Ovladač mu pošle náhodné pohyby a jejich výsledek musí přijít zpět ověřeným kanálem MacBridge. Párování Bluetooth „MacBridge HID“ potvrzujte jen na vlastním Macu. Vypnutí přijímání v MacBridge zastaví vstup na ovladači, samotné příslušenství ale odeberete v nastavení Bluetooth.
