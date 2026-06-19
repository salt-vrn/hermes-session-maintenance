🌐 [English](README.md)

# hermes-session-maintenance

Ежемесячный скрипт очистки сессий для [Hermes Agent](https://hermes-agent.nousresearch.com) — закрывает зомби-сессии, удаляет старые данные, делает бэкап state.db и освобождает место на диске. Без единого потраченного токена LLM.

## Проблема

Hermes хранит каждую сессию и сообщение в `state.db` (SQLite). За месяцы использования:

- **Зомби-сессии** (никогда не закрытые) утекают в память
- **FTS5-индексы** растут с каждым сообщением
- **SQLite не освобождает страницы** без VACUUM
- **Потребление RAM растёт** по мере загрузки данных сессий

Этот скрипт решает все четыре проблемы автоматически.

## Что делает

Для каждого профиля Hermes (default + все именованные):

| Шаг | Действие | Порог |
|-----|----------|-------|
| 1 | Проверка формата | `started_at` — unix-секунды (не мс/ISO) |
| 2 | Закрывает зомби-сессии | `ended_at IS NULL` и старше 1 дня |
| 3 | Удаляет завершённые сессии | Старше 7 дней (с cascade сообщений и FTS) |
| 4 | Бэкап state.db | Копия с меткой времени в `~/.hermes/backups/` (хранение 30 дней) |
| 5 | VACUUM state.db | Освобождает место на диске |

## Быстрый старт

```bash
# Копируем скрипт
mkdir -p ~/.hermes/scripts
cp scripts/session-maintenance.sh ~/.hermes/scripts/
chmod +x ~/.hermes/scripts/session-maintenance.sh

# Предпросмотр (без изменений)
bash ~/.hermes/scripts/session-maintenance.sh --dry-run

# Запускаем
bash ~/.hermes/scripts/session-maintenance.sh
```

### Запланировать как Hermes Cron

Скажите агенту:

> "Создай ежемесячный крон-job для запуска session-maintenance.sh 1-го числа в 04:00"

Или используйте `/cron create` с параметрами:
- **Schedule:** `0 4 1 * *`
- **Script:** `session-maintenance.sh`
- **no_agent:** `true`
- **deliver:** `origin`

## Пример вывода

```
=== Session Maintenance Start ===
10:00:01 default: zombies=3 pruned=12 freed=45MB remaining=150 sessions, 8420 messages
10:00:05 frame: zombies=0 pruned=2 freed=8MB remaining=45 sessions, 2100 messages
=== Session Maintenance Done ===
```

Вывод dry-run:

```
=== Session Maintenance Start === (DRY-RUN)
10:00:01 default: [DRY-RUN] would close 3 zombie sessions
10:00:01 default: [DRY-RUN] would prune ended sessions older than 7 days
10:00:02 default: [DRY-RUN] would backup and VACUUM (45MB)
10:00:02 default: [DRY-RUN] current state: 150 sessions, 8420 messages
=== Session Maintenance Done ===
```

## Настройка

Вверху файла `session-maintenance.sh`:

```bash
DAYS_ZOMBIE=1    # Закрывать сессии старше N дней без ended_at
DAYS_PRUNE=7     # Удалять завершённые сессии старше N дней
```

## Как работает

1. **Обнаружение профилей** — автоматически находит `state.db` в `~/.hermes/` и `~/.hermes/profiles/*/`
2. **Проверка формата** — убеждается что `started_at` в unix-секундах; пропускает профиль если формат неожиданный
3. **Закрытие зомби** — устанавливает `ended_at = started_at` для брошенных сессий (без выдуманной длительности)
4. **Pruning** — использует `hermes sessions prune` для удаления старых сессий с cascade (app-aware, безопасно)
5. **Бэкап** — копирует state.db в `~/.hermes/backups/` перед VACUUM (хранение 30 дней)
6. **VACUUM** — пересобирает файл SQLite, возвращая неиспользованные страницы ОС
7. **Отчёт** — статистика по каждому профилю с освобождённым местом

## ⚠️ Важно: VACUUM и Gateway

VACUUM требует **эксклюзивной блокировки** базы данных. Если Hermes gateway активно пишет в state.db, VACUUM завершится ошибкой `database is locked`.

**Безопасные подходы:**
- Запланировать на часы низкой активности (например, 04:00) — агенты спят, VACUUM займёт секунды
- Сначала запустить `--dry-run` для проверки
- Если VACUUM не удался с `database is locked` — бэкап в безопасности, повторите в следующем месяце

Скрипт делает бэкап перед VACUUM как страховку.

## Безопасность

- Активные сессии (< 1 дня) **никогда не затрагиваются**
- Удаляются только завершённые сессии старше 7 дней
- Формат `started_at` проверяется перед любыми изменениями
- `ended_at = started_at` (без выдуманных длительностей)
- Бэкап перед VACUUM с хранением 30 дней
- `flock` предотвращает параллельное выполнение
- Каждый профиль обрабатывается независимо
- Отчёт до/после

## Требования

- **Linux** (требуется GNU grep с PCRE, flock, du -b)
- Hermes Agent установлен
- Bash 4+
- Python 3 (для операций с SQLite — поставляется с Hermes)

## Лицензия

MIT

---

> Проект от [NeiroHost.ru](https://neirohost.ru) — хостинг AI-агентов на базе Hermes и OpenClaw
