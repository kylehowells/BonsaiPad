#!/usr/bin/env python3
"""Losslessly unpack PTQ1_0 trits into PQ2_0, preserving scales and other tensors."""
import argparse
import ctypes
import hashlib
import json
from pathlib import Path
import sys

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Vendor/llama.cpp/gguf-py"))
import gguf


def repack(blocks):
    lut = (((np.arange(256, dtype=np.uint16)[:, None] * np.array([1, 3, 9, 27, 81], dtype=np.uint16)) & 255) * 3 >> 8).astype(np.uint8)
    # Reference codec stages: 16 bytes x 5 trits, 8 bytes x 5, 2 bytes x 4.
    trits = np.concatenate([
        lut[blocks[:, :16]].transpose(0, 2, 1).reshape(-1, 80),
        lut[blocks[:, 16:24]].transpose(0, 2, 1).reshape(-1, 40),
        lut[blocks[:, 24:26], :4].transpose(0, 2, 1).reshape(-1, 8),
    ], axis=1)
    packed = trits[:, 0::4] | (trits[:, 1::4] << 2) | (trits[:, 2::4] << 4) | (trits[:, 3::4] << 6)
    result = np.empty((len(blocks), 34), dtype=np.uint8)
    result[:, :2] = blocks[:, 26:28]
    result[:, 2:] = packed
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--reference-lib", type=Path, required=True)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        raise SystemExit("Output exists; refusing to overwrite it")
    lib = ctypes.CDLL(str(args.reference_lib.resolve()))
    for name in ["dequantize_row_ptq1_0", "dequantize_row_pq2_0"]:
        getattr(lib, name).argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int64]
    reader = gguf.GGUFReader(args.input)
    writer = gguf.GGUFWriter(args.output, reader.get_field("general.architecture").contents())
    for field in reader.fields.values():
        if field.name.startswith("GGUF.") or field.name == "general.architecture":
            continue
        value = 142 if field.name == "general.file_type" else field.contents()
        writer.add_key_value(field.name, value, field.types[0], sub_type=field.types[-1] if field.types[0] == gguf.GGUFValueType.ARRAY else None)
    for tensor in reader.tensors:
        target_type = gguf.GGMLQuantizationType.PQ2_0 if tensor.tensor_type == gguf.GGMLQuantizationType.PTQ1_0 else tensor.tensor_type
        shape = list(tensor.data.shape)
        size = tensor.n_bytes
        if target_type != tensor.tensor_type:
            shape[-1] = shape[-1] // 28 * 34
            size = size // 28 * 34
        writer.add_tensor_info(tensor.name, shape, tensor.data.dtype, size, target_type)
    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_ti_data_to_file()
    report = {"input": str(args.input), "output": str(args.output), "verified_values": 0, "repacked_tensors": [], "unchanged_tensors": []}
    # Compare every converted value against the independent C reference decoders.
    chunk_blocks = 8192
    ref_a = np.empty(chunk_blocks * 128, dtype=np.float32)
    ref_b = np.empty_like(ref_a)
    for tensor in reader.tensors:
        if tensor.tensor_type != gguf.GGMLQuantizationType.PTQ1_0:
            writer.write_tensor_data(tensor.data, tensor_endianess=reader.endianess)
            report["unchanged_tensors"].append(tensor.name)
            continue
        blocks = tensor.data.reshape(-1, 28)
        first_name = next(iter(writer.tensors[0]))
        assert first_name == tensor.name
        info = writer.tensors[0].pop(first_name)
        assert info.nbytes == len(blocks) * 34
        writer.write_padding(writer.fout[0], writer.fout[0].tell())
        digest = hashlib.sha256()
        for start in range(0, len(blocks), chunk_blocks):
            source = np.ascontiguousarray(blocks[start:start + chunk_blocks])
            target = repack(source)
            count = len(source) * 128
            lib.dequantize_row_ptq1_0(source.ctypes.data, ref_a.ctypes.data, count)
            lib.dequantize_row_pq2_0(target.ctypes.data, ref_b.ctypes.data, count)
            if not np.array_equal(ref_a[:count].view(np.uint32), ref_b[:count].view(np.uint32)):
                raise RuntimeError(f"Non-lossless conversion in {tensor.name} at block {start}")
            if not np.array_equal(source[:, 26:28], target[:, :2]):
                raise RuntimeError("Scale bytes changed")
            data = target.tobytes()
            writer.fout[0].write(data)
            digest.update(data)
            report["verified_values"] += count
        writer.write_padding(writer.fout[0], len(blocks) * 34)
        report["repacked_tensors"].append({"name": tensor.name, "sha256": digest.hexdigest()})
        print(f"Verified {tensor.name}: {tensor.n_elements:,} identical values", flush=True)
    writer.close()
    args.report.write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
