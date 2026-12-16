# Автокликер для macOS и Windows / Autoclicker for macOS and Windows

[Русский](#русский) · [English](#english)

---

## Русский

Следит за экраном и нажимает на нужную кнопку, когда появляется заданный текст. Распознавание работает на вашем компьютере, экран никуда не отправляется.

Есть две версии: для macOS и для Windows.

### Скачать

- **macOS 14 Sonoma или новее:** `Автокликер.dmg` из [релиза v1.0](https://github.com/gordienkoivan03-hash/autoclicker/releases/tag/v1.0).
- **Windows 10/11:** `AutoclickerWindows.exe` из того же релиза. Версия пока тестовая и не проверена на реальных Windows-компьютерах.

### Установка на macOS

1. Скачайте `Автокликер.dmg` и перетащите приложение в «Программы».
2. При первом запуске, если macOS предупредит о неизвестном разработчике: «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть».
3. Выдайте разрешения «Запись экрана» и «Универсальный доступ».

### Установка на Windows

1. Скачайте `AutoclickerWindows.exe` и запустите.
2. SmartScreen может предупредить о неизвестном издателе: нажмите «Подробнее» → «Выполнить в любом случае».
3. Если распознавание не работает, проверьте, что установлен русский язык распознавания (Windows 10/11).

### Сборка из исходников

macOS (на Mac с macOS 14+):

```
bash build.sh        # собрать «Автокликер.app»
bash make_dmg.sh     # упаковать в «Автокликер.dmg»
```

Windows: сборка `.exe` выполняется в GitHub Actions (`.github/workflows/build-windows.yml`). Запустите workflow вручную во вкладке Actions или создайте тег `v*`. Исходник: `windows/autoclicker_win.py`.

### Как пользоваться

1. Добавьте правило: какой текст ждём (например, «Вы ещё здесь?») и на какую надпись нажать.
2. Включите переключатель или сочетание ⌃⌥⌘K (на Windows: Ctrl+Alt+K).
3. Журнал покажет, что и где было нажато.

Ограничения: текст ищется целыми словами; кнопки, которые не видны системе доступности, нажимаются мышью только если текст совпадает с отдельной короткой надписью.

### Ответственность

Вы сами отвечаете за то, как используете программу. Перед автоматизацией проверьте правила сервиса, с которым работаете.

Лицензия: см. [LICENSE](LICENSE). Все права защищены.

---

## English

Watches the screen and clicks the button you need when a given text appears. Text recognition runs on your computer; the screen is never sent anywhere.

There are two versions: for macOS and for Windows.

### Download

- **macOS 14 Sonoma or newer:** `Автокликер.dmg` from [release v1.0](https://github.com/gordienkoivan03-hash/autoclicker/releases/tag/v1.0).
- **Windows 10/11:** `AutoclickerWindows.exe` from the same release. This version is still experimental and has not been tested on real Windows machines.

### Installation on macOS

1. Download `Автокликер.dmg` and drag the app into Applications.
2. On first launch, if macOS warns about an unidentified developer: System Settings → Privacy & Security → Open Anyway.
3. Grant "Screen Recording" and "Accessibility" permissions.

### Installation on Windows

1. Download `AutoclickerWindows.exe` and run it.
2. SmartScreen may warn about an unknown publisher: click "More info" → "Run anyway".
3. If recognition does not work, check that Russian OCR language is installed (Windows 10/11).

### Building from source

macOS (on a Mac running macOS 14+):

```
bash build.sh        # build "Автокликер.app"
bash make_dmg.sh     # package into "Автокликер.dmg"
```

Windows: the `.exe` is built in GitHub Actions (`.github/workflows/build-windows.yml`). Run the workflow manually from the Actions tab or push a `v*` tag. Source: `windows/autoclicker_win.py`.

### Usage

1. Add a rule: the text to wait for (e.g. "Вы ещё здесь?") and the label to click.
2. Turn it on with the switch or ⌃⌥⌘K (on Windows: Ctrl+Alt+K).
3. The log shows what was clicked and where.

Limitations: text is matched as whole words; buttons not exposed to the accessibility API are clicked with the mouse only when the text matches a separate short label.

### Responsibility

You are responsible for how you use this software. Check the terms of any service you automate.

License: see [LICENSE](LICENSE). All rights reserved.
