#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Models
curl -fL --retry 5 -C - -o Models/Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF/resolve/500fdfc33ca0baaa2e59230b8d20a9062ab188fa/Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf
curl -fL --retry 5 -C - -o Models/Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/28a7093cc25bc151cc2b284c5570f12ce343fdcf/Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf
shasum -a 256 -c Models/SHA256SUMS
