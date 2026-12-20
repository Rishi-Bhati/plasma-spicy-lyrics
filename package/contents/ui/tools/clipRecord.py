#!/usr/bin/env python3
"""Record a Spicy Lyrics cinema clip (audio via parec + PNG frames -> H.264/AAC MP4).

Usage:
    clipRecord.py --dir DIR [--duration 15] [--fps 15] [--title TITLE] [--out-dir DIR]

Watches DIR for sequentially numbered PNG frames (frame_000000.png, ...) while
recording the default sink monitor via parec for --duration seconds, then muxes
audio + frames with ffmpeg (applying -itsoffset by first frame arrival) into
~/Videos/SpicyLyrics/<sanitized title>-<timestamp>.mp4 and copies the file URI
to the Wayland clipboard with wl-copy if available.

Memory is bounded O(1): parec streams raw PCM directly to disk, frame discovery
counts entries via os.scandir without buffering frames or large lists in RAM, and
ffmpeg reads frames sequentially from disk.
"""
import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Optional

DEFAULT_RATE = 48000
DEFAULT_CHANNELS = 2
DEFAULT_FORMAT = "s16le"
DEFAULT_FPS = 15.0
DEFAULT_DURATION = 15.0
MAX_TITLE_CHARS = 80

_FORBIDDEN_RE = re.compile(r'[\x00-\x1f/\\:*?"<>|]+')
_SPACE_RE = re.compile(r"\s+")
_FRAME_RE = re.compile(r"^frame_(\d+)\.png$")


def sanitize_title(title: str, fallback: str = "SpicyLyrics") -> str:
    """Return a filesystem-safe clip filename stem from a track title."""
    cleaned = _FORBIDDEN_RE.sub(" ", (title or "").strip())
    cleaned = _SPACE_RE.sub(" ", cleaned).strip(" .-_")
    if not cleaned:
        return fallback
    if len(cleaned) > MAX_TITLE_CHARS:
        cleaned = cleaned[:MAX_TITLE_CHARS].rstrip(" .-_")
    return cleaned or fallback


def default_output_dir() -> Path:
    return Path.home() / "Videos" / "SpicyLyrics"


def build_output_path(
    title: str,
    output_dir: Optional[Path] = None,
    timestamp: Optional[str] = None,
) -> Path:
    """Build ~/Videos/SpicyLyrics/<sanitized title>-<timestamp>.mp4."""
    base = Path(output_dir) if output_dir is not None else default_output_dir()
    stamp = timestamp or time.strftime("%Y%m%d-%H%M%S")
    stem = sanitize_title(title)
    return base / f"{stem}-{stamp}.mp4"


def build_parec_argv(
    device: str = "@DEFAULT_MONITOR@",
    rate: int = DEFAULT_RATE,
    channels: int = DEFAULT_CHANNELS,
    fmt: str = DEFAULT_FORMAT,
) -> list[str]:
    """Build parec argv for raw PCM capture from the default sink monitor."""
    return [
        "parec",
        "-d",
        device,
        "--raw",
        f"--rate={int(rate)}",
        f"--channels={int(channels)}",
        f"--format={fmt}",
    ]


def build_ffmpeg_argv(
    frames_pattern: str,
    audio_path: Optional[Path],
    output_path: Path,
    *,
    fps: float = DEFAULT_FPS,
    out_fps: float = DEFAULT_FPS,
    itsoffset: float = 0.0,
    start_number: int = 0,
    frame_count: Optional[int] = None,
    rate: int = DEFAULT_RATE,
    channels: int = DEFAULT_CHANNELS,
    fmt: str = DEFAULT_FORMAT,
    crf: int = 20,
    preset: str = "veryfast",
) -> list[str]:
    """Build ffmpeg argv muxing raw PCM audio and PNG image sequence to H.264/AAC MP4."""
    safe_fps = max(1.0, float(fps))
    safe_out_fps = max(1.0, float(out_fps))
    argv = ["ffmpeg", "-hide_banner", "-loglevel", "error"]

    has_audio = audio_path is not None
    if has_audio:
        argv.extend([
            "-f",
            fmt,
            "-ar",
            str(int(rate)),
            "-ac",
            str(int(channels)),
            "-i",
            str(audio_path),
        ])

    if itsoffset > 0.001:
        argv.extend(["-itsoffset", f"{itsoffset:.3f}"])

    argv.extend([
        "-framerate",
        f"{safe_fps:.4f}",
        "-start_number",
        str(int(start_number)),
        "-i",
        frames_pattern,
    ])

    if frame_count is not None and frame_count > 0:
        argv.extend(["-frames:v", str(int(frame_count))])

    argv.extend([
        "-c:v",
        "libx264",
        "-preset",
        preset,
        "-crf",
        str(int(crf)),
        "-vf",
        "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p",
        "-r",
        f"{safe_out_fps:.2f}",
    ])

    if has_audio:
        argv.extend(["-c:a", "aac", "-b:a", "192k", "-shortest"])

    argv.extend(["-movflags", "+faststart", "-y", str(output_path)])
    return argv


