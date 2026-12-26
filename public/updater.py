"""Anonymous HTTPS updater for the public FC Online Alert repository."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
from urllib.request import Request, urlopen

REPO = "zzzizzzi80-tech/fifa"
BASE = Path(__file__).resolve().parent
MANIFEST = "public_version.json"
MANAGED = {"alert.py", "idle_input.py", "updater.py", "README.txt"}
MAX_FILE = 500_000


def read_https(url, limit):
    req = Request(url, headers={"User-Agent": "FCOnlineDiscordAlert", "Accept": "application/json" if "api.github.com/" in url else "*/*"})
    with urlopen(req, timeout=12) as res:
        if res.geturl() != url:
            raise ValueError("예상하지 못한 다운로드 주소")
        data = res.read(limit + 1)
        if len(data) > limit:
            raise ValueError("다운로드 크기 초과")
        return data


def current_commit():
    url = f"https://api.github.com/repos/{REPO}/git/ref/heads/main"
    data = json.loads(read_https(url, 100_000))
    commit = data["object"]["sha"]
    if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("커밋 정보 오류")
    return commit


def read_remote(name, commit):
    if name not in MANAGED | {MANIFEST} or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("허용되지 않은 파일 또는 커밋")
    return read_https(f"https://raw.githubusercontent.com/{REPO}/{commit}/public/{name}", MAX_FILE)


def version_tuple(version):
    if not isinstance(version, str) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError("버전 형식 오류")
    return tuple(map(int, version.split(".")))


def parse_manifest(raw):
    obj = json.loads(raw)
    version_tuple(obj["version"])
    files = obj["files"]
    if not isinstance(files, dict) or set(files) != MANAGED:
        raise ValueError("파일 목록 오류")
    if not all(isinstance(h, str) and re.fullmatch(r"[0-9a-f]{64}", h) for h in files.values()):
        raise ValueError("파일 검증 정보 오류")
    return obj


def current_manifest(base):
    try:
        return parse_manifest((base / MANIFEST).read_bytes())
    except (OSError, ValueError, KeyError, TypeError):
        return {"version": "0.0.0", "files": {}}


def check_integrity(base, manifest):
    for name, digest in manifest["files"].items():
        try:
            if hashlib.sha256((base / name).read_bytes()).hexdigest() != digest:
                return False
        except OSError:
            return False
    return set(manifest["files"]) == MANAGED


def apply_package(base, remote_manifest_bytes, payloads):
    manifest = parse_manifest(remote_manifest_bytes)
    if set(payloads) != MANAGED:
        raise ValueError("필수 파일 누락")
    for name, data in payloads.items():
        if hashlib.sha256(data).hexdigest() != manifest["files"][name]:
            raise ValueError("해시 불일치: " + name)
        if name.endswith(".py"):
            compile(data, name, "exec")
    # Stage all validated files first. If replacement fails, restore the backups.
    with tempfile.TemporaryDirectory(prefix=".fc-update-", dir=base) as temp:
        stage = Path(temp)
        new = stage / "new"; old = stage / "old"
        new.mkdir(); old.mkdir()
        entries = {**payloads, MANIFEST: remote_manifest_bytes}
        for name, data in entries.items():
            (new / name).write_bytes(data)
            if (base / name).exists():
                shutil.copy2(base / name, old / name)
        replaced = []
        try:
            for name in entries:
                os.replace(new / name, base / name)
                replaced.append(name)
        except OSError:
            for name in reversed(replaced):
                if (old / name).exists():
                    os.replace(old / name, base / name)
                else:
                    (base / name).unlink(missing_ok=True)
            raise


def check_for_update(base):
    """Return a pinned candidate or None without changing the installation."""
    commit = current_commit()
    raw = read_remote(MANIFEST, commit)
    remote = parse_manifest(raw)
    local = current_manifest(base)
    rv, lv = version_tuple(remote["version"]), version_tuple(local["version"])
    if rv < lv or (rv == lv and check_integrity(base, remote)):
        return None
    return commit, raw, remote["version"]


def install_candidate(base, candidate):
    """Download all files at the checked commit, then install as a transaction."""
    commit, raw, version = candidate
    remote = parse_manifest(raw)
    if remote["version"] != version:
        raise ValueError("버전 불일치")
    local = current_manifest(base)
    if version_tuple(version) < version_tuple(local["version"]):
        return "현재 버전이 더 최신입니다."
    if version_tuple(version) == version_tuple(local["version"]) and check_integrity(base, remote):
        return "최신 버전입니다."
    payloads = {name: read_remote(name, commit) for name in sorted(MANAGED)}
    apply_package(base, raw, payloads)
    return f"v{version} 업데이트 완료"


def install_if_new(base, ask=lambda version: True):
    candidate = check_for_update(base)
    if candidate is None:
        return "최신 버전입니다."
    if not ask(candidate[2]):
        return "업데이트를 건너뛰었습니다."
    return install_candidate(base, candidate)
