// clang++ -O3 -std=c++17 Scripts/repack-native.cpp -I Vendor/llama.cpp/ggml/include \
//   -L <mac-runtime-dir> -lggml-base -Wl,-rpath,<absolute-mac-runtime-dir> -o /tmp/bonsai-repack
#include "../App/BonsaiPacking.hpp"
#include <iostream>

int main(int argc, char **argv) {
	if (argc != 3) { std::cerr << "Usage: repack-native input.gguf output.gguf\n"; return 2; }
	if (FILE *existing = fopen(argv[2], "rb")) { fclose(existing); std::cerr << "Output already exists\n"; return 2; }
	try {
		bonsai::repack(argv[1], argv[2], [](double p) {
			static int last = -1;
			int percent = int(p * 100);
			if (percent != last) { last = percent; std::cout << percent << "%\n" << std::flush; }
		});
	} catch (const std::exception &e) { std::cerr << e.what() << '\n'; return 1; }
}
