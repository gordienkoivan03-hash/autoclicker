"""Автокликер для Windows 10/11.

Смотрит на экран, распознаёт текст встроенным движком Windows (Windows.Media.Ocr)
и нажимает нужную надпись по правилу «когда появится X — нажать Y».
Сборка .exe выполняется через GitHub Actions (см. .github/workflows/build-windows.yml).
"""

import asyncio
import ctypes
import ctypes.wintypes as wt
import json
import os
import threading
import time
import tkinter as tk
from dataclasses import dataclass, asdict, field
from tkinter import ttk, scrolledtext

import mss
from PIL import Image

# ---------- Правила и настройки ----------

SETTINGS_PATH = os.path.join(os.path.expanduser("~"), ".autoclicker_settings.json")


@dataclass
class Rule:
    enabled: bool = True
    trigger: str = ""   # какой текст ждём
    target: str = ""    # на какую надпись нажать; пусто — на сам найденный текст
    app: str = ""       # только в этой программе (часть названия окна); пусто — в любой


@dataclass
class Settings:
    rules: list = field(default_factory=lambda: [Rule(enabled=False, trigger="Вы ещё здесь?", target="Да")])
    interval: float = 0.5     # как часто смотреть на экран, секунды
    cooldown: float = 1.5     # через сколько нажать снова, если текст не исчез
    return_mouse: bool = True  # возвращать курсор на место после клика

    @staticmethod
    def load() -> "Settings":
        try:
            with open(SETTINGS_PATH, encoding="utf-8") as f:
                data = json.load(f)
            rules = [Rule(**r) for r in data.get("rules", [])]
            return Settings(
                rules=rules or Settings().rules,
                interval=data.get("interval", 0.5),
                cooldown=data.get("cooldown", 1.5),
                return_mouse=data.get("return_mouse", True),
            )
        except (OSError, ValueError, TypeError):
            return Settings()

    def save(self) -> None:
        data = asdict(self)
        with open(SETTINGS_PATH, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)


# ---------- Поиск текста (как на macOS: целые слова, регистр и ё/е не важны) ----------

LOOKALIKE = {"a": "а", "b": "в", "c": "с", "e": "е", "h": "н", "k": "к", "m": "м",
             "o": "о", "p": "р", "t": "т", "x": "х", "y": "у", "ё": "е"}


def normalize(s: str) -> str:
    out = []
    for ch in s.lower():
        if ch.isalnum():
            out.append(LOOKALIKE.get(ch, ch))
    return "".join(out)


def contains_whole(needle: str, text: str) -> bool:
    """Есть ли needle в text как целая надпись (с учётом нормализации)."""
    n = normalize(needle)
    if not n:
        return False
    return n == normalize(text) or (n in normalize(text) and _whole_word_in(needle, text))


def _whole_word_in(needle: str, text: str) -> bool:
    import re
    pattern = r"(?<![\w])" + r"\W*".join(re.escape(c) for c in needle.strip()) + r"(?![\w])"
    return re.search(pattern, text, flags=re.IGNORECASE) is not None


# ---------- Распознавание текста: Windows.Media.Ocr ----------

class OcrEngine:
    def __init__(self):
        from winrt.windows.media.ocr import OcrEngine as WinOcr
        from winrt.windows.globalization import Language
        self._engine = WinOcr.try_create_from_user_profile_languages()
        if self._engine is None:
            self._engine = WinOcr.try_create_from_language(Language("ru-RU"))

    async def read_lines(self, image: Image.Image):
        """Возвращает список (текст, прямоугольник (x, y, w, h)) в пикселях."""
        from winrt.windows.graphics.imaging import BitmapEncoder, SoftwareBitmap, BitmapPixelFormat, BitmapAlphaMode
        from winrt.windows.storage.streams import InMemoryRandomAccessStream, DataWriter
        from winrt.windows.graphics.imaging import BitmapDecoder

        import io
        buf = io.BytesIO()
        image.convert("RGB").save(buf, format="BMP")
        stream = InMemoryRandomAccessStream()
        writer = DataWriter(stream.get_output_stream_at(0))
        writer.write_bytes(buf.getvalue())
        await writer.store_async()
        await writer.flush_async()
        stream.seek(0)
        decoder = await BitmapDecoder.create_async(stream)
        bitmap = await decoder.get_software_bitmap_async()
        result = await self._engine.recognize_async(bitmap)

        lines = []
        for line in result.lines:
            words = list(line.words)
            if not words:
                continue
            text = " ".join(w.text for w in words)
            xs = [w.bounding_rect.x for w in words]
            ys = [w.bounding_rect.y for w in words]
            xe = [w.bounding_rect.x + w.bounding_rect.width for w in words]
            ye = [w.bounding_rect.y + w.bounding_rect.height for w in words]
            x, y = min(xs), min(ys)
            lines.append((text, (int(x), int(y), int(max(xe) - x), int(max(ye) - y))))
        return lines


