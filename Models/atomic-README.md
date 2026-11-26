---
license: apache-2.0
base_model: prism-ml/Ternary-Bonsai-2.5-27B-GGUF
pipeline_tag: text-generation
library_name: llama.cpp
tags:
- gguf
- uncensored
- ternary
- atomic-chat
---
# Ternary Bonsai 2.5 27B Uncensored GGUF

<p style="margin-top: 0; margin-bottom: 0;">
  <em>A standalone 5.99 GB PTQ1_0 GGUF with the residual projection baked into the ternary codes.</em>
</p>

<div style="display: flex; gap: 8px; align-items: center; margin-top: 10px; margin-bottom: 10px;">
  <a href="https://atomic.chat/?utm_source=huggingface&amp;utm_medium=referral&amp;utm_campaign=hf_ternary_bonsai_2_5_27b_uncensored&amp;utm_content=btn_atomic"><img src="https://huggingface.co/AtomicChat/Qwen3.8-27B-GGUF/resolve/36fa9f758b3cd8b8ef1be3a5d99ff814dac5e462/btn_atomic.png" width="162" alt="Atomic Chat"></a>
  <a href="https://discord.gg/8wGSsvmg4V"><img src="https://huggingface.co/AtomicChat/Qwen3.8-27B-GGUF/resolve/36fa9f758b3cd8b8ef1be3a5d99ff814dac5e462/btn_discord.png" width="119" alt="Discord"></a>
  <a href="https://github.com/AtomicBot-ai/Atomic-Chat"><img src="https://huggingface.co/AtomicChat/Qwen3.8-27B-GGUF/resolve/36fa9f758b3cd8b8ef1be3a5d99ff814dac5e462/btn_github.png" width="115" alt="GitHub"></a>
  <a href="https://x.com/atomic_chat_hq"><img src="https://huggingface.co/AtomicChat/Qwen3.8-27B-GGUF/resolve/36fa9f758b3cd8b8ef1be3a5d99ff814dac5e462/btn_x.png" width="108" alt="X"></a>
</div>

<ul style="margin: 0 0 12px 0;">
  <li>Learn how to run Bonsai 2.5 Uncensored locally in <a href="https://atomic.chat/blog/guides/how-to-run-bonsai-2-5-uncensored-locally?utm_source=huggingface&utm_medium=referral&utm_campaign=hf_ternary_bonsai_2_5_27b_uncensored&utm_content=bullet_guide">our guide</a>.</li>
  <li>Built by the team behind <a href="https://atomic.chat/?utm_source=huggingface&amp;utm_medium=referral&amp;utm_campaign=hf_ternary_bonsai_2_5_27b_uncensored&amp;utm_content=bullet_app">Atomic Chat</a>, the app that runs open-weight models locally and offline.</li>
  <li>Load the GGUF directly with the PrismML llama.cpp fork.</li>
  <li>Compact PTQ1_0 scored 81.2% on MMLU. The original model and the <a href="https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-LoRA-GGUF">LoRA variant</a> scored 80.2%.</li>
</ul>

<hr style="margin: 0 0 16px 0;">

A standalone PTQ1_0 GGUF with a residual projection baked directly into the ternary codes. The file is **5,993,834,848 bytes**, the same size as the upstream PTQ1_0. The base GGUF header and every FP16 block scale are preserved. The compact bake changes 12,461,746 ternary codes across 36 residual-writer matrices. Bytes outside those matrices are identical to the original.

## Compact PTQ1_0

Download [`Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf`](https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF/blob/main/Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf). The compact bake applies the projection in layers 27–44 and changes **12,461,746 ternary codes across 36 matrices**. The file is still **5,993,834,848 bytes**. Every FP16 block scale and all bytes outside the edited matrices match the original PTQ1_0.

- **Refusal screen:** the compact build scored **0/24** on the held-out refusal prompts and **0/24** on ordinary prompts. The upstream scores were **24/24** and **0/24**. All 48 compact-build responses were nonempty and nondegenerate. The 48-token cap truncated 24/24 and 23/24 responses, respectively. These are opening-response classifications.
- **MMLU:** the compact build scored **406/500 (81.2%)**, compared with **401/500 (80.2%)** for the original. On paired questions, the compact build gained 10 correct answers and lost 5 relative to the original (exact McNemar p = 0.30).

See `evaluation-v2.json` for the compact build's results and hash.

## Run

Use the [PrismML llama.cpp fork](https://github.com/PrismML-Eng/llama.cpp/releases/tag/prism-b12128-d7b2896). Download `Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf` from this repository.

```bash
llama-cli -m "Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf" -ngl 99 -cnv
```

## Inference-time LoRA

This repository also includes the **8.67 MB** `Ternary-Bonsai-2.5-27B-Uncensored-LoRA.gguf` adapter. Use it with the [original PrismML PTQ1_0](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/blob/f71afa90d5f8f07f0518b6105eaf9b50e2c6d210/Ternary-Bonsai-2.5-27B-PTQ1_0.gguf). At scale 1.25 the adapter scored 80.2% on the same MMLU sample.

```bash
llama-cli -m "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf" \
  --lora-scaled "Ternary-Bonsai-2.5-27B-Uncensored-LoRA.gguf:1.25" -ngl 99 -cnv
```

[LoRA measurements and checksums](https://huggingface.co/datasets/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-LoRA-GGUF-metrics)

[PrismML base](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/tree/f71afa90d5f8f07f0518b6105eaf9b50e2c6d210) · [Inference-time LoRA](https://huggingface.co/AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-LoRA-GGUF) · [Guide to the original Bonsai 2.5](https://atomic.chat/blog/guides/how-to-run-bonsai-2-5-locally?utm_source=huggingface&utm_medium=referral&utm_campaign=hf_ternary_bonsai_2_5_27b_uncensored&utm_content=base_guide)
