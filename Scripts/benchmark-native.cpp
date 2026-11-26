#include "../App/BonsaiSpeculation.hpp"
#include "../Vendor/llama.cpp/vendor/nlohmann/json.hpp"
#include <fstream>
#include <iostream>
#include <sstream>

int main(int argc, char **argv) {
	if (argc < 4) return 2;
	bool mtp = argc > 4 && std::string(argv[4]) == "--mtp";
	try {
		ggml_backend_load_all(); llama_backend_init();
		auto mp = llama_model_default_params(); mp.n_gpu_layers = 99; mp.load_mtp = mtp; mp.load_mode = LLAMA_LOAD_MODE_MMAP;
		std::unique_ptr<llama_model, decltype(&llama_model_free)> model(llama_model_load_from_file(argv[1], mp), llama_model_free);
		if (!model) throw std::runtime_error("model load failed");
		auto cp = llama_context_default_params(); cp.n_ctx = 16384; cp.n_batch = 128; cp.n_ubatch = 64;
		cp.n_seq_max = 1; cp.n_threads = cp.n_threads_batch = 4; cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
		cp.n_rs_seq = mtp ? 1 : 0; cp.n_outputs_max = mtp ? 2 : 0; cp.n_outputs_max_per_seq = mtp ? 2 : 0;
		std::unique_ptr<llama_context, decltype(&llama_free)> ctx(llama_init_from_model(model.get(), cp), llama_free);
		if (!ctx) throw std::runtime_error("context load failed");
		std::unique_ptr<BonsaiSpeculation> spec;
		if (mtp) spec = std::make_unique<BonsaiSpeculation>(model.get(), ctx.get(), cp);
		std::ifstream promptFile(argv[2]); std::stringstream contents; contents << promptFile.rdbuf();
		const auto *vocab = llama_model_get_vocab(model.get());
		auto tokenize = [&](const std::string &text) {
			int n = -llama_tokenize(vocab, text.data(), (int)text.size(), nullptr, 0, true, true);
			std::vector<llama_token> tokens(n); llama_tokenize(vocab, text.data(), (int)text.size(), tokens.data(), n, true, true); return tokens;
		};
		std::atomic<bool> cancel(false);
		nlohmann::ordered_json report = {{"model", argv[1]}, {"mtp", mtp}, {"runs", nlohmann::ordered_json::array()}};
		std::vector<llama_token> cache;
		for (int run = 0; run < 3; ++run) {
			auto tokens = tokenize(contents.str());
			std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(llama_sampler_init_greedy(), llama_sampler_free);
			std::string output; std::vector<llama_token> generated;
			auto emit = [&](llama_token token, int, double) {
				generated.push_back(token); char piece[1024]; int n = llama_token_to_piece(vocab, token, piece, sizeof(piece), 0, false); if (n > 0) output.append(piece,n);
			};
			BonsaiSpeculation::Timings stats;
			if (spec) stats = spec->generate(tokens, cache, sampler.get(), 256, true, cancel, emit);
			else {
				llama_memory_clear(llama_get_memory(ctx.get()), true);
				auto start = std::chrono::steady_clock::now();
				for (int pos = 0; pos < (int)tokens.size(); pos += 128) {
					auto b = llama_batch_get_one(tokens.data()+pos, std::min(128, (int)tokens.size()-pos));
					if (llama_decode(ctx.get(), b) != 0) throw std::runtime_error("prefill failed");
				}
				auto decodeStart = std::chrono::steady_clock::now(); stats.prefill = std::chrono::duration<double>(decodeStart-start).count();
				for (int i = 0; i < 256; ++i) {
					llama_token token = llama_sampler_sample(sampler.get(), ctx.get(), -1); llama_sampler_accept(sampler.get(), token); emit(token,i+1,0);
					auto b = llama_batch_get_one(&token,1); if (llama_decode(ctx.get(),b) != 0) throw std::runtime_error("decode failed");
				}
				stats.decode = std::chrono::duration<double>(std::chrono::steady_clock::now()-decodeStart).count(); stats.generated = 256;
			}
			report["runs"].push_back({{"output",output},{"tokens",generated},{"prompt_tokens",tokens.size()},{"prefill_seconds",stats.prefill},{"decode_seconds",stats.decode},{"tokens_per_second",stats.generated/stats.decode},{"drafted",stats.drafted},{"accepted",stats.accepted}});
			std::ofstream(argv[3]) << report.dump(2) << '\n';
			std::cout << run+1 << ": " << stats.generated/stats.decode << " t/s, " << stats.accepted << '/' << stats.drafted << " accepted\n" << std::flush;
		}
	} catch (const std::exception &e) { std::cerr << e.what() << '\n'; return 1; }
}
