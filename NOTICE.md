# Источники и лицензии

Origin предоставляет интерфейс для поиска, выбора и импорта треков. Проект не является источником аудиозаписей и не хранит их на своих серверах.

- **Аудиозаписи.** Браузер и настольное приложение получают выбранные файлы напрямую из репозиториев `fcensor-data/FkCensorData_XX` на GitHub. Номер хранилища указан в поле `storage` каждой записи. Аудиофайлы каталога не входят в репозиторий и установщики Origin.
- **Каталог.** Метаданные основаны на проекте [FkCensorData](https://github.com/fcensor-data/FkCensorData) и данных Яндекс Музыки. В `catalog/replacements.json` указаны ревизия снимка и сведения о записях.
- Обложки, названия и товарные знаки принадлежат соответствующим правообладателям. Origin — независимый проект. Spotify и Яндекс Музыка не являются его разработчиками.
- Знак Яндекс Музыки взят из [официального набора](https://www.yandex.ru/support/music/ru/content-requirements/visual). Используется [SVG для тёмного фона](https://yastatic.net/s3/doc-binary/src/mediaservices/yandex_music_icon_main.svg).
- [Inter](https://rsms.me/inter/) распространяется по [SIL Open Font License 1.1](desktop/assets/Inter-LICENSE). В приложении используются статические начертания с латиницей и кириллицей.
- [Phosphor Icons](https://phosphoricons.com/) распространяются по [лицензии MIT](desktop/assets/Phosphor-LICENSE).
- Временные файлы для импорта создаются с помощью [Symphonia](https://github.com/pdeljanov/Symphonia) (MPL-2.0), [audio2mp3-core](https://github.com/reynierlabaut/audio2mp3-core) (MIT или Apache-2.0) и [rust-id3](https://codeberg.org/polyfloyd/rust-id3) (MIT).
- Версии библиотек Rust приведены в [Cargo.lock](desktop/Cargo.lock). Лицензии сторонних компонентов сохраняют силу.

Для собственного кода Origin отдельная лицензия пока не выбрана.
