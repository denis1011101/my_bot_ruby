[![CI](https://github.com/denis1011101/my_bot_ruby/actions/workflows/CI.yml/badge.svg)](https://github.com/denis1011101/my_bot_ruby/actions/workflows/CI.yml)

This is my pets project for make life little bit easy!

## Run

```bash
make start
```

## Семейный чат

1. Добавь бота обычным участником в семейную группу с включённым режимом приватности. Отправь из аккаунта `ADMIN_CHAT_ID` команду `/chatid@имя_бота`. Бот пришлёт ID группы в личку.
2. В `.env` установи `FAMILY_CHAT_ID` равным полученному ID. По умолчанию база хранится в `data/family.sqlite3`. Для деплоя, который заменяет рабочую папку, задай `FAMILY_DB_PATH` с абсолютным путём в постоянной папке сервера.
3. Запускай `scripts/start.sh` раз в минуту. Скрипт выполняет один проход, а напоминания, срок которых наступил между запусками, отправляются при следующей проверке. Например, в `crontab`:

   ```cron
   * * * * * /bin/bash -l /path/to/my_bot_ruby/scripts/start.sh
   ```

Доступны `/help`, `/note текст`, `/notes`, `/delnote ID`, `/remind завтра 19:00 текст`, `/reminders` и `/cancel ID`. Участники группы могут управлять общими записями. При включённом режиме приватности адресуй команду боту, например `/notes@имя_бота`. Даты напоминаний можно указать словами «сегодня», «завтра» или в формате `ДД.ММ.ГГГГ`. Время Екатеринбурга.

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
