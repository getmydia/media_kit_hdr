#!/usr/bin/env python3
"""Builds libmpv-source-<date>.tar.xz, the source of the Windows libmpv-2.dll.

That DLL is GPLv3 and comes from shinchiro/mpv-winbuild-cmake, whose recipe
tracks branch heads for most packages, so the recipe alone does not say what was
compiled. This script takes the pin from
packages/media_kit_hdr_libs_windows/windows/CMakeLists.txt and:

1. finds the workflow run that built the release, and the recipe commit it used;
2. configures the recipe and asks ninja which packages mpv depends on. The
   recipe's own `download` target leaves out some of them (curl, libsixel);
3. reads each git package's revision from the build logs. A run restores the
   source cache of an earlier run and logs what its `git fetch` moved, so the
   chain of cached runs gives the revision a package was left at. A package that
   had not moved within the logs still kept is at the commit a later run moved it
   from, or at its branch's present head if none has. The recipe never updates curl once it is cached, so its revision
   has to be worked out by hand and listed in REVISIONS below;
4. checks everything out, verifies tarball hashes, and packs one archive.

GitHub deletes workflow logs after 90 days and upstream keeps 30 releases, so
run it when bumping the pin, not later.

Needs cmake, ninja, meson, a C compiler, cargo, git, xz and an authenticated gh:

    nix shell nixpkgs#{cmake,ninja,meson,gcc,pkg-config,cargo,git,xz,gh} \\
      -c python3 tool/libmpv_source.py --work /some/empty/dir
"""

import argparse
import concurrent.futures
import hashlib
import io
import json
import pathlib
import re
import subprocess
import sys
import urllib.request
import zipfile

REPO = "shinchiro/mpv-winbuild-cmake"
JOB = "Building mpv (x86_64)"
ROOT = pathlib.Path(__file__).resolve().parent.parent
CMAKE = ROOT / "packages/media_kit_hdr_libs_windows/windows/CMakeLists.txt"

# Packages the recipe leaves out of its `update` step stay at whatever commit
# upstream's cache first cloned, which no log states. For those, per release:
# the revision, and how it was found. Compare string literals added and removed
# by the package's commits with the strings in libmpv-2.dll to narrow the range,
# then take the workflow runs in it. While upstream's cache is not reset the
# revision stays the same from one release to the next; check that the version
# string in the DLL (for curl, "8.22.0-DEV") still matches.
REVISIONS = {
    "20261204": {
        # Error strings removed by 26b9f3aa (2026-08-06 12:51 UTC) are absent
        # and one removed by 7f6a7566 (2026-08-07 07:20 UTC) is present. Both
        # workflow runs in between saw this commit as the head of master.
        "curl": "24ff74fa8db2dd84b2acd190a1bcc04b7d69e1e7",
    },
}

README = """\
Source of libmpv-2.dll, release {date}
======================================

This is the corresponding source (GPLv3, section 1) of the libmpv-2.dll in
{asset}
from https://github.com/{repo}/releases/tag/{date}

recipe/        the build scripts and patches, {repo}
               at {recipe}. Its README.md has the build steps.
packages/      the source of every package the build links, one directory each.
               Unpacked tarballs are kept as downloaded.
REVISIONS.tsv  where each package comes from, its exact revision, and how that
               revision was established:
                 log     named by the build's own log
                 recipe  fixed by the recipe
                 unmoved the branch did not move in the logs before the build;
                         this is where a later log or the branch itself has it
                 binary  inferred from strings in the DLL and the times of the
                         builds that could have fetched it

To build from these files, run ./prepare.sh once. It turns each directory in
packages/ into a git repository, because the recipe replaces any that is not one
with a fresh clone, and drops the pins to upstream history from the recipe. Then
configure it with

    cmake -G Ninja -S recipe -B build -DSINGLE_SOURCE_LOCATION=$PWD/packages \\
      -DTARGET_ARCH=x86_64-w64-mingw32 -DCOMPILER_TOOLCHAIN=clang \\
      -DCLANG_PACKAGES_LTO=ON

and follow recipe/README.md from there, but do not run `ninja update`, which
fetches newer sources. FFmpeg and mpv will report a different version string,
because it comes from the git history, which is not included. The Rust crates subrandr uses are in
packages/subrandr/vendor. The compiler and its runtime libraries (LLVM and
mingw-w64) are not included; recipe/toolchain names them and downloads them.
"""

