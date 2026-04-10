# Nextcloud + OnlyOffice (Docker Compose, Ubuntu)

Готовый комплект для self-hosted совместного редактирования документов:
- Nextcloud
- MariaDB
- Redis
- OnlyOffice Document Server

Целевые внешние адреса:
- Nextcloud: http://185.197.75.192:8880
- OnlyOffice: http://185.197.75.192:8081

## Что делает комплект

- Поднимает единый стек с фиксированными именами контейнеров:
  - `nextcloud`
  - `nextcloud-db`
  - `nextcloud-redis`
  - `onlyoffice`
- Настраивает интеграцию OnlyOffice в Nextcloud автоматически через `occ`.
- Фиксирует JWT (без случайной генерации) и проверяет совпадение секрета внутри OnlyOffice и Nextcloud.
- Проверяет порты и конфликтующие старые контейнеры (включая старые compose-стеки).
- Выполняет health-check внешнего доступа и внутренней связности контейнеров.

## Требования

- Ubuntu сервер
- Docker Engine
- Docker Compose plugin (`docker compose`)
- Доступ к интернету для pull образов

## Файлы

- `docker-compose.yml` — описание стека
- `.env` — все параметры (IP, порты, JWT, пароли)
- `setup.sh` — единый скрипт развёртывания/первичной настройки
- `cleanup-old-containers.sh` — удаление старых конфликтующих контейнеров

## Быстрый запуск

```bash
chmod +x setup.sh cleanup-old-containers.sh
./setup.sh
```

Скрипт:
1. Проверит Docker и Compose plugin.
2. Проверит занятость портов `8880` и `8081`.
3. Найдёт старые конфликтующие контейнеры и предложит очистку.
4. Создаст недостающие Docker volumes.
5. Запустит `docker compose up -d`.
6. Дождётся готовности MariaDB/Redis/Nextcloud/OnlyOffice.
7. Настроит app onlyoffice в Nextcloud через `occ`.
8. Пропишет trusted domains и `allow_local_remote_servers=true`.
9. Проверит JWT и health-check.

## Параметры по умолчанию (.env)

- `SERVER_IP=185.197.75.192`
- `NEXTCLOUD_EXTERNAL_PORT=8880`
- `ONLYOFFICE_EXTERNAL_PORT=8081`
- `NEXTCLOUD_ADMIN_USER=admin`
- `NEXTCLOUD_ADMIN_PASSWORD=admin123456`
- `JWT_SECRET=MyOnlyOfficeSecret2026`

Измените `.env` при необходимости **до** запуска `setup.sh`.

## Перезапуск

```bash
docker compose up -d
```

или полный пересозданный старт:

```bash
docker compose down
docker compose up -d
```

## Удаление

Остановить и удалить контейнеры:

```bash
docker compose down
```

Остановить и удалить контейнеры + volumes (полный сброс данных):

```bash
docker compose down -v
```

Удалить только старые конфликтующие контейнеры:

```bash
./cleanup-old-containers.sh
```

## Где открывать

- Nextcloud: http://185.197.75.192:8880
- OnlyOffice: http://185.197.75.192:8081

## Логи

```bash
docker logs nextcloud
docker logs onlyoffice
docker logs nextcloud-db
docker logs nextcloud-redis
```

## Проверка интеграции OnlyOffice

1. Войти в Nextcloud под админом.
2. Загрузить `.docx` файл.
3. Открыть файл — должен открыться редактор OnlyOffice в браузере.
4. Проверить совместное редактирование (2 вкладки/2 пользователя).
5. Проверить комментарии в документе.

CLI-проверки:

```bash
docker exec -u www-data nextcloud php occ app:list | rg onlyoffice
docker exec -u www-data nextcloud php occ config:app:get onlyoffice DocumentServerUrl
docker exec -u www-data nextcloud php occ config:app:get onlyoffice jwt_secret
docker exec onlyoffice bash -lc "grep -n '\"secret\"' /etc/onlyoffice/documentserver/local.json"
```

## Если снова `Invalid token`

1. Сравнить JWT в `.env` и фактические значения:

```bash
docker exec -u www-data nextcloud php occ config:app:get onlyoffice jwt_secret
docker exec onlyoffice bash -lc "grep -n '\"secret\"' /etc/onlyoffice/documentserver/local.json"
```

2. Убедиться, что `JWT_HEADER=Authorization` в `.env`.
3. Перезапустить сервисы:

```bash
docker compose restart onlyoffice nextcloud
```

4. Повторно применить конфиг:

```bash
./setup.sh
```

## Если порт занят

Проверить кто держит порт:

```bash
ss -ltnp | rg ':8880|:8081'
docker ps --format '{{.Names}} {{.Ports}}'
```

Освободить порт (остановить конфликтующий сервис/контейнер), затем снова:

```bash
./setup.sh
```

## Если остались старые контейнеры

```bash
./cleanup-old-containers.sh
```

или при запуске `setup.sh` подтвердить очистку в интерактивном вопросе.
