# Házfelmérő Mac – terv

**Cél:** a telefonon felmért ingatlan átvitele Macre (macOS 27), ott minden szerkesztés és pontosítás kényelmesen, egérrel és
billentyűvel; az eredmény visszavihető a telefonra. Saját használat, nincs App Store, nincs felhő, minden adat a gépeken marad.

## Megközelítések
1. **Natív SwiftUI Mac-app, közös kóddal (választott).** Valódi oldalsáv, vizsgálópanel, menük, visszavonás. Több munka.
2. Mac Catalyst: kevés munka, de telefonos képernyők nagyban; a pontos szerkesztéshez rossz.
3. Webes szerkesztő: a geometriát és a 3D-motort újra kellene írni.

Átvitel: egyetlen `.hazfelmero` fájl (AirDrop, Fájlok, kábel). iCloudhoz fizetős fejlesztői fiók kellene; a helyi hálózati
szinkron több hibalehetőség, kevés haszonnal.

## Átviteli fájl
- Apple Archive (LZFSE) az ingatlan mappájából: `project.json`, szkennelések, LiDAR-pontok, AR-térképek, kész 3D-modellek;
  kapcsolóval a 3D-hez készült fotók is (ettől nagy).
- Típus: `hu.hazfelmero.terv`, kiterjesztés `hazfelmero`; mindkét app exportálja és megnyitja.
- Betöltés: ideiglenes mappába, ellenőrzés (dekódolható `project.json`, csak sima fájl és mappa, nincs kilépő útvonal), majd átmozgatás.
- Ha az ingatlan már megvan: **Csere** (a helyi, a fájlból hiányzó adatfájlok megmaradnak), **Megtartás másolatként** (új azonosító), Mégse;
  a kérdés mutatja mindkét változat módosítási idejét.

## Mac-app
- Adatok: `~/Library/Application Support/Hazfelmero`; helyi aláírás („Sign to Run Locally”), nincs 7 napos lejárat, nincs sandbox.
- Ablak: bal oldalsáv (ingatlan → szint → szoba), középen a rajz (Alaprajz / Kontúr / 3D), jobbra vizsgálópanel.
- Szerkesztés: minden, amit a telefon tud (kontúr, sarok- és falhúzás, beugrás, pillér, fülke, javaslatok, falhossz- és átlómérés, belmagasság,
  derékszögesítés, falvastagság, nyílások, szoba elhelyezése és forgatása, szintek, nevek, színsémák), plusz nyílások és bútorok
  felvétele, mozgatása, törlése egérrel; ⌘Z/⇧⌘Z mindenre; nyílbillentyűk 1 cm, ⌥ 1 mm, ⇧ 10 cm; régi → új érték és változás.
- 3D: modell készítése a fotókból (a Mac gyorsabb), bejárás WASD + egér, babaház, tárgynevek, USDZ.
- Export: PDF, CSV, DXF, PNG, USDZ (élethű modell, illetve a **javított** alaprajzból felhúzott falak).

## Kódszervezés
- `FloorPlanKit/`: tiszta logika és tesztek (ide kerül az archívum is). `Shared/`: mindkét app fájljai. `Hazfelmero/`: iPhone. `HazfelmeroMac/`: Mac.

## Nem cél
Szkennelés vagy AR a Macen, egyidejű szerkesztés összefésülése, több felhasználó.
