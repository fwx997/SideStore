"""Advance the published host sequence; optional patch numbers never become permanent."""
from datetime import datetime, timedelta, timezone
import json
import os
import re
from urllib.parse import urlsplit, urlunsplit
from urllib.request import urlopen


def next_build_number(previous, day=None):
    match = re.fullmatch(r"(\d{8})\.(\d+)(?:\.\d+)?", previous)
    if not match:
        raise ValueError("The published combined build must contain a date and sequence")
    datetime.strptime(match[1], "%Y%m%d")
    today = day or datetime.now(timezone(timedelta(hours=8))).strftime("%Y%m%d")
    datetime.strptime(today, "%Y%m%d")
    return f"{max(today, match[1])}.{int(match[2]) + 1}"


def latest_catalog_build(catalog):
    apps = [app for app in catalog.get("apps", []) if app.get("bundleIdentifier") == "com.kdt.livecontainer"]
    if len(apps) != 1:
        raise ValueError("The update source must contain the combined host")
    builds = [apps[0].get("buildVersion")]
    builds += [version.get("buildVersion") for version in apps[0].get("versions", [])]
    valid = [build for build in builds if isinstance(build, str) and re.fullmatch(r"\d{8}\.\d+(?:\.\d+)?", build)]
    if not valid:
        raise ValueError("The update source contains no usable build number")
    return max(valid, key=lambda build: tuple(int(part) for part in build.split(".")))


def main():
    address = urlsplit(os.environ["COMBINED_UPDATE_URL"])
    if address.scheme != "https" or not address.hostname or address.username or address.password:
        raise ValueError("The combined update address must use HTTPS")
    source = urlunsplit((address.scheme, address.netloc, address.path.rsplit("/", 1)[0] + "/source.json", "", ""))
    with urlopen(source, timeout=30) as response:
        data = response.read(262145)
    if len(data) > 262144:
        raise ValueError("The update source is unexpectedly large")
    print(next_build_number(latest_catalog_build(json.loads(data))))


if __name__ == "__main__": main()
