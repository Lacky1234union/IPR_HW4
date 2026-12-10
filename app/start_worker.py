import json
import os
import sys
from urllib.request import Request, urlopen

from metadata import iam_token


if __name__ == "__main__":
    url = f"https://payload.lockbox.api.cloud.yandex.net/lockbox/v1/secrets/{os.environ['SECRET_ID']}/payload"
    with urlopen(Request(url, headers={"Authorization": f"Bearer {iam_token()}"}), timeout=10) as reply:
        payload = json.load(reply)
    for entry in payload["entries"]:
        os.environ[entry["key"]] = entry["textValue"]

    worker = os.path.join(os.path.dirname(__file__), "worker.py")
    os.execv(sys.executable, [sys.executable, worker])