def build_wl_copy_argv() -> list[str]:
    """Build wl-copy argv for copying a file:// URI as text/uri-list."""
    return ["wl-copy", "-t", "text/uri-list"]


def compute_timing(
    record_start: float,
    first_frame_ts: Optional[float],
    last_frame_ts: Optional[float],
    frame_count: int,
    target_fps: float = DEFAULT_FPS,
) -> tuple[float, float]:
    """Return (itsoffset_sec, effective_input_fps) from monotonic timestamps."""
    if first_frame_ts is None or frame_count <= 0:
        return 0.0, float(target_fps)

    itsoffset = max(0.0, round(first_frame_ts - record_start, 3))
    if frame_count >= 2 and last_frame_ts is not None and last_frame_ts > first_frame_ts:
        span = last_frame_ts - first_frame_ts
        effective_fps = (frame_count - 1) / span
        max_fps = max(float(target_fps) * 2.0, 30.0)
        effective_fps = max(1.0, min(max_fps, effective_fps))
    else:
        effective_fps = float(target_fps)
    return itsoffset, effective_fps


def _scan_frame_stats(frames_dir: Path) -> tuple[int, Optional[int]]:
    """Count matching frame_NNNNNN.png files and find the lowest index (O(1) RAM)."""
    count = 0
    min_idx: Optional[int] = None
    try:
        with os.scandir(frames_dir) as it:
            for entry in it:
                m = _FRAME_RE.match(entry.name)
                if not m:
                    continue
                count += 1
                idx = int(m.group(1))
                if min_idx is None or idx < min_idx:
                    min_idx = idx
    except OSError:
        return 0, None
    return count, min_idx


def _contiguous_frame_count(frames_dir: Path, start_idx: int) -> int:
    """Count contiguous non-empty frame_NNNNNN.png files starting at start_idx."""
    n = 0
    while True:
        candidate = frames_dir / f"frame_{start_idx + n:06d}.png"
        try:
            st = candidate.stat()
        except OSError:
            break
        if st.st_size <= 0:
            break
        n += 1
    return n


