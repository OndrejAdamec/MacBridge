# Soukromí v MacBridge

Při zapnutém sdílení aplikace sleduje vstup klávesnice a myši. Když ovládáte druhý Mac, posílá mu tyto události přes šifrované spojení Bluetooth LE. Zahrnují i citlivý text, který na něm napíšete. MacBridge vstup nezapisuje do protokolů a neposílá ho na GitHub. Párujte pouze vlastní zařízení a před potvrzením porovnejte kódy. Název zařízení a přítomnost Bluetooth služby mohou být viditelné v okolí.

Nastavení a jména a veřejné klíče spárovaných zařízení zůstávají v uživatelských předvolbách. Soukromá identita zařízení je v souboru `~/Library/Application Support/MacBridge/identity.key` s přístupem pro vlastníka. Nesdílejte jej. Zařízení lze odebrat v nastavení. Po ukončení aplikace odstranění uvedeného souboru zruší místní identitu a další připojení bude vyžadovat nové párování.

MacBridge standardně kontroluje aktualizace na GitHubu. GitHub a jeho poskytovatelé stahování mohou vidět IP adresu, čas, požadovanou adresu a údaje v hlavičkách včetně verze aplikace. MacBridge ukládá čas kontroly, nalezenou verzi a nastavení. Sparkle může uložit stažené aktualizace do mezipaměti. Automatickou kontrolu lze vypnout v Nastavení → Obecné → Aktualizace. Ruční kontrola také kontaktuje GitHub. Automatická instalace je volitelná a ve výchozím stavu vypnutá.

V režimu Bluetooth klávesnice a myši posílá ovladač stisky a pohyby jako běžné Bluetooth příslušenství. Chrání je šifrování Bluetooth vzniklé při párování v systému, ne šifrovaný kanál MacBridge. Ten se dál používá pro ověření přijímače, stav a polohu kurzoru. Ovladač může být v okolí viditelný jako „MacBridge HID“.
