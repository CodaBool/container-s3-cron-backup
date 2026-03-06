#!/usr/bin/env sh
set -e

. /home/backup/.env

NAME=${BACKUP_NAME:-backup}
KEEP_LAST=${KEEP_LAST:-7}
FILE_NAME="/tmp/${NAME}-$(date "+%Y-%m-%d_%H-%M-%S").tar.gz"

if [ -z "${TARGET}" ]; then
  echo "TARGET env var is not set so we use the default value (/data)"
  TARGET=/data
fi

# default chunk size is 8Mb, increase for better R2 class A pricing
aws configure set default.s3.multipart_chunksize 1GB
aws configure set default.s3.multipart_threshold 1GB

echo -e "archiving folders: ${TARGET}\n"
tar -zcf "${FILE_NAME}" ${TARGET} \
  --ignore-failed-read \
  --checkpoint=800000 \
  --checkpoint-action="echo=%T"

echo -e "\nuploading to R2 [${FILE_NAME}]"

aws s3 --endpoint-url ${R2_BUCKET_URL} cp "${FILE_NAME}" "s3://${BUCKET}"

echo "removing local archive"
rm "${FILE_NAME}"
echo "done"

if [ -n "${WEBHOOK_URL}" ]; then
  echo "notifying webhook"
  curl -m 10 --retry 5 "${WEBHOOK_URL}"
fi

echo "checking existing backups..."
BACKUP_OBJECTS="$(
  aws s3 --endpoint-url ${R2_BUCKET_URL} ls s3://${BUCKET} |
    awk '{print $4}' |
    grep -v '^$' |
    sort
)"

OBJECT_COUNT="$(printf "%s\n" "$BACKUP_OBJECTS" | grep -c '.*' || true)"


if [ "$OBJECT_COUNT" -gt "$KEEP_LAST" ]; then
  NUM_TO_DELETE=$((OBJECT_COUNT - KEEP_LAST))
  echo "too many backups ($OBJECT_COUNT), deleting $NUM_TO_DELETE oldest..."

  printf "%s\n" "$BACKUP_OBJECTS" | head -n "$NUM_TO_DELETE" | while read -r obj; do
    [ -z "$obj" ] && continue
    echo "deleting $obj"
    aws s3 --endpoint-url ${R2_BUCKET_URL} rm "${R2_BUCKET_URL}/backup/${obj}"
  done
else
  echo "backup count ($OBJECT_COUNT) is within limit"
fi
