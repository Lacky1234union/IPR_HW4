# ДЗ 4. Облака

## Проверка на двух VPS

На первом VPS запущен HAProxy. Каждый backend слушает свой loopback, а до второго HAProxy ходит через два SSH-проброса через управляющую машину. На порту 28483 доступна локальная статистика. Если входящий HTTP на 28480 снаружи фильтруется, скрипт обращается к HAProxy через отдельный SSH-туннель.

```bash
./vps/demo.sh PRIMARY_SSH_ALIAS SECONDARY_SSH_ALIAS
```

Для внешнего HTTPS-входа можно запустить `HW4_PUBLIC=1 ./vps/demo.sh PRIMARY_SSH_ALIAS SECONDARY_SSH_ALIAS` при установленном `cloudflared`. В этом режиме временный публичный адрес ведёт через SSH-проброс к HAProxy. После завершения скрипта туннель отключается.

Скрипту нужны SSH с ключом, root на двух Linux VPS с systemd и Python 3, Docker на первом VPS и разрешённые SSH-пробросы. Он временно запускает два backend и HAProxy, проверяет переключение при остановке второго backend и убирает тестовые процессы при выходе. Подробности фактического прогона в [отчёте](REPORT.md).

## Конфигурация Yandex Cloud

Следующие разделы описывают подготовленный Terraform для штатной облачной демонстрации.

Один проект Terraform создаёт ресурсы для уровней 6, 8 и 10 в Yandex Cloud. Нужен отдельный каталог с активным биллингом. Отдельная ВМ probe служит для SSH и проверки из сети. Сервисные ВМ и обработчики без публичных IP. У backend-порта 8080 один разрешённый источник из сети, группа безопасности ALB. Входящий HTTP на ALB ограничен адресом клиента демонстрации.

```mermaid
flowchart LR
    Client["Клиент"] --> ALB["Внешний ALB :80"]
    ALB --> W1["web-1 :8080"]
    ALB --> W2["web-2 :8080"]
    W1 --> F["Закрытая Cloud Function"]
    W2 --> F
    F --> Q["Message Queue"]
    Q --> G["1–3 прерываемые ВМ"]
    G --> S["Бакет результатов"]
    S --> F
    Q -. "метрика очереди" .-> G
    Client -. "SSH" .-> P["probe"]
    P -. "SSH" .-> W1
    P -. "SSH" .-> W2
    P -. "SSH" .-> G
```

Публичная подсеть `10.40.1.0/24` содержит probe и узлы ALB. В приватной подсети `10.40.2.0/24` стоят backend и worker ВМ. NAT-шлюз даёт им исходящий доступ для вызова функции, чтения Lockbox и работы с очередью и бакетом. Сервисы слушают только прикладной порт на backend. Управление по SSH идёт через probe.

Для `GET /` backend отвечает своим hostname. ALB проверяет `GET /health`. Запросы к `/tasks` проксируются в Cloud Functions с IAM-токеном сервисного аккаунта backend. Ключи S3 и SQS хранятся в Lockbox. Функция пишет задание в очередь и читает готовый результат. Воркеры удаляют сообщение после записи объекта `results/<task_id>.json`. Условие `If-None-Match: *` защищает результат от перезаписи при повторной доставке. После внезапного завершения ВМ повторная доставка возможна по истечении таймаута видимости.

## Развёртывание

Нужны Terraform, настроенный `yc`, Python 3, `jq` и SSH. До запуска проверьте квоты на 6 ВМ в выбранной зоне, включая прерываемые, и настройте оповещение о расходах в консоли биллинга. Каталог должен разрешать создание ресурсов, назначение ролей и использование сервисных аккаунтов.

```bash
cp example.tfvars terraform.tfvars
# Заполнить folder_id, уникальное name, admin_cidr (свой внешний IPv4 /32)
# и ssh_public_key (строку из файла .pub). Приватный ключ нужен клиенту SSH.
export YC_TOKEN="$(yc iam create-token)"
terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
terraform output
```

Файлы состояния и планы содержат ключи сервисных аккаунтов. Храните их локально и не добавляйте в репозиторий. Если Terraform получит временный отказ сразу после назначения ролей, проверьте причину в выводе и повторите `terraform apply` после распространения IAM-прав.

## Демонстрация уровней 4–8

