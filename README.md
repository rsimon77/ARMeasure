# Házfelmérő

*[Magyar leírás](README.hu.md)*

Measure your home with an iPhone's LiDAR scanner and turn it into an accurate, editable floor plan. Házfelmérő ("house surveyor")
is a pair of native SwiftUI apps: an iPhone app that scans and measures, and a Mac app for refining the plan with a mouse and keyboard.

The app interface is in Hungarian. Everything is processed and stored on your own devices: no account, no cloud service, no third-party dependencies.

## Features

**Scanning (iPhone)**
- Room scanning with RoomPlan, with extra LiDAR sampling to refine wall positions
- Several rooms in one session, so they line up with each other
- AR distance measuring, and calibration against a laser distance meter

**Refining (iPhone and Mac)**
- Enter laser-measured wall lengths and diagonals; the whole room is adjusted to fit, and contradictory measurements are flagged
- Suggestions for jogs, pillars and wall niches found in the LiDAR points, which you accept or reject
- Contour editor: drag corners and walls and see old value → new value → difference, or nudge by 1 cm or 1 mm
- Optional right-angle correction and a view that colours walls by measurement quality

**3D**
- Optional photorealistic room model built from photos taken during the scan
- Walk through the room or view it from outside as a dollhouse; recognised objects are labelled

**Export**

| Format | Contents |
|---|---|
| PDF | To-scale plan on A4 or A3 (print at 100%) |
| CSV | Measurement tables, formatted for Hungarian Excel |
| DXF | CAD drawing in metres |
| PNG | Images of the plan |
| USDZ | 3D model |

Properties are organised as **property → level → room**.

## Requirements

- iPhone app: iOS 27 and an iPhone with LiDAR (developed for the iPhone 16 Pro Max)
- Mac app: macOS 27
- Xcode 27. A free Apple account is enough; a paid developer membership is not needed.

## Build and run

Open `Hazfelmero.xcodeproj`.

### iPhone

1. Connect the iPhone, trust the computer, and turn on **Settings → Privacy & Security → Developer Mode**.
2. In **Signing & Capabilities** of the **Hazfelmero** target, choose your own team. If Xcode reports that the bundle identifier is taken, change it to a unique one.
3. Select the **Hazfelmero** scheme and your iPhone, then press Run.
4. If iOS does not trust the developer, approve it in **Settings → General → VPN & Device Management**.

With a free account the app stops opening after 7 days. Press Run again to renew it. Your data is kept as long as you do not delete the app.

### Mac

Select the **HazfelmeroMac** scheme and **My Mac**, then press Run. The Mac app is signed locally and does not expire.
Its data is stored in `~/Library/Application Support/Hazfelmero`.

## Moving plans between iPhone and Mac

A property travels as a single `.hazfelmero` file.

- **iPhone → Mac:** open the property, tap Share, choose **Átviteli fájl elkészítése** (create transfer file), then **Küldés Macre (AirDrop)**. Double-click the file on the Mac or drop it on the window.
- **Mac → iPhone:** click **Küldés iPhone-ra** in the toolbar and send the file with AirDrop.

If the property already exists, you can replace it, keep the incoming one as a copy, or cancel. There is no automatic sync, so edit a plan on one device at a time.

## Getting accurate results

1. Calibrate once: measure two or three wall-to-wall distances of 3–5 m with a laser meter and enter them in Settings together with the app's AR readings.
2. Scan slowly in good light, 1–2 m from the walls, and show every wall from floor to ceiling, including the corners.
3. Measure the walls marked red or yellow in the quality view with a laser. One lengthwise, one crosswise and one diagonal measurement per room help a lot.
4. Turn on right-angle correction only if the room really is square.

## Limitations

- Scanning, AR measuring and USDZ export of the raw scan work only on the iPhone. The Mac's USDZ is built from the corrected plan.
- Mirrors, glass and glossy black surfaces confuse LiDAR.
- Jogs are not detected within 10 cm of doors and windows, and a built-in wardrobe may be taken for a pillar.
- The photorealistic model needs about 100–200 MB per room and has holes where the camera did not look.
- Accuracy has not been systematically checked against laser measurements yet. Do not rely on it for construction or legal purposes.

## Project structure

| Folder | Contents |
|---|---|
| `FloorPlanKit/` | Swift package: geometry, adjustment, detection, drawing, export and the transfer format, with tests |
| `Shared/` | Code used by both apps: storage, transfer, plan view, 3D model building |
| `Hazfelmero/` | iPhone app: scanning, AR measuring, screens |
| `HazfelmeroMac/` | Mac app |
| `docs/` | Design documents (in Hungarian) |

Run the tests with:

```bash
cd FloorPlanKit && swift test -c release
```
