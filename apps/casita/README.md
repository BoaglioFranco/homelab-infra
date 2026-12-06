# Casita

Manifests for Casita: the API, notification service, UI, Cloudflare tunnel, and
its PostgreSQL database. Images are published from the `casita` repository and
pinned here by `sha-<commit>` tag. Applying changes is manual; there is no Git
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
