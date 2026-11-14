# ─── 3D Shops · AI 3D (packages/three_d_service, packages/three_d_model_server) ───
# Photos on a product → self-hosted image-to-3D → optimized, validated GLB/USDZ written to
# products/{id}.model3dUrl. The app reaches it only through the model3d / productAi
# callables (functions/src/shops3d); every Cloud Run service here is IAM-only.
# Reuses: looks_containers (images), compute_jobs_dead_letter (poison messages).

variable "three_d_bucket" {
  description = "Firebase Storage bucket holding shops/ media and three_d/ assets"
  type        = string
  default     = "mpepe-2b4bd.appspot.com"
}

variable "three_d_image_tag" {
  description = "Image tag for the three_d_service and model server images"
  type        = string
  default     = "latest"
}

variable "functions_service_account" {
  description = "Service account the Cloud Functions run as (the only caller of ova3d-api)"
  type        = string
  default     = ""
}

variable "three_d_trellis_endpoint_id" {
  description = "Vertex AI endpoint id serving the TRELLIS image (deployed separately; empty = TripoSR only)"
  type        = string
  default     = ""
}

variable "three_d_daily_budget_usd" {
  description = "Kill switch: AI spend per day for 3D + listing help"
  type        = number
  default     = 50
}

locals {
  ova3d_registry = "${var.region}-docker.pkg.dev/${var.project_id}/oneova-looks-${var.environment}"
  ova3d_common_env = {
    OVA3D_ENV                = var.environment
    OVA3D_PROJECT_ID         = var.project_id
    OVA3D_REGION             = var.region
    OVA3D_REPOSITORY_BACKEND = "firestore"
    OVA3D_STORAGE_BACKEND    = "gcs"
    OVA3D_QUEUE_BACKEND      = "pubsub"
    OVA3D_SCANNER_BACKEND    = "clamd"
    OVA3D_RATE_LIMIT_BACKEND = "firestore"
    OVA3D_BUCKET             = var.three_d_bucket
    OVA3D_PROVIDERS_FILE     = "config/providers.yaml"
    OVA3D_PUBSUB_TOPIC_LIGHT = google_pubsub_topic.ova3d_light.name
    OVA3D_PUBSUB_TOPIC_HEAVY = google_pubsub_topic.ova3d_heavy.name
    OVA3D_PUSH_AUDIENCE      = "https://ova3d-worker"
    OVA3D_PUSH_SERVICE_ACCOUNT = google_service_account.ova3d_push.email
    OVA3D_DAILY_BUDGET_USD   = tostring(var.three_d_daily_budget_usd)
    OVA3D_TRELLIS_ENDPOINT_ID = var.three_d_trellis_endpoint_id
    OVA3D_TRIPOSR_URL        = google_cloud_run_v2_service.ova3d_triposr.uri
    OVA3D_MESHTOOLS_URL      = google_cloud_run_v2_service.ova3d_meshtools.uri
  }
}

# ─── Service accounts (least privilege) ─────────────────────────────────────────

resource "google_service_account" "ova3d_api" {
  project      = var.project_id
  account_id   = "ova3d-api-${var.environment}"
  display_name = "Oneova 3D API"
}

resource "google_service_account" "ova3d_worker" {
  project      = var.project_id
  account_id   = "ova3d-worker-${var.environment}"
  display_name = "Oneova 3D workers"
}

resource "google_service_account" "ova3d_push" {
  project      = var.project_id
  account_id   = "ova3d-push-${var.environment}"
  display_name = "Oneova 3D Pub/Sub push + scheduler"
}

resource "google_project_iam_member" "ova3d_roles" {
  for_each = {
    api_datastore      = ["roles/datastore.user", google_service_account.ova3d_api.email]
    api_pubsub         = ["roles/pubsub.publisher", google_service_account.ova3d_api.email]
    api_aiplatform     = ["roles/aiplatform.user", google_service_account.ova3d_api.email]
    worker_datastore   = ["roles/datastore.user", google_service_account.ova3d_worker.email]
    worker_pubsub      = ["roles/pubsub.publisher", google_service_account.ova3d_worker.email]
    worker_aiplatform  = ["roles/aiplatform.user", google_service_account.ova3d_worker.email]
  }
  project = var.project_id
  role    = each.value[0]
  member  = "serviceAccount:${each.value[1]}"
}

resource "google_storage_bucket_iam_member" "ova3d_bucket" {
  for_each = toset([google_service_account.ova3d_api.email, google_service_account.ova3d_worker.email])
  bucket   = var.three_d_bucket
  role     = "roles/storage.objectAdmin"
  member   = "serviceAccount:${each.value}"
}

