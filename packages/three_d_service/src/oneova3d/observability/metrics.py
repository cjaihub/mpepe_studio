"""Prometheus metrics. Scraped by Google Managed Prometheus (sidecar on Cloud Run).

GPU utilisation comes from the model server / Vertex endpoint metrics in Cloud
Monitoring; queue depth from Pub/Sub `num_undelivered_messages`. Both are on the
same dashboard (deploy/monitoring/dashboard.json).
"""

from prometheus_client import Counter, Gauge, Histogram

_DUR = (0.5, 1, 2.5, 5, 10, 30, 60, 120, 300, 600, 1200, 1800)

HTTP_LATENCY = Histogram(
    "ova3d_http_request_seconds", "API latency", ["method", "route", "status"],
    buckets=(0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10),
)
JOBS = Counter("ova3d_jobs_total", "Jobs finished", ["kind", "status"])
JOBS_CREATED = Counter("ova3d_jobs_started_total", "Jobs started", ["kind"])
JOB_DURATION = Histogram("ova3d_job_duration_seconds", "End-to-end job time", ["kind", "status"], buckets=_DUR)
STAGE_DURATION = Histogram("ova3d_stage_duration_seconds", "Pipeline stage time", ["stage", "outcome"],
                           buckets=_DUR)
GENERATION_COST = Histogram("ova3d_job_cost_usd", "Actual cost per job", ["kind"],
                            buckets=(0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2))
QUALITY_SCORE = Histogram("ova3d_quality_score", "Quality score of produced models", [],
                          buckets=(0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0))
PROVIDER_CALLS = Counter("ova3d_provider_calls_total", "AI provider calls", ["provider", "capability", "outcome"])
PROVIDER_LATENCY = Histogram("ova3d_provider_seconds", "AI provider latency", ["provider", "capability"],
                             buckets=_DUR)
PROVIDER_COST = Counter("ova3d_provider_cost_usd_total", "AI spend", ["provider", "capability"])
STORAGE_BYTES = Counter("ova3d_storage_bytes_written_total", "Bytes written to storage", ["kind"])
QUEUE_DEPTH = Gauge("ova3d_queue_depth", "Messages waiting (in-process queues only)", ["pool"])
COST_DECISIONS = Counter("ova3d_cost_decisions_total", "Smart Cost Engine outcomes", ["decision"])
