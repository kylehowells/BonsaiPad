#pragma once
#include "../Vendor/llama.cpp/common/common.h"
#include "../Vendor/llama.cpp/common/speculative.h"
#include <atomic>
#include <chrono>
#include <functional>
#include <memory>
#include <stdexcept>

// One-token MTP verification, following Prism's speculative-simple driver.
// The target sampler verifies every draft; recurrent snapshots provide bounded rollback.
class BonsaiSpeculation {
	llama_context *_target;
	std::unique_ptr<llama_context, decltype(&llama_free)> _draft;
	common_params_speculative _params;
	common_speculative_ptr _spec;
	using Clock = std::chrono::steady_clock;
public:
	struct Timings { double prefill = 0, decode = 0; int generated = 0, reused = 0, drafted = 0, accepted = 0; };
	BonsaiSpeculation(llama_model *model, llama_context *target, llama_context_params params)
	: _target(target), _draft(nullptr, llama_free) {
		params.ctx_type = LLAMA_CONTEXT_TYPE_MTP;
		params.ctx_other = target;
		_draft.reset(llama_init_from_model(model, params));
		if (!_draft) throw std::runtime_error("MTP context allocation failed");
		_params.types = {COMMON_SPECULATIVE_TYPE_DRAFT_MTP};
		_params.draft.ctx_tgt = target;
		_params.draft.ctx_dft = _draft.get();
		_params.draft.n_max = 1;
		_params.draft.n_min = 0;
		_params.draft.p_min = 0.6f;
		_params.draft.n_gpu_layers = 99;
		reset();
	}
	void reset() {
		_spec.reset();
		llama_memory_clear(llama_get_memory(_target), true);
		llama_memory_clear(llama_get_memory(_draft.get()), true);
		_spec.reset(common_speculative_init(_params, 1));
		if (!_spec) throw std::runtime_error("MTP initialization failed");
	}
	Timings generate(const std::vector<llama_token> &tokens, std::vector<llama_token> &cache,
		llama_sampler *sampler, int maxTokens, bool benchmark, std::atomic<bool> &cancelled,
		const std::function<void(llama_token, int, double)> &emit) {
		Timings stats;
		const bool reuse = !benchmark && !cache.empty() && cache.size() < tokens.size() &&
			std::equal(cache.begin(), cache.end(), tokens.begin());
		if (!reuse) { reset(); cache.clear(); }
		stats.reused = (int)cache.size();
		auto start = Clock::now();
		common_batch batch(_target);
		const int prefillEnd = (int)tokens.size() - 1;
		for (int pos = stats.reused; pos < prefillEnd; pos += 128) {
			if (cancelled.load()) { cache.clear(); return stats; }
			batch.clear();
			int n = std::min(128, prefillEnd - pos);
			for (int i = 0; i < n; ++i) batch.add(tokens[pos+i], pos+i, 0, false);
			if (llama_process(_target, LLAMA_PROCESS_TYPE_DECODE, batch.get()) != 0 ||
				!common_speculative_flush_lean(_spec.get(), batch) || !common_speculative_process(_spec.get(), batch))
				throw std::runtime_error("MTP prompt processing failed");
			cache.insert(cache.end(), tokens.begin()+pos, tokens.begin()+pos+n);
		}
		common_speculative_begin(_spec.get(), 0, cache);
		auto decodeStart = Clock::now();
		stats.prefill = std::chrono::duration<double>(decodeStart-start).count();
		llama_token last = tokens.back();
		const llama_vocab *vocab = llama_model_get_vocab(llama_get_model(_target));
		bool ended = false;
		while (stats.generated < maxTokens && !cancelled.load() && !ended) {
			const int past = (int)cache.size();
			std::vector<llama_token> draft;
			auto &request = common_speculative_get_draft_params(_spec.get(), 0);
			request = {};
			request.n_max = std::max(0, std::min({1, maxTokens-stats.generated-1, (int)llama_n_ctx(_target)-past-2}));
			// Upstream treats n_max == 0 as "no override", so disable drafting explicitly at the budget boundary.
			request.drafting = request.n_max > 0;
			request.pos0 = past;
			request.id_last = last;
			request.prompt = &cache;
			request.result = &draft;
			common_speculative_draft(_spec.get());
			if (draft.size() > 1) throw std::runtime_error("MTP exceeded its rollback window");
			if (!llama_memory_seq_rm(llama_get_memory(_draft.get()), 0, past, -1))
				throw std::runtime_error("MTP draft rollback failed");
			batch.clear();
			batch.add(last, past, 0, true);
			if (!draft.empty()) batch.add(draft[0], past+1, 0, true);
			if (llama_process(_target, LLAMA_PROCESS_TYPE_DECODE, batch.get()) != 0 ||
				!common_speculative_flush_lean(_spec.get(), batch) || !common_speculative_process(_spec.get(), batch))
				throw std::runtime_error("MTP verification failed");
			std::vector<llama_token> accepted;
			for (int i = 0; i <= (int)draft.size(); ++i) {
				llama_token token = llama_sampler_sample(sampler, _target, i);
				llama_sampler_accept(sampler, token);
				accepted.push_back(token);
				if (i == (int)draft.size() || token != draft[i]) break;
			}
			stats.drafted += (int)draft.size();
			stats.accepted += (int)accepted.size()-1;
			common_speculative_accept(_spec.get(), 0, (uint16_t)accepted.size()-1);
			for (llama_token token : accepted) {
				cache.push_back(last);
				last = token;
				if (!benchmark && llama_vocab_is_eog(vocab, token)) { ended = true; break; }
				++stats.generated;
				emit(token, stats.generated, std::chrono::duration<double>(Clock::now()-decodeStart).count());
			}
			const int keep = (int)cache.size();
			if (!llama_memory_seq_rm(llama_get_memory(_target), 0, keep, -1) ||
				!llama_memory_seq_rm(llama_get_memory(_draft.get()), 0, keep, -1))
				throw std::runtime_error("MTP state rollback failed");
		}
		stats.decode = std::chrono::duration<double>(Clock::now()-decodeStart).count();
		if (cancelled.load()) cache.clear();
		return stats;
	}
};
