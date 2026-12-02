#!/usr/bin/env bash
# One-time setup + redeploy for the reels HLS job. Safe to re-run.
#
# What it creates in our own Google Cloud project:
#   - gs://<project>-reels: a PUBLIC bucket that holds only the converted
#     reel chunks and posters (the original uploads stay in Firebase Storage).
#   - reels-worker service account with only what the job needs.
#   - the `reels-transcode` Cloud Run Job (FFmpeg, 4 vCPU / 4 GiB).
#   - permission for Cloud Functions to start the job and clean up the bucket.
#
# After this, deploy only the new functions and the rules:
#   firebase deploy --only functions:reelsHlsOnCreate,functions:reelsHlsOnDelete,firestore:rules
set -euo pipefail

PROJECT="${PROJECT:-mpepe-2b4bd}"
REGION="${REGION:-us-central1}"
JOB="${JOB:-reels-transcode}"
SOURCE_BUCKET="${SOURCE_BUCKET:-${PROJECT}.firebasestorage.app}"
REELS_BUCKET="${REELS_BUCKET:-${PROJECT}-reels}"
REELS_CDN_BASE="${REELS_CDN_BASE:-https://storage.googleapis.com/${REELS_BUCKET}}"
JOB_SA="reels-worker@${PROJECT}.iam.gserviceaccount.com"
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
# 2nd-gen Cloud Functions run as the default compute service account.
FN_SA="${FN_SA:-${PROJECT_NUMBER}-compute@developer.gserviceaccount.com}"

cd "$(dirname "$0")"
gcloud config set project "$PROJECT" >/dev/null

# 1. Public output bucket. Objects never change once written, so they are
#    served with a one-year cache header (set per object by the job).
gcloud storage buckets describe "gs://${REELS_BUCKET}" >/dev/null 2>&1 ||
  gcloud storage buckets create "gs://${REELS_BUCKET}" --location="$REGION" \
    --uniform-bucket-level-access
gcloud storage buckets add-iam-policy-binding "gs://${REELS_BUCKET}" \
  --member=allUsers --role=roles/storage.objectViewer >/dev/null

# 2. Job service account: read uploads, write chunks, update the post.
gcloud iam service-accounts describe "$JOB_SA" >/dev/null 2>&1 ||
  gcloud iam service-accounts create reels-worker --display-name="Reels HLS job"
gcloud storage buckets add-iam-policy-binding "gs://${SOURCE_BUCKET}" \
  --member="serviceAccount:${JOB_SA}" --role=roles/storage.objectViewer >/dev/null
gcloud storage buckets add-iam-policy-binding "gs://${REELS_BUCKET}" \
  --member="serviceAccount:${JOB_SA}" --role=roles/storage.objectAdmin >/dev/null
gcloud projects add-iam-policy-binding "$PROJECT" --member="serviceAccount:${JOB_SA}" \
  --role=roles/datastore.user --condition=None >/dev/null

# 3. Build and deploy the job. 4 vCPU / 4 GiB handles a 60 s reel in well under a minute.
gcloud run jobs deploy "$JOB" --source . --region "$REGION" \
  --service-account "$JOB_SA" --cpu 4 --memory 4Gi --task-timeout 15m --max-retries 1 \
  --set-env-vars "REELS_BUCKET=${REELS_BUCKET},REELS_CDN_BASE=${REELS_CDN_BASE}"

# 4. Cloud Functions may start the job (with per-run settings) and delete a
#    deleted post's chunks.
gcloud run jobs add-iam-policy-binding "$JOB" --region "$REGION" \
  --member="serviceAccount:${FN_SA}" --role=roles/run.developer >/dev/null
gcloud iam service-accounts add-iam-policy-binding "$JOB_SA" \
  --member="serviceAccount:${FN_SA}" --role=roles/iam.serviceAccountUser >/dev/null
gcloud storage buckets add-iam-policy-binding "gs://${REELS_BUCKET}" \
  --member="serviceAccount:${FN_SA}" --role=roles/storage.objectAdmin >/dev/null

echo "Reels job ready."
echo "Next: firebase deploy --only functions:reelsHlsOnCreate,functions:reelsHlsOnDelete,firestore:rules"
echo "Later (optional): put Cloud CDN in front of gs://${REELS_BUCKET} and re-run with"
echo "  REELS_CDN_BASE=https://<cdn domain>, and add that host to the app's reels_hls_hosts Remote Config key"