# Signed preview URLs (IAM signBlob as itself, no key files).
resource "google_service_account_iam_member" "ova3d_api_sign_self" {
  service_account_id = google_service_account.ova3d_api.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.ova3d_api.email}"
}

# ─── Secrets (values added by an admin, never in git) ─────────────────────────

resource "google_secret_manager_secret" "ova3d" {
  for_each  = toset(["ova3d-ai-webhook-secret", "ova3d-metrics-token"])
  project   = var.project_id
  secret_id = each.key
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_iam_member" "ova3d" {
  for_each = {
    for pair in setproduct(
      ["ova3d-ai-webhook-secret", "ova3d-metrics-token", "OPENROUTER_API_KEY"],
      [google_service_account.ova3d_api.email, google_service_account.ova3d_worker.email],
    ) : "${pair[0]}|${pair[1]}" => pair
  }
  project   = var.project_id
  secret_id = each.value[0]
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${each.value[1]}"
  depends_on = [google_secret_manager_secret.ova3d]
}

# ─── Queues: one topic per worker pool + storage events ───────────────────────

resource "google_pubsub_topic" "ova3d_light" {
  project = var.project_id
  name    = "ova3d-light-${var.environment}"
  labels  = { environment = var.environment, system = "three-d" }
}

resource "google_pubsub_topic" "ova3d_heavy" {
  project = var.project_id
  name    = "ova3d-heavy-${var.environment}"
  labels  = { environment = var.environment, system = "three-d" }
}

resource "google_pubsub_topic" "ova3d_storage_events" {
  project = var.project_id
  name    = "ova3d-storage-events-${var.environment}"
  labels  = { environment = var.environment, system = "three-d" }
}

data "google_project" "this" {
  project_id = var.project_id
}

locals {
  pubsub_agent = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-pubsub.iam.gserviceaccount.com"
}

resource "google_service_account_iam_member" "ova3d_push_token" {
  service_account_id = google_service_account.ova3d_push.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.pubsub_agent
}

resource "google_pubsub_subscription" "ova3d" {
  for_each = {
    light   = { topic = google_pubsub_topic.ova3d_light.id, endpoint = "${google_cloud_run_v2_service.ova3d_worker_light.uri}/internal/v1/tasks/light", ack = 600 }
    heavy   = { topic = google_pubsub_topic.ova3d_heavy.id, endpoint = "${google_cloud_run_v2_service.ova3d_worker_heavy.uri}/internal/v1/tasks/heavy", ack = 600 }
    storage = { topic = google_pubsub_topic.ova3d_storage_events.id, endpoint = "${google_cloud_run_v2_service.ova3d_worker_light.uri}/api/v1/webhooks/storage", ack = 300 }
  }
  project                    = var.project_id
  name                       = "sub-ova3d-${each.key}-${var.environment}"
  topic                      = each.value.topic
  ack_deadline_seconds       = each.value.ack
  message_retention_duration = "259200s"

  push_config {
    push_endpoint = each.value.endpoint
    oidc_token {
      service_account_email = google_service_account.ova3d_push.email
      audience              = "https://ova3d-worker"
    }
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.compute_jobs_dead_letter.id
    max_delivery_attempts = 8
  }

  retry_policy {
    minimum_backoff = "10s"
    maximum_backoff = "600s"
  }
}

resource "google_pubsub_topic_iam_member" "ova3d_dead_letter_publisher" {
  project = var.project_id
  topic   = google_pubsub_topic.compute_jobs_dead_letter.name
  role    = "roles/pubsub.publisher"
  member  = local.pubsub_agent
}

resource "google_pubsub_subscription_iam_member" "ova3d_dead_letter_subscriber" {
  for_each     = google_pubsub_subscription.ova3d
  project      = var.project_id
  subscription = each.value.name
  role         = "roles/pubsub.subscriber"
  member       = local.pubsub_agent
}

# Scan product photos as soon as they land (they are the 3D generation input).
data "google_storage_project_service_account" "gcs" {
  project = var.project_id
}

resource "google_pubsub_topic_iam_member" "ova3d_gcs_publisher" {
  project = var.project_id
  topic   = google_pubsub_topic.ova3d_storage_events.name
  role    = "roles/pubsub.publisher"
  member  = "serviceAccount:${data.google_storage_project_service_account.gcs.email_address}"
}

resource "google_storage_notification" "ova3d_shop_media" {
  bucket             = var.three_d_bucket
  payload_format     = "JSON_API_V1"
  topic              = google_pubsub_topic.ova3d_storage_events.id
  event_types        = ["OBJECT_FINALIZE"]
  object_name_prefix = "shops/"
  depends_on         = [google_pubsub_topic_iam_member.ova3d_gcs_publisher]
}

