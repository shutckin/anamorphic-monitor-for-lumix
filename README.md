# Anamorphic Monitor for Lumix

**Unofficial app. Not affiliated with, endorsed or supported by Panasonic. LUMIX is a trademark of Panasonic Holdings Corporation.**

An iPhone field monitor for the Panasonic Lumix S1R II, connected with a single USB‑C cable or over Wi‑Fi. It was built for vertical anamorphic shooting: the camera is rotated 90°, the 1.5x anamorphic lens is rotated too, and the phone shows a correctly desqueezed, upright picture.

[Русская версия ниже](#по-русски)

![Monitor with camera values on the frame edges](docs/screenshots/monitor.webp)

| Outdoor brightness (HDR boost) | Focus peaking |
|---|---|
| ![](docs/screenshots/outdoor-brightness.webp) | ![](docs/screenshots/peaking.webp) |
| **False color** | **Frame guides 16:9 + 9:16** |
| ![](docs/screenshots/false-color.webp) | ![](docs/screenshots/guides-16x9-9x16.webp) |
| **Histogram and waveform** | **All tools** |
| ![](docs/screenshots/scopes.webp) | ![](docs/screenshots/tools.webp) |
| **Desqueeze presets** | **In-camera desqueeze correction** |
| ![](docs/screenshots/desqueeze.webp) | ![](docs/screenshots/camera-desqueeze.webp) |
| **White balance with arrows and presets** | **Shutter** |
| ![](docs/screenshots/white-balance.webp) | ![](docs/screenshots/shutter.webp) |
| **Picture over Wi-Fi** | **Cable picture quality** |
| ![](docs/screenshots/wireless.webp) | ![](docs/screenshots/cable-quality.webp) |

> Status: personal tool, early and rough. Tested only on **Lumix S1R II, firmware 1.6, iPhone 17 Pro, iOS 27**. Other Lumix bodies may or may not work.

## What it does

- **Live view over USB** at about 25 fps (PTP protocol). 1280×960 JPEG frames are the most this camera sends over the cable: it refuses 1920×1080 and 1920×1440. A picture quality setting asks the camera for lighter JPEG compression.
- **Live view over Wi‑Fi**, no cable: one button finds the camera over Bluetooth, turns on its network and starts the picture. The camera sends at most 960×720 over Wi‑Fi (the same as Panasonic's own LUMIX Flow). Camera settings and recording need the cable.
- **LUTs in the app:** load your own 3D LUTs (`.cube`, up to 65³) from Files or AirDrop and switch between them. The camera sends clean V‑Log and the phone applies the LUT, which keeps mid‑tones and gradients closer to the camera screen than a LUT baked into the compressed live view. Turn off the camera's LUT View Assist for the monitor output, or the LUT is applied twice. To build your own LUTs into the app, put `.cube` files in `LumixProbe/BundledLUTs/` (ignored by git): they appear in the list on first launch.
- **Outdoor brightness:** keeps the screen at full brightness while the monitor is open and lifts the picture into the iPhone's HDR (EDR) headroom, like HDR video, so it stays readable in sunlight. Exposure tools are measured before the lift. Keep iPhone Auto‑Brightness on outdoors: only then does the screen reach its peak.
- **Desqueeze** with independent width and height scale, 90° rotation and flips, lens presets, and a correction for the camera's own in‑camera desqueeze. Proportions stay right when you magnify the frame on the camera (the camera sends the magnified area unsqueezed, and the app notices it by the frame shape).
- **Monitoring tools:** focus peaking, zebra, false color, histogram, waveform, magnifier (2x / 4x), frame guides (several at once, e.g. 16:9 + 9:16 with the shared area highlighted), thirds grid, safe area.
- **Camera values on the frame edges**, cinema‑camera style: ISO, shutter, white balance / Kelvin, iris, battery, record state. Values can be changed from the phone with arrows and popular presets.
- **Record start/stop** and **file type switch** (MP4 Lite / MOV).
- **Orientation lock**, clean view by swipe, tools on demand.
- **Diagnostics screen** with a log, for setting things up and reporting problems.

## Why not a "webcam" (UVC) mode

iPhone does not support external UVC cameras (only iPad and Mac do). The app uses the camera's tethering mode instead: set the camera's USB mode to **PC (Tether)**.

## Install with an AI agent (easiest)

Don't code? Give your AI coding agent (Claude Code, Codex, Cursor…) the link to this repository and say:

> Install the app from this repository on my iPhone. Follow INSTALL-WITH-AI.md.

The agent checks Xcode, sets up signing with your Apple ID, builds and installs the app, and tells you what to tap on the iPhone. Step-by-step instructions for the agent: [INSTALL-WITH-AI.md](INSTALL-WITH-AI.md).

## Build and install by hand

You need a Mac with Xcode and a free Apple ID.

1. Open `LumixProbe.xcodeproj` (the project's working name).
2. Create `Config/Signing.local.xcconfig`:
   ```
   DEVELOPMENT_TEAM = <your Team ID>
   APP_BUNDLE_ID = com.<yourname>.anamorphicmonitor
   ```
3. Connect the iPhone, select it as the run destination and press Run.
4. On the iPhone: Settings → General → VPN & Device Management → trust your developer profile.

With a free Apple ID the app stops launching after 7 days; build and install again to renew. A paid Apple Developer account extends it to a year.

## Using it

1. Camera: USB mode **PC (Tether)**. If you use in‑camera anamorphic desqueeze, tell the app (Desqueeze → "Desqueeze в камере"), or switch it off in the camera.
2. Connect the camera to the iPhone with a USB‑C cable and open the app. The picture starts by itself. Without a cable, tap "Connect over Wi-Fi" and follow the steps.
3. Pick the desqueeze preset and check it with a round object: it must look round.
4. For a LUT: turn off the camera's LUT output to the monitor, long‑press the LUT button and load a `.cube` file.

The interface is in English or Russian, following the iPhone language (or Settings → Anamorphic Monitor → Language).

## How it talks to the camera

Standard PTP (ISO 15740) through Apple's ImageCaptureCore, plus Panasonic vendor commands for live view and settings. No firmware changes, no encryption bypass, no Panasonic code. Protocol notes collected while building this are in [PANASONIC-CODES.md](PANASONIC-CODES.md) (in Russian), Wi‑Fi research in [WIFI.md](WIFI.md).

Thanks to the open projects whose public protocol descriptions made this possible: [libgphoto2](https://github.com/gphoto/libgphoto2) and [tethr](https://github.com/baku89/tethr).

## License

MIT, see [LICENSE](LICENSE). Use at your own risk.

---

## По-русски

**Неофициальное приложение, не связано с Panasonic. LUMIX — торговая марка Panasonic Holdings Corporation.**

Монитор на iPhone для Panasonic Lumix S1R II по одному кабелю USB‑C или по Wi‑Fi. Сделан для вертикальной анаморфотной съёмки: камера повёрнута на 90°, анаморфотный объектив 1.5x тоже повёрнут, а на телефоне получается правильно растянутая картинка в нужном положении.

> Это личный инструмент, сырой. Проверен только на **Lumix S1R II с прошивкой 1.6, iPhone 17 Pro, iOS 27**. На других камерах Lumix может не заработать.

**Что умеет:**
- живая картинка по кабелю, около 25 кадров в секунду, до 1280×960 (больше камера по кабелю не отдаёт), с настройкой качества;
- живая картинка по Wi‑Fi без кабеля: одна кнопка находит камеру по Bluetooth и запускает картинку, до 960×720 (это предел камеры, как и у LUMIX Flow); настройки камеры и запись только по кабелю;
- LUT в приложении: свои 3D LUT `.cube` из «Файлов» или AirDrop, переключение между ними; камера отдаёт чистый V‑Log, LUT накладывает телефон (в камере выключите вывод LUT на монитор). Свои LUT можно встроить в сборку: положите `.cube` в `LumixProbe/BundledLUTs/` (папка не идёт в git);
- яркость для улицы: экран на максимум и подъём картинки в запас яркости HDR, как у HDR-видео, чтобы было видно на солнце (держите включённой автояркость iPhone);
- desqueeze: ширина и высота отдельно, поворот, отражения, пресеты, поправка на desqueeze в самой камере; пропорции остаются правильными и при увеличении кадра на камере (камера отдаёт увеличенный участок без своего сжатия, приложение это видит по форме кадра);
- пики фокуса, зебра, ложный цвет, гистограмма, волновой монитор, лупа, рамки (несколько сразу, например 16:9 + 9:16);
- значения камеры по краям кадра: ISO, выдержка, баланс белого, диафрагма, батарея, запись; менять можно с телефона;
- старт и стоп записи, переключение MP4 Lite / MOV, фиксация поворота экрана, чистая картинка смахиванием;
- окно диагностики с журналом: помогает при первой настройке и при поиске проблем.

**Почему не «веб-камера»:** iPhone не поддерживает внешние камеры UVC (это умеют только iPad и Mac). Поэтому в камере нужен режим USB **PC (Tether)**.

**Проще всего поставить через ИИ-агента:** дайте Claude Code, Codex или Cursor ссылку на этот репозиторий и напишите: «Установи приложение из этого репозитория на мой iPhone, следуй INSTALL-WITH-AI.md». Агент сам проверит Xcode, настроит подпись, соберёт и поставит приложение, а вам скажет, что нажать на телефоне.

**Язык:** английский или русский, по языку iPhone (или Настройки → Anamorphic Monitor → Язык).

**Как собрать вручную:** нужен Mac с Xcode и бесплатная учётная запись Apple. Откройте `LumixProbe.xcodeproj`, создайте файл `Config/Signing.local.xcconfig` со своими `DEVELOPMENT_TEAM` и `APP_BUNDLE_ID` (пример выше), выберите iPhone и нажмите Run. На iPhone: Настройки → Основные → VPN и управление устройством → доверять профилю разработчика. С бесплатной учётной записью приложение работает 7 дней, потом его нужно переустановить.

**Лицензия:** MIT. Используете на свой риск.
