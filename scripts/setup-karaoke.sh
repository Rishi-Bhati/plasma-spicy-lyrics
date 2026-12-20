#!/usr/bin/env bash
# Set up ~/venvs/karaoke with PyTorch (CUDA 12.8) + Demucs runtime dependencies.
# Excludes torchaudio intentionally to avoid CUDA 13 / torch wheel clashes.
set -euo pipefail

VENV_DIR="${KARAOKE_VENV_DIR:-$HOME/venvs/karaoke}"
PY_BIN="$VENV_DIR/bin/python"
TORCH_INDEX_URL="https://download.pytorch.org/whl/cu128"
PY_VERSION="${KARAOKE_PYTHON_VERSION:-3.12}"

check_imports() {
    [ -x "$PY_BIN" ] && "$PY_BIN" -c \
        "import torch, demucs, julius, einops, yaml, openunmix, numpy, soundfile" \
        >/dev/null 2>&1
}

if check_imports; then
    echo "Karaoke Python environment already ready (skipping install)." >&2
    printf '%s\n' "$PY_BIN"
    exit 0
fi

if command -v uv >/dev/null 2>&1; then
    echo "Creating/updating $VENV_DIR using uv (Python $PY_VERSION)..." >&2
    if [ ! -x "$PY_BIN" ]; then
        uv venv --python "$PY_VERSION" --seed "$VENV_DIR" >&2
    fi
    uv pip install --python "$PY_BIN" --index-url "$TORCH_INDEX_URL" torch >&2
    # Install demucs with --no-deps so torchaudio is not pulled in.
    uv pip install --python "$PY_BIN" --no-deps demucs >&2
    uv pip install --python "$PY_BIN" julius einops pyyaml openunmix numpy soundfile >&2
else
    command -v python3 >/dev/null 2>&1 || {
        echo "Error: neither uv nor python3 was found." >&2
        exit 1
    }
    echo "Creating/updating $VENV_DIR using python3 -m venv..." >&2
    if [ ! -x "$PY_BIN" ]; then
        python3 -m venv "$VENV_DIR" >&2
    fi
    "$PY_BIN" -m pip install --upgrade pip >&2
    "$PY_BIN" -m pip install --index-url "$TORCH_INDEX_URL" torch >&2
    # Install demucs with --no-deps so torchaudio is not pulled in.
    "$PY_BIN" -m pip install --no-deps demucs >&2
    "$PY_BIN" -m pip install julius einops pyyaml openunmix numpy soundfile >&2
fi

if ! check_imports; then
    echo "Error: installation finished but required imports failed in $PY_BIN." >&2
    exit 1
fi

echo "Karaoke setup complete. Set karaokePython in Spicy Lyrics settings to:" >&2
printf '%s\n' "$PY_BIN"