def _copy_uri(output_path: Path) -> bool:
    if not shutil.which("wl-copy"):
        return False
    uri = output_path.resolve().as_uri() + "\n"
    try:
        res = subprocess.run(
            build_wl_copy_argv(),
            input=uri.encode("utf-8"),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.0,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def record_and_mux(
    frames_dir: Path,
    duration: float,
    fps: float,
    title: str,
    output_dir: Optional[Path] = None,
) -> dict:
    """Record default sink monitor audio while PNG frames arrive, then mux MP4."""
    if not frames_dir.is_dir():
        return {"ok": False, "error": f"Frames directory not found: {frames_dir}"}
    if not shutil.which("ffmpeg"):
        return {"ok": False, "error": "ffmpeg is not installed"}

    stop_requested = False

    def _on_signal(_signum, _frame):
        nonlocal stop_requested
        stop_requested = True

    prev_sigterm = signal.signal(signal.SIGTERM, _on_signal)
    prev_sigint = signal.signal(signal.SIGINT, _on_signal)

    audio_path = frames_dir / "audio.s16le"
    parec_proc: Optional[subprocess.Popen] = None
    record_start = time.monotonic()
    first_frame_ts: Optional[float] = None
    last_frame_ts: Optional[float] = None
    prev_count = 0

    try:
        if shutil.which("parec"):
            with open(audio_path, "wb") as audio_fh:
                parec_proc = subprocess.Popen(
                    build_parec_argv(),
                    stdout=audio_fh,
                    stderr=subprocess.DEVNULL,
                )
                deadline = record_start + max(0.5, float(duration))
                while not stop_requested:
                    now = time.monotonic()
                    if now >= deadline:
                        break
                    count, _ = _scan_frame_stats(frames_dir)
                    if count > prev_count:
                        if first_frame_ts is None:
                            first_frame_ts = now
                        last_frame_ts = now
                        prev_count = count
                    time.sleep(min(0.05, max(0.0, deadline - now)))
        else:
            deadline = record_start + max(0.5, float(duration))
            while not stop_requested:
                now = time.monotonic()
                if now >= deadline:
                    break
                count, _ = _scan_frame_stats(frames_dir)
                if count > prev_count:
                    if first_frame_ts is None:
                        first_frame_ts = now
                    last_frame_ts = now
                    prev_count = count
                time.sleep(min(0.05, max(0.0, deadline - now)))
    finally:
        if parec_proc is not None and parec_proc.poll() is None:
            parec_proc.terminate()
            try:
                parec_proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                parec_proc.kill()
                parec_proc.wait(timeout=1.0)
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)

    # Allow an in-flight PNG save right at the deadline up to 0.3s to flush.
    flush_deadline = time.monotonic() + 0.3
    count, min_idx = _scan_frame_stats(frames_dir)
    if count > prev_count:
        last_frame_ts = time.monotonic()
        if first_frame_ts is None:
            first_frame_ts = last_frame_ts

    if count == 0 or min_idx is None:
        return {"ok": False, "error": "No PNG frames were captured"}

    while time.monotonic() < flush_deadline:
        n_ready = _contiguous_frame_count(frames_dir, min_idx)
        if n_ready >= count:
            break
        time.sleep(0.03)

    n_frames = _contiguous_frame_count(frames_dir, min_idx)
    if n_frames <= 0:
        return {"ok": False, "error": "Captured frames were empty"}

    itsoffset, effective_fps = compute_timing(
        record_start, first_frame_ts, last_frame_ts, n_frames, target_fps=fps
    )

    use_audio: Optional[Path] = None
    try:
        if audio_path.is_file() and audio_path.stat().st_size > 0:
            use_audio = audio_path
    except OSError:
        use_audio = None

    output_path = build_output_path(title, output_dir=output_dir)
    output_path.parent.mkdir(parents=True, exist_ok=True)

    ffmpeg_argv = build_ffmpeg_argv(
        str(frames_dir / "frame_%06d.png"),
        use_audio,
        output_path,
        fps=effective_fps,
        out_fps=fps,
        itsoffset=itsoffset,
        start_number=min_idx,
        frame_count=n_frames,
    )
    proc = subprocess.run(
        ffmpeg_argv,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        err_lines = [ln for ln in (proc.stderr or "").splitlines() if ln.strip()]
        return {
            "ok": False,
            "error": err_lines[-1] if err_lines else f"ffmpeg failed ({proc.returncode})",
        }

    copied = _copy_uri(output_path)
    return {
        "ok": True,
        "path": str(output_path),
        "uri": output_path.resolve().as_uri(),
        "frames": n_frames,
        "fps": round(effective_fps, 2),
        "itsoffset": itsoffset,
        "audio": use_audio is not None,
        "copied": copied,
    }


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Record Spicy Lyrics cinema clip")
    ap.add_argument("--dir", required=True, help="Directory where PNG frames appear")
    ap.add_argument("--duration", type=float, default=DEFAULT_DURATION, help="Seconds to record")
    ap.add_argument("--fps", type=float, default=DEFAULT_FPS, help="Target frame rate")
    ap.add_argument("--title", default="SpicyLyrics", help="Track title for output filename")
    ap.add_argument("--out-dir", default=None, help="Override output directory")
    args = ap.parse_args(argv)

    out_dir = Path(args.out_dir).expanduser() if args.out_dir else None
    result = record_and_mux(
        Path(args.dir).expanduser(),
        duration=args.duration,
        fps=args.fps,
        title=args.title,
        output_dir=out_dir,
    )
    print(json.dumps(result))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
