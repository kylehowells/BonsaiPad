#!/usr/bin/env python3
"""Repeatable local Metal coding workload; server startup is excluded from timings."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import urllib.error
import urllib.request


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--binary", type=Path, required=True)
    p.add_argument("--model", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--spec", action="store_true")
    p.add_argument("--repetitions", type=int, default=3)
    p.add_argument("--tokens", type=int, default=256)
    p.add_argument("--port", type=int, default=8799)
    p.add_argument("--batch", type=int, default=128)
    p.add_argument("--ubatch", type=int, default=64)
    args = p.parse_args()
    base = f"http://127.0.0.1:{args.port}"

    def request(path, payload=None):
        req = urllib.request.Request(base + path, data=json.dumps(payload).encode() if payload is not None else None,
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=900) as response:
            return json.load(response)

    command = [str(args.binary.resolve()), "-m", str(args.model.resolve()), "-c", "16384", "-np", "1",
               "-b", str(args.batch), "-ub", str(args.ubatch), "-t", "4", "-tb", "4", "-ngl", "99", "-fa", "on",
               "--host", "127.0.0.1", "--port", str(args.port), "--offline", "--no-webui", "--cache-ram", "0"]
    if args.spec:
        command += ["--spec-type", "draft-mtp", "--spec-draft-n-min", "0", "--spec-draft-n-max", "1", "--spec-draft-p-min", "0.6"]
    env = {k: v for k, v in os.environ.items() if k.startswith(("GGML_", "LLAMA_"))}
    report = {"command": command, "environment": env, "runs": []}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.with_suffix(".log").open("w") as log:
        process = subprocess.Popen(command, stdout=log, stderr=log)
        try:
            for _ in range(300):
                if process.poll() is not None:
                    raise RuntimeError(f"Server exited {process.returncode}; see {log.name}")
                try:
                    if request("/health").get("status") == "ok":
                        break
                except (urllib.error.URLError, TimeoutError):
                    pass
                time.sleep(1)
            else:
                raise TimeoutError("Server never became ready")
            prompt = (Path(__file__).resolve().parents[1] / "App/BenchmarkPrompt.txt").read_text()
            report["prompt"] = prompt
            for i in range(args.repetitions):
                start = time.monotonic()
                result = request("/completion", {"prompt": prompt, "n_predict": args.tokens, "temperature": 0,
                    "seed": 1234, "cache_prompt": False, "ignore_eos": True, "samplers": ["temperature"]})
                result["wall_seconds"] = time.monotonic() - start
                result["output_sha256"] = hashlib.sha256(result["content"].encode()).hexdigest()
                report["runs"].append(result)
                args.output.write_text(json.dumps(report, indent=2) + "\n")
                print(json.dumps({"run": i + 1, "timings": result.get("timings"), "output_sha256": result["output_sha256"]}), flush=True)
        finally:
            process.terminate()
            try:
                process.wait(timeout=20)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    main()