# ─── Cloud Run: API (callables only), light + heavy workers ───────────────────

resource "google_cloud_run_v2_service" "ova3d_api" {
  provider = google-beta
  project  = var.project_id
  name     = "ova3d-api-${var.environment}"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_ALL" # reachable by Cloud Functions; IAM below admits only them
  # Fixed audience so the functions can mint tokens without knowing the URL in advance.
  custom_audiences = ["https://ova3d-api"]

  template {
    service_account                  = google_service_account.ova3d_api.email
    max_instance_request_concurrency = 80
    timeout                          = "60s"
    scaling {
      min_instance_count = 0
      max_instance_count = 50
    }

    containers {
      name  = "api"
      image = "${local.ova3d_registry}/three-d-api:${var.three_d_image_tag}"
      resources {
        limits = { cpu = "1", memory = "1Gi" }
      }
      dynamic "env" {
        for_each = merge(local.ova3d_common_env, {
          OVA3D_ROLE                    = "api"
          OVA3D_AUTH_BACKEND            = "gateway"
          OVA3D_GATEWAY_AUDIENCE        = "https://ova3d-api"
          OVA3D_GATEWAY_SERVICE_ACCOUNT = var.functions_service_account
          OVA3D_SIGNING_SERVICE_ACCOUNT = google_service_account.ova3d_api.email
        })
        content {
          name  = env.key
          value = env.value
        }
      }
      env {
        name = "OPENROUTER_API_KEY"
        value_source {
          secret_key_ref {
            secret  = "OPENROUTER_API_KEY"
            version = "latest"
          }
        }
      }
      env {
        name = "OVA3D_METRICS_TOKEN"
        value_source {
          secret_key_ref {
            secret  = "ova3d-metrics-token"
            version = "latest"
          }
        }
      }
      startup_probe {
        http_get {
          path = "/healthz"
        }
      }
    }

    containers {
      name  = "clamav"
      image = "clamav/clamav:1.4"
      resources {
        limits = { cpu = "1", memory = "2Gi" }
      }
      startup_probe {
        tcp_socket {
          port = 3310
        }
        period_seconds    = 5
        failure_threshold = 60
      }
    }
  }

  depends_on = [google_project_service.required_services]
}

resource "google_cloud_run_v2_service_iam_member" "ova3d_api_functions" {
  count    = var.functions_service_account == "" ? 0 : 1
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.ova3d_api.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${var.functions_service_account}"
}

resource "google_cloud_run_v2_service" "ova3d_worker_light" {
  provider = google-beta
  project  = var.project_id
  name     = "ova3d-worker-light-${var.environment}"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_INTERNAL_ONLY"
  custom_audiences = ["https://ova3d-worker"] # Pub/Sub push + scheduler OIDC audience

  template {
    service_account                  = google_service_account.ova3d_worker.email
    max_instance_request_concurrency = 8
    timeout                          = "900s"
    scaling {
      min_instance_count = 0
      max_instance_count = 100
    }

    containers {
      name  = "worker"
      image = "${local.ova3d_registry}/three-d-api:${var.three_d_image_tag}"
      resources {
        limits = { cpu = "2", memory = "2Gi" }
      }
      dynamic "env" {
        for_each = merge(local.ova3d_common_env, {
          OVA3D_ROLE         = "worker"
          OVA3D_AUTH_BACKEND = "firebase"
        })
        content {
          name  = env.key
          value = env.value
        }
      }
      env {
        name = "OVA3D_AI_WEBHOOK_SECRET"
        value_source {
          secret_key_ref {
            secret  = "ova3d-ai-webhook-secret"
            version = "latest"
          }
        }
      }
      env {
        name = "OPENROUTER_API_KEY"
        value_source {
          secret_key_ref {
            secret  = "OPENROUTER_API_KEY"
            version = "latest"
          }
        }
      }
    }

    containers {
      name  = "clamav"
      image = "clamav/clamav:1.4"
      resources {
        limits = { cpu = "1", memory = "2Gi" }
      }
    }
  }

  depends_on = [google_project_service.required_services]
}

