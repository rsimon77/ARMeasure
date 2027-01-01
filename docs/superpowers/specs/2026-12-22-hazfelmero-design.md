# Házfelmérő – terv

## Cél
Saját használatú, magyar nyelvű iPhone-app (iPhone 16 Pro Max, iOS 27), amely LiDAR-ral és AR-rel
felméri egy ház belső méreteit, és a lehető legpontosabb alaprajzot adja, exportálható formában.
Jóváhagyva: 2026-12-22, azzal a kiegészítéssel, hogy a LiDAR-mérés legyen a lehető legpontosabb, több
pontosítási lehetőséggel.

## Nem cél
AI-tervezés, megosztás/együttműködés, árajánlat, iCloud, App Store-megjelenés, LiDAR nélküli eszközök.

## Korlátok
- Ingyenes Apple-fiók: az aláírás 7 napig él; fizetős jogosultságot igénylő funkció nem használható.
- Külső függőség és hálózati szolgáltatás nincs.
- RoomPlan és LiDAR szimulátorban nem fut: ott mintaadatokkal dolgozunk.

## Megközelítések
1. **RoomPlan + saját LiDAR-finomítás (ezt választottuk).** A RoomPlan felismeri a falakat és nyílászárókat,
   a nyers mélységadatból pedig újraillesztjük a falsíkokat.
2. Csak RoomPlan: egyszerűbb, de a pontossága adott, és nem derül ki belőle, melyik fal bizonytalan.
3. Csak saját pontfelhő-feldolgozás: teljes kontroll, de a felismerést nulláról kellene megírni.

## Működés
- **Projekt → szintek → szobák.** Helyi JSON-fájlok a telefonon.
- **Szkennelés:** szobánként, közös AR-munkamenetben, így a szobák egymáshoz képest a helyükre kerülnek.
  Megszakítás után a mentett AR-térképpel folytatható. Ha ez nem sikerül, a szoba kézzel mozgatható, forgatható.
- **Alaprajz:** falak, ajtók, ablakok, méretvonalak, név, alapterület, belmagasság, kapcsolható bútorok.

## Pontosítás
1. **Falsík-illesztés:** szkennelés közben csak a nagy megbízhatóságú mélységpontokat gyűjtjük. Falanként robusztus
   egyenest illesztünk rájuk (a bútor kiugró pontként kiesik), a sarkok az illesztett egyenesek metszéspontjai.
   Korlát: legfeljebb 6 cm és 3° korrekció; kevés pontnál marad a RoomPlan eredménye.
2. **Minőségjelzés:** falanként pontszám, szórás és jó/közepes/gyenge besorolás.
3. **Precíziós fal–fal mérés:** két szemközti falra célozva sok képkockából illesztett síkok távolsága, szórással.
4. **Pont–pont AR-mérőszalag:** képkockák mediánjával.
5. **Mérések hozzárendelése:** falhoz vagy átlóhoz több mérés is adható (lézeres, mérőszalagos, AR).
6. **Kiegyenlítés:** a sarkok súlyozott legkisebb négyzetes igazítása; a pontosabb eszköz nagyobb súlyt kap.
   Az ellentmondó mérést az app megjelöli.
7. **Kalibráció:** ismert távolságok és LiDAR-mérések párjaiból méretarány-korrekció az új szkennelésekhez.
8. **Derékszögesítés:** kapcsolható; csak a 90°-hoz 2°-on belüli sarkokra hat.

## Export
PDF (A4/A3, 1:50, 1:100 vagy automatikus lépték, méretarány-léccel), CSV (szobák, falak, nyílászárók, mérések),
DXF (rétegekkel, méterben), PNG, USDZ (RoomPlan 3D-modell).

## Az építőre bízva
Kinézet, fájlszerkezet, számítási paraméterek. A számítás külön, telefon nélkül tesztelhető Swift-csomagba kerül.
