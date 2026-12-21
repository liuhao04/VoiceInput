"""Look up the matching macOS build and grant the configured internal group access."""
import os
import sys
import time
from pathlib import Path

import jwt
import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry


def main():
    version, build, group, action = sys.argv[1:]
    now = int(time.time())
    token = jwt.encode(
        {"iat": now, "exp": now + 300, "iss": os.environ["NOTARIZE_API_ISSUER_ID"],
         "aud": "appstoreconnect-v1"},
        Path(os.environ["NOTARIZE_API_KEY_PATH"]).read_bytes(), algorithm="ES256",
        headers={"kid": os.environ["NOTARIZE_API_KEY_ID"]},
    )
    session = requests.Session()
    session.mount("https://", HTTPAdapter(max_retries=Retry(
        total=3, backoff_factor=1, status_forcelist=(429, 500, 502, 503, 504),
        allowed_methods={"GET"},
    )))
    session.headers["Authorization"] = f"Bearer {token}"
    base = "https://api.appstoreconnect.apple.com/v1/"

    def get(path, **params):
        r = session.get(base + path, params=params, timeout=30)
        r.raise_for_status()
        return r.json()["data"]

    app, = get("apps", **{"filter[bundleId]": "com.voiceinput.mac"})
    groups = get("apps/" + app["id"] + "/betaGroups", limit=200)
    if not any(g["id"] == group and g["attributes"]["isInternalGroup"] for g in groups):
        raise ValueError("Configured group is not an internal VoiceInput group")
    builds = get("builds", **{"filter[app]": app["id"], "filter[version]": build,
                              "filter[preReleaseVersion.version]": version,
                              "filter[preReleaseVersion.platform]": "MAC_OS"})
    if not builds:
        print("MISSING")
        return
    item, = builds
    state = item["attributes"]["processingState"]
    if state == "PROCESSING":
        print(state)
        return
    if state != "VALID" or item["attributes"]["expired"]:
        raise RuntimeError(f"Unusable TestFlight build ({state})")
    url = base + "betaGroups/" + group + "/builds?limit=200"
    while url:
        page = session.get(url, timeout=30)
        page.raise_for_status()
        result = page.json()
        if any(b["id"] == item["id"] for b in result["data"]):
            break
        url = result["links"].get("next")
    else:
        if action == "assign":
            r = session.post(base + "betaGroups/" + group + "/relationships/builds",
                             json={"data": [{"type": "builds", "id": item["id"]}]}, timeout=30)
            r.raise_for_status()
        print("PENDING_GROUP")
        return
    detail = get("builds/" + item["id"] + "/buildBetaDetail")["attributes"]["internalBuildState"]
    if detail in ("READY_FOR_BETA_TESTING", "IN_BETA_TESTING"):
        print("READY")
    else:
        raise RuntimeError(f"Internal TestFlight state: {detail}")


if __name__ == "__main__":
    main()
