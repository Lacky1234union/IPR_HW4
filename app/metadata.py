import json
from urllib.request import Request, urlopen


def iam_token():
    url = "http://169.254.169.254/computeMetadata/v1/instance/service-accounts/default/token"
    with urlopen(Request(url, headers={"Metadata-Flavor": "Google"}), timeout=3) as reply:
        return json.load(reply)["access_token"]
