#pragma once
#include "../Vendor/llama.cpp/ggml/include/gguf.h"
#include <array>
#include <cstdio>
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

// Packing only: preserves all 128 ternary values and the original fp16 scale.
// Streaming keeps memory independent of the model's size. GGUF owns the metadata layout.
namespace bonsai {
inline void repack(const char *source, const char *destination, const std::function<void(double)> &progress) {
	using Context = std::unique_ptr<gguf_context, decltype(&gguf_free)>;
	using File = std::unique_ptr<FILE, decltype(&fclose)>;
	Context input(gguf_init_from_file(source, {true, nullptr}), gguf_free);
	Context output(gguf_init_from_file(source, {true, nullptr}), gguf_free);
	if (!input || !output) throw std::runtime_error("Could not read model metadata");
	const int64_t count = gguf_get_n_tensors(input.get());
	if (count != 851) throw std::runtime_error("Unexpected model tensor count");
	size_t total = 0, done = 0;
	for (int64_t i = 0; i < count; ++i) {
		total += gguf_get_tensor_size(input.get(), i);
		if (gguf_get_tensor_type(input.get(), i) == GGML_TYPE_PTQ1_0)
			gguf_set_tensor_type(output.get(), gguf_get_tensor_name(input.get(), i), GGML_TYPE_PQ2_0);
	}
	gguf_set_val_u32(output.get(), "general.file_type", GGML_TYPE_PQ2_0);
	File in(fopen(source, "rb"), fclose);
	File out(fopen(destination, "wb"), fclose);
	if (!in || !out || !gguf_write_to_file_ptr(output.get(), out.get(), true))
		throw std::runtime_error("Could not create optimized model; check free storage");
	constexpr size_t chunk = 32768;
	std::vector<uint8_t> raw(chunk * 28), packed(chunk * 34);
	std::array<std::array<uint8_t, 5>, 256> lut{};
	for (int x = 0; x < 256; ++x) {
		int factor = 1;
		for (int j = 0; j < 5; ++j, factor *= 3) lut[x][j] = (((x * factor) & 255) * 3) >> 8;
	}
	auto write = [&](const void *data, size_t bytes) {
		if (fwrite(data, 1, bytes, out.get()) != bytes) throw std::runtime_error("Optimized model write failed; check free storage");
	};
	for (int64_t i = 0; i < count; ++i) {
		const size_t size = gguf_get_tensor_size(input.get(), i);
		if (fseeko(in.get(), gguf_get_data_offset(input.get()) + gguf_get_tensor_offset(input.get(), i), SEEK_SET) != 0)
			throw std::runtime_error("Model seek failed");
		const bool convert = gguf_get_tensor_type(input.get(), i) == GGML_TYPE_PTQ1_0;
		size_t remaining = size;
		while (remaining) {
			const size_t bytes = std::min(remaining, raw.size());
			if (fread(raw.data(), 1, bytes, in.get()) != bytes) throw std::runtime_error("Incomplete source model");
			if (convert) {
				if (bytes % 28) throw std::runtime_error("Invalid packed tensor size");
				for (size_t b = 0; b < bytes / 28; ++b) {
					const uint8_t *s = raw.data() + b * 28;
					uint8_t *d = packed.data() + b * 34;
					d[0] = s[26]; d[1] = s[27];
					// Four adjacent trits per output byte, traversing the reference decoder's stages.
					int dst = 2;
					for (int stage = 0; stage < 2; ++stage) {
						int n = stage == 0 ? 16 : 8, offset = stage == 0 ? 0 : 16;
						for (int j = 0; j < 5; ++j) for (int x = 0; x < n; x += 4)
							d[dst++] = lut[s[offset+x]][j] | (lut[s[offset+x+1]][j] << 2) | (lut[s[offset+x+2]][j] << 4) | (lut[s[offset+x+3]][j] << 6);
					}
					d[32] = lut[s[24]][0] | (lut[s[25]][0] << 2) | (lut[s[24]][1] << 4) | (lut[s[25]][1] << 6);
					d[33] = lut[s[24]][2] | (lut[s[25]][2] << 2) | (lut[s[24]][3] << 4) | (lut[s[25]][3] << 6);
				}
				write(packed.data(), bytes / 28 * 34);
			} else { write(raw.data(), bytes); }
			remaining -= bytes; done += bytes;
		}
		const size_t end = ftello(out.get()), align = gguf_get_alignment(output.get());
		std::vector<uint8_t> padding((align - end % align) % align);
		write(padding.data(), padding.size());
		progress(double(done) / total);
	}
	if (fflush(out.get()) != 0) throw std::runtime_error("Optimized model flush failed");
}
}
