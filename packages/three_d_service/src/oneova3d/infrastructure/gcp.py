"""Google Cloud adapters: Cloud Storage, Pub/Sub, Firebase Auth, FCM notifications."""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import timedelta
from typing import Any

from ..domain.errors import NotFound, PermissionDenied, Unauthenticated
from ..domain.models import Principal, Role, WorkerPool
from ..observability import metrics
from ..ports import BlobInfo, BlobStorage, JobQueue, Notifier, TaskMessage, TokenVerifier

log = logging.getLogger(__name__)


class GcsBlobStorage(BlobStorage):
    """Firebase Storage *is* a GCS bucket, so seller uploads and generated assets share one bucket,
    separated by prefix and protected by storage.rules (client) + IAM (server).
    Uniform bucket-level access, CMEK optional, public access prevention enforced."""

    def __init__(self, bucket: str, project: str | None, signing_service_account: str | None = None):
        from google.cloud import storage

        self.client = storage.Client(project=project)
        self.bucket = self.client.bucket(bucket)
        self.bucket_name = bucket
        self.signing_sa = signing_service_account
        self._creds = None

    async def put(self, key: str, data: bytes, content_type: str, *, immutable: bool = False) -> BlobInfo:
        blob = self.bucket.blob(key)
        blob.cache_control = "public, max-age=31536000, immutable" if immutable else "private, max-age=0"
        await asyncio.to_thread(blob.upload_from_string, data, content_type=content_type)
        metrics.STORAGE_BYTES.labels(content_type.split("/")[-1]).inc(len(data))
        return BlobInfo(key, len(data), content_type, blob.md5_hash, str(blob.generation))

    async def get(self, key: str) -> bytes:
        from google.api_core.exceptions import NotFound as GNotFound

        try:
            return await asyncio.to_thread(self.bucket.blob(key).download_as_bytes)
        except GNotFound as e:
            raise NotFound(f"Blob {key} not found") from e

    async def stat(self, key: str) -> BlobInfo | None:
        blob = await asyncio.to_thread(self.bucket.get_blob, key)
        if blob is None:
            return None
        return BlobInfo(key, int(blob.size or 0), blob.content_type or "application/octet-stream", blob.md5_hash,
                        str(blob.generation))

    async def delete(self, key: str) -> None:
        from google.api_core.exceptions import NotFound as GNotFound

        try:
            await asyncio.to_thread(self.bucket.blob(key).delete)
        except GNotFound:
            pass

    async def list(self, prefix: str) -> list[BlobInfo]:
        blobs = await asyncio.to_thread(lambda: list(self.client.list_blobs(self.bucket_name, prefix=prefix)))
        return [BlobInfo(b.name, int(b.size or 0), b.content_type or "", b.md5_hash) for b in blobs]

    def uri(self, key: str) -> str:
        return f"gs://{self.bucket_name}/{key}"

    async def public_url(self, key: str) -> str:
        """Firebase download-token URL, the format 3D Shops already stores in model3dUrl."""
        import uuid
        from urllib.parse import quote

        blob = await asyncio.to_thread(self.bucket.get_blob, key)
        if blob is None:
            raise NotFound(f"Blob {key} not found")
        meta = dict(blob.metadata or {})
        token = (meta.get("firebaseStorageDownloadTokens") or "").split(",")[0]
        if not token:
            token = uuid.uuid4().hex
            blob.metadata = {**meta, "firebaseStorageDownloadTokens": token}
            await asyncio.to_thread(blob.patch)
        return (f"https://firebasestorage.googleapis.com/v0/b/{self.bucket_name}/o/{quote(key, safe='')}"
                f"?alt=media&token={token}")

    async def signed_url(self, key: str, ttl_s: int, *, method: str = "GET") -> str:
        import google.auth
        import google.auth.transport.requests

        if self._creds is None:
            self._creds, _ = google.auth.default()
        if not self._creds.valid:
            await asyncio.to_thread(self._creds.refresh, google.auth.transport.requests.Request())
        sa = self.signing_sa or getattr(self._creds, "service_account_email", None)
        return await asyncio.to_thread(
            self.bucket.blob(key).generate_signed_url,
            version="v4", expiration=timedelta(seconds=ttl_s), method=method,
            service_account_email=sa, access_token=self._creds.token,  # IAM signBlob on Cloud Run
        )


class PubSubQueue(JobQueue):
    """One topic per worker pool; each topic has a push subscription to its own Cloud Run worker,
    a retry policy with exponential backoff and a dead-letter topic."""

    def __init__(self, project: str, topics: dict[WorkerPool, str]):
        from google.cloud import pubsub_v1

        self.publisher = pubsub_v1.PublisherClient()
        self.paths = {pool: self.publisher.topic_path(project, t) for pool, t in topics.items()}

    async def publish(self, pool: WorkerPool, message: TaskMessage) -> None:
        data = json.dumps({"job_id": message.job_id, "stage": message.stage, "attempt": message.attempt}).encode()
        future = self.publisher.publish(self.paths[pool], data, job_id=message.job_id, stage=message.stage)
        await asyncio.to_thread(future.result, 30)


