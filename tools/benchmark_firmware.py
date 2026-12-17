"""Stock Icepi Zero firmware benchmark."""

import subprocess
import time
from pathlib import Path


def measure(root, llvm_build, jobs, profile):
    """Time app compilation and linking, including Make overhead and objcopy."""
    repo = Path(__file__).resolve().parents[1]
    app = root.resolve() / "icepi_zero"
    image = app / "demo.bin"
    make = [
        "make", "-s", f"-j{jobs}", "RISCC_TOOLCHAIN_READY=1",
        f"LLVM_BUILD={llvm_build.resolve()}", f"ICEPI_BUILD={app}",
        f"DEMO_FIRMWARE_BUILD={app / 'runtime'}",
    ]
    subprocess.run([*make, "demo-firmware"], cwd=repo, check=True)
    image.with_suffix(".o").unlink(missing_ok=True)
    # Skip the phony runtime submake even on a warm build.
    start = time.perf_counter()
    subprocess.run([*make, "-o", "demo-firmware", image], cwd=repo, check=True)
    compile_ms = (time.perf_counter() - start) * 1000
    return dict(
        width=32, opt="O2", suite="firmware", name="icepi_zero",
        base=dict(size=image.stat().st_size, compile_ms=round(compile_ms, 3),
                  peak_stack_bytes=profile(image, 32, "icepi_zero", board=True),
                  sram=None, cache=None),
    )
