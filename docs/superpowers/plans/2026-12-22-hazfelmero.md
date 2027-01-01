# Házfelmérő – építési terv

**Terv:** ../specs/2026-12-22-hazfelmero-design.md. **Végrehajtás:** egy munkamenetben, tesztekkel.
**Felépítés:** `FloorPlanKit` (tiszta Swift, macOS-en tesztelhető) + `Hazfelmero` (SwiftUI, RoomPlan, ARKit).

- [ ] 1. Modell és szoba-összeállítás (`Model`, `RoomAssembler`): rendezetlen falakból zárt sokszög; hiányzó fal = virtuális él.
- [ ] 2. Pontosítás (`PointCloud`, `WallRefiner`, `PlaneFit`, `Adjustment`, `Calibration`).
- [ ] 3. Kirajzolás és export (`LevelLayout`, `PlanRenderer`, `PDFExport`, `CSVExport`, `DXFExport`).
- [ ] 4. App: szkennelés, AR-mérés, alaprajz, szerkesztés, kalibráció, export.
- [ ] 5. Szimulátoros próba mintaadattal, eszközre fordítás, kódellenőrzés, útmutató.

**Külön tesztelendő kockázatok:** falhoz közeli bútor és szegélyléc; kevés mélységpont; ellentmondó kézi mérés;
hiányzó fal; tükrözött rajz; ékezetes és pontosvesszős nevek az exportban; lapra nem férő lépték.