PREPARE = r"""#!/usr/bin/env bash
# Makes the recipe build the sources in packages/ instead of cloning them again.
set -euo pipefail
cd "$(dirname "$0")"

for dir in packages/*/; do
  # A directory holding only a tarball is unpacked by the recipe itself. An
  # interrupted run leaves a repository without an upstream, so finish that one.
  if ! grep -q GIT_REPOSITORY "recipe/packages/$(basename "$dir").cmake"; then
    continue
  fi
  if [ -e "$dir/.git" ] && git -C "$dir" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    continue
  fi
  (
    cd "$dir"
    git init -q -b source
    git config user.name source
    git config user.email source@localhost
    git config core.autocrlf false
    git config gc.auto 0
    git add -A -f
    git commit -q --allow-empty --no-verify --no-gpg-sign -m "Source as built"
    # The recipe resets to the upstream branch after each package.
    git remote add origin . 2>/dev/null || true
    git fetch -q origin
    git branch -q --set-upstream-to=origin/source
  )
done

# These name commits of the original repositories.
sed -i '/^ *GIT_RESET /d' recipe/packages/*.cmake
# Not part of libmpv, and it looks up mpv's latest release while configuring.
sed -i '/^ *mpv-release$/d' recipe/packages/CMakeLists.txt
echo "Ready to configure."
"""


def run(*args, cwd=None, binary=False):
    done = subprocess.run(
        [str(a) for a in args], cwd=cwd, capture_output=True, text=not binary
    )
    if done.returncode:
        err = done.stderr if not binary else done.stderr.decode(errors="replace")
        raise RuntimeError(f"{' '.join(map(str, args))}\n{err.strip()}")
    return done.stdout if binary else done.stdout.strip()


def api(path):
    return json.loads(run("gh", "api", f"repos/{REPO}/{path}"))


def read_pin():
    name = re.search(r'set\(LIBMPV "([^"]+)"\)', CMAKE.read_text()).group(1)
    date, commit = re.fullmatch(
        r"mpv-dev-x86_64-(\d{8})-git-([0-9a-f]+)\.7z", name
    ).groups()
    return name, date, commit


def norm(url):
    return re.sub(r"(\.git)?/*$", "", url)


def job_log(run_id):
    """The x86_64 build log, or None once GitHub has deleted it."""
    try:
        data = run("gh", "api", f"repos/{REPO}/actions/runs/{run_id}/logs", binary=True)
    except RuntimeError as error:
        if "HTTP 410" in str(error) or "HTTP 404" in str(error):
            return None
        raise
    with zipfile.ZipFile(io.BytesIO(data)) as logs:
        for name in logs.namelist():
            if re.fullmatch(rf"\d+_{re.escape(JOB)}\.txt", name):
                return logs.read(name).decode(errors="replace")
    return None


def fetched(log):
    """{(repository, branch): (from, to)} for each branch the log saw move."""
    moved, repository = {}, None
    for line in log.splitlines():
        line = line.split(" ", 1)[-1]
        if line.startswith("From "):
            repository = norm(line[5:].strip())
        elif line.startswith("Removing "):
            repository = None
        elif repository:
            match = re.match(
                r"\s*\+?\s*([0-9a-f]+)\.{2,3}([0-9a-f]+)\s+(\S+)\s+->\s+origin/", line
            )
            if match:
                moved[repository, match.group(3)] = match.group(1, 2)
            # git names no commit for a branch it had not seen before.
            match = re.match(r"\s*\* \[new branch\]\s+(\S+)\s+->", line)
            if match:
                moved[repository, match.group(1)] = (None, None)
    return moved


def revisions_from_logs(run_id):
    """Walks the source cache back through the runs that filled it."""
    seen, runs = {}, []
    while run_id and run_id not in runs:
        log = job_log(run_id)
        if log is None:
            break
        runs.append(run_id)
        for key, (_, sha) in fetched(log).items():
            seen.setdefault(key, sha)  # the newest run wins
        cache = re.search(r"Cache restored from key: \S*-repository-(\d+)", log)
        run_id = cache.group(1) if cache else None
    oldest = api(f"actions/runs/{runs[-1]}")["created_at"]
    print(f"read {len(runs)} build logs, back to {oldest}")
    return seen, oldest


