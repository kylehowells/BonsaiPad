#import "BonsaiRuntime.h"
#include "BonsaiPacking.hpp"
#include "BonsaiSpeculation.hpp"
#include "../Vendor/llama.cpp/include/llama.h"
#include "../Vendor/llama.cpp/ggml/include/ggml-backend.h"
#include "../Vendor/llama.cpp/tools/mtmd/mtmd.h"
#include "../Vendor/llama.cpp/tools/mtmd/mtmd-helper.h"
#include <atomic>
#include <vector>
#include <string>
#include <chrono>
#include <os/proc.h>
#include <mach/mach.h>
#import <Metal/Metal.h>

static FILE *runtimeLog = nullptr;
static void logCallback(enum ggml_log_level level, const char *text, void *) {
	if (runtimeLog) { fputs(text, runtimeLog); fflush(runtimeLog); }
}
static NSError *runtimeError(NSString *message) {
	return [NSError errorWithDomain:@"BonsaiRuntime" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
static llama_sampler *makeSampler(bool benchmark) {
	llama_sampler *sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
	if (benchmark) llama_sampler_chain_add(sampler, llama_sampler_init_greedy());
	else {
		llama_sampler_chain_add(sampler, llama_sampler_init_top_k(20));
		llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.95f, 1));
		llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.7f));
		llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
	}
	return sampler;
}
@implementation BonsaiRuntime {
	llama_model *_model;
	llama_context *_context;
	std::atomic<bool> _cancelled;
	std::atomic<bool> _loadedFlag;
	NSString *_metrics;
	NSDictionary *_lastTimings;
	std::vector<llama_token> _cachedTokens;
	std::unique_ptr<BonsaiSpeculation> _mtp;
	mtmd_context *_vision;
}
+ (NSString *)memoryReport {
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	return [NSString stringWithFormat:@"RAM %.1f GB · app available %.1f GB · Metal recommended %.1f GB", NSProcessInfo.processInfo.physicalMemory / 1e9, os_proc_available_memory() / 1e9, device.recommendedMaxWorkingSetSize / 1e9];
}
+ (BOOL)repackModel:(NSString *)path output:(NSString *)output progress:(void (^)(double))progress error:(NSError **)error {
	try {
		bonsai::repack(path.UTF8String, output.UTF8String, [&](double fraction) { progress(fraction); });
		return YES;
	} catch (const std::exception &e) {
		if (error) *error = runtimeError([NSString stringWithUTF8String:e.what()]);
		return NO;
	}
}
- (BOOL)loaded { return _loadedFlag.load(); }
- (NSString *)metrics { @synchronized(self) { return _metrics ?: @"Not loaded"; } }
- (NSDictionary *)lastTimings { @synchronized(self) { return _lastTimings ?: @{}; } }
- (void)cancel { _cancelled.store(true); }
- (void)unload {
	_loadedFlag.store(false);
	_mtp.reset();
	if (_vision) mtmd_free(_vision);
	_vision = nullptr;
	if (_context) llama_free(_context);
	if (_model) llama_model_free(_model);
	_context = nullptr; _model = nullptr;
	_cachedTokens.clear();
}
- (void)dealloc { [self unload]; }
- (BOOL)loadModel:(NSString *)path logPath:(NSString *)logPath error:(NSError **)error {
	[self unload];
	if (!runtimeLog) runtimeLog = fopen(logPath.UTF8String, "a");
	fprintf(runtimeLog ?: stderr, "\nDEVICE MEMORY %s\n", [BonsaiRuntime memoryReport].UTF8String);
	if (os_proc_available_memory() < 6500000000ULL) {
		if (error) *error = runtimeError([NSString stringWithFormat:@"Insufficient app memory allowance. %@. Install the build with Increased Memory Limit enabled, or free memory and retry.", [BonsaiRuntime memoryReport]]);
		return NO;
	}
	llama_log_set(logCallback, nullptr);
	ggml_backend_load_all();
	llama_backend_init();
	llama_model_params mp = llama_model_default_params();
	mp.n_gpu_layers = 99;
	mp.load_mode = LLAMA_LOAD_MODE_MMAP;
	mp.load_mtp = [path containsString:@"-mtp.gguf"];
	_model = llama_model_load_from_file(path.UTF8String, mp);
	if (!_model) { if(error) *error = runtimeError(@"Model loading failed. See Console / runtime.log."); return NO; }
	llama_context_params cp = llama_context_default_params();
	cp.n_ctx = 16384;
	cp.n_batch = 128;
	cp.n_ubatch = 64;
	cp.n_seq_max = 1;
	cp.n_threads = 4; cp.n_threads_batch = 4;
	cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
	cp.type_k = GGML_TYPE_F16; cp.type_v = GGML_TYPE_F16;
	if (mp.load_mtp) { cp.n_rs_seq = 1; cp.n_outputs_max = 2; cp.n_outputs_max_per_seq = 2; }
	_context = llama_init_from_model(_model, cp);
	if (!_context) { [self unload]; if(error) *error = runtimeError(@"Context allocation failed. See runtime.log."); return NO; }
	if (mp.load_mtp) {
		try { _mtp = std::make_unique<BonsaiSpeculation>(_model, _context, cp); }
		catch (const std::exception &e) { [self unload]; if(error) *error = runtimeError([NSString stringWithUTF8String:e.what()]); return NO; }
	}
	@synchronized(self) { _metrics = [NSString stringWithFormat:@"%@ · Metal · 16K context · %.1f GB available", _mtp ? @"PQ2 + MTP" : ([path containsString:@"PQ2"] ? @"PQ2" : @"PTQ1"), os_proc_available_memory()/1e9]; }
	_loadedFlag.store(true);
	return YES;
}
- (NSString *)generate:(NSString *)prompt maxTokens:(int)maxTokens update:(void (^)(NSString *))update error:(NSError **)error {
	if (!_context) { if(error) *error = runtimeError(@"Load the model first."); return nil; }
	_cancelled.store(false);
	const llama_vocab *vocab = llama_model_get_vocab(_model);
	const char *input = prompt.UTF8String;
	int size = (int)strlen(input);
	int count = -llama_tokenize(vocab, input, size, nullptr, 0, true, true);
	if (count <= 0 || count + maxTokens > (int)llama_n_ctx(_context)) {
		if(error) *error = runtimeError([NSString stringWithFormat:@"Context full (%d prompt tokens + %d output budget). Start a new chat or shorten the request.", count, maxTokens]); return nil;
	}
	std::vector<llama_token> tokens(count);
	llama_tokenize(vocab, input, size, tokens.data(), count, true, true);
	bool benchmark = [NSProcessInfo.processInfo.arguments containsObject:@"--benchmark"];
	if (_mtp) {
		std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(makeSampler(benchmark), llama_sampler_free);
		std::string output;
		try {
			auto stats = _mtp->generate(tokens, _cachedTokens, sampler.get(), maxTokens, benchmark, _cancelled,
				[&](llama_token token, int generated, double elapsed) {
					char piece[1024]; int n = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
					if (n > 0) output.append(piece, n);
					if (generated % 32 == 0) {
						@synchronized(self) { _metrics = [NSString stringWithFormat:@"MTP · %d tokens · %.2f tok/s", generated, generated / std::max(elapsed, 0.001)]; }
						fprintf(runtimeLog ?: stderr, "DECODE %s\n", self.metrics.UTF8String); if (runtimeLog) fflush(runtimeLog);
					}
					NSString *text = [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding];
					if (text) update(text);
				});
			double rate = stats.generated / std::max(stats.decode, 0.001);
			@synchronized(self) {
				_lastTimings = @{@"mtp": @YES, @"prompt_tokens": @(count), @"reused_tokens": @(stats.reused), @"prefill_seconds": @(stats.prefill), @"generated_tokens": @(stats.generated), @"decode_seconds": @(stats.decode), @"tokens_per_second": @(rate), @"drafted_tokens": @(stats.drafted), @"accepted_drafts": @(stats.accepted), @"available_bytes": @(os_proc_available_memory()), @"thermal_state": @(NSProcessInfo.processInfo.thermalState)};
				_metrics = [NSString stringWithFormat:@"MTP · %d prompt (%d reused) · %.1fs prefill · %d generated · %.2f tok/s · %d/%d drafts accepted", count, stats.reused, stats.prefill, stats.generated, rate, stats.accepted, stats.drafted];
			}
			fprintf(runtimeLog ?: stderr, "\nBENCHMARK %s\n", self.metrics.UTF8String); if (runtimeLog) fflush(runtimeLog);
			return [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding] ?: @"";
		} catch (const std::exception &e) {
			_cachedTokens.clear(); if (error) *error = runtimeError([NSString stringWithUTF8String:e.what()]); return nil;
		}
	}
	bool canReuse = !benchmark && !_cachedTokens.empty() && _cachedTokens.size() <= tokens.size() && std::equal(_cachedTokens.begin(), _cachedTokens.end(), tokens.begin());
	if (!canReuse) {
		llama_memory_clear(llama_get_memory(_context), true);
		_cachedTokens.clear();
	}
	int reused = (int)_cachedTokens.size();
	auto start = std::chrono::steady_clock::now();
	for (int pos = reused; pos < count; pos += 128) {
		if (_cancelled.load()) return @"";
		int n = std::min(128, count - pos);
		llama_batch batch = llama_batch_get_one(tokens.data() + pos, n);
		if (llama_decode(_context, batch) != 0) { _cachedTokens.clear(); if(error) *error = runtimeError(@"Prompt evaluation failed."); return nil; }
		_cachedTokens.insert(_cachedTokens.end(), tokens.begin() + pos, tokens.begin() + pos + n);
	}
	auto decodeStart = std::chrono::steady_clock::now();
	fprintf(runtimeLog ?: stderr, "\nPREFILL %d tokens (%d reused, %d new) in %.2fs\n", count, reused, count - reused, std::chrono::duration<double>(decodeStart - start).count());
	if (runtimeLog) fflush(runtimeLog);
	llama_sampler *sampler = makeSampler(benchmark);
	std::string output;
	int generated = 0;
	for (; generated < maxTokens && !_cancelled.load(); generated++) {
		llama_token token = llama_sampler_sample(sampler, _context, -1);
		llama_sampler_accept(sampler, token);
		if (!benchmark && llama_vocab_is_eog(vocab, token)) break;
		char piece[1024];
		int n = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
		if (n > 0) output.append(piece, n);
		if ((generated + 1) % 32 == 0) {
			double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - decodeStart).count();
			@synchronized(self) { _metrics = [NSString stringWithFormat:@"%d tokens · %.2f tok/s · %.1f GB available", generated + 1, (generated + 1) / std::max(elapsed, 0.001), os_proc_available_memory()/1e9]; }
			fprintf(runtimeLog ?: stderr, "DECODE %s\n", _metrics.UTF8String);
			if (runtimeLog) fflush(runtimeLog);
		}
		NSString *current = [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding];
		if (current) update(current);
		llama_batch batch = llama_batch_get_one(&token, 1);
		if (llama_decode(_context, batch) != 0) { _cachedTokens.clear(); llama_sampler_free(sampler); if(error) *error = runtimeError(@"Token evaluation failed."); return nil; }
		_cachedTokens.push_back(token);
	}
	llama_sampler_free(sampler);
	auto end = std::chrono::steady_clock::now();
	double seconds = std::chrono::duration<double>(end - decodeStart).count();
	double prefill = std::chrono::duration<double>(decodeStart - start).count();
	@synchronized(self) { _lastTimings = @{@"prompt_tokens": @(count), @"reused_tokens": @(reused), @"prefill_seconds": @(prefill), @"generated_tokens": @(generated), @"decode_seconds": @(seconds), @"tokens_per_second": @(generated / std::max(seconds, 0.001)), @"available_bytes": @(os_proc_available_memory()), @"thermal_state": @(NSProcessInfo.processInfo.thermalState)}; }
	@synchronized(self) { _metrics = [NSString stringWithFormat:@"%d prompt (%d reused) · %.1fs prefill · %d generated · %.2f tok/s · %.1f GB available%@", count, reused, prefill, generated, generated / std::max(seconds, 0.001), os_proc_available_memory()/1e9, generated == maxTokens ? @" · output limit reached" : @""]; }
	fprintf(runtimeLog ?: stderr, "\nBENCHMARK %s\n", _metrics.UTF8String);
	return [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding] ?: @"";
}
- (NSString *)generateVision:(NSString *)prompt imagePaths:(NSArray<NSString *> *)imagePaths projectorPath:(NSString *)projectorPath maxTokens:(int)maxTokens update:(void (^)(NSString *))update error:(NSError **)error {
	if (!_context) { if (error) *error = runtimeError(@"Load the model first."); return nil; }
	if (imagePaths.count == 0) return [self generate:prompt maxTokens:maxTokens update:update error:error];
	_cancelled.store(false);
	using Bitmap = std::unique_ptr<mtmd_bitmap, decltype(&mtmd_bitmap_free)>;
	using Chunks = std::unique_ptr<mtmd_input_chunks, decltype(&mtmd_input_chunks_free)>;
	try {
		if (!_vision) {
			@synchronized(self) { _metrics = @"Loading vision projector into Metal…"; }
			update(@"");
			mtmd_helper_log_set(logCallback, nullptr);
			mtmd_context_params params = mtmd_context_params_default();
			params.use_gpu = true;
			params.n_threads = 4;
			params.warmup = false;
			params.image_min_tokens = 64;
			params.image_max_tokens = 512;
			_vision = mtmd_init_from_file(projectorPath.UTF8String, _model, params);
			if (!_vision || !mtmd_support_vision(_vision)) {
				if (_vision) mtmd_free(_vision);
				_vision = nullptr;
				throw std::runtime_error("Vision projector failed to load. Download the matching PrismML projector in Model.");
			}
		}
		std::vector<Bitmap> bitmaps;
		std::vector<const mtmd_bitmap *> inputs;
		for (NSString *path in imagePaths) {
			if (_cancelled.load()) return @"";
			auto media = mtmd_helper_bitmap_init_from_file(_vision, path.UTF8String, false, mtmd_helper_init_opt_default());
			if (!media.bitmap || mtmd_bitmap_is_audio(media.bitmap)) {
				if (media.bitmap) mtmd_bitmap_free(media.bitmap);
				throw std::runtime_error("An attached image could not be decoded.");
			}
			bitmaps.emplace_back(media.bitmap, mtmd_bitmap_free);
			inputs.push_back(media.bitmap);
		}
		Chunks chunks(mtmd_input_chunks_init(), mtmd_input_chunks_free);
		mtmd_input_text text = {prompt.UTF8String, strlen(prompt.UTF8String), true, true};
		if (mtmd_tokenize(_vision, chunks.get(), &text, inputs.data(), inputs.size()) != 0) throw std::runtime_error("Image prompt preparation failed (image marker mismatch or invalid image).");
		const int count = (int)mtmd_helper_get_n_tokens(chunks.get());
		if (count + maxTokens > (int)llama_n_ctx(_context)) throw std::runtime_error("Image conversation exceeds the 16K context. Start a new chat or attach fewer images.");
		// Vision chunks contain embeddings/M-RoPE positions, not ordinary token
		// IDs. Use normal target decoding for image turns; retain the MTP driver
		// for text-only conversations and reset its state before switching back.
		_cachedTokens.clear();
		if (_mtp) _mtp->reset();
		else llama_memory_clear(llama_get_memory(_context), true);
		auto start = std::chrono::steady_clock::now();
		llama_pos past = 0;
		const size_t nChunks = mtmd_input_chunks_size(chunks.get());
		for (size_t i = 0; i < nChunks; i++) {
			if (_cancelled.load()) return @"";
			@synchronized(self) { _metrics = [NSString stringWithFormat:@"Vision · processing chunk %zu/%zu · %lu image(s)", i + 1, nChunks, (unsigned long)imagePaths.count]; }
			update(@"");
			if (mtmd_helper_eval_chunk_single(_vision, _context, mtmd_input_chunks_get(chunks.get(), i), past, 0, 128, i + 1 == nChunks, &past) != 0) throw std::runtime_error("Vision encoding or image prompt evaluation failed. See App Console / runtime.log.");
		}
		auto decodeStart = std::chrono::steady_clock::now();
		const llama_vocab *vocab = llama_model_get_vocab(_model);
		std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(makeSampler(false), llama_sampler_free);
		common_batch batch(_context);
		std::string output;
		int generated = 0;
		for (; generated < maxTokens && !_cancelled.load(); generated++) {
			llama_token token = llama_sampler_sample(sampler.get(), _context, -1);
			llama_sampler_accept(sampler.get(), token);
			if (llama_vocab_is_eog(vocab, token)) break;
			char piece[1024]; int n = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false);
			if (n > 0) output.append(piece, n);
			if ((generated + 1) % 16 == 0) {
				double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - decodeStart).count();
				@synchronized(self) { _metrics = [NSString stringWithFormat:@"Vision · %d tokens · %.2f tok/s", generated + 1, (generated + 1)/std::max(elapsed, 0.001)]; }
			}
			NSString *current = [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding];
			if (current) update(current);
			batch.clear(); batch.add(token, past++, 0, true);
			if (llama_process(_context, LLAMA_PROCESS_TYPE_DECODE, batch.get()) != 0) throw std::runtime_error("Vision response token evaluation failed.");
		}
		double prefill = std::chrono::duration<double>(decodeStart - start).count();
		double decode = std::chrono::duration<double>(std::chrono::steady_clock::now() - decodeStart).count();
		@synchronized(self) {
			_lastTimings = @{@"vision": @YES, @"mtp": @NO, @"images": @(imagePaths.count), @"prompt_tokens": @(count), @"generated_tokens": @(generated), @"prefill_seconds": @(prefill), @"decode_seconds": @(decode), @"tokens_per_second": @(generated/std::max(decode, 0.001))};
			_metrics = [NSString stringWithFormat:@"Vision · %lu image(s) · %.1fs prefill · %d tokens · %.2f tok/s", (unsigned long)imagePaths.count, prefill, generated, generated/std::max(decode, 0.001)];
		}
		fprintf(runtimeLog ?: stderr, "\nVISION %s\n", self.metrics.UTF8String); if (runtimeLog) fflush(runtimeLog);
		return [[NSString alloc] initWithBytes:output.data() length:output.size() encoding:NSUTF8StringEncoding] ?: @"";
	} catch (const std::exception &exception) {
		_cachedTokens.clear();
		if (error) *error = runtimeError([NSString stringWithUTF8String:exception.what()]);
		return nil;
	}
}
@end
