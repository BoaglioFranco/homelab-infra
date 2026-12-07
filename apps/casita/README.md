# Casita

Manifests for Casita: the API, notification service, UI, Cloudflare tunnel,
its PostgreSQL database, and the Strimzi-managed Kafka and Kafka Connect that
carry the outbox. Images are published from the `casita` repository and pinned
here by `sha-<commit>` tag. Applying changes is manual; there is no Git
reconciliation controller.

Run the commands below from the repository root on the homelab server, where
`kubectl` and the Infisical machine identity in `~/.config/infisical/credentials`
are configured.

## Secrets

All secrets come from the Infisical project
`1239898e-9537-423b-a106-50ddca4bb1a1`, environment `prod`. Each
`scripts/apply-*-secret` script renders a `*.yaml.tpl` template and applies it;
values stay out of this repository. After changing a value in Infisical, rerun
the matching script and restart the Deployment that reads it (environment
variables are only read at startup).

| Infisical folder | Kubernetes Secret | Script |
| --- | --- | --- |
| `/api` | `api-config` | `scripts/apply-api-secret` |
| `/notifications` | `notifications-config` | `scripts/apply-notifications-secret` |
| `/postgres` (`POSTGRES_PASSWORD`) | `casita-app-credentials` | `scripts/apply-casita-postgres-credentials` |
| `/postgres` (`DEBEZIUM_PASSWORD`) | `casita-debezium-credentials` | `scripts/apply-casita-debezium-credentials` |
| `/postgres` | `postgres-config` (referenced by the import's `externalClusters` entry) | `scripts/apply-postgres-secret` |
| `/cloudflared` | `cloudflared-config` | `scripts/apply-cloudflared-secret` |
| `/ghcr` | `ghcr-pull` | `scripts/apply-ghcr-secret` |

## Database

The database is a CloudNativePG `Cluster`, `casita-db`
(`postgres-cluster.yaml`), with one instance and a 10 GiB PVC on
`local-path-retain`. The operator is shared with Immich; see
`apps/immich/README.md` for installing it.

It holds two databases, declared as CNPG `Database` resources
(`postgres-databases.yaml`):

- `casita`, used by the API.
- `notifications`, used by the notification service.

Both are owned by the `casita_app` role, declared under `managed.roles` with its
password from the `casita-app-credentials` Secret. CNPG watches that Secret
(`cnpg.io/reload`); after rotating the password in Infisical, rerun
`scripts/apply-casita-postgres-credentials`, update the password inside
`DATABASE_URL` in `/api` and `/notifications`, rerun their scripts, and restart
both Deployments. Each service runs its own schema migrations on startup.

The services connect through the `casita-db-rw` Service:

```text
postgres://casita_app:<password>@casita-db-rw:5432/<database>?sslmode=require
```

CNPG also creates `casita-db-app` (a default application Secret) and the
`casita-db-r`/`casita-db-ro` Services; Casita does not use them.

To open `psql` as the superuser:

```sh
kubectl exec -it -n casita casita-db-1 -c postgres -- psql -U postgres -d casita
```

Backups are not configured. The `Retain` policy keeps volume data after PVC
deletion; it does not provide a backup.

### Initial import

`casita-db` was created on 2026-12-06 by a one-shot `monolith` import from the
previous plain `postgres` Deployment. CNPG only runs the `bootstrap` section
when the cluster is first created; it is kept in the manifest as a record and
has no effect afterwards. `casita_app` was that instance's superuser, and CNPG
does not import superuser roles, so `postInitSQL` creates the role before the
restore assigns ownership.


## Kafka and Debezium

The API writes schedule changes to its `outbox` table. Debezium, running in
Kafka Connect, reads new rows from the WAL and publishes them to the Kafka
topic `casita.calendar_event`; the notification service consumes them. The
message contract and the Go side are described in the `casita` repository,
`plans/outbox-reader-debezium-kafka.md`.

Everything Kafka-related is managed by the Strimzi operator (`apps/strimzi/`),
which watches this namespace:

- `kafka.yaml`: `Kafka` cluster `casita` (4.3.2) with one `KafkaNodePool` node
  that is both KRaft controller and broker, 2 GiB PVC on `local-path-retain`.
  Plaintext listener without authentication, cluster-internal only. Clients
  connect to `casita-kafka-bootstrap:9092`. The entity operator runs only the
  Topic Operator.
- `kafka-topics.yaml`: `KafkaTopic` `casita.calendar_event` (3 partitions,
  7-day retention).
- `kafka-connect.yaml`:
  - `KafkaConnect` `casita` (pod `casita-connect-0`) running
    `ghcr.io/boagliofranco/casita-kafka-connect`, built from
    `kafka-connect/` in the casita repository by its publish workflow. Bump
    its `sha-` tag with the other images when the Dockerfile changes.
  - `KafkaConnector` `casita-outbox`. Its settings mirror the casita repo's
    `debezium/casita-outbox-connector.json`; change both together.
  - A `Role` that lets Connect read only `casita-debezium-credentials`, which
    the connector references as `${secrets:...}`.
- `postgres-publication.yaml`: publication `casita_outbox` on `public.outbox`
  in `casita`.
- `postgres-cluster.yaml`: the `debezium` role (`LOGIN`, `REPLICATION`, no
  table privileges) and `max_slot_wal_keep_size: 1GB`.

Everything is sized for near-zero traffic. Measured: Kafka about 480 MiB,
Connect about 500 MiB, Topic Operator about 160 MiB, and the Strimzi operator
about 250 MiB.

Apply order:

1. `scripts/apply-casita-debezium-credentials`
2. `postgres-cluster.yaml`
3. the Strimzi operator (`apps/strimzi/README.md`)
4. `kafka.yaml`
5. `kafka-topics.yaml`
6. `postgres-publication.yaml` (needs the `outbox` table from API migration 004)
7. `kafka-connect.yaml`

To check the state:

```sh
kubectl get kafka,kafkanodepool,kafkatopic,kafkaconnect,kafkaconnector -n casita
kubectl get kafkaconnector casita-outbox -n casita \
  -o jsonpath='{.status.connectorStatus.connector.state} {.status.connectorStatus.tasks[*].state}'
```

To read the topic:

```sh
kubectl exec -it -n casita casita-dual-0 -- /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server localhost:9092 --topic casita.calendar_event \
  --from-beginning --formatter-property print.key=true \
  --formatter-property print.headers=true
```

To check the replication slot (`active` should be `t` and the lag small; a
heartbeat every minute keeps it moving):

```sh
kubectl exec -n casita casita-db-1 -c postgres -- psql -U postgres -d casita -c \
  "SELECT slot_name, active, wal_status,
          pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)) AS lag
   FROM pg_replication_slots"
```

If the connector is down long enough for 1 GB of WAL to accumulate, Postgres
invalidates the slot (`wal_status` = `lost`) instead of filling the disk, and
the connector task fails. To recover:

1. Delete the `KafkaConnector`.
2. Drop the slot: `SELECT pg_drop_replication_slot('casita_outbox')`.
3. Reset the connector's stored offsets. Recreate it with
   `spec.state: stopped`, then use Strimzi's offset management (the
   `strimzi.io/connector-offsets: reset` annotation), or delete and recreate
   the `casita-connect-offsets` topic.
4. Apply it again with the connector running.

Changes made in between are not published; the next change to an event sends
its full state.