def moves_after(run_id, started):
    """Where each branch stood before the first later run that moved it."""
    path = "actions/workflows/mpv_clang.yml/runs?per_page=100&created=>=" + started
    listing = api(path)
    if listing["total_count"] > 100:
        sys.exit("more than 100 runs since the build; page through them")
    runs = sorted(
        (r for r in listing["workflow_runs"] if r["status"] == "completed"),
        key=lambda r: r["created_at"],
    )
    ids = [r["id"] for r in runs if r["id"] != int(run_id)]
    seen = {}
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        for log in pool.map(job_log, ids):
            for key, (sha, _) in fetched(log or "").items():
                seen.setdefault(key, sha)  # the oldest run wins
    print(f"read {len(ids)} later runs")
    return seen


def configure(work, commit):
    recipe = work / "recipe-build"
    run("git", "clone", "-q", f"https://github.com/{REPO}.git", recipe)
    run("git", "checkout", "-q", commit, cwd=recipe)
    # Neither is a dependency of mpv, and mpv-release needs /bin/bash and the
    # network at configure time.
    lists = recipe / "packages/CMakeLists.txt"
    lists.write_text(
        re.sub(r"(?m)^\s+mpv-(release|packaging)\n", "", lists.read_text())
    )
    build = work / "build"
    run(
        "cmake", "-G", "Ninja", "-S", recipe, "-B", build,
        "-DTARGET_ARCH=x86_64-w64-mingw32",
        "-DCOMPILER_TOOLCHAIN=clang",
        "-DCLANG_PACKAGES_LTO=ON",
        f"-DSINGLE_SOURCE_LOCATION={work / 'unused'}",
    )  # fmt: skip
    return build


def packages(build):
    """What mpv depends on, read from the generated build."""
    inputs = run("ninja", "-C", build, "-t", "inputs", "packages/mpv")
    names = set(re.findall(r"-stamp/([^/\s]+)-download$", inputs, re.M))
    if not {"mpv", "ffmpeg", "curl"} <= names:
        raise RuntimeError(f"unexpected dependency list: {sorted(names)}")
    # The `update` target names every package whose checkout is kept current.
    update = run("ninja", "-C", build, "-t", "commands", "packages/CMakeFiles/update")
    updated = set(re.findall(r"(\S+)-force-update\b", update))
    if not {"mpv", "ffmpeg"} <= updated:
        raise RuntimeError("could not read the recipe's update target")
    found = {}
    for name in sorted(names):
        prefix = build / "packages" / f"{name}-prefix"
        info = {}
        for kind in ("git", "url"):
            path = prefix / f"src/{name}-stamp/{name}-{kind}info.txt"
            if path.exists():
                info = dict(re.findall(r"(?m)^([\w()]+)=(.*)$", path.read_text()))
        if info.get("method") == "git":
            clone = (prefix / f"tmp/{name}-gitclone.cmake").read_text()
            branch = re.search(r'checkout "([^"]+)" --', clone).group(1)
            recipe = (build.parent / f"recipe-build/packages/{name}.cmake").read_text()
            reset = re.search(r"(?m)^\s*GIT_RESET ([0-9a-f]{40})", recipe)
            info |= {
                "branch": branch,
                "reset": reset and reset.group(1),
                "updated": name in updated,
            }
        elif info.get("method") != "url":
            # The x265 bit-depth variants build from x265's own checkout.
            if name.startswith("x265-") and "x265" in names:
                continue
            raise RuntimeError(f"{name}: no download information")
        found[name] = info
    return found


def fetch_git(name, info, out, logged, known, later, oldest):
    url, branch, target = info["repository"], info["branch"], out / name
    for attempt in range(3):
        try:
            run("git", "clone", "-q", "--no-checkout", "--filter=tree:0", url, target)
            break
        except RuntimeError:
            run("rm", "-rf", target)
            if attempt == 2:
                raise
    if info["reset"]:
        how, sha = "recipe", info["reset"]
    elif name in known:
        how, sha = "binary", known[name]
    elif (norm(url), branch) in logged:
        how, sha = "log", logged[norm(url), branch]
    else:
        how, sha = "unmoved", later.get((norm(url), branch), f"origin/{branch}")
    if not sha:
        raise RuntimeError(f"{name}: a log has {branch} as new, without its commit")
    sha = run("git", "rev-parse", "--verify", f"{sha}^{{commit}}", cwd=target)
    if how == "unmoved":
        moved = run("git", "rev-list", "-1", f"--since={oldest}", sha, cwd=target)
        if moved:
            raise RuntimeError(f"{name}: {moved} is newer than {oldest}, yet no log has it")
    run("git", "checkout", "-q", "--detach", sha, cwd=target)
    if info["init_submodules"] == "TRUE" and (target / ".gitmodules").exists():
        paths = [p for p in info["submodules"].split(";") if p]
        run("git", "submodule", "update", "-q", "--init", "--recursive",
            "--filter=tree:0", "--", *paths, cwd=target)  # fmt: skip
    return name, url, sha, how


