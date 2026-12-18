#!/usr/bin/env bash
# Crée les ressources AWS du contrat dans Floci. IDEMPOTENT : peut être relancé sans erreur.
# Exécuté par le service `init` (image amazon/aws-cli) avec AWS_ENDPOINT_URL=http://floci:4566.
set -euo pipefail

BUCKET_NAME="${BUCKET_NAME:-uploads}"
QUEUE_NAME="${QUEUE_NAME:-jobs}"
DLQ_NAME="${QUEUE_NAME}-dlq"
TABLE_NAME="${TABLE_NAME:-results}"

# En mode Swarm, les identifiants arrivent par Docker secrets (comme pour l'API et le worker)
[ -f /run/secrets/aws_access_key_id ] && AWS_ACCESS_KEY_ID="$(cat /run/secrets/aws_access_key_id)"
[ -f /run/secrets/aws_secret_access_key ] && AWS_SECRET_ACCESS_KEY="$(cat /run/secrets/aws_secret_access_key)"
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_PAGER=""

echo "==> Attente de Floci sur ${AWS_ENDPOINT_URL}"
for _ in $(seq 1 30); do
  aws s3api list-buckets >/dev/null 2>&1 && break
  sleep 2
done

# --- Bucket S3 : head-bucket réussit s'il existe déjà ---------------------------
if aws s3api head-bucket --bucket "$BUCKET_NAME" 2>/dev/null; then
  echo "==> Bucket $BUCKET_NAME déjà présent"
else
  echo "==> Création du bucket $BUCKET_NAME"
  aws s3api create-bucket --bucket "$BUCKET_NAME" >/dev/null
fi

# --- Dead-letter queue, puis son ARN -------------------------------------------
DLQ_URL="$(aws sqs get-queue-url --queue-name "$DLQ_NAME" --query QueueUrl --output text 2>/dev/null || true)"
if [ -z "$DLQ_URL" ]; then
  echo "==> Création de la DLQ $DLQ_NAME"
  aws sqs create-queue --queue-name "$DLQ_NAME" >/dev/null
  DLQ_URL="$(aws sqs get-queue-url --queue-name "$DLQ_NAME" --query QueueUrl --output text)"
fi
DLQ_ARN="$(aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names QueueArn \
  --query Attributes.QueueArn --output text)"

# --- Queue principale + RedrivePolicy --------------------------------------------
# create-queue n'est idempotent qu'avec des attributs identiques : on crée la queue nue,
# puis on applique TOUJOURS les attributs avec set-queue-attributes.
QUEUE_URL="$(aws sqs get-queue-url --queue-name "$QUEUE_NAME" --query QueueUrl --output text 2>/dev/null || true)"
if [ -z "$QUEUE_URL" ]; then
  echo "==> Création de la queue $QUEUE_NAME"
  aws sqs create-queue --queue-name "$QUEUE_NAME" >/dev/null
  QUEUE_URL="$(aws sqs get-queue-url --queue-name "$QUEUE_NAME" --query QueueUrl --output text)"
fi
echo "==> RedrivePolicy de $QUEUE_NAME vers $DLQ_NAME (maxReceiveCount=3)"
aws sqs set-queue-attributes \
  --queue-url "$QUEUE_URL" \
  --attributes "{\"RedrivePolicy\":\"{\\\"deadLetterTargetArn\\\":\\\"${DLQ_ARN}\\\",\\\"maxReceiveCount\\\":3}\"}"

# --- Table DynamoDB, attendue ACTIVE ---------------------------------------------
if aws dynamodb describe-table --table-name "$TABLE_NAME" >/dev/null 2>&1; then
  echo "==> Table $TABLE_NAME déjà présente"
else
  echo "==> Création de la table $TABLE_NAME (clé job_id, PAY_PER_REQUEST)"
  aws dynamodb create-table \
    --table-name "$TABLE_NAME" \
    --attribute-definitions AttributeName=job_id,AttributeType=S \
    --key-schema AttributeName=job_id,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST >/dev/null
fi
for _ in $(seq 1 30); do
  STATUS="$(aws dynamodb describe-table --table-name "$TABLE_NAME" --query Table.TableStatus --output text 2>/dev/null || true)"
  [ "$STATUS" = "ACTIVE" ] && break
  sleep 2
done

echo "==> Init terminée"