# ---------- Окна и нажатие ----------

user32 = ctypes.windll.user32


class RECT(ctypes.Structure):
    _fields_ = [("left", wt.LONG), ("top", wt.LONG), ("right", wt.LONG), ("bottom", wt.LONG)]


def window_title_at(x: int, y: int) -> str:
    hwnd = user32.WindowFromPoint(wt.POINT(x, y))
    if not hwnd:
        return ""
    length = user32.GetWindowTextLengthW(hwnd)
    buf = ctypes.create_unicode_buffer(length + 1)
    user32.GetWindowTextW(hwnd, buf, length + 1)
    return buf.value


def is_own_window(x: int, y: int) -> bool:
    """Окна самого кликера не трогаем: их заголовок содержит имя приложения."""
    return "Автокликер" in window_title_at(x, y)


def get_cursor():
    pt = wt.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    return pt.x, pt.y


def click_at(x: int, y: int, return_mouse: bool) -> None:
    original = get_cursor()
    user32.SetCursorPos(x, y)
    time.sleep(0.02)
    user32.mouse_event(0x0002, 0, 0, 0, 0)  # LEFTDOWN
    time.sleep(0.04)
    user32.mouse_event(0x0004, 0, 0, 0, 0)  # LEFTUP
    if return_mouse:
        time.sleep(0.04)
        user32.SetCursorPos(*original)


# ---------- Движок: снимок экрана → распознавание → нажатие ----------

class Engine:
    def __init__(self, log, status, on_click):
        self.log = log
        self.status = status
        self.on_click = on_click
        self.settings = Settings.load()
        self._stop = threading.Event()
        self._thread = None
        self._attempts = {}
        self._next_try = {}

    def update(self, settings: Settings) -> None:
        self.settings = settings

    def start(self) -> None:
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()

    def _run(self) -> None:
        try:
            ocr = OcrEngine()
        except Exception as exc:  # распознавание недоступно — сообщаем и выходим
            self.status(f"Не получилось запустить распознавание: {exc}")
            return

        loop = asyncio.new_event_loop()
        asyncio.set_event_loop(loop)
        with mss.mss() as sct:
            while not self._stop.is_set():
                s = self.settings
                active = [r for r in s.rules if r.enabled and r.trigger.strip()]
                if not active:
                    self.status("Нет включённых правил: добавьте или включите правило")
                    time.sleep(0.5)
                    continue
                try:
                    shot = sct.grab(sct.monitors[0])
                    image = Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")
                    lines = loop.run_until_complete(ocr.read_lines(image))
                    self.status("Слежу за экраном…")
                    self._act(lines, active, s)
                except Exception as exc:
                    self.status(f"Ошибка распознавания: {exc}")
                time.sleep(s.interval)

    def _act(self, lines, rules, s: Settings) -> None:
        now = time.time()
        for rule in rules:
            trigger = rule.trigger.strip()
            key = trigger
            found = None
            for text, (x, y, w, h) in lines:
                if contains_whole(trigger, text):
                    cx, cy = x + w // 2, y + h // 2
                    if is_own_window(cx, cy):
                        continue
                    if rule.app.strip() and rule.app.strip().lower() not in window_title_at(cx, cy).lower():
                        continue
                    found = (cx, cy)
                    break
            if not found:
                self._attempts.pop(key, None)
                continue
            if now < self._next_try.get(key, 0):
                continue
            if self._attempts.get(key, 0) >= 3:
                continue

            point = found
            target = rule.target.strip()
            if target:
                best = None
                for text, (x, y, w, h) in lines:
                    if contains_whole(target, text):
                        cx, cy = x + w // 2, y + h // 2
                        if is_own_window(cx, cy):
                            continue
                        best = (cx, cy)
                        break
                if not best:
                    continue
                point = best

            click_at(point[0], point[1], s.return_mouse)
            self._attempts[key] = self._attempts.get(key, 0) + 1
            self._next_try[key] = now + s.cooldown
            label = target or trigger
            self.log(f"Нажал «{label}»")
            self.on_click(point)


# ---------- Окно ----------