def fetch_url(name, info, out):
    url = info["url(s)"]
    algorithm, expected = info["hash"].split("=")
    target = out / name
    target.mkdir()
    request = urllib.request.Request(url, headers={"User-Agent": "curl/8"})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    if hashlib.new(algorithm.lower(), data).hexdigest() != expected.lower():
        raise RuntimeError(f"{name}: {url} does not match its hash")
    (target / url.rsplit("/", 1)[1]).write_bytes(data)
    return name, url, info["hash"], "recipe"


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--work", type=pathlib.Path, required=True)
    work = parser.parse_args().work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    if any(work.iterdir()):
        sys.exit(f"{work} is not empty")

    asset, date, mpv = read_pin()
    body = api(f"releases/tags/{date}")["body"]
    run_id = re.search(r"/actions/runs/(\d+)", body).group(1)
    build_run = api(f"actions/runs/{run_id}")
    recipe, started = build_run["head_sha"], build_run["created_at"]
    sys.stdout.reconfigure(line_buffering=True)
    print(f"{asset}: run {run_id}, recipe {recipe}, started {started}")

    logged, oldest = revisions_from_logs(run_id)
    later = moves_after(run_id, started)
    wanted = packages(configure(work, recipe))
    print(f"{len(wanted)} packages")
    known = REVISIONS.get(date, {})
    unknown = [
        name
        for name, info in wanted.items()
        if info["method"] == "git"
        and not (info["updated"] or info["reset"] or name in known)
    ]
    if unknown:
        sys.exit(f"add these to REVISIONS for {date}: {', '.join(unknown)}")

    top = work / f"libmpv-source-{date}"
    out = top / "packages"
    out.mkdir(parents=True)
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        jobs = [
            pool.submit(fetch_git, name, info, out, logged, known, later, oldest)
            if info["method"] == "git"
            else pool.submit(fetch_url, name, info, out)
            for name, info in wanted.items()
        ]
        rows, errors = [], []
        for job in concurrent.futures.as_completed(jobs):
            try:
                rows.append(job.result())
                print("  " + "  ".join(rows[-1]), flush=True)
            except Exception as error:  # report every failure, not the first
                errors.append(str(error))
                print(f"  FAILED {error}", flush=True)
    if errors:
        sys.exit(f"{len(errors)} packages failed")

    # The one revision the DLL's own file name states.
    built = next(sha for name, _, sha, _ in rows if name == "mpv")
    if not built.startswith(mpv):
        sys.exit(f"resolved mpv {built}, but the pinned build is {mpv}")

    subrandr = out / "subrandr"
    config = run("cargo", "vendor", "--locked", "vendor", cwd=subrandr)
    (subrandr / ".cargo").mkdir(exist_ok=True)
    with (subrandr / ".cargo/config.toml").open("a") as file:
        file.write("\n" + config + "\n")

    run("git", "clone", "-q", f"https://github.com/{REPO}.git", top / "recipe")
    run("git", "checkout", "-q", recipe, cwd=top / "recipe")
    (top / "README").write_text(
        README.format(date=date, asset=asset, repo=REPO, recipe=recipe)
    )
    (top / "prepare.sh").write_text(PREPARE)
    (top / "prepare.sh").chmod(0o755)
    (top / "REVISIONS.tsv").write_text(
        "package\tsource\trevision\testablished by\n"
        + "".join("\t".join(row) + "\n" for row in sorted(rows))
    )

    archive = work / f"{top.name}.tar.xz"
    run("tar", "--create", "--file", archive, "--use-compress-program=xz -T0 -6",
        "--exclude=.git", "--sort=name", "--owner=0", "--group=0",
        "--numeric-owner", f"--mtime={started}", "-C", work, top.name)  # fmt: skip
    with archive.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    print(f"{archive}\n{archive.stat().st_size} bytes, sha256 {digest}")


if __name__ == "__main__":
    main()
