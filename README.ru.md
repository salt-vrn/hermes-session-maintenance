🌐 [English](README.md)

# Session Maintenance для Hermes Agent

Ежемесячный скрипт очистки сессий для [Hermes Agent](https://hermes-agent.nousresearch.com) — закрывает зомби-сессии, удаляет старые данные и освобождает место на диске. Без единого потраченного токена LLM.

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
| 1 | Закрывает зомби-сессии | `ended_at IS NULL` и старше 1 дня |
| 2 | Удаляет завершённые сессии | Старше 7 дней (с cascade сообщений и FTS) |
| 3 | VACUUM state.db | Освобождает место на диске |

## Быстрый старт

```bash
# Копируем скрипт
mkdir -p ~/.hermes/scripts
cp scripts/session-maintenance.sh ~/.hermes/scripts/
chmod +x ~/.hermes/scripts/session-maintenance.sh

# Запускаем вручную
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
  default: zombies=3 pruned=12 freed=45MB remaining=150 sessions, 8420 messages
  frame: zombies=0 pruned=2 freed=8MB remaining=45 sessions, 2100 messages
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
2. **Закрытие зомби** — устанавливает `ended_at = started_at + 3600` для брошенных сессий
3. **Pruning** — использует `hermes sessions prune` для удаления старых сессий с cascade
4. **VACUUM** — пересобирает файл SQLite, возвращая неиспользованные страницы ОС
5. **Отчёт** — статистика по каждому профилю с освобождённым местом

## Безопасность

- Активные сессии (< 1 дня) **никогда не затрагиваются**
- Удаляются только завершённые сессии старше 7 дней
- Каждый профиль обрабатывается независимо
- Отчёт до/после

## Требования

- Hermes Agent установлен
- Bash 4+
- Python 3 (для операций с SQLite — поставляется с Hermes)

## Лицензия

MIT

---

> Проект от [NeiroHost.ru](https://neirohost.ru) — хостинг AI-агентов на базе Hermes и OpenClaw