resource "google_cloud_run_v2_service" "ova3d_worker_heavy" {
  provider = google-beta
  project  = var.project_id
  name     = "ova3d-worker-heavy-${var.environment}"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_INTERNAL_ONLY"
  custom_audiences = ["https://ova3d-worker"]

  template {
    service_account                  = google_service_account.ova3d_worker.email
    max_instance_request_concurrency = 2
    timeout                          = "900s"
    scaling {
      min_instance_count = 0
      max_instance_count = 50
    }

    containers {
      name  = "worker"
      image = "${local.ova3d_registry}/three-d-heavy:${var.three_d_image_tag}"
      resources {
        limits = { cpu = "4", memory = "8Gi" }
      }
      dynamic "env" {
        for_each = merge(local.ova3d_common_env, {
          OVA3D_ROLE            = "worker"
          OVA3D_AUTH_BACKEND    = "firebase"
          OVA3D_AI_CALLBACK_URL = "${google_cloud_run_v2_service.ova3d_worker_light.uri}/api/v1/webhooks/ai"
        })
        content {
          name  = env.key
          value = env.value
        }
      }
      env {
        name = "OPENROUTER_API_KEY"
        value_source {
          secret_key_ref {
            secret  = "OPENROUTER_API_KEY"
            version = "latest"
          }
        }
      }
    }

    containers {
      name  = "clamav"
      image = "clamav/clamav:1.4"
      resources {
        limits = { cpu = "1", memory = "2Gi" }
      }
    }
  }

  depends_on = [google_project_service.required_services]
}

resource "google_cloud_run_v2_service_iam_member" "ova3d_push_invoker" {
  for_each = {
    light = google_cloud_run_v2_service.ova3d_worker_light.name
    heavy = google_cloud_run_v2_service.ova3d_worker_heavy.name
  }
  project  = var.project_id
  location = var.region
  name     = each.value
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.ova3d_push.email}"
}

# Re-queue async GPU tasks that never called back.
resource "google_cloud_scheduler_job" "ova3d_sweep" {
  project  = var.project_id
  region   = var.region
  name     = "ova3d-sweep-${var.environment}"
  schedule = "*/5 * * * *"

  http_target {
    http_method = "POST"
    uri         = "${google_cloud_run_v2_service.ova3d_worker_light.uri}/internal/v1/sweep"
    oidc_token {
      service_account_email = google_service_account.ova3d_push.email
      audience              = "https://ova3d-worker"
    }
  }
}

# ─── Self-hosted GPU model servers (Cloud Run L4, scale to zero) ──────────────
# TRELLIS runs as a Vertex AI endpoint (custom container) — see docs/shops3d/ai-3d/deployment.md.

resource "google_cloud_run_v2_service" "ova3d_triposr" {
  provider = google-beta
  project  = var.project_id
  name     = "ova3d-triposr-${var.environment}"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_INTERNAL_ONLY"

  template {
    service_account                  = google_service_account.ova3d_worker.email
    max_instance_request_concurrency = 1
    timeout                          = "600s"
    scaling {
      min_instance_count = 0
      max_instance_count = var.cloud_run_gpu_max_instances
    }
    node_selector = {
      "run.googleapis.com/accelerator" = "nvidia-l4"
    }
    containers {
      image = "${local.ova3d_registry}/three-d-model-triposr:${var.three_d_image_tag}"
      resources {
        limits = { cpu = "4", memory = "16Gi", "nvidia.com/gpu" = "1" }
      }
      env {
        name  = "OVA3D_ALLOWED_BUCKET"
        value = var.three_d_bucket
      }
    }
  }

  depends_on = [google_project_service.required_services, google_artifact_registry_repository.looks_containers]
}

resource "google_cloud_run_v2_service" "ova3d_meshtools" {
  provider = google-beta
  project  = var.project_id
  name     = "ova3d-meshtools-${var.environment}"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_INTERNAL_ONLY"

  template {
    service_account                  = google_service_account.ova3d_worker.email
    max_instance_request_concurrency = 1
    timeout                          = "600s"
    scaling {
      min_instance_count = 0
      max_instance_count = var.cloud_run_gpu_max_instances
    }
    node_selector = {
      "run.googleapis.com/accelerator" = "nvidia-l4"
    }
    containers {
      image = "${local.ova3d_registry}/three-d-meshtools:${var.three_d_image_tag}"
      resources {
        limits = { cpu = "4", memory = "16Gi", "nvidia.com/gpu" = "1" }
      }
      env {
        name  = "OVA3D_ALLOWED_BUCKET"
        value = var.three_d_bucket
      }
    }
  }

  depends_on = [google_project_service.required_services, google_artifact_registry_repository.looks_containers]
}

resource "google_cloud_run_v2_service_iam_member" "ova3d_gpu_invoker" {
  for_each = {
    triposr   = google_cloud_run_v2_service.ova3d_triposr.name
    meshtools = google_cloud_run_v2_service.ova3d_meshtools.name
  }
  project  = var.project_id
  location = var.region
  name     = each.value
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.ova3d_worker.email}"
}

output "ova3d_api_url" {
  description = "Set as OVA3D_SERVICE_URL in functions/.env.<project>"
  value       = google_cloud_run_v2_service.ova3d_api.uri
}
