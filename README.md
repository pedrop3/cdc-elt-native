# cdc-elt-native

> Pipeline CDC → ELT com Spring Boot compilado em native image (GraalVM). Postgres como origem transacional, Debezium para captura de mudanças, star schema em DuckDB.

[![Java](https://img.shields.io/badge/Java-21-orange)](https://openjdk.org/projects/jdk/21/)
[![Spring Boot](https://img.shields.io/badge/Spring%20Boot-4-brightgreen)](https://spring.io/projects/spring-boot)
[![GraalVM](https://img.shields.io/badge/GraalVM-CE%2021-blue)](https://www.graalvm.org/)
[![Build Validation](https://github.com/pedrop3/cdc-elt-native/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/pedrop3/cdc-elt-native/actions/workflows/ci.yml)


---

## Índice

- [Motivação](#motivação)
- [Arquitetura](#arquitetura)
- [Modelo de dados](#modelo-de-dados)
- [Stack](#stack)
- [Estrutura do projeto](#estrutura-do-projeto)
- [Rodando localmente](#rodando-localmente)
- [Como funciona cada camada](#como-funciona-cada-camada)
- [Native image](#native-image)
- [Benchmark](#benchmark)
- [Testes](#testes)
- [Endpoints](#endpoints)
- [Roadmap](#roadmap)

---

## Motivação

O domínio é uma empresa fictícia de aluguel de veículos por assinatura. O banco transacional registra viagens, faturas e clientes; o time de dados precisa de um data mart analítico atualizado em minutos, não no batch da madrugada.

O projeto resolve três coisas ao mesmo tempo:

1. **CDC de verdade** — captura via WAL do Postgres, não polling com `WHERE updated_at > ?`
2. **ELT, não ETL** — o dado bruto pousa no warehouse e a transformação roda lá dentro, em SQL
3. **Native image em pipeline de dados** — a parte menos documentada. Drivers JDBC, Spring Batch e serialização Kafka são exatamente onde o GraalVM reclama

---

## Arquitetura

```
┌──────────────┐
│  PostgreSQL  │  wal_level=logical
│    (OLTP)    │  publication: customers, vehicles, trips, invoices
└──────┬───────┘
       │ logical replication slot
       ▼
┌──────────────┐
│   Debezium   │  container standalone
│    Server    │  snapshot inicial + streaming
└──────┬───────┘
       │ tópico por tabela
       ▼
┌──────────────┐
│  Redpanda    │  cdc.public.trips
│   (Kafka)    │  cdc.public.invoices ...
└──────┬───────┘
       │
       ▼
┌──────────────────────────────────────┐
│  fleet-ingestor        [native]      │
│  Spring Kafka                        │
│  desserializa envelope Debezium      │
│  buffer 5k registros / 30s           │
│  ack manual pós-flush                │
└──────┬───────────────────────────────┘
       │ Parquet
       ▼
┌──────────────┐
│    MinIO     │  landing/{table}/dt=YYYY-MM-DD/part-*.parquet
│   (S3 API)   │  append-only, imutável
└──────┬───────┘
       │
       ▼
┌──────────────────────────────────────┐
│  fleet-transformer     [native]      │
│  Spring Batch, @Scheduled 5min       │
│  dedup → dims → facts → watermark    │
└──────┬───────────────────────────────┘
       │ SQL
       ▼
┌──────────────┐
│    DuckDB    │  star schema
│    (OLAP)    │  SCD Type 2 em dim_customer
└──────┬───────┘
       │
       ▼
┌──────────────────────────────────────┐
│  fleet-api             [native]      │
│  Spring Web MVC + virtual threads    │
└──────────────────────────────────────┘
```

**Por que Debezium Server em container e não embarcado?** O Debezium Engine usa `ServiceLoader` e reflection de forma agressiva. Fazê-lo funcionar em native image é possível mas custa muito tempo e não é o ponto do projeto. Deixando-o como processo separado, a aplicação Spring só consome Kafka — que tem hints prontos.

---

## Modelo de dados

### Origem (OLTP)

```sql
customers (id, name, plan_tier, city, created_at, updated_at)
vehicles  (id, plate, model, category, status)
trips     (id, customer_id, vehicle_id, started_at, ended_at, km, city)
invoices  (id, customer_id, period, amount_cents, status, paid_at)
```

Volume simulado: ~500k viagens/dia, com `UPDATE` frequente em `invoices.status` (`pending → paid → refunded`) e `vehicles.status`.

### Destino (OLAP — star schema)

```
                    ┌──────────────┐
                    │   dim_date   │
                    └──────┬───────┘
                           │
┌──────────────┐    ┌──────▼───────┐    ┌──────────────┐
│ dim_customer │◄───┤  fact_trips  ├───►│ dim_vehicle  │
│  (SCD Type 2)│    └──────────────┘    │  (SCD Type 1)│
│              │                        └──────────────┘
│              │    ┌──────────────┐
│              │◄───┤fact_invoices │
└──────────────┘    └──────────────┘
```

```sql
dim_customer (customer_sk, id, name, plan_tier, city,
              valid_from, valid_to, is_current)     -- SCD Type 2
dim_vehicle  (vehicle_sk, id, plate, model, category)
dim_date     (date_sk, date, year, month, quarter, day_of_week, is_weekend)

fact_trips    (trip_sk, customer_sk, vehicle_sk, date_sk,
               km, revenue_cents, duration_min)
fact_invoices (invoice_sk, customer_sk, date_sk, amount_cents, status)
```

`dim_customer` é SCD Type 2 nas colunas `plan_tier` e `city`: quando mudam, a versão vigente é fechada e uma nova é aberta. Fatos históricos continuam apontando para a versão correta na data do evento.

---

## Stack

| Camada | Tecnologia               | Por quê |
|---|--------------------------|---|
| Runtime | Java 21, Spring Boot 4.1 | Virtual threads, AOT nativo maduro |
| Compilação | GraalVM CE 21            | Startup e footprint |
| OLTP | PostgreSQL 16            | Logical replication |
| CDC | Debezium Server 2.7      | Padrão de mercado, lê o WAL |
| Broker | Redpanda                 | API Kafka sem ZooKeeper/JVM |
| Landing | MinIO + Parquet          | Colunar, particionado, imutável |
| OLAP | DuckDB                   | Embarcado, zero infra, ótimo em analítico |
| Batch | Spring Batch 6           | Restart, chunking, histórico de execução |
| Migrations | Flyway                   | Versionamento em ambos os bancos |

---

## Estrutura do projeto

```
cdc-elt-native/
├── compose.yaml
├── settings.gradle.kts           # include dos módulos
├── buildSrc/                     # convention plugins (Java 21, Spring Boot, GraalVM)
├── fleet-common/                 # DTOs de envelope Debezium, hints compartilhados
├── fleet-ingestor/               # Kafka → Parquet
│   ├── src/main/java/
│   └── Dockerfile.native
├── fleet-transformer/            # Spring Batch: raw → star schema
│   ├── src/main/resources/sql/   # merges, dedup, SCD
│   └── Dockerfile.native
├── fleet-api/                    # REST analítico
│   └── Dockerfile.native
├── loadgen/                      # gerador de carga sintética
└── docs/
    ├── benchmark.md
    └── native-hints.md
```

---

## Rodando localmente

### Pré-requisitos

- JDK 21 (GraalVM CE para o build nativo)
- Docker + Docker Compose
- Gradle (via wrapper `./gradlew`, não precisa instalar)
- ~8 GB de RAM livre para o build nativo

### Modo JVM (desenvolvimento)

```bash
git clone https://github.com/<user>/cdc-elt-native
cd cdc-elt-native

# infra
docker compose up -d postgres redpanda debezium minio

# migrations
./gradlew -pl fleet-transformer flyway:migrate

# carga sintética
./gradlew :loadgen:bootRun

# serviços
./gradlew :fleet-ingestor:bootRun
./gradlew :fleet-transformer:bootRun
./gradlew :fleet-api:bootRun
```

### Modo nativo

```bash
export MAVEN_OPTS=-Xmx8g
./gradlew -Pnative -DskipTests package

docker compose --profile native up -d
```

Build nativo leva de 3 a 6 minutos por módulo. Use JVM no dia a dia; nativo no CI e antes de tag.

### Verificando o fluxo ponta a ponta

```bash
# 1. altera um registro na origem
docker compose exec postgres psql -U fleet -d fleet -c \
  "UPDATE invoices SET status='paid', paid_at=now() WHERE id=42;"

# 2. o evento aparece no tópico
docker compose exec redpanda rpk topic consume cdc.public.invoices -n 1

# 3. em até 5 min, refletido no warehouse
curl "localhost:8083/analytics/revenue?from=2026-01-01&to=2026-12-31"
```

---

## Como funciona cada camada

### fleet-ingestor

Consome os tópicos CDC e escreve a landing zone. **Nenhuma transformação de negócio acontece aqui** — é o "L" do ELT.

- `@KafkaListener` com roteamento por tópico
- Desserializa o envelope Debezium: `op`, `before`, `after`, `source.lsn`, `ts_ms`
- Enriquece com metadados: `_op`, `_lsn`, `_ingested_at`
- Buffer com flush por **5.000 registros ou 30 segundos**
- Escrita em `s3://landing/{table}/dt=YYYY-MM-DD/part-{uuid}.parquet`
- `AckMode.MANUAL` — offset só commita depois do flush confirmado

**Sobre o writer Parquet:** `parquet-avro` do Hadoop arrasta um grafo de dependências hostil ao native image. O projeto usa o próprio DuckDB como writer via `COPY (...) TO 's3://...' (FORMAT PARQUET)`, o que elimina Hadoop do classpath inteiro.

Idempotência garantida pela chave `(source_table, pk, lsn)` — reprocessar o mesmo offset não duplica.

### fleet-transformer

Job Spring Batch disparado por `@Scheduled(fixedDelay = 5m)` via `JobLauncher`, com o watermark passado como `JobParameter`.

```
Step 1  loadRawStep        registra os Parquet novos como view no DuckDB
Step 2  dedupStep          ROW_NUMBER() por PK, ordenado por _lsn DESC
Step 3  dimDateStep        ─┐
Step 4  dimVehicleStep     ─┼─ SimpleFlow paralelo
Step 5  dimCustomerStep    ─┘
Step 6  factTripsStep      ─┐
Step 7  factInvoicesStep   ─┴─ dependem de 3-5
Step 8  watermarkStep      persiste o último _lsn processado
```

Os steps são **tasklets executando SQL**, não `ItemReader/Writer` linha a linha — o warehouse faz o trabalho pesado, que é o princípio do ELT. Reader/Writer só onde há lógica Java por registro.

O `JobRepository` no Postgres dá de graça: restart de step falho, histórico de execuções e o watermark como parâmetro versionado — sem precisar de tabela de controle própria.

**SCD Type 2 em `dim_customer`:**

```sql
-- 1. fecha as versões cujas colunas rastreadas mudaram
UPDATE dim_customer d
SET valid_to = s._ts, is_current = false
FROM staging_customer s
WHERE d.id = s.id AND d.is_current
  AND (d.plan_tier, d.city) IS DISTINCT FROM (s.plan_tier, s.city);

-- 2. insere a nova versão (mudanças + registros inéditos)
INSERT INTO dim_customer (id, name, plan_tier, city, valid_from, valid_to, is_current)
SELECT s.id, s.name, s.plan_tier, s.city, s._ts, '9999-12-31', true
FROM staging_customer s
LEFT JOIN dim_customer d ON d.id = s.id AND d.is_current
WHERE d.id IS NULL
   OR (d.plan_tier, d.city) IS DISTINCT FROM (s.plan_tier, s.city);
```

Os fatos resolvem a surrogate key por vigência:

```sql
JOIN dim_customer d
  ON d.id = t.customer_id
 AND t.started_at BETWEEN d.valid_from AND d.valid_to
```

### fleet-api

`spring.threads.virtual.enabled=true`. Queries analíticas são I/O bound e virtual threads funcionam em native no Java 21.

---

## Native image

A parte mais instrutiva do projeto. O que quebra e como resolver:

| Problema | Causa | Solução |
|---|---|---|
| Driver DuckDB | Sem hints publicados | `RuntimeHintsRegistrar` registrando `Driver` e classes de `ResultSet` |
| POJOs de evento | Jackson usa reflection | `@RegisterReflectionForBinding(TripEvent.class)` no listener |
| Jackson polimórfico | `@JsonTypeInfo` não resolve em build time | Evitado — DTOs concretos por tabela |
| Spring Batch | Job config via XML não suportado | Apenas Java config, `@EnableBatchProcessing` |
| Arquivos `.sql` | Não entram no binário | `@ImportRuntimeHints` registrando `sql/**/*.sql` |
| Flyway | Migrations são recursos | Padrão `db/migration/**` já coberto pela extensão do Spring |
| Timezones | Só UTC embutido por padrão | `-H:+IncludeAllTimeZones` |
| Build lento | 3–6 min por módulo | Nativo só no CI; dev em JVM |
| OOM no build | Linker do GraalVM é faminto | `jvmArgs.add("-Xmx8g")` no `graalvmNative` |

```kotlin
// build.gradle.kts — o plugin org.springframework.boot já liga o AOT ao aplicar org.graalvm.buildtools.native
graalvmNative {
    binaries {
        named("main") {
            buildArgs.addAll(
                "-H:+IncludeAllTimeZones",
                "--initialize-at-build-time=org.slf4j",
            )
            jvmArgs.add("-Xmx8g")
        }
    }
}
```

**Truque que economiza horas:** rode a suíte de testes na JVM com o tracing agent e boa parte dos hints de reflection é gerada automaticamente.

```bash
./gradlew test -Pagent
./gradlew metadataCopy --task test --dir src/main/resources/META-INF/native-image
```

Detalhes em [`docs/native-hints.md`](docs/native-hints.md).

---

## Benchmark

> Preencher com números reais da sua máquina. Formato sugerido:

| Métrica | JVM | Native | Δ |
|---|---|---|---|
| Startup (ingestor) | — | — | — |
| RSS idle | — | — | — |
| RSS sob carga (500k/dia) | — | — | — |
| Throughput (msg/s) | — | — | — |
| Tempo de build | — | — | — |
| Tamanho da imagem | — | — | — |

**Metas de aceitação:** startup < 200 ms, RSS idle < 150 MB.

O trade-off honesto: native ganha em startup e memória, perde em tempo de build e em throughput de pico sob carga sustentada (o JIT eventualmente supera o AOT). Para um pipeline que escala horizontalmente em Kubernetes, o startup rápido tende a compensar.

---

## Testes

```bash
./gradlew test                      # unitários + Testcontainers na JVM
./gradlew nativeTest                # contrato contra o binário nativo
```

Testcontainers sobe Postgres, Redpanda e MinIO reais. Sem mock de infra.

### Critérios de aceitação

- [ ] `UPDATE invoices SET status='paid'` reflete em `fact_invoices` em menos de 5 min
- [ ] `DELETE` em `trips` remove a linha do fato
- [ ] Trocar `plan_tier` cria linha nova em `dim_customer`, fecha a anterior, e viagens antigas continuam apontando para a versão histórica correta
- [ ] Rodar o job duas vezes sobre o mesmo batch não duplica nada
- [ ] Step falho reinicia de onde parou, sem reprocessar steps concluídos
- [ ] Binário nativo: startup < 200 ms, RSS idle < 150 MB

---

## Endpoints

| Método | Rota | Descrição |
|---|---|---|
| `GET` | `/analytics/revenue?from=&to=&city=&groupBy=` | Receita agregada. `groupBy`: `month`, `city`, `plan_tier` |
| `GET` | `/analytics/fleet-utilization?category=` | Taxa de utilização por categoria de veículo |
| `GET` | `/analytics/cohort?plan_tier=` | Retenção por coorte de entrada |
| `GET` | `/actuator/health` | Liveness e readiness |
| `GET` | `/actuator/prometheus` | Métricas Micrometer |

---

## Roadmap

- [ ] **Backfill** — reprocessar histórico sem parar o streaming
- [ ] **Data quality** — expectativas (não-nulo, ranges, integridade referencial) falhando o job
- [ ] **Schema evolution** — adicionar coluna na origem sem quebrar o pipeline
- [ ] **Exactly-once** — transações Kafka no ingestor
- [ ] **ClickHouse** como alternativa ao DuckDB para volume maior
- [ ] **Comparativo Quarkus** — reimplementar o ingestor e comparar os dois builds nativos

---

## Ordem de implementação sugerida

Se você está reproduzindo o projeto do zero:

1. Postgres + Flyway + gerador de carga — sem Spring ainda
2. Debezium Server → Redpanda; valide os eventos no console
3. Ingestor em JVM, Parquet na landing
4. Warehouse + SQL dos merges à mão, direto no DuckDB CLI
5. Empacote o SQL no Spring Batch
6. API
7. **Só então** o native build — um módulo por vez, começando pela API

Deixar o native para o fim é deliberado: depurar reflection num pipeline que você ainda não sabe se está correto é a forma mais rápida de abandonar o projeto.

---

## Licença

MIT