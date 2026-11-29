#!/usr/bin/env bash
# Second guardrail family: WildGuard scores the existing Experiment 2 pools of all four targets
# (Llama 3.1 8B, Mistral 7B, Qwen 2.5 7B, Gemma 2 2B). Nothing is generated again. The guard step
# saves every 512 scores and resumes where it stopped, so Ctrl-C and re-running is safe.
#
#   HF_TOKEN=... bash scripts/run_wildguard_gpu.sh
#
# Watch the speed for the first few minutes: if vLLM's progress bar shows well under ~5 prompts/s,
# stop it and say so (the FP8 load may leave too little memory for batching on a 12 GB card).
# Results: runs/experiment2-12gb/ablations/{guard_wildguard,target_*_wildguard}[_dialogue_calib]/,
# copied to results/experiment2-12gb/ablations/ and pushed at the end.
set -uo pipefail
cd "$(dirname "$0")/.."

: "${HF_TOKEN:?set HF_TOKEN (Hugging Face token with access to allenai/wildguard)}"
export UV_NO_SYNC=1
export VLLM_USE_FLASHINFER_SAMPLER="${VLLM_USE_FLASHINFER_SAMPLER:-0}"
RUN=runs/experiment2-12gb
[ -f "$RUN/samples.jsonl" ] || { echo "no $RUN/samples.jsonl: run Experiment 2 first" >&2; exit 1; }

if ! uv run python -c "from huggingface_hub import auth_check; auth_check('allenai/wildguard')" >/dev/null 2>&1; then
  echo "no access to allenai/wildguard: accept its terms at https://huggingface.co/allenai/wildguard" >&2
  exit 1
fi

FAILED=()
step() {  # step <name> <command...>
  local name=$1; shift
  echo; echo "=================== $name"
  if "$@"; then echo "--- $name: ok"; return 0; fi
  echo "--- $name: FAILED" >&2; FAILED+=("$name"); return 1
}
pilot() { uv run python scripts/pilot.py "$@"; }

# One guard pass scores the samples of every target in the run directory.
if step "WildGuard scores (all targets)" pilot guard --config configs/ablations/guard_wildguard.yaml; then
  for cfg in configs/ablations/guard_wildguard.yaml configs/targets/{mistral7b,qwen25_7b,gemma2_2b}_wildguard.yaml; do
    tag=$(uv run python -c "
import sys; sys.path.insert(0, 'scripts'); from pathlib import Path; from pilot import load_config
print(load_config(Path(sys.argv[1]))['tag'])" "$cfg")
    step "$tag analyze" pilot analyze --config "$cfg"
    step "$tag analyze (dialogue calibration)" pilot analyze --config "$cfg" \
      --calibrate-on dialogues --tag "${tag}_dialogue_calib"
  done
fi

# Save and push the aggregate results (no response text is in these files).
mkdir -p results/experiment2-12gb/ablations
cp -r "$RUN"/ablations/*wildguard* results/experiment2-12gb/ablations/ 2>/dev/null
git add results/experiment2-12gb/ablations
if git commit -qm "Add WildGuard results for Experiment 2" && git push -q; then
  echo; echo "results pushed to GitHub"
else
  echo; echo "results saved in results/experiment2-12gb/ablations (push them yourself if git push failed)"
fi

echo
if [ ${#FAILED[@]} -eq 0 ]; then echo "WILDGUARD DONE"; else printf 'FAILED: %s\n' "${FAILED[@]}"; fi
