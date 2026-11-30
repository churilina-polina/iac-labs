# Лабораторная работа №4. CI/CD на GitHub Actions

**Задача:** выполнить базовый уровень [воркшопа inview по CI/CD](https://github.com/inview-club/workshops/tree/main/2026/04-ci-cd/basic): настроить пайплайн тестирования, сборки и «деплоя» Go-приложения. По условию лабы инструмент можно выбрать между GitLab CI и GitHub Actions, я выбрала **GitHub Actions**.

Приложение взято из воркшопа без изменений логики: CLI на Go, которое считает количество, сумму, минимум, максимум и среднее для переданных чисел (`main.go`, `stats.go`, тесты в `stats_test.go`). В исходниках специально оставлены ошибки форматирования, они нужны для задания 3.

Пайплайн: [.github/workflows/lab4-ci.yml](../.github/workflows/lab4-ci.yml). GitHub Actions читает workflow только из папки `.github/workflows` в корне репозитория, поэтому файл лежит там, а все команды выполняются в `lab4/` (`defaults.run.working-directory`).

## Схема пайплайна

```
test ──► build ──► deploy
format (не блокирует сборку)
```

| Джоба | Что делает |
|---|---|
| `test` | `go test -v ./...` в контейнере `golang:1.25-alpine` |
| `format` | `gofmt -l .` и проверка `test -z "$(gofmt -l .)"`; при ошибке пайплайн не падает |
| `build` | Только после успешного `test`: `go build -o "$BUILD_PATH" .`, бинарник сохраняется как артефакт |
| `deploy` | Скачивает артефакт и запускает бинарник `./$BUILD_PATH 10 20 30 40` без пересборки. В `main` ждёт ручного подтверждения, в остальных ветках выполняется сразу |

## Как задания воркшопа сделаны в GitHub Actions

Воркшоп написан под GitLab CI, поэтому ниже соответствие каждому заданию.

### Задание 1. Runner

В GitLab нужно было зарегистрировать свой Runner с Docker executor. В GitHub Actions раннеры GitHub (`runs-on: ubuntu-latest`) доступны сразу, регистрировать их не нужно. Аналог Docker executor — параметр `container:`: каждая джоба выполняется внутри указанного Docker-образа. Я взяла `golang:1.25-alpine`, тот же образ, что рекомендован в воркшопе.

### Задание 2. Базовый пайплайн

Stages в GitHub Actions задаются зависимостями между джобами. `test` и `build` — отдельные джобы, а `build` объявлена с `needs: test`, поэтому сборка начинается только после успешных тестов.

### Задание 3. Проверка качества кода

- Джоба `format` проверяет форматирование стандартным `gofmt`. На исходниках воркшопа она падает и показывает файлы `main.go` и `stats.go`.
- Аналог `allow_failure: true` из GitLab — `continue-on-error: true` на уровне джобы. Джоба остаётся красной, но пайплайн целиком получает статус Success. Кроме того, `build` зависит только от `test`, поэтому ошибка форматирования сборку не блокирует.
- Глобальная переменная `BUILD_PATH: bin/stats` объявлена в блоке `env:` на уровне всего workflow, её используют `build` и `deploy`.
- Дополнительное задание: код отформатирован через `gofmt -w .` отдельным коммитом, после этого `format` проходит.

### Задание 4. Артефакты и деплой

- `build` сохраняет бинарник через `actions/upload-artifact`, `deploy` скачивает его через `actions/download-artifact` и запускает. В `deploy` нет ни исходников, ни компилятора: используется только контейнер `alpine:3.21` и бинарник из артефакта.
- Правила запуска. Аналога `when: manual` в GitHub Actions нет, но есть **environments** с правилами защиты. `deploy` выбирает окружение по ветке:

  ```yaml
  environment: ${{ github.ref_name == github.event.repository.default_branch && 'production' || 'development' }}
  ```

  У окружения `production` настроен обязательный ревьюер, поэтому в основной ветке `deploy` останавливается со статусом «Waiting for review» и продолжается только после ручного подтверждения. У окружения `development` правил нет, и в остальных ветках `deploy` выполняется автоматически.

  Окружение `production` создано командой:

  ```bash
  gh api -X PUT repos/churilina-polina/iac-labs/environments/production \
    --input - <<< '{"reviewers":[{"type":"User","id":241725081}]}'
  ```

«Деплой», как и в воркшопе, учебный: приложение запускается внутри джобы.

## Результаты

### Ветка `lab4`, исходный код с ошибками форматирования

[Запуск №1](https://github.com/churilina-polina/iac-labs/actions/runs/46415736445): `format` красная, остальные джобы зелёные, итоговый статус Success.

![пайплайн с ошибкой форматирования](images/01-pipeline-format-fail.jpg)

`gofmt -l` нашёл два неотформатированных файла:

![джоба format](images/02-format-job-fail.jpg)

Тесты проходят:

![джоба test](images/03-test-job.jpg)

![джоба test, итог](images/03b-test-job-end.jpg)

В ветке `lab4` `deploy` выполнилась автоматически (окружение `development`) и запустила бинарник из артефакта:

![джоба deploy в ветке](images/04-deploy-branch.jpg)

Бинарник сохранён как артефакт запуска:

![артефакт](images/05-artifact.jpg)

### Ветка `lab4`, после исправления форматирования

Все джобы зелёные, включая `format`:

![пайплайн без ошибок](images/06-pipeline-all-green.jpg)

![джоба format без ошибок](images/07-format-ok.jpg)

### Основная ветка `main`: ручное подтверждение деплоя

После слияния PR в `main` ([запуск №5](https://github.com/churilina-polina/iac-labs/actions/runs/46419368851)) пайплайн дошёл до `deploy` и остановился со статусом «production waiting for review»:

![ожидание подтверждения](images/08-main-waiting.jpg)

Подтверждение запуска в окружение `production`:

![подтверждение](images/09-main-approve.jpg)

После подтверждения `deploy` выполнился, и весь пайплайн в `main` завершился успешно:

![деплой в main](images/10-main-deploy-done.jpg)

Приложение запущено из артефакта:

![вывод деплоя в main](images/10b-main-deploy-log.jpg)

### История запусков

Видно, как отличается поведение по веткам: в `lab4` все запуски прошли автоматически, а запуск в `main` ждал подтверждения (Waiting).

![история запусков](images/11-runs-history.jpg)

## Грабли

**Грабля 1: в GitHub Actions нет `allow_failure` и `when: manual`.** Пришлось подобрать аналоги: `continue-on-error` для джобы, которой разрешено падать, и environment с обязательным ревьюером для ручного запуска в `main`.

**Грабля 2: предупреждение о Node.js 20.** На первых запусках GitHub показывал предупреждения: `actions/checkout@v4`, `upload-artifact@v4` и `download-artifact@v4` работают на устаревшем Node.js 20. Обновила их до текущих версий на Node.js 24 (`checkout@v7`, `upload-artifact@v7`, `download-artifact@v8`), и предупреждения пропали.

**Грабля 3: правки отчёта запускали пайплайн.** Workflow срабатывает на изменения в `lab4/`, а README и скриншоты тоже лежат там. Исключила их из триггера через `!lab4/README.md` и `!lab4/images/**` в `paths`.

## Выводы

- Пайплайн из воркшопа целиком переносится с GitLab CI на GitHub Actions: stages становятся зависимостями `needs`, Docker executor — параметром `container:`, `allow_failure` — `continue-on-error`, `when: manual` — защищённым environment.
- Проверка форматирования показывает проблему, но не мешает собрать и запустить приложение.
- Бинарник собирается один раз и передаётся в `deploy` через артефакт, без пересборки.
- В основной ветке деплой требует подтверждения человека, в остальных ветках идёт автоматически.
