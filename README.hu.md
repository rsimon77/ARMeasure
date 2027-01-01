# Házfelmérő

*[English description](README.md)*

LiDAR-os alaprajzkészítő iPhone-app saját használatra (iOS 27, iPhone 16 Pro Max).
Saját Mac-app is tartozik hozzá a tervek átviteléhez és szerkesztéséhez (macOS 27).
Az adataid a saját eszközeiden maradnak, a nyers fájlok a Fájlok appban is elérhetők (Az iPhone-omon → Házfelmérő).

## Telepítés a telefonra (ingyenes Apple-fiókkal)

1. Kösd a telefont kábellel a Machez, oldd fel, és fogadd el a „Megbízol ebben a számítógépben?” kérdést.
2. Nyisd meg a `Hazfelmero.xcodeproj` fájlt.
3. **Xcode → Settings → Accounts:** ha az Apple-fiókod nincs a listában, add hozzá.
4. Bal oldalt a kék **Hazfelmero** projekt → **Hazfelmero** target → **Signing & Capabilities** → **Team:** a saját neved (Personal Team).
5. Telefonon: **Beállítások → Adatvédelem és biztonság → Fejlesztői mód** bekapcsolása, majd újraindítás.
6. Xcode felső sávjában válaszd ki a telefonodat, és nyomd meg a ▶ gombot.
7. Ha a telefon nem bízik a fejlesztőben: **Beállítások → Általános → VPN és eszközfelügyelet** → a fiókod → Megbízom.

Ingyenes fióknál az app **7 nap után nem indul el**. Ilyenkor csatlakoztasd a telefont, és nyomd meg újra a ▶ gombot.
Az adataid megmaradnak, ha közben **nem törlöd** az appot.

## Pontos felmérés lépésről lépésre

1. **Kalibráció (egyszer):** mérj meg lézeres távmérővel 2–3 fal–fal távolságot (3–5 m), majd a Beállításokban add meg ezeket
   az app AR-mérésével együtt. A korrekció csak az utána készült szkennelésekre és AR-mérésekre hat.
2. **Szkennelés:** jó fényben, lassan, 1–2 m-re a falaktól. Minden falat mutass meg a padlótól a mennyezetig, a sarkokat is.
   A tükör, az üveg és a fényes fekete felület megzavarja a LiDAR-t.
3. **Több szoba:** a „Mentés és következő szoba” gombbal menj tovább, és ne zárd be a szkennelést, így a szobák egymáshoz
   igazodnak. Később a „Folytatás a korábbi helyről” gombbal folytathatod.
4. **Ellenőrzés:** kapcsold be a „Minőség színezve” nézetet. A piros és a sárga falakat érdemes megmérni.
5. **Pontosítás:** koppints a falra, és írd be a lézerrel mért hosszt. Szobánként egy hosszanti, egy keresztirányú
   és egy átlós mérés sokat javít. Ha egy mérés ellentmond a többinek, az app jelzi.
6. **Derékszögesítés:** csak akkor kapcsold be, ha a szoba tényleg derékszögű.

## Beugrások, fülkék és a kontúr javítása

Szkennelés után az app a LiDAR-pontokból beugrásokat, pilléreket és falfülkéket javasol. A szoba oldalán egyenként
elfogadhatod vagy elvetheted őket. A **Kontúr szerkesztése** képernyőn két ujjal nagyíthatsz, a sarkokat és a falakat
húzással vagy nyilakkal (1 cm / 1 mm) mozgathatod, és látod a régi → új értéket meg a változást. Halványan a mért pontok is látszanak.
Ajtók és ablakok 10 cm-es körzetében nincs automatikus felismerés, és a beépített szekrényt pillérnek nézheti.

## Élethű 3D-modell

Kapcsold be az **Élethű 3D-modell** kapcsolót **szkennelés előtt**, és járj körbe lassan, minden felületet megmutatva.
Utána a szoba oldalán készíthető el a modell, amely bejárható, babaházként forgatható és USDZ-be exportálható.
Szobánként kb. 100–200 MB. Tükör, üveg, vékony és sötét tárgyak hibásak lehetnek; amit a kamera nem látott, ott lyuk marad.

## Mac-app

**Telepítés:** a kész app a saját `Applications` mappádban van (`~/Applications/Hazfelmero.app`). Újraépítés: Xcode-ban válaszd a
**HazfelmeroMac** sémát és a **My Mac** célt, majd ▶. A Mac-app nem jár le 7 nap után. Az adatai:
`~/Library/Application Support/Hazfelmero`.

**Telefonról Macre:** ingatlan → megosztás ikon → **Átviteli fájl elkészítése** → **Küldés Macre (AirDrop)**. A Macen nyisd meg a kapott
`.hazfelmero` fájlt dupla kattintással, vagy húzd az ablakra. Ha a szobákhoz 3D-fotók is vannak, külön kapcsolóval ezeket is átküldheted.

**Macről telefonra:** az eszköztár küldés gombjával készíts átviteli fájlt, és AirDroppal küldd a telefonra. Ha az ingatlan már megvan, az app
rákérdez: **Csere**, **Megtartás másolatként** vagy **Mégse**. Nincs automatikus szinkron: egyszerre csak az egyik eszközön szerkessz.

**Lapok:** *Alaprajz* (elrendezés, falhossz, mérések), *Kontúr* (sarkok, falak, nyílások, bútorok, javaslatok), *3D* (bejárás, babaház).
Kontúr lapon a nyilak 1 cm-t, ⌥-val 1 mm-t léptetnek, a ⌥ húzás közben kikapcsolja az illesztést, a ⌘Z visszavon.

Szkennelni, AR-ban mérni és a nyers szkennelésből USDZ-t készíteni csak a telefonon lehet. A Mac USDZ-je a javított alaprajzból készül.

## Felépítés az appban

Egy **ingatlan** = egy ház vagy lakás. Ezen belül vannak a **szintek**, azokon a **szobák**. Szobánként szkennelj;
a szobát a szint szobalistájából másik szintre is áthelyezheted. A falfülke a fal részleteinél adható meg mélységgel.
A színséma (8 féle) és a világos/sötét megjelenés a Beállításokban választható.

## Export

PDF (A4/A3, méretarányos: nyomtatáskor 100%-ot válassz), CSV (magyar Excelhez), DXF (CAD, méterben), PNG,
USDZ (3D-modell a nyers szkennelésből, a kézi pontosítások nélkül).

## Felépítés

- `FloorPlanKit/`: geometria, pontosítás, rajzolás, export. Tesztek: `cd FloorPlanKit && swift test`
- `Hazfelmero/Capture/`: RoomPlan-szkennelés, LiDAR-mintavétel, AR-mérés
- `Hazfelmero/Model3D/`: fényképek rögzítése, 3D-modell bejárása a telefonon
- `Shared/`: a két app közös kódja (tárolás, átvitel, rajz, export, 3D-modell készítése)
- `HazfelmeroMac/`: a Mac-app
- `Hazfelmero/Views/`: képernyők

A ▶ gomb a gyors, optimalizált (Release) változatot futtatja; Debug módban a 3D-modell készítése nagyon lassú.
