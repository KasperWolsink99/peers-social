"""Platform-independent HTTP access. Mutations are never automatically retried."""
from __future__ import annotations

import base64
import time
from io import BytesIO
from typing import Any

from PIL import Image, ImageOps
import requests

POST_FRAME = (1200, 1500)
PROFILE_FRAME = (512, 512)


def center_crop(image: bytes, frame: tuple[int, int]) -> dict[str, float]:
    """Normalized centered fill crop matching the requested output frame."""
    with Image.open(BytesIO(image)) as source:
        oriented = ImageOps.exif_transpose(source)
        width, height = oriented.size
    aspect = frame[0] / frame[1]
    if width / height > aspect:
        crop_width, crop_height = height * aspect, height
    else:
        crop_width, crop_height = width, width / aspect
    return {
        "left": (width - crop_width) / 2 / width,
        "top": (height - crop_height) / 2 / height,
        "width": crop_width / width,
        "height": crop_height / height,
    }


class AppClient:
    def __init__(self, base_url: str, timeout: float = 30):
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.session = requests.Session()
        self.session.trust_env = False  # Local traffic must not use developer proxies.
        self.session.headers["Connection"] = "close"

    def close(self) -> None:
        self.session.close()

    def request(self, method: str, path: str, **kwargs: Any) -> requests.Response:
        kwargs.setdefault("timeout", self.timeout)
        return self.session.request(method, self.base_url + path, allow_redirects=False, **kwargs)

    @staticmethod
    def expect(response: requests.Response, status: int) -> Any:
        assert response.status_code == status, (
            f"{response.request.method} {response.url}: expected {status}, "
            f"got {response.status_code}: {response.text[:2000]}"
        )
        assert response.headers.get("Content-Type", "").split(";")[0] == "application/json"
        return response.json()

    def health(self) -> dict:
        return self.expect(self.request("GET", "/health"), 200)

    def create_profile(self, username: str = "alice", name: str = "Alice", **fields: Any) -> dict:
        if fields.get("imageBase64") is not None and "imageCrop" not in fields:
            image = base64.b64decode(fields["imageBase64"])
            fields = {**fields, "imageCrop": center_crop(image, PROFILE_FRAME)}
        response = self.request("POST", "/profile", json={"username": username, "name": name, **fields})
        return self.expect(response, 201)["profile"]

    def update_post_visibility(self, visibility: int) -> dict:
        response = self.request("POST", "/profile/visibility", json={"postVisibility": visibility})
        return self.expect(response, 200)["profile"]

    def get_profile(self) -> dict:
        return self.expect(self.request("GET", "/profile"), 200)["profile"]

    def create_post(self, description: str, image: bytes | list[bytes],
                    crops: list[dict[str, float]] | None = None) -> dict:
        images = [image] if isinstance(image, bytes) else image
        if crops is None:
            crops = [center_crop(data, POST_FRAME) for data in images]
        response = self.request("POST", "/posts", json={
            "description": description,
            "imagesBase64": [base64.b64encode(data).decode("ascii") for data in images],
            "imageCrops": crops,
        })
        return self.expect(response, 201)["post"]

    def create_post_at(self, description: str, image: bytes, timestamp: int,
                       crops: list[dict[str, float]] | None = None) -> dict:
        if crops is None:
            crops = [center_crop(image, POST_FRAME)]
        response = self.request("POST", "/test/posts", json={
            "description": description, "createdAt": timestamp,
            "imagesBase64": [base64.b64encode(image).decode("ascii")],
            "imageCrops": crops,
        })
        return self.expect(response, 201)["post"]

    def activity(self, action: str = "snapshot") -> dict:
        return self.expect(self.request("POST", "/test/activity", json={"action": action}), 200)

    def feed_window(self, action: str = "snapshot", batch_id: str | None = None) -> dict:
        fields = {"action": action}
        if batch_id is not None:
            fields["batchId"] = batch_id
        return self.expect(self.request("POST", "/test/feed", json=fields), 200)

    def get_feed(self) -> list[dict]:
        return self.expect(self.request("GET", "/feed"), 200)["posts"]

    def peers(self) -> dict:
        return self.expect(self.request("GET", "/peers"), 200)

    def connect(self, endpoint: str) -> None:
        self.expect(self.request("POST", "/peers/connect", json={"endpointId": endpoint}), 202)

    def respond(self, endpoint: str, accept: bool) -> None:
        self.expect(self.request("POST", "/peers/respond", json={"endpointId": endpoint, "accept": accept}), 202)

    def sync_events(self) -> list[dict]:
        return self.expect(self.request("GET", "/test/sync/events"), 200)

    def sync(self) -> None:
        self.expect(self.request("POST", "/sync", json={}), 202)


    def delete_post(self, post_id: str) -> None:
        self.expect(self.request("POST", "/posts/delete", json={"id": post_id}), 200)

    def add_comment(self, post_id: str, body: str) -> dict:
        return self.expect(self.request("POST", "/comments", json={"postId": post_id, "body": body}), 201)["comment"]

    def delete_comment(self, comment_id: str) -> None:
        self.expect(self.request("POST", "/comments/delete", json={"id": comment_id}), 200)

    def toggle_like(self, post_id: str, comment_id: str | None = None) -> None:
        target = {"id": post_id}
        if comment_id is not None:
            target["commentId"] = comment_id
        self.expect(self.request("POST", "/likes/toggle", json=target), 200)

    def storage(self) -> dict:
        return self.expect(self.request("GET", "/test/storage"), 200)

    def image_exists(self, image_hash: str) -> bool:
        return self.expect(self.request("POST", "/test/images", json={"hash": image_hash}), 200)["exists"]

    def inventory(self) -> dict:
        return self.expect(self.request("GET", "/test/sync/inventory"), 200)

    def export_bundle(self, recipient_id: str, inventory: dict | None = None) -> dict:
        return self.expect(self.request("POST", "/test/sync/export", json={
            "recipientId": recipient_id, "inventory": inventory,
        }), 200)

    def import_bundle(self, bundle: dict) -> None:
        self.expect(self.request("POST", "/test/sync/import", json=bundle), 200)


def wait_until(read, predicate, *, timeout: float = 15):
    """Poll observable state, never retry a mutation. Include last state on failure."""
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        last = read()
        if predicate(last):
            return last
        time.sleep(min(0.05, max(0, deadline - time.monotonic())))
    raise AssertionError(f"State did not converge within {timeout}s; last observation: {last!r}")
