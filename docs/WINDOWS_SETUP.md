# Локальный запуск в Windows

Используйте **Godot 4.7.2 Standard x86-64**, вариант с GDScript. Для клонирования нужен Git для Windows. Для запуска из редактора дополнительных библиотек, Python, .NET и шаблонов экспорта не требуется. Проверка проекта проведена на Linux. [Godot 4.7.2](https://github.com/godotengine/godot-builds/releases/tag/4.7.2-stable) · [Git для Windows](https://git-scm.com/download/win)

## Чистое клонирование

В PowerShell из каталога, где будут храниться проекты:

```powershell
git clone --branch codex/stage-06-balance https://github.com/zon1c1598/Rise-of-Khanate.git
Set-Location Rise-of-Khanate
git status --short --branch
git rev-parse --short HEAD
```

1. Скачайте и распакуйте Windows x86-64 архив стандартного Godot. Запустите редактор.
2. В менеджере проектов выберите **Import** и укажите `Rise-of-Khanate\project.godot`.
3. Дождитесь импорта ресурсов. Нажмите **F5**. В меню выберите новую кампанию или продолжите сохранённую. Кампания начинается с пяти клеток и карточки Павлодара.

В настольном Codex откройте корень клона. Контекст для следующей сессии лежит в [AGENTS.md](../AGENTS.md) и [PROGRESS.md](../PROGRESS.md).

## Управление

- Колесо — масштаб к указателю, ПКМ, средняя кнопка мыши или WASD — перемещение. Home либо «Вся область» — общий вид.
- «К столице» возвращает к Павлодару. Можно выбрать крепость на карте или в нижнем списке. Кнопка «Приблизить на карте» работает также для выбранной клетки.
- «Сетка» переключает границы клеток. «Слои» открывает управление водоёмами, дорогами, крепостями, контуром, владениями и режимом движения.
- «Расширить владения» приобретает от одной до пяти соседних клеток из показанного маршрута. «Летопись» показывает события и затронутые клетки. Снимки 5, 40, 80 и 160, а также песочница с тестовым отступлением доступны через «Меню».

## Автоматическая проверка

После установки подставьте путь к консольному EXE Godot, лежащему в том же архиве:

```powershell
$GodotExe = 'C:\Tools\Godot\Godot_v4.7.2-stable_win64_console.exe'
& $GodotExe --headless --path . --editor --import --quit
& $GodotExe --headless --path . --script res://tests/test_atlas.gd
& $GodotExe --headless --path . --script res://tests/test_territory.gd
& $GodotExe --headless --path . --script res://tests/test_campaign_ui.gd
& $GodotExe --headless --path . --script res://tests/test_economy.gd
& $GodotExe --headless --path . --script res://tests/test_construction.gd
& $GodotExe --headless --path . --script res://tests/test_balance.gd
```

Python 3.12 с `tools/geo/requirements.txt` нужен для переподготовки геоданных и их тестов. Для повторной подготовки художественных слоёв дополнительно установите `numpy` и `Pillow`, затем выполните `python tools/art/prepare_polish.py` и `python tools/art/bake_polish_map.py`. Готовые игровые файлы и снимок карты уже входят в клон. Если позднее понадобится экспорт, включите `data/world/*.json`, `data/territory/*.json` `data/visual/*.json` и `data/economy/*.json`, `data/construction/*.json` в фильтр файлов ресурсов профиля экспорта. [Источники и генерация](../data/geo/source/README.md)
