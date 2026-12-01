[![CI](https://github.com/denis1011101/my_bot_ruby/actions/workflows/CI.yml/badge.svg)](https://github.com/denis1011101/my_bot_ruby/actions/workflows/CI.yml)

This is my pets project for make life little bit easy!

## Run

```bash
make start
```

## Семейный чат

1. Добавь бота обычным участником в семейную группу с включённым режимом приватности. Отправь из аккаунта `ADMIN_CHAT_ID` команду `/chatid@имя_бота`. Бот пришлёт ID группы в личку.
2. В `.env` установи `FAMILY_CHAT_ID` равным полученному ID. По умолчанию база хранится в `data/family.sqlite3`. Для деплоя, который заменяет рабочую папку, задай `FAMILY_DB_PATH` с абсолютным путём в постоянной папке сервера.
3. Для быстрой реакции на кнопки запусти `bash scripts/start.sh --poll` как постоянный процесс на сервере. Он также проверяет напоминания и выполняет остальные задачи. Если до этого бот запускался из cron каждую минуту, убери этот запуск при переходе на `--poll`.

Доступны `/help`, `/note текст`, `/notes`, `/open ID`, `/delnote ID`, `/remind завтра 19:00 текст`, `/reminders` и `/cancel ID`. Участники группы могут управлять общими записями. При включённом режиме приватности адресуй команду боту, например `/notes@имя_бота`. Даты напоминаний можно указать словами «сегодня», «завтра» или в формате `ДД.ММ.ГГГГ`. Время Екатеринбурга.

Владелец может отправить `/note текст` боту в личку. Заметка появится в общем списке `/notes`, а сообщение с кнопками придёт в личку. Чтобы опубликовать её в группе, нажми **«Закрепить в группе»**.

### Список покупок

Отправь в семейную группу одно сообщение с названием и пунктами на отдельных строках:

```text
/note@имя_бота Список покупок
Молоко
Хлеб
```

Под заметкой нажми **«С чекбоксами»**, чтобы добавить кнопки к пунктам. Кнопка **«Без чекбоксов»** вернёт текстовый вид. При повторном включении отметки восстановятся. Строки с `- [ ]` при создании сразу открывают заметку в режиме чекбоксов.

Чтобы закрепить заметку в группе, владелец может открыть её командой `/open ID` в личке и нажать **«Закрепить в группе»** или отправить `/pin ID`. Найти номер можно через `/notes` в личке или группе. Для закрепления нужно выдать боту право администратора **«Закрепление сообщений»** в семейной группе.

Пункты в закреплённом сообщении меняются при нажатии на кнопки в группе или в открытой владельцем заметке в личке. Отметки хранятся в SQLite вместе с текстом заметки и попадают в YAML-бэкап.

### Ночной бэкап

Для ручной выгрузки укажи путь к `family.yml`:

```bash
bundle exec ruby bin/family_data export /path/to/family.yml
```

Для ночных бэкапов укажи в `.env` `FAMILY_BACKUP_REPO` с абсолютным путём к отдельной рабочей копии приватного репозитория. У этой копии должна быть настроена отправка изменений через `git push`. Скрипт сохраняет `family.yml` и коммитит его при изменениях. Например, для запуска в 03:15 по часовому поясу cron:

```cron
15 3 * * * /bin/bash -l /path/to/my_bot_ruby/scripts/backup_family.sh
```

YAML содержит тексты семейных записей. Старые версии файла остаются в истории Git.

Для восстановления загрузи снимок в пустую или новую базу. Затем укажи боту путь к восстановленной базе через `FAMILY_DB_PATH`.

```bash
FAMILY_DB_PATH=/path/to/restored.sqlite3 bundle exec ruby bin/family_data restore /path/to/family.yml
```

В базе сохраняются статусы из снимка. Напоминание, отправленное после бэкапа, может прийти повторно после восстановления.

## Автодеплой

`my-bot-ruby-auto-release.timer` проверяет `origin/main` каждые пять минут. Сервер обновляется после успешного запуска `Ruby Tests` для точного коммита, отправленного в `main`, если переход возможен вперёд и нужные Ruby и гемы уже установлены. Локальные изменения останавливают обновление. `.env`, SQLite и подмодуль `data/secrets` остаются на сервере.

Установи скрипт обновления вне рабочей копии. На сервере рабочая копия находится в `/root/apps/my_bot_ruby`. Настройки сервера можно задать в `/etc/my_bot_ruby.release.env`. Для уведомлений заполни `TELEGRAM_BOT_TOKEN` и `TELEGRAM_CHAT_ID` в этом файле. Для закрытого репозитория понадобится также `RELEASE_GITHUB_TOKEN` с правом чтения GitHub Actions.

```bash
sudo install -D -m 0755 bin/auto_release /usr/local/libexec/my-bot-ruby-auto-release
sudo install -m 0644 systemd/my-bot-ruby-auto-release.{service,timer} /etc/systemd/system/
sudoedit /etc/my_bot_ruby.release.env
sudo chmod 0600 /etc/my_bot_ruby.release.env
sudo bash -c 'set -a; . /etc/my_bot_ruby.release.env; BUNDLE_WITHOUT=development:test /usr/local/libexec/my-bot-ruby-auto-release --check "${RELEASE_CHECKOUT:-/root/apps/my_bot_ruby}" "${RELEASE_BRANCH:-main}"'
sudo systemctl daemon-reload
sudo systemctl enable --now my-bot-ruby-auto-release.timer
```

Если бот работает постоянно, установи `systemd/my-bot-ruby.service`, укажи `RELEASE_BOT_SERVICE=my-bot-ruby.service` и включи сервис после отключения старого запуска из cron. При обновлении updater перезапускает активный сервис. Расписание YAML-бэкапа можно оставить в cron.

После релиза приходит сообщение в Telegram с предыдущим и новым коммитами и ссылкой на сравнение. Если Telegram временно недоступен, отправка повторится на следующей проверке. `--check` проверяет кандидата без переключения рабочей копии и отправки уведомлений. Журнал доступен через `journalctl -u my-bot-ruby-auto-release.service`.

## Debug mode

```bash
FORCE_SEND=1 make start
```
or repo settings:
```
Name: FORCE_SEND
Value: true
```

## Old information for deploy:

crontab -e:

*/10 * * * * /bin/bash -l -c 'cd /home/my_bot_ruby && '\''./start.sh'\'''


fix: The file uses Windows line endings (\r\n). Run dos2unix or similar to fix it.

sed -i 's/\r//g' start.sh
