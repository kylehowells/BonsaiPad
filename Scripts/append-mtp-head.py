#!/usr/bin/env python3
"""Append the compatible base-model draft head without replacing any target tensors."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Vendor/llama.cpp/gguf-py"))
import gguf


def main():
    p = argparse.ArgumentParser()
    p.add_argument("target", type=Path)
    p.add_argument("donor", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--report", type=Path, required=True)
    args = p.parse_args()
    if args.output.exists():
        raise SystemExit("Output already exists")
    target, donor = gguf.GGUFReader(args.target), gguf.GGUFReader(args.donor)
    assert target.get_field("general.architecture").contents() == donor.get_field("general.architecture").contents() == "qwen35"
    names = {t.name for t in target.tensors}
    additions = [t for t in donor.tensors if t.name not in names]
    assert len(additions) == 15 and all(t.name.startswith("blk.64.") for t in additions)
    assert target.get_field("qwen35.block_count").contents() == 64
    assert donor.get_field("qwen35.block_count").contents() == 65
    assert donor.get_field("qwen35.nextn_predict_layers").contents() == 1
    # The draft head consumes the same hidden-space Hadamard transform.
    for name in ["qwen35.embedding_length", "prism.hadamard.block_size"]:
        assert target.get_field(name).contents() == donor.get_field(name).contents()
    for name in donor.fields:
        if name.startswith("prism.hadamard."):
            assert target.get_field(name).contents() == donor.get_field(name).contents(), name
    writer = gguf.GGUFWriter(args.output, "qwen35")
    fields = dict(target.fields)
    for key in ["qwen35.block_count", "qwen35.nextn_predict_layers"]:
        fields[key] = donor.fields[key]
    for field in fields.values():
        if field.name.startswith("GGUF.") or field.name == "general.architecture":
            continue
        writer.add_key_value(field.name, field.contents(), field.types[0],
            sub_type=field.types[-1] if field.types[0] == gguf.GGUFValueType.ARRAY else None)
    tensors = list(target.tensors) + additions
    for t in tensors:
        writer.add_tensor_info(t.name, t.data.shape, t.data.dtype, t.n_bytes, t.tensor_type)
    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_ti_data_to_file()
    for t in tensors:
        writer.write_tensor_data(t.data, tensor_endianess=target.endianess)
    writer.close()
    actual = gguf.GGUFReader(args.output)
    report = {"target": str(args.target), "donor": str(args.donor), "output": str(args.output), "original_tensors": [], "added_tensors": [t.name for t in additions]}
    for before, after in zip(tensors, actual.tensors, strict=True):
        assert before.name == after.name and before.tensor_type == after.tensor_type and np.array_equal(before.shape, after.shape)
        assert hashlib.sha256(before.data).digest() == hashlib.sha256(after.data).digest(), before.name
        if before.name in names:
            report["original_tensors"].append(before.name)
    args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(f"Verified {len(names)} unchanged target tensors; appended {len(additions)} draft-head tensors.")


if __name__ == "__main__":
    main()
