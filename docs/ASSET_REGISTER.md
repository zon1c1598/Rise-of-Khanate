# Rise of Khanate — реестр ресурсов этапа 01

| Путь | Ресурс и происхождение | Условия | Размер и назначение | Статус |
|---|---|---|---|---|
| `references/CONCEPT_A.png`, `references/CONCEPT_C.png` | Два концепта из стартового пакета, одобрены владельцем | Права и авторство отдельно не задокументированы | 1672×941 каждый, художественные ориентиры для этапа 02 | Оба изучены. В игровую сцену не включены |
| `assets/fonts/alegreya/Alegreya.ttf` | Alegreya, The Alegreya Project Authors, Google Fonts | SIL OFL 1.1, текст лицензии рядом с TTF | Векторная гарнитура с кириллицей, заголовки и подписи узлов | Отображение проверено в Godot |
| `assets/fonts/manrope/Manrope.ttf` | Manrope, The Manrope Project Authors, Google Fonts | SIL OFL 1.1, текст лицензии рядом с TTF | Векторная гарнитура с кириллицей, кнопки, координаты, служебные подписи | Отображение проверено в Godot |
| `src/map/terrain.gdshader`, `src/map/map_layers.gd`, `src/map/map_labels.gd` | Процедурная отрисовка проекта | Исходники проекта | Текстура условного грунта, карта, шкала, условные знаки | Технический визуал этапа 01 |
| `data/geo/source/region.geojson` | Who’s On First, Mesoshapes, WOF 85672911 | CC0 по каталогу страны, атрибуция Who’s On First и Mesoshapes | Вектор WGS 84, основной контур | Сопоставлен с Natural Earth |
| `data/geo/source/settlements.geojson` | © OpenStreetMap contributors, снимок Civic Perks / Geofabrik от 09.12.2026 | ODbL 1.0, исходные точки и производные геоданные доступны с веткой | 11 точек WGS 84 с ID узлов OSM | Все привязки проверены |
| `data/geo/source/water.geojson` | HydroRIVERS для Иртыша, Natural Earth для шести озёр | CC BY 4.0 для оси HydroRIVERS, Public Domain для озёр | Вектор WGS 84, гидрография | Региональная обрезка. Исходники и атрибуция приведены в реестре геоданных |
| `data/geo/source/reference_*.geojson` | Natural Earth 1:10 млн v5.1.2 | Public Domain | Контур KZ-PAV и ось Иртыша для сравнения | Использованы при сверке |
| `docs/review/*.png` | Кадры работающего Godot и отдельная схема сверки, созданная из геоданных | Унаследованная атрибуция соответствующих наборов | 1366×768, 1920×1080 и 2040×1260 | Проверены визуально |

Шрифты взяты из ревизии Google Fonts `0971bed9ebd93c249db44ee5a31ec097da47fe24`. [Alegreya](https://github.com/google/fonts/tree/0971bed9ebd93c249db44ee5a31ec097da47fe24/ofl/alegreya) · [Manrope](https://github.com/google/fonts/tree/0971bed9ebd93c249db44ee5a31ec097da47fe24/ofl/manrope)

Источники, лицензии и SHA-256 геоданных записаны рядом со снимком. [Происхождение геоданных](../data/geo/source/README.md) · [Машиночитаемый реестр](../data/geo/source/sources.json)

## Ресурсы, ожидающие этапа 02

Грунт и растительность, карты высот и тени, дорожные и береговые элементы, здания, знамёна, орнаменты панелей и иконки ресурсов. Для них пока определены спецификации из плана. Сведения об авторе, лицензии и фактических размерах вносятся после получения файлов. [План этапа 02](STAGE_02_PLAN.md)
