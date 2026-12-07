# Мониторинг Spring Boot в Grafana

Стенд запускает Spring Boot 3.5.14 и Java 21 в отдельном кластере Kind. Prometheus собирает метрики Micrometer, Fluent Bit передаёт JSON-логи в Elasticsearch, а Kibana читает этот же индекс. Трассировки Micrometer Tracing и OpenTelemetry поступают в Jaeger. Grafana подключается к трём источникам данных и сохраняет настройки на PVC.

## Запуск в Kind

Понадобятся запущенный Docker, `kind`, `kubectl`, `helm`, `jq` и `openssl`. Для Docker Desktop выделите около 6 ГиБ памяти. Нужен доступ к Maven Central, реестрам образов и Grafana Community Helm Charts. Команды запускаются из корня проекта.

```bash
./scripts/deploy.sh
export KUBECONFIG="$PWD/.lab/kubeconfig"
helm -n monitoring list
kubectl -n monitoring get pods,svc,pvc
```

Сценарий создаёт кластер `jvm-observability`, собирает и загружает локальный образ Java, применяет манифесты и устанавливает чарт Grafana 14.7.1. Пароль администратора создаётся случайно в Kubernetes Secret. Контекст кластера хранится в проекте.

Запустите каждый port-forward в отдельном терминале.

```bash
KUBECONFIG="$PWD/.lab/kubeconfig" kubectl -n monitoring port-forward svc/grafana 3000:80
KUBECONFIG="$PWD/.lab/kubeconfig" kubectl -n monitoring port-forward svc/jvm-demo 8080:8080
```

Grafana доступна по адресу `http://localhost:3000`. Имя пользователя — `admin`. Получить пароль можно командой ниже.

```bash
KUBECONFIG="$PWD/.lab/kubeconfig" kubectl -n monitoring get secret grafana-admin \
  -o 'go-template={{index .data "admin-password" | base64decode}}{{"\n"}}'
```

## Проверка работы

```bash
HOLD_ALERT_SECONDS=90 ./scripts/smoke.sh
```

Сценарий проверяет `up{job="jvm-demo"} == 1` через Grafana, наличие обоих дашбордов, метрики CPU и GC, лог и трассировку одного запроса. Для нагрузки он удерживает 210 МиБ в куче JVM размером 256 МиБ. Grafana оценивает условие `> 80%` каждые 10 секунд и переводит алерт в Alerting после 30 секунд превышения. Сценарий ждёт Normal, Pending, Alerting и возврата в Normal после освобождения памяти. Пауза 90 секунд оставляет время на снимок Alerting. Ответы API сохраняются в `.lab/evidence/`.

- `/d/jvm-lab/spring-boot-observability` открывает **Spring Boot Observability**. Параметр `var-traceId` заполняет поле **Trace ID**. Идентификатор выводит тестовый сценарий и возвращает `GET http://localhost:8080/work`.
- `/d/micrometer-4701/jvm-micrometer` открывает **JVM (Micrometer)**. В верхних фильтрах выбираются `jvm-demo` и `jvm-demo:8080`.
- `/alerting/grafana/jvm-heap-over-80/view` открывает правило **JVM Heap Above 80 Percent**.
- `kubectl -n monitoring port-forward svc/kibana 5601:5601` открывает Kibana на `http://localhost:5601` при установленном `KUBECONFIG`. Создайте Data View `jvm-demo-logs` с полем времени `@timestamp`.

Локальный тест приложения запускается отдельно. Он использует MockMvc, реестр Micrometer и ограничение кучи из того же профиля JVM.

```bash
mvn -B -f app/pom.xml test
```

## Файлы

| Файл | Содержимое |
| --- | --- |
| `k8s/telemetry.yaml` | Prometheus, Elasticsearch, Kibana и Jaeger |
| `k8s/app.yaml` | Приложение, Service, Fluent Bit и его конфигурация |
| `app/src/main/resources/application.yaml` | Actuator, метка `application`, OTLP и формат логов |
| `grafana/values.yaml` | PVC, источники данных, импорт и правило алерта |
| `grafana/jvm-lab.json` | Панели памяти, CPU, GC, логов и трассировки |
| `grafana/4701-rev10.json` | Исходный дашборд из каталога Grafana Labs |

Файл 4701 хранится в исходном виде. Сценарий развёртывания связывает параметр `DS_PROMETHEUS` с источником Prometheus и присваивает стабильный UID `micrometer-4701` перед импортом. Старые панели проходят миграцию схемы при загрузке файла Grafana. Панели расширенных процессных метрик 4701 могут оставаться пустыми, поскольку для них каталог указывает дополнительный реестр метрик. [JVM (Micrometer), версия 10](https://grafana.com/grafana/dashboards/4701-jvm-micrometer/)

## Снимки для отчёта

1. Терминал с `helm list`, `kubectl get pods,svc,pvc` и состоянием PVC.
2. **Connections → Data sources → Prometheus** и результат проверки соединения.
3. Панели памяти, CPU, GC, логов и трассировки с тем же `traceId`, что и в логе.
4. Импортированный **JVM (Micrometer)** вместе с выбранным приложением.
5. Правило алерта и тестовый переход в Alerting с графиком выше 80%. После освобождения памяти нужно подтвердить возврат в Normal.

## Источники

- [Установка Grafana через Helm](https://grafana.com/docs/grafana/latest/setup-grafana/installation/helm/)
- [Spring Boot Actuator и Micrometer](https://docs.spring.io/spring-boot/3.5/reference/actuator/metrics.html)
- [Трассировка в Spring Boot](https://docs.spring.io/spring-boot/3.5/reference/actuator/tracing.html)
- [Загрузка правил Grafana Alerting из файлов](https://grafana.com/docs/grafana/latest/alerting/set-up/provision-alerting-resources/file-provisioning/)

## Запуск в Killercoda

Поместите содержимое архива на учебную машину и из корня проекта запустите команды ниже. Сценарий использует готовый Kubeadm, загружает Java-образ в containerd и привязывает PVC Grafana к локальному PV. Он очищает кэш пакетов перед сборкой и ждёт завершения инициализации Kibana перед первым запуском JVM. [Kubernetes One Node 4GB](https://killercoda.com/playgrounds/course/kubernetes-playgrounds/one-node-4GB)

```bash
./scripts/deploy.sh --killercoda
export KUBECONFIG="$PWD/.lab/kubeconfig"
kubectl -n monitoring port-forward --address 0.0.0.0 svc/grafana 3000:80
```

В другом терминале запустите локальное перенаправление для приложения и выполните `./scripts/smoke.sh`. Интерфейс Grafana доступен через **Traffic / Ports** на порту 3000. Данные и конфигурация временной машины доступны, пока активен сценарий.

```bash
KUBECONFIG="$PWD/.lab/kubeconfig" kubectl -n monitoring port-forward svc/jvm-demo 8080:8080
```
