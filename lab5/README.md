# Лабораторная работа №5. Политики Rego и OPA для ролей OpenSearch

**Задача:** разработать набор политик на Rego, которые проверяют определения ролей безопасности и используют данные из OpenSearch, развернуть OPA для их применения и подготовить минимальный набор входных данных для демонстрации.

## Окружение

| Что | Значение |
|---|---|
| Управляющая машина | MacBook (Apple Silicon, arm64), macOS 27 |
| Инструменты | ansible-core 2.19, ansible-lint 26.10 в venv (`iac-labs/.venv`), OPA 1.23.3 (`brew install opa`) для `opa test` |
| Целевая машина | VM Ubuntu 24.04 LTS (aarch64) в [Lima](https://lima-vm.io), 4 vCPU / 8 GB RAM / 30 GB диска |
| OpenSearch | 3.8.0 с security plugin, роль из [второй лабы](https://github.com/churilina-polina/iac-labs/tree/lab2/lab2) |
| OPA | 1.23.3, статический бинарник linux/arm64 как systemd-сервис на той же VM |

Роль `opensearch` скопирована из второй лабы без изменений вместе с моделью прав из отдельных файлов (`templates/security/`). Без Molecule: здесь он не нужен, а сами роли уже проверены там. Dashboards выключен (`opensearch_dashboards_enabled: false`), для проверки ролей он не нужен.

## Структура

```
lab5/
├── ansible.cfg
├── site.yml                     # OpenSearch, затем OPA
├── lima-vm.yaml                 # VM, на Mac проброшен только порт 8181 (API OPA)
├── inventory/
│   ├── hosts.yml                # одна VM в группах opensearch и opa
│   └── group_vars/
│       ├── opensearch/          # параметры OpenSearch, пароли в vault.yml
│       └── opa/main.yml         # откуда OPA берёт данные
├── roles/
│   ├── opensearch/              # из второй лабы
│   └── opa/                     # новое: установка OPA, политики, данные из OpenSearch
├── policies/                    # политики Rego, их загружает OPA
│   ├── lib.rego                 # разбор прав и групп действий
│   ├── writer.rego              # роль записи
│   ├── reader.rego              # роль чтения
│   ├── cluster_admin.rego       # роль администратора кластера
│   └── report.rego              # проверка ролей, которые реально есть в OpenSearch
├── tests/roles_test.rego        # модульные тесты политик (opa test)
├── inputs/                      # минимальный набор входных данных
├── scripts/check-inputs.sh      # прогоняет inputs/ через API OPA
└── demo/break-writer-role.yml   # меняет роль в OpenSearch в обход Ansible
```

## Часть 1. Развёртывание OPA

### Выбор способа

| Способ | Почему не подошёл или подошёл |
|---|---|
| Бинарник на Mac, запуск руками | Не воспроизводится, живёт отдельно от OpenSearch, после перезагрузки Mac его нужно запускать снова |
| Docker-контейнер | В VM нет Docker, ставить его ради одного статического бинарника значит добавить ещё один слой. Контейнеру нужен был бы доступ к API OpenSearch на хосте |
| Kubernetes (Deployment или sidecar) | Для одного узла и одного сервиса избыточно, кластера в стенде нет |
| **Бинарник + systemd через Ansible на VM с OpenSearch** | **Выбран** |

Почему выбран последний вариант:

- OPA собран в один статический бинарник на Go без зависимостей, поэтому ему не нужны ни пакеты, ни контейнерная среда.
- Развёртывание описано кодом в роли `opa`, как и OpenSearch в первых лабах: один `ansible-playbook site.yml` поднимает весь стенд, повторный запуск даёт `changed=0`.
- OPA стоит рядом с OpenSearch, поэтому Ansible читает роли через `127.0.0.1:9200`, и API безопасности OpenSearch не нужно открывать наружу.
- systemd даёт автозапуск, перезапуск при падении, отдельного пользователя `opa` и ограничения песочницы (`ProtectSystem=strict`, `ProtectHome`, `NoNewPrivileges`).

### Роль `opa`

| Шаг | Что делает |
|---|---|
| `install.yml` | Создаёт системного пользователя `opa`, скачивает бинарник нужной архитектуры с GitHub Releases и сверяет его SHA-256 с файлом `.sha256` из того же релиза |
| `policies.yml` | Копирует `policies/` в `/etc/opa/policies` и проверяет их `opa check --strict` прямо на сервере |
| `opensearch_data.yml` | Читает роли и группы действий (Security REST API) и список data streams (`GET _data_stream`) под `admin` и записывает их в `/var/lib/opa/data/{roles,action_groups,data_streams}/data.json` |
| `service.yml` | Ставит unit из шаблона [opa.service.j2](roles/opa/templates/opa.service.j2) и запускает сервис |
| `verify.yml` | Ждёт `/health` и проверяет, что данные OpenSearch загрузились в `data.opensearch` |

OPA запускается так (из unit-файла):

```
opa run --server --addr 127.0.0.1:8181 --log-level info --disable-telemetry \
  /etc/opa/policies opensearch:/var/lib/opa/data
```

- Префикс `opensearch:` кладёт файлы данных в `data.opensearch`, поэтому в политиках роли доступны как `data.opensearch.roles`, группы действий как `data.opensearch.action_groups`, а data streams как `data.opensearch.data_streams`.
- Политики и данные OPA читает при старте. Если они изменились, роль перезапускает сервис через handler. Handler срабатывает в конце роли, то есть только после того, как `opa check` принял новые политики.
- API у OPA без аутентификации, поэтому он слушает только `127.0.0.1` внутри VM. На Mac Lima пробрасывает только этот порт ([lima-vm.yaml](lima-vm.yaml)).

Данные из OpenSearch я записываю в файлы, а не отправляю через `PUT /v1/data`. Так они переживают перезапуск OPA, `copy` меняет файл только при расхождении, а записывать данные в OPA через API не требуется.

### Параметры роли

| Параметр | По умолчанию | Зачем |
|---|---|---|
| `opa_version` | `1.23.3` | Версия OPA |
| `opa_listen_address` / `opa_port` | `127.0.0.1` / `8181` | Адрес REST API |
| `opa_log_level` | `info` | Уровень логов |
| `opa_policies_src` | `{{ playbook_dir }}/policies/` | Откуда брать политики |
| `opa_opensearch_sync` | `true` | Выгружать ли данные из OpenSearch |
| `opa_opensearch_url` | `https://127.0.0.1:9200` | Адрес OpenSearch |
| `opa_opensearch_user` / `opa_opensearch_password` | `admin` / `""` | Учётка для Security REST API, пароль из vault |
| `opa_opensearch_validate_certs` | `false` | Сертификат OpenSearch демонстрационный, самоподписанный |

Все параметры описаны в [argument_specs.yml](roles/opa/meta/argument_specs.yml), Ansible проверяет их перед запуском роли.

## Часть 2. Политики

### Что получает политика

На вход приходит определение роли в том же виде, в каком его возвращает и принимает Security REST API OpenSearch:

```json
{
  "role": {
    "cluster_permissions": ["indices:data/write/bulk"],
    "index_permissions": [
      {"index_patterns": ["logs"], "allowed_actions": ["indices:data/write/index", "indices:data/write/bulk*"]}
    ]
  }
}
```

Каждая политика отдаёт `deny` (набор нарушений с объяснением) и `allow` (`true`, если нарушений нет):

| Адрес в OPA | Что проверяет |
|---|---|
| `POST /v1/data/roles/writer` | input как роль записи |
| `POST /v1/data/roles/reader` | input как роль чтения |
| `POST /v1/data/roles/cluster_admin` | input как роль администратора кластера |
| `GET /v1/data/roles/report` | роли `logs_writer`, `logs_reader`, `cluster_admin`, которые реально есть в OpenSearch |

### Как используются данные OpenSearch

В ролях OpenSearch права часто записаны не действиями, а группами действий: `read`, `crud`, `cluster_monitor`, `cluster_all` и так далее. По имени группы нельзя понять, что она разрешает. Например, `read` — это не только `indices:data/read*`, но и запросы метаданных, а `cluster_composite_ops` наряду с `_bulk` включает ещё и `_mget`.

Поэтому [lib.rego](policies/lib.rego) раскрывает группы по `data.opensearch.action_groups`, которые выгружены из того же кластера. Вложенные группы (`crud` → `read`, `write`) раскрываются через `graph.reachable`. Если в роли встретилось имя без `:`, которого нет среди групп OpenSearch, политика считает это нарушением: такую роль OpenSearch не поймёт.

Шаблоны с `*` сравниваются по части до звёздочки:

- `within(p, prefix)`: шаблон целиком лежит внутри пространства, например `indices:data/write/bulk*` внутри `indices:data/write`;
- `overlaps(p, prefix)`: шаблон задевает хотя бы одно действие из пространства. Так `*`, `indices:*` и `indices:data/*` распознаются как дающие чтение.

Второе использование данных OpenSearch — список data streams. Политика записи проверяет по нему, что `logs` в кластере действительно data stream, а не обычный индекс с таким именем.

### Правила

| Роль | Разрешено | Нарушение |
|---|---|---|
| Запись (`writer.rego`) | Шаблон индексов ровно `logs`; все действия, и кластерные, и индексные, внутри `indices:data/write` | Любой другой шаблон, в том числе `logs*`; действие, задевающее `indices:data/read` (чтение) или `cluster:` (права на кластер); любое другое действие, например `indices:admin/mapping/put` из группы `write`; отсутствие права записи в `logs`; `logs` нет среди data streams OpenSearch |
| Чтение (`reader.rego`) | Шаблоны внутри `logs*` (`logs`, `logs*`, `logs-2026*`); действия внутри `indices:data/read` и запросы метаданных, которые ничего не меняют (поля маппинга, `resolve/index`, просмотр алиасов) | Шаблон шире `logs*` или регулярное выражение; запись; права на кластер; отсутствие права чтения |
| Администратор кластера (`cluster_admin.rego`) | В кластерных правах только действия `cluster:*`; должна покрывать `cluster:monitor/health` (информация) и `cluster:admin/settings/update` (настройки); в индексных правах только просмотр состояния `indices:monitor/*` | Действие с данными (`indices:data`) где угодно (например `cluster_composite_ops`, `indices_all`, `*`); не кластерное действие в кластерных правах; любое индексное право кроме `indices:monitor/*`, например `indices:admin/delete`, которое удаляет индексы вместе с данными; отсутствие одного из двух обязательных прав |

Для всех трёх ролей нарушением считаются непустые `tenant_permissions`. Это доступ к тенантам OpenSearch Dashboards, через него можно читать и менять сохранённые объекты Dashboards в обход `index_permissions`. По заданию ни одной из ролей он не нужен.

Кластерное `indices:data/write/bulk` у роли записи разрешено, потому что без него OpenSearch не принимает даже один документ (выяснилось во второй лабе). Оно лежит внутри `indices:data/write`, поэтому отдельного исключения в политике не понадобилось.

### Входные данные

Минимальный набор в [inputs/](inputs/): по одной правильной и одной неправильной роли на каждую политику.

| Файл | Что внутри | Ожидание |
|---|---|---|
| `writer_ok.json` | роль `logs_writer` из OpenSearch | разрешено |
| `writer_bad.json` | `logs*` вместо `logs`, группа `crud` (чтение + запись), `cluster_monitor` | запрещено |
| `reader_ok.json` | роль `logs_reader` из OpenSearch | разрешено |
| `reader_bad.json` | все индексы `*`, запись документа, `cluster_composite_ops`, права на тенант Dashboards | запрещено |
| `cluster_admin_ok.json` | роль `cluster_admin` из OpenSearch | разрешено |
| `cluster_admin_bad.json` | `cluster_all` и поиск по данным в кластерных правах, `indices:monitor/stats` и `indices:admin/delete` на все индексы | запрещено |

[check-inputs.sh](scripts/check-inputs.sh) отправляет каждый файл в нужную политику (по началу имени) и сравнивает `allow` с ожиданием (по окончанию `_ok` / `_bad`).

## Часть 3. Тесты политик

В [roles_test.rego](tests/roles_test.rego) 23 модульных теста. Данные OpenSearch в них подставляются через `with data.opensearch`: фрагмент встроенных групп действий и data stream `logs`. Поэтому тесты не зависят от кластера.

| Политика | Что проверяют |
|---|---|
| writer | правильная роль проходит; добавленное чтение, `cluster_all`, шаблон `logs*`, `mapping/put` из группы `write`, роль без записи, неизвестная группа ловятся; если `logs` нет среди data streams, правильная роль тоже запрещается |
| reader | правильная роль проходит; `cluster_composite_ops_ro` разрешена; `crud`, `cluster_composite_ops`, шаблон `*`, `cluster_monitor`, права на тенант ловятся |
| cluster_admin | правильная роль проходит; `indices:monitor/stats` на индексы разрешено; `cluster_composite_ops`, `indices:*` и `indices:admin/delete` на индексы, роль без права менять настройки ловятся |
| report | все три роли проходят; отсутствующая в OpenSearch роль отмечается как нарушение |

Большинство тестов проверяют не только то, что роль запрещена, но и конкретное сообщение о нарушении. Так тест не пройдёт, если роль запрещена по другой причине.

## Запуск

```bash
cd lab5
source ../.venv/bin/activate
limactl start --name=opensearch-lab5 lima-vm.yaml
ansible-playbook site.yml
```

Пароли зашифрованы Ansible Vault, как во второй лабе. Ключ `.vault_pass` в репозиторий не попадает.

Проверка:

```bash
opa test policies tests -v                                   # модульные тесты
curl -s localhost:8181/v1/data/roles/report | jq             # роли из OpenSearch
./scripts/check-inputs.sh                                    # входные данные
```

Обновить данные после изменения ролей в OpenSearch: `ansible-playbook site.yml --tags opa_data`.

## Результаты

### Окружение

![окружение](images/01-environment.jpg)

### Развёртывание

Первый прогон `site.yml`: роль `opensearch`, затем `opa`. На скриншоте часть с OPA: из OpenSearch выгружены роли, группы действий и data streams, в конце handler перезапустил OPA с новыми политиками и данными.

![развёртывание OPA](images/02-playbook-opa.jpg)

Повторный прогон: `changed=0`.

![идемпотентность](images/03-idempotence.jpg)

OPA работает как systemd-сервис от пользователя `opa`, слушает `127.0.0.1:8181`:

![systemctl status opa](images/04-systemd.jpg)

### Данные из OpenSearch в OPA

Три настоящие роли, группы действий (26 штук, видно, во что раскрываются `read` и `crud`) и data stream `logs`:

![данные OpenSearch в OPA](images/05-opensearch-data.jpg)

### Модульные тесты

![opa test](images/06-opa-test.jpg)

### Проверка ролей из OpenSearch

```json
{
  "result": {
    "allow": true,
    "roles": {
      "cluster_admin": {"allow": true, "policy": "cluster_admin", "violations": []},
      "logs_reader": {"allow": true, "policy": "reader", "violations": []},
      "logs_writer": {"allow": true, "policy": "writer", "violations": []}
    }
  }
}
```

![отчёт по ролям](images/07-report.jpg)

### Входные данные

```
OK   cluster_admin_bad    policy=cluster_admin allow=false expected=false
       - индексное право "indices:admin/delete" не нужно: на индексы разрешён только просмотр состояния (indices:monitor/*)
       - кластерное право "indices:data/read/search" даёт доступ к данным индексов
OK   cluster_admin_ok     policy=cluster_admin allow=true  expected=true
OK   reader_bad           policy=reader        allow=false expected=false
       - индексное право "indices:data/write/index" даёт запись
       - кластерное право "indices:admin/aliases*" не относится к чтению
       - кластерное право "indices:data/write/bulk" даёт запись
       - кластерное право "indices:data/write/reindex" даёт запись
       - права на тенанты Dashboards ["global_tenant"] этой роли не нужны
       - шаблон индексов "*" выходит за пределы logs*
OK   reader_ok            policy=reader        allow=true  expected=true
OK   writer_bad           policy=writer        allow=false expected=false
       - индексное право "indices:admin/mapping/put" не относится к записи
       - индексное право "indices:admin/mappings/fields/get*" не относится к записи
       - индексное право "indices:admin/resolve/index" не относится к записи
       - индексное право "indices:data/read*" даёт чтение данных
       - кластерное право "cluster:monitor/*" даёт права на уровне кластера
       - роль не даёт права записи в data stream logs
       - шаблон индексов "logs*": запись разрешена только в data stream "logs"
OK   writer_ok            policy=writer        allow=true  expected=true
```

У `cluster_admin_bad` нет нарушения про обязательные права: `cluster_all` (`cluster:*`) покрывает и `cluster:monitor/health`, и `cluster:admin/settings/update`. `indices:monitor/stats` тоже прошло, это просмотр состояния индексов. Нарушения только там, где роль выходит за свои рамки: поиск по данным и удаление индексов. По `writer_bad` видно, как раскрываются группы: `crud` превратилась в действия групп `read` и `write`, и каждое лишнее действие названо отдельно.

![проверка входных данных](images/08-inputs.jpg)

### Изменение роли в обход Ansible

Чтобы убедиться, что политики смотрят на настоящие данные OpenSearch, я добавила роли `logs_writer` право `read` напрямую через API ([break-writer-role.yml](demo/break-writer-role.yml)) и обновила данные OPA:

```bash
ansible-playbook demo/break-writer-role.yml
ansible-playbook site.yml --tags opa_data
curl -s localhost:8181/v1/data/roles/report | jq
```

OPA нашёл нарушения: группа `read` раскрылась в три действия, и ни одно из них не относится к записи.

![нарушение найдено](images/09-drift-detected.jpg)

Обычный прогон `site.yml` вернул роль к описанию из `roles.yml` (роль `opensearch` заметила расхождение) и заново выгрузил данные. Отчёт снова чистый:

![роль восстановлена](images/10-drift-fixed.jpg)

## Грабли

**Грабля 1: рекурсия через весь `data`.** Сначала группы действий я брала как `object.get(data, ["opensearch", "action_groups"], {})`. `opa check` выдал ошибку рекурсии: обращение ко всему `data` включает и сами политики, которые от этих групп зависят. Помогли прямые ссылки `data.opensearch.action_groups` со значением по умолчанию через `default`.

**Грабля 2: тело запроса к Data API.** Первый прогон `check-inputs.sh` показал, что правильные роли запрещены с сообщением «роль не даёт права записи». Файлы уходили в OPA как есть, а Data API ждёт входные данные в поле `input`, и без него `input.role` был пустым. Теперь скрипт оборачивает файл в `{"input": ...}`, а сами файлы остаются обычным input, который подходит и для `opa eval -i`.

**Грабля 3: просмотр алиасов.** В группе `cluster_composite_ops_ro`, которая нужна для `_mget` и `_msearch`, есть `indices:admin/aliases/get*` и `exists*`. Политика чтения сначала считала их лишними, хотя они ничего не меняют. Я добавила их к разрешённым запросам метаданных и написала тест, что `cluster_composite_ops_ro` проходит, а `cluster_composite_ops` (там уже `_bulk`) нет.

**Грабля 4: пропадал `allow`.** Когда роль нарушала политику, в ответе OPA поля `allow` не было вовсе: правило без `default` при ложном условии просто не определено. Теперь в каждой политике `default allow := false`.

**Грабля 5: `--watch` подхватывал политики наполовину.** Сначала OPA был запущен с `--watch` и сам перечитывал файлы при изменении. Когда я добавила проверку data streams и прав на тенанты, Ansible копировал политики по одному файлу. OPA увидел новый `cluster_admin.rego` раньше обновлённого `lib.rego`, получил ошибку компиляции и остался на старых политиках. Новый каталог `data_streams` он тоже не заметил: `--watch` следит только за каталогами, которые были при старте. Теперь OPA читает всё при старте, а роль перезапускает его через handler после `opa check`.

## Выводы

- OPA развёрнут кодом: роль `opa` ставит проверенный по SHA-256 бинарник как systemd-сервис, раскладывает политики и данные из OpenSearch. Повторный прогон даёт `changed=0`.
- Три политики проверяют роли записи, чтения и администратора кластера по требованиям задания. Группы действий раскрываются по данным из того же кластера, поэтому `read`, `crud` или `cluster_all` проверяются по тому, что они реально разрешают. По тем же данным проверяется, что `logs` действительно data stream.
- 23 модульных теста, 6 входных файлов и проверка трёх настоящих ролей из OpenSearch проходят. Изменение роли в обход Ansible OPA находит.

Ограничения:

- Данные в OPA обновляются при прогоне Ansible, а не сразу после изменения роли в OpenSearch.
- API OPA без аутентификации, поэтому он доступен только с localhost.
- Политики проверяют `cluster_permissions`, `index_permissions` и `tenant_permissions`. Ограничения DLS/FLS и маскирование полей не проверяются: они только сужают доступ, а не расширяют его.
- Шаблоны со звёздочкой в середине (`indices:*/write`) разбираются по части до первой звёздочки, то есть строже, чем на самом деле.

## Про инструменты

- **OPA**: отдельный сервис, который принимает решения по политикам. Приложение отправляет данные и получает ответ, а логика проверки живёт отдельно от него.
- **Rego**: декларативный язык политик. Правила описывают, что считается нарушением, а OPA сам находит все совпадения. Удобно, что каждое нарушение можно вернуть с понятным текстом.
- **`opa test`**: модульные тесты на том же Rego, данные подменяются через `with`, поэтому тесты не требуют ни кластера, ни сервера.
