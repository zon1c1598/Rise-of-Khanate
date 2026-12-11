# Источники геоданных Павлодарской области

Снимки получены 11 декабря 2026 года. GeoJSON хранит координаты WGS 84 в порядке долгота, широта. URL с фиксированной Git-ревизией, SHA-256 полных исходных файлов и условия для каждого набора указаны в [sources.json](sources.json). SHA-256 локальных извлечений и файлов игры указаны в [манифесте карты](../../world/manifest.json).

- **Граница.** Data from Who’s On First / Mesoshapes (Mapzen). Запись `85672911`, ISO `KZ-PAV`, `src:geom=meso`. Лицензия репозитория страны перечисляет Mesoshapes как CC0, общий каталог Mesoshapes указывает наличие источников с разными условиями. У записи нет отдельного поля `meso:source`. Сохранены атрибуция и ссылка на лицензию каталога страны. Для сверки выделен независимый контур Natural Earth `KAZ-3205`, `ne_id=1159314731`. [Who’s On First](https://github.com/whosonfirst-data/whosonfirst-data-admin-kz/blob/65a9c3ae2290e0deac0b0d6e8867b04f0ba9bf57/LICENSE.md) · [Mesoshapes](https://github.com/whosonfirst/whosonfirst-sources/blob/master/sources/meso.json)
- **Поселения.** © OpenStreetMap contributors. ODbL 1.0. Снимок Civic Perks / Geofabrik от 9 декабря 2026 года, координаты извлечены из части 2. Входные точки, производная таблица координат и связанные поля карты, выведенные из этих точек, доступны по ODbL вместе с генератором. У каждого узла есть URL объекта. [Атрибуция и условия OpenStreetMap](https://www.openstreetmap.org/copyright) · [Снимок Civic Perks](https://github.com/Civic-Perks/civic-perks-osm-kz/tree/d291b23f12698626d669a7a94b679e51c341cde1) · [ODbL 1.0](../licenses/ODbL-1.0.txt)
- **Иртыш.** HydroRIVERS v1.0. Lehner, B. & Grill, G. (2013), *Global river hydrography and network routing: baseline data and new approaches to study the world’s large river systems*, *Hydrological Processes* 27(15), 2171–2186. CC BY 4.0. Извлечены координаты из публичного зеркала Flussströmung `ob.bin` (HRB1). Выбран индекс 31133 выше по течению, затем пройден путь по указателям вниз. Полученная линия обрезана по окну области, перепроецирована, упрощена и обрезана по контуру. Метеорологические и расходные поля зеркала в проект не входят. [HydroRIVERS](https://www.hydrosheds.org/products/hydrorivers) · [Зеркало и атрибуция](https://github.com/Kirman442/hydrorivers_v2/tree/e32376b81aa352679a14ea33f3b19cb380e2fc5f) · [CC BY 4.0](../licenses/CC-BY-4.0.txt)
- **Озёра, сравнительный контур и река.** Made with Natural Earth, открытые векторы 1:10 млн v5.1.2, Public Domain. Озёра отобраны по `ne_id`, референс Иртыша по `name=Ertis` и `dissolve=29River` в границах региона. [Условия Natural Earth](https://www.naturalearthdata.com/about/terms-of-use/) · [Зафиксированный выпуск](https://github.com/nvkelso/natural-earth-vector/tree/f1890d9f152c896d250a77557a5751a93d494776)

## Воспроизведение

Из корня проекта, в Python 3.12. Сохранённый снимок позволяет выполнить генерацию без сети. Подготовка снимков из первичных источников требует доступа к указанным в реестре URL и `curl`. Файлы с расходящимися контрольными суммами отклоняются.

```sh
python -m venv .venv
.venv/bin/python -m pip install -r tools/geo/requirements.txt
# По желанию повторить загрузку и выделение ровно тех же исходных объектов.
.venv/bin/python tools/geo/fetch_sources.py --cache /tmp/khanate-upstream
.venv/bin/python tools/geo/build_world.py --coordinate-table docs/SETTLEMENT_COORDINATES.csv
.venv/bin/python tests/test_geography.py
```

Пределы точности, преобразование координат и результаты сопоставления описаны в [отчёте](../../../docs/STAGE_01_RESULTS.md).

## Дополнение этапа 02

- **Опорные дороги.** Natural Earth 1:10 млн v5.1.2, Public Domain. Выделена 41 исходная линия, пересекающая контур WOF. У исходных записей нет стабильного NE ID, поэтому локальные ID составлены из версии и индекса записи в зафиксированном GeoJSON. Слои выпрямлены с допуском 100 м при подготовке к показу. Схематическая переправа получается пересечением дороги с осью HydroRIVERS. [Контрольные суммы и URLs](visual_sources.json)
- **Баянаульские озёра.** В `bayanaul_lakes.geojson` три точечных ориентира © OpenStreetMap contributors, ODbL 1.0. Жасыбай — опорная точка на озере из ссылающегося на OSM атласа, исходный OSM relation `5992637`. Сабындыколь — координаты природного водоёма `way/30434304` из снимка Civic Perks. Для Торайгыра доступен именованный ориентир у берега — `node/846218871`, родник Торайғыр бұлағы. На карте показан условный знак для каждой точки. Обрезка игрового полигона применяется к имеющимся шести региональным контурам.
- При запросах к основным OSM API и HydroSHEDS облачный прокси ответил HTTP 403. GLWD 2004 проверен отдельно, условия выбранной редакции запрещают перераспространение. Загруженные для проверки материалы GLWD в проект не включены.

```sh
# После повторной подготовки исходного снимка этапа 01.
.venv/bin/python tools/geo/fetch_visual_sources.py --cache /tmp/khanate-visual-upstream
.venv/bin/python tools/geo/build_world.py --coordinate-table docs/SETTLEMENT_COORDINATES.csv
```
