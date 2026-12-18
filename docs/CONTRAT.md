# 📜 Contrat d'interface — v1

> Source de vérité partagée par l'API, le worker, la plateforme et la CI.
> À remplir **ensemble** en séquence 0, puis à valider dans l'issue « Contrat d'interface v1 »
> (template `📜 Contrat d'interface`). Toute modification ultérieure passe par une PR relue
> par les rôles concernés.
>
> Validé par : API ☑ · Worker ☑ · Plateforme ☑ · CI & Ops ☐

## Ressources AWS (Floci)

| Élément | Valeur |
|---|---|
| Endpoint (dans le réseau Docker) | `http://floci:4566` |
| Région | `us-east-1` |
| Bucket S3 | `uploads` |
| Queue SQS | `jobs` |
| Dead-letter queue | `jobs-dlq`, `maxReceiveCount=3` (RedrivePolicy posée sur `jobs`) |
| Table DynamoDB | `results`, clé de partition `job_id` (type S), `PAY_PER_REQUEST` |
| Clé S3 d'un fichier | `<job_id>/<filename>` (`filename` passé par `secure_filename`) |

## Message SQS (JSON, publié par l'API)

```json
{
  "job_id": "uuid v4",
  "bucket": "uploads",
  "key": "<job_id>/<filename>",
  "submitted_at": "ISO 8601 UTC"
}
```

## Item DynamoDB (`results`)

| Attribut | Type | Écrit par | Remarque |
|---|---|---|---|
| `job_id` | S | API | clé de partition |
| `status` | S | API, Worker | `PENDING` → `DONE` ou `FAILED` |
| `filename` | S | API | nom du fichier sécurisé |
| `submitted_at` | S | API | ISO 8601 UTC |
| `processed_at` | S | Worker | ISO 8601 UTC |
| `lines` | N | Worker | nombre de lignes (`str.splitlines`) |
| `words` | N | Worker | nombre de mots (`str.split`) |
| `bytes` | N | Worker | taille en octets |
| `sha256` | S | Worker | empreinte SHA-256 hexadécimale |
| `error` | S | Worker | message d'erreur si `FAILED` |

## API HTTP (port 8000)

| Route | Requête | Réponses |
|---|---|---|
| `POST /upload` | multipart, champ `file`, 10 Mo max | `202 {"job_id": …}` · `400` champ manquant · `413` fichier > 10 Mo |
| `GET /status/<job_id>` | – | `200` item · `404` si inconnu |
| `GET /healthz` | – | `200 {"status": "ok", "version": …}` · `503` si Floci inaccessible |
| `GET /metrics` | – | `200` métriques Prometheus |

## Gestion des erreurs du worker

| Cas | Décision |
|---|---|
| Succès | item `DONE`, puis `delete_message` |
| Fichier S3 absent | item `FAILED` (+ `error`), puis `delete_message` |
| Message illisible | remise immédiate en queue (retry) ; après 3 réceptions, la RedrivePolicy l'envoie en DLQ |

## Métriques Prometheus

| Service | Port | Métriques |
|---|---|---|
| API | 8000 (`GET /metrics`) | `uploads_total`, `http_requests_total{route,code}`, `upload_bytes` |
| Worker | 9100 | `jobs_processed_total`, `jobs_failed_total`, `job_processing_seconds` |

## Configuration commune

| Variable | Défaut |
|---|---|
| `AWS_ENDPOINT_URL` | `http://floci:4566` |
| `AWS_DEFAULT_REGION` | `us-east-1` |
| `BUCKET_NAME` | `uploads` |
| `QUEUE_NAME` | `jobs` |
| `TABLE_NAME` | `results` |
| `METRICS_PORT` (worker) | `9100` |

**Secrets** : Docker secrets `aws_access_key_id` et `aws_secret_access_key`, lus dans
`/run/secrets/<nom>` (variable `SECRETS_DIR`), avec repli sur les variables d'environnement
en développement (valeurs factices `test`/`test`). En Swarm les secrets sont obligatoires ;
s'ils sont absents, le service démarre mais chaque appel AWS échoue (credentials manquants).