class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Автокликер")
        self.geometry("760x620")
        self.minsize(700, 560)
        self.enabled = False
        self.clicks = 0
        self.engine = Engine(self._log_threadsafe, self._status_threadsafe, self._click_threadsafe)
        self.settings = self.engine.settings
        self._build()

    def _build(self) -> None:
        top = ttk.Frame(self, padding=12)
        top.pack(fill="x")
        self.state_label = ttk.Label(top, text="Автокликер выключен", font=("Segoe UI", 14, "bold"))
        self.state_label.pack(side="left")
        self.toggle_btn = ttk.Button(top, text="Включить (Ctrl+Alt+K)", command=self.toggle)
        self.toggle_btn.pack(side="right")

        self.status_label = ttk.Label(self, text="Выключен", padding=(12, 0))
        self.status_label.pack(fill="x")

        rules_box = ttk.LabelFrame(self, text="Правила", padding=12)
        rules_box.pack(fill="x", padx=12, pady=8)
        header = ttk.Frame(rules_box)
        header.pack(fill="x")
        for text, w in [("Вкл.", 5), ("Когда на экране появится", 26), ("нажать на", 22), ("только в программе", 18)]:
            ttk.Label(header, text=text, width=w).pack(side="left", padx=2)
        self.rule_rows = []
        self.rules_frame = ttk.Frame(rules_box)
        self.rules_frame.pack(fill="x")
        for rule in self.settings.rules:
            self._add_row(rule)
        btns = ttk.Frame(rules_box)
        btns.pack(fill="x", pady=(8, 0))
        ttk.Button(btns, text="Добавить правило", command=lambda: self._add_row(Rule())).pack(side="left")
        ttk.Button(btns, text="Сохранить", command=self.save_rules).pack(side="right")

        opts = ttk.LabelFrame(self, text="Настройки", padding=12)
        opts.pack(fill="x", padx=12)
        self.return_var = tk.BooleanVar(value=self.settings.return_mouse)
        ttk.Checkbutton(opts, text="Возвращать курсор на место после нажатия", variable=self.return_var).pack(anchor="w")

        log_box = ttk.LabelFrame(self, text="Журнал", padding=8)
        log_box.pack(fill="both", expand=True, padx=12, pady=8)
        self.log_text = scrolledtext.ScrolledText(log_box, height=10, state="disabled", font=("Consolas", 10))
        self.log_text.pack(fill="both", expand=True)

        self.bind_all("<Control-Alt-k>", lambda e: self.toggle())
        self.protocol("WM_DELETE_WINDOW", self._on_close)

    def _add_row(self, rule: Rule) -> None:
        row = ttk.Frame(self.rules_frame)
        row.pack(fill="x", pady=2)
        enabled = tk.BooleanVar(value=rule.enabled)
        trig = ttk.Entry(row, width=28)
        trig.insert(0, rule.trigger)
        tgt = ttk.Entry(row, width=24)
        tgt.insert(0, rule.target)
        app = ttk.Entry(row, width=20)
        app.insert(0, rule.app)
        ttk.Checkbutton(row, variable=enabled, width=5).pack(side="left", padx=2)
        trig.pack(side="left", padx=2)
        tgt.pack(side="left", padx=2)
        app.pack(side="left", padx=2)
        entry = {"row": row, "enabled": enabled, "trigger": trig, "target": tgt, "app": app}
        ttk.Button(row, text="Удалить", width=9, command=lambda: self._remove_row(entry)).pack(side="left", padx=2)
        self.rule_rows.append(entry)

    def _remove_row(self, entry) -> None:
        entry["row"].destroy()
        self.rule_rows.remove(entry)

    def _collect_rules(self):
        return [Rule(enabled=r["enabled"].get(), trigger=r["trigger"].get(),
                     target=r["target"].get(), app=r["app"].get()) for r in self.rule_rows]

    def save_rules(self) -> None:
        self.settings.rules = self._collect_rules()
        self.settings.return_mouse = self.return_var.get()
        self.settings.save()
        self.engine.update(self.settings)
        self._log("Правила сохранены")

    def toggle(self) -> None:
        if not self.enabled:
            self.save_rules()
            self.enabled = True
            self.clicks = 0
            self.state_label.config(text="Автокликер включён")
            self.toggle_btn.config(text="Выключить (Ctrl+Alt+K)")
            self.engine.start()
            self._log("Включён")
        else:
            self.enabled = False
            self.engine.stop()
            self.state_label.config(text="Автокликер выключен")
            self.toggle_btn.config(text="Включить (Ctrl+Alt+K)")
            self.status_label.config(text="Выключен")
            self._log("Выключен")

    def _log(self, text: str) -> None:
        self.log_text.config(state="normal")
        self.log_text.insert("end", time.strftime("%H:%M:%S") + "  " + text + "\n")
        self.log_text.see("end")
        self.log_text.config(state="disabled")

    def _log_threadsafe(self, text: str) -> None:
        self.after(0, self._log, text)

    def _status_threadsafe(self, text: str) -> None:
        self.after(0, lambda: self.status_label.config(text=text))

    def _click_threadsafe(self, point) -> None:
        def bump():
            self.clicks += 1
            self.status_label.config(text=f"Нажатий с момента включения: {self.clicks}")
        self.after(0, bump)

    def _on_close(self) -> None:
        self.engine.stop()
        self.destroy()


if __name__ == "__main__":
    ctypes.windll.shcore.SetProcessDpiAwareness(1)
    App().mainloop()
