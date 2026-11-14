"""Media inspection: magic-byte sniffing, image checks, hashing, video frame extraction."""

from __future__ import annotations

import asyncio
import hashlib
import io
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path

from ..domain.errors import InvalidInput, ProviderError
from ..ports import FrameExtractor

IMAGE_TYPES = {"image/jpeg", "image/png", "image/webp", "image/heic"}
VIDEO_TYPES = {"video/mp4", "video/quicktime", "video/webm"}


def sniff(data: bytes) -> str | None:
    """Return the real content type from magic bytes (never trust the client's header)."""
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    if data[4:8] == b"ftyp":
        brand = data[8:12]
        if brand in (b"heic", b"heix", b"mif1", b"msf1"):
            return "image/heic"
        if brand == b"qt  ":
            return "video/quicktime"
        return "video/mp4"
    if data[:4] == b"\x1aE\xdf\xa3":
        return "video/webm"
    if data[:4] == b"glTF":
        return "model/gltf-binary"
    return None


@dataclass(frozen=True)
class ImageFacts:
    width: int
    height: int
    sha256: str
    dhash: int


def inspect_image(data: bytes) -> ImageFacts:
    from PIL import Image, UnidentifiedImageError

    Image.MAX_IMAGE_PIXELS = 80_000_000  # decompression-bomb guard
    try:
        with Image.open(io.BytesIO(data)) as im:
            im.verify()
        with Image.open(io.BytesIO(data)) as im:
            width, height = im.size
            gray = im.convert("L").resize((9, 8))
            px = list(gray.tobytes())
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError) as e:
        raise InvalidInput(f"Unreadable or unsafe image: {e}") from e
    dhash = 0
    for row in range(8):
        for col in range(8):
            dhash = (dhash << 1) | (px[row * 9 + col] > px[row * 9 + col + 1])
    return ImageFacts(width, height, hashlib.sha256(data).hexdigest(), dhash)


def media_fingerprint(hashes: list[str]) -> str:
    """Order-independent fingerprint of a media set."""
    return hashlib.sha256("|".join(sorted(hashes)).encode()).hexdigest()


def thumbnail(data: bytes, size: int = 512) -> bytes:
    from PIL import Image

    with Image.open(io.BytesIO(data)) as im:
        im = im.convert("RGB")
        im.thumbnail((size, size))
        out = io.BytesIO()
        im.save(out, format="WEBP", quality=82)
        return out.getvalue()


class FfmpegFrameExtractor(FrameExtractor):
    """Samples evenly spaced, sharp frames from a short product video (ffmpeg in the worker image)."""

    def __init__(self, timeout_s: float = 120, max_duration_s: float = 90):
        self.timeout_s, self.max_duration_s = timeout_s, max_duration_s

    async def _probe_duration(self, path: Path) -> float:
        proc = await asyncio.create_subprocess_exec(
            "ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path),
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        out, _ = await asyncio.wait_for(proc.communicate(), 30)
        try:
            return float(out.decode().strip())
        except ValueError as e:
            raise InvalidInput("Could not read the video") from e

    async def extract(self, video: bytes, max_frames: int) -> list[bytes]:
        if not shutil.which("ffmpeg"):
            raise ProviderError("ffmpeg not installed in this worker", retryable=False)
        with tempfile.TemporaryDirectory(prefix="ova3d-v-") as tmp:
            src = Path(tmp) / "in.video"
            src.write_bytes(video)
            duration = await self._probe_duration(src)
            if duration <= 0 or duration > self.max_duration_s:
                raise InvalidInput(f"Video must be between 1 and {int(self.max_duration_s)} seconds")
            fps = max_frames / duration
            proc = await asyncio.create_subprocess_exec(
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(src),
                "-vf", f"fps={fps:.4f},scale='min(1600,iw)':-2", "-frames:v", str(max_frames),
                "-q:v", "3", str(Path(tmp) / "f%03d.jpg"),
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            _, err = await asyncio.wait_for(proc.communicate(), self.timeout_s)
            if proc.returncode != 0:
                raise InvalidInput(f"Could not decode video: {err.decode()[-200:]}")
            return [p.read_bytes() for p in sorted(Path(tmp).glob("f*.jpg"))]