def _ensure_firebase(project: str | None) -> Any:
    import firebase_admin

    try:
        return firebase_admin.get_app()
    except ValueError:
        return firebase_admin.initialize_app(options={"projectId": project} if project else None)


class FirebaseTokenVerifier(TokenVerifier):
    """Verifies Firebase ID tokens issued by the existing Oneova Authentication module.

    Roles come from custom claims set by the existing auth/admin tooling:
      role: "seller" | "admin"  or  roles: [...]   (everyone is at least a buyer)
    """

    def __init__(self, project: str | None):
        _ensure_firebase(project)

    async def verify(self, token: str) -> Principal:
        from firebase_admin import auth

        try:
            claims = await asyncio.to_thread(auth.verify_id_token, token, check_revoked=True)
        except auth.RevokedIdTokenError as e:
            raise Unauthenticated("Session revoked") from e
        except (auth.InvalidIdTokenError, auth.ExpiredIdTokenError, ValueError) as e:
            raise Unauthenticated("Invalid or expired token") from e
        except auth.UserDisabledError as e:
            raise PermissionDenied("Account disabled") from e
        roles = {Role.BUYER}
        raw = claims.get("roles") or ([claims["role"]] if claims.get("role") else [])
        if claims.get("seller") is True:
            raw = [*raw, "seller"]
        for r in raw:
            if r in Role.__members__.values() and r != Role.SERVICE:
                roles.add(Role(r))
        return Principal(uid=claims["uid"], roles=frozenset(roles), email_verified=bool(claims.get("email_verified")))


class PubSubPushVerifier:
    """Verifies the OIDC token Pub/Sub attaches to push requests."""

    def __init__(self, audience: str, service_account: str | None):
        self.audience, self.service_account = audience, service_account

    async def verify(self, token: str) -> Principal:
        from google.auth.transport import requests
        from google.oauth2 import id_token

        try:
            claims = await asyncio.to_thread(id_token.verify_oauth2_token, token, requests.Request(), self.audience)
        except ValueError as e:
            raise Unauthenticated("Invalid push token") from e
        if self.service_account and claims.get("email") != self.service_account:
            raise PermissionDenied("Unexpected push identity")
        if not claims.get("email_verified"):
            raise PermissionDenied("Push identity not verified")
        return Principal(uid=claims["email"], roles=frozenset({Role.SERVICE}), email_verified=True)


class GatewayVerifier:
    """Requests forwarded by Oneova's callable functions (functions/src/shops3d/model3d.ts).

    The functions already ran requireAccount / limit / isAdmin; they call this service with a
    Google OIDC token for their service account and pass the caller in headers.
    """

    def __init__(self, audience: str, service_account: str):
        self.audience, self.service_account = audience, service_account

    async def verify(self, token: str, headers: Any) -> Principal:
        from google.auth.transport import requests
        from google.oauth2 import id_token

        try:
            claims = await asyncio.to_thread(id_token.verify_oauth2_token, token, requests.Request(), self.audience)
        except ValueError as e:
            raise Unauthenticated("Invalid gateway token") from e
        if claims.get("email") != self.service_account or not claims.get("email_verified"):
            raise PermissionDenied("Unexpected caller")
        return principal_from_gateway_headers(headers)


def principal_from_gateway_headers(headers: Any) -> Principal:
    import re

    uid = str(headers.get("x-oneova-uid") or "")
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", uid):
        raise Unauthenticated("Missing caller")
    roles = {Role.BUYER, Role.SELLER}  # on Oneova any signed-in account can run a shop
    if "admin" in str(headers.get("x-oneova-roles") or "").split(","):
        roles.add(Role.ADMIN)
    return Principal(uid=uid, roles=frozenset(roles), email_verified=True)


class FirebaseNotifier(Notifier):
    """Writes to the existing `notifications` collection; onNotificationCreated (functions/src/
    notifications.ts) applies the user's settings and sends the push. No direct FCM here."""

    def __init__(self, db: Any, project: str | None):
        self.db = db

    async def notify(self, user_id: str, title: str, message: str, data: dict[str, str]) -> None:
        from google.cloud import firestore

        await self.db.collection("notifications").add({
            "userId": user_id,
            "recipientId": user_id,
            "category": "system",
            "priority": "normal",
            "type": "system",
            "title": title[:80],
            "body": message[:200],
            "deepLink": data.get("deepLink", ""),
            "groupId": f"model3d_{data.get('productId', '')}",
            "payload": data,
            "isRead": False,
            "createdAt": firestore.SERVER_TIMESTAMP,
            "timestamp": firestore.SERVER_TIMESTAMP,
        })
