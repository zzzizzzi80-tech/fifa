"""Authenticated, manifest-verified update launcher for the private repository."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

REPO = "zzzizzzi80-tech/fifa"
BASE = Path(__file__).resolve().parent
MANIFEST = "private_version.json"
MANAGED = {"alert.py", "idle_input.py", "updater.py", "README.txt"}
MAX_FILE = 500_000


def gh_executable():
    candidates = [shutil.which("gh"), str(Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "GitHub CLI" / "gh.exe"),
                  str(Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Links" / "gh.exe")]
    return next((p for p in candidates if p and Path(p).is_file()), None)


def gh_environment():
    env = os.environ.copy()
    for k in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"):
        env.pop(k, None)
    env["GH_NO_UPDATE_NOTIFIER"] = "1"
    env["GH_PROMPT_DISABLED"] = "1"
    return env


def api(gh, endpoint):
    # gh uses its own credential storage; the updater never reads or prints tokens.
    result = subprocess.run([gh, "api", "--hostname", "github.com", "--method", "GET", endpoint],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20,
                            check=True, env=gh_environment())
    if len(result.stdout) > 3_000_000:
        raise ValueError("응답 크기 초과")
    return json.loads(result.stdout)


def verify_private(gh):
    repo = api(gh, f"repos/{REPO}")
    if repo.get("private") is not True or repo.get("full_name", "").casefold() != REPO.casefold():
        raise RuntimeError("비공개 저장소를 확인하지 못했습니다.")


def read_remote(gh, name, commit):
    if name not in MANAGED | {MANIFEST}:
        raise ValueError("허용되지 않은 파일")
    info = api(gh, f"repos/{REPO}/contents/{name}?ref={commit}")
    if info.get("type") != "file" or info.get("path") != name or info.get("encoding") != "base64":
        raise ValueError("파일 응답 형식 오류")
    data = base64.b64decode("".join(info["content"].split()), validate=True)
    if len(data) != info.get("size") or len(data) > MAX_FILE:
        raise ValueError("파일 크기 오류")
    return data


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


def install_if_new(gh, base, ask):
    verify_private(gh)
    ref = api(gh, f"repos/{REPO}/git/ref/heads/main")
    commit = ref["object"]["sha"]
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("커밋 정보 오류")
    raw = read_remote(gh, MANIFEST, commit)
    remote = parse_manifest(raw)
    local = current_manifest(base)
    comparison = (version_tuple(remote["version"]), version_tuple(local["version"]))
    if comparison[0] < comparison[1]:
        return "현재 버전이 더 최신입니다."
    if comparison[0] == comparison[1] and check_integrity(base, remote):
        return "최신 버전입니다."
    if not ask(remote["version"]):
        return "업데이트를 건너뛰었습니다."
    payloads = {name: read_remote(gh, name, commit) for name in sorted(MANAGED)}
    apply_package(base, raw, payloads)
    return f"v{remote['version']} 업데이트 완료"


def login():
    gh = gh_executable()
    if not gh:
        print("GitHub CLI(gh) is required for private updates.")
        if input("Install official GitHub CLI with winget? (Y/N): ").strip().lower() != "y":
            return 1
        try:
            subprocess.run(["winget", "install", "--id", "GitHub.cli", "--exact", "--source", "winget"], check=True)
        except (OSError, subprocess.CalledProcessError):
            print("Install from https://cli.github.com/ and run FIRST_LOGIN.bat again.")
            return 1
        gh = gh_executable()
        if not gh:
            print("Please open FIRST_LOGIN.bat again after installation.")
            return 1
    env = gh_environment()
    env.pop("GH_PROMPT_DISABLED", None)
    # Reuse the existing login if it can already read the private repository.
    try:
        verify_private(gh)
        print("Private repository authentication verified.")
        return 0
    except Exception:
        pass
    result = subprocess.run([gh, "auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web"],
                            env=env)
    if result.returncode:
        print("GitHub login was not completed.")
        return 1
    try:
        verify_private(gh)
        print("Private repository authentication verified.")
        return 0
    except Exception:
        print("The signed-in GitHub account cannot access the private repository.")
        return 1


def launch():
    import tkinter as tk
    from tkinter import messagebox
    root = tk.Tk()
    root.withdraw()
    try:
        gh = gh_executable()
        if not gh:
            messagebox.showinfo("비공개 업데이트", "최초 1회 FIRST_LOGIN.bat를 실행해 인증하세요. 기존 버전을 실행합니다.")
        else:
            status = install_if_new(gh, BASE, lambda v: messagebox.askyesno("FC온라인 업데이트", f"v{v} 버전으로 업데이트할까요?"))
            print(status)
    except Exception as e:
        # No subprocess output or credentials are displayed in the UI.
        messagebox.showwarning("업데이트 확인 실패", "비공개 저장소 인증 또는 연결을 확인하세요.\nFIRST_LOGIN.bat로 다시 인증할 수 있습니다.\n기존 버전을 실행합니다.")
        print("Update check failed:", type(e).__name__)
    finally:
        root.destroy()
    return subprocess.call([sys.executable, str(BASE / "alert.py")], cwd=str(BASE))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--login", action="store_true")
    args = parser.parse_args()
    sys.exit(login() if args.login else launch())
