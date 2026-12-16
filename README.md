# Автокликер для macOS / Autoclicker for macOS

[Русский](#русский) · [English](#english)

---

## Русский

Следит за экраном и нажимает на нужную кнопку, когда появляется заданный текст. Распознавание работает на вашем Mac, экран никуда не отправляется.

Требуется macOS 14 Sonoma или новее.

### Установка

1. Скачайте `Автокликер.dmg` и перетащите приложение в «Программы».
2. При первом запуске, если macOS предупредит о неизвестном разработчике: «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть».
3. Выдайте разрешения «Запись экрана» и «Универсальный доступ».

### Сборка из исходников

```
bash build.sh        # собрать «Автокликер.app»
bash make_dmg.sh     # упаковать в «Автокликер.dmg»
```

### Как пользоваться

1. Добавьте правило: какой текст ждём (например, «Вы ещё здесь?») и на какую надпись нажать.
2. Включите переключатель или сочетание ⌃⌥⌘K.
3. Журнал покажет, что и где было нажато.

Ограничения: текст ищется целыми словами; кнопки, которые не видны системе доступности, нажимаются мышью только если текст совпадает с отдельной короткой надписью.

### Ответственность

Вы сами отвечаете за то, как используете программу. Перед автоматизацией проверьте правила сервиса, с которым работаете.

Лицензия: см. [LICENSE](LICENSE). Все права защищены.

---

## English

Watches the screen and clicks the button you need when a given text appears. Text recognition runs on your Mac; the screen is never sent anywhere.

Requires macOS 14 Sonoma or newer.

### Installation

1. Download `Автокликер.dmg` and drag the app into Applications.
2. On first launch, if macOS warns about an unidentified developer: System Settings → Privacy & Security → Open Anyway.
3. Grant "Screen Recording" and "Accessibility" permissions.

### Building from source

```
bash build.sh        # build "Автокликер.app"
bash make_dmg.sh     # package into "Автокликер.dmg"
```

### Usage

1. Add a rule: the text to wait for (e.g. "Вы ещё здесь?") and the label to click.
2. Turn it on with the switch or ⌃⌥⌘K.
3. The log shows what was clicked and where.

Limitations: text is matched as whole words; buttons not exposed to the accessibility API are clicked with the mouse only when the text matches a separate short label.

### Responsibility

You are responsible for how you use this software. Check the terms of any service you automate.

License: see [LICENSE](LICENSE). All rights reserved.