1. Сделайте скриншот консоли после входа и скриншоты сети, подсети и probe с её привязкой к сети.
2. Выполните команды ниже. Скрипт проверяет два разных ответа ALB, останавливает один backend, ждёт переключения, затем с probe проверяет отсутствие прямого доступа к живому backend. При выходе скрипт запускает остановленный сервис.
3. Для отчёта сохраните настройки групп безопасности и страницы сетевых интерфейсов обеих backend ВМ. Во время остановки сохраните состояние целей на вкладке Health checks. В выводе `ip -brief address` виден внутренний адрес probe, внешний выдаёт `terraform output -raw probe_ip`.

```bash
mkdir -p evidence
set -o pipefail
./scripts/check-web.sh 2>&1 | tee evidence/web.txt
```

## Демонстрация уровня 10

На видео зафиксируйте UTC-время и окна Message Queue и Instance Groups. На графике Monitoring выберите сервис `message-queue`, метрику `queue.messages.stored_count` и очередь из `terraform output -raw queue_name`. Число ВМ с временными отметками можно брать из списка группы.

```bash
url=$(terraform output -raw url)
group=$(terraform output -raw worker_group_id)
date -u +%FT%TZ
yc compute instance-group list-instances "$group"
curl -i "https://functions.yandexcloud.net/$(terraform output -raw function_id)"
```

У вызова функции без авторизации ожидается отказ. Сначала покажите пустую очередь и дождитесь одного работающего воркера. Отправьте 36 задач по 20 секунд, чтобы один воркер не успел разобрать очередь до первой оценки метрики.

```bash
python3 app/load.py "$url" --count 36 --delay 20 --parallel 4 --output submitted.json
yc compute instance-group list-instances "$group"
```

Зафиксируйте рост до двух или трёх ВМ, затем пустую очередь и возвращение к одной ВМ. Порог масштабирования равен пяти сообщениям на ВМ. Окно измерения 60 секунд, прогрев 120, стабилизация 180. На уменьшение группы и загрузку новых ВМ уйдёт несколько минут. В JSON результатов от двух или более ВМ должны различаться `worker_id`.

```bash
jq -r '.accepted[].task_id' submitted.json |
  while read -r task; do curl -fsS "$url/tasks/$task"; printf '\n'; done |
  tee evidence/results.jsonl
jq -r .worker_id evidence/results.jsonl | sort -u
```

Для отдельной проверки сбоя запустите долгую задачу после уменьшения группы до одной ВМ. В консоли или через `yc compute instance-group list-instances "$group"` возьмите ID воркера и его внутренний IP.

```bash
probe=$(terraform output -raw probe_ip)
task=$(curl -fsS "$url/tasks" -H 'Content-Type: application/json' \
  --data '{"text":"retry demo","delay_seconds":180}' | jq -r .task_id)
echo "$task"
# Подставить внутренний IP и ID worker-ВМ из списка группы.
ssh -J "ubuntu@$probe" "ubuntu@$worker_ip" sudo journalctl -u hw4-worker -f
```

Дождитесь `started` с этим `task_id` и `attempt=1`. В другом терминале заморозьте процесс и удалите ВМ с запросом на замену. Это имитирует сбой без штатного подтверждения сообщения. Целевой размер группы при этом не меняется.

```bash
ssh -J "ubuntu@$probe" "ubuntu@$worker_ip" 'sudo systemctl kill --signal=SIGSTOP hw4-worker'
yc compute instance-group delete-instances "$group" --instance-ids "$worker_id" --create-another --async
yc compute instance-group list-instances "$group"
```

У заменившей ВМ снимите журнал с тем же `task_id`, попыткой 2 или больше и событием `completed`. После таймаута видимости (240 секунд от первого старта) задача снова доступна очереди. Сохраните один результат из `curl -fsS "$url/tasks/$task"` и покажите один объект для этого ID в бакете. Весь опыт может занять 7–10 минут.

## Удаление

Скопируйте отчёт, видео и доказательства до удаления ресурсов. При уничтожении проекта Terraform удалит и результаты в выделенном для ДЗ бакете.

```bash
terraform destroy
```

[Условие задания и исходники курса](https://github.com/Nikfilk2030/missing_semester_hse_cs/tree/main/2026/amcs/year_1/hw_4)

В `app/common.py`, `app/worker.py`, `app/load.py` и `app/requirements.txt` использованы файлы из примера курса.
