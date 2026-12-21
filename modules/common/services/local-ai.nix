# 3-node Tailnet hybrid AI architecture (NixOS and macOS). Platform halves in
# ../nixos/services/local-ai.nix and ../darwin/services/local-ai.nix run the
# inference engine (llama-server or mlx_lm.server), optional LiteLLM hub, and
# optional whisper-server on localhost behind Caddy (services.reverse-proxy).
#
#   http://<host>:<port>/v1        This node's inference backend (Tailnet-only)
#   http://<host>:<hub.port>/v1    Unified LiteLLM router (Tailnet-only)
#   https://<host>.<tailnet>/whisper/  Local Whisper STT server (via Caddy)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.services.local-ai;
  inherit (pkgs.stdenv.hostPlatform) isDarwin;

  settingsFormat = pkgs.formats.yaml { };
  internal = config.services.reverse-proxy.privateRanges;

  defaultModels = {
    coder = {
      repo = "unsloth/Qwen3.6-35B-A3B-GGUF";
      file = if isDarwin then "Qwen3.6-35B-A3B-UD-IQ4_XS.gguf" else "Qwen3.6-35B-A3B-UD-Q4_K_XL.gguf";
      mlxModel = null;
      extraArgs = [
        "--temp"
        "0.6"
        "--top-p"
        "0.95"
        "--top-k"
        "20"
        "--min-p"
        "0"
      ]
      ++ lib.optionals (!isDarwin && (cfg.gpuAcceleration or null) == "cuda") [
        "-ot"
        ".ffn_.*_exps.=CPU"
      ];
    };
    reason = {
      repo = "unsloth/gemma-4-31B-it-GGUF";
      file = "gemma-4-31B-it-Q4_K_M.gguf";
      mlxModel = "mlx-community/gemma-4-31b-it-4bit";
      extraArgs = [ ];
    };
    fast = {
      repo = "unsloth/Qwen3.5-9B-GGUF";
      file = "Qwen3.5-9B-UD-Q4_K_XL.gguf";
      mlxModel = null;
      extraArgs = [ ];
    };
  };

  pullCommand = pkgs.writeShellScript "llama-models-pull" ''
    export HF_HOME=${lib.escapeShellArg "${cfg.modelDir}/.hf"} HF_HUB_DISABLE_TELEMETRY=1
    status=0
    pull() {
      local repo=$1 dir=$2 file=$3
      ${lib.getExe pkgs.huggingface-cli} download "$repo" "$file" --local-dir "$dir" || status=1
    }
    ${lib.optionalString (cfg.engine == "llama-cpp") ''
      pull ${lib.escapeShellArg cfg.model.repo} ${lib.escapeShellArg "${cfg.modelDir}/${cfg.model.repo}"} ${lib.escapeShellArg cfg.model.file}
    ''}
    ${lib.optionalString
      (cfg.stt.enable && cfg.stt.modelPath == "${cfg.modelDir}/ggml-large-v3-turbo.bin")
      ''
        pull "ggerganov/whisper.cpp" ${lib.escapeShellArg cfg.modelDir} "ggml-large-v3-turbo.bin"
      ''
    }
    exit $status
  '';

  # Per-role defaults sized to fill each node's VRAM / unified memory with system headroom:
  # - fast (zephyrus, RTX 5070 Ti 12GB, Qwen3.5-9B ~6GB): 128k / 2 = 64k/slot
  # - coder/balanced (legion, RTX 4080 16GB, Qwen3.6-35B MoE CPU-offloaded ~8.7GB): 256k / 2 = 128k/slot
  # - reason/deep (macbook-pro, M1 Pro 32GB, Gemma 4 31B ~18.3GB): 128k / 1 = 128k/slot
  roleDefaults = {
    fast = {
      contextSize = 131072;
      parallel = 2;
    };
    coder = {
      contextSize = 262144;
      parallel = 2;
    };
    reason = {
      contextSize = 131072;
      parallel = 1;
    };
  };

  nodeDefaults = {
    local-fast = {
      host = "zephyrus";
      port = 8083;
      model = "qwen3.5-9b";
      inherit (roleDefaults.fast) contextSize parallel;
    };
    local-balanced = {
      host = "legion";
      port = 8081;
      model = "qwen3.6-35b-a3b";
      inherit (roleDefaults.coder) contextSize parallel;
    };
    local-deep = {
      host = "macbook-pro";
      port = 8082;
      model = "gemma-4-31b";
      inherit (roleDefaults.reason) contextSize parallel;
    };
  };

  mkNodeMeta = name: fallback:
    let
      n = cfg.nodes.${name} or fallback;
      ctx = if (n.contextSize or null) != null then n.contextSize else fallback.contextSize;
      par = if (n.parallel or null) != null then n.parallel else fallback.parallel;
    in
    {
      base_url = "http://${n.host}:${toString n.port}";
      inherit (n) model;
      default_slot_ctx = ctx / par;
    };

  autoRouterNodesJson = builtins.toJSON (lib.mapAttrs mkNodeMeta nodeDefaults);
  fastNode = cfg.nodes.local-fast or nodeDefaults.local-fast;
  balancedNode = cfg.nodes.local-balanced or nodeDefaults.local-balanced;

  autoRouterDir = pkgs.writeTextDir "auto_router.py" ''
    import asyncio
    import json
    import logging
    import re
    import time
    import urllib.request
    from litellm.integrations.custom_logger import CustomLogger

    logger = logging.getLogger("tailnet_auto_router")

    FAST_BASE_URL = "http://${fastNode.host}:${toString fastNode.port}"
    FAST_URL = f"{FAST_BASE_URL}/v1/chat/completions"
    FAST_MODEL = "${fastNode.model}"
    LOCAL_NODES = json.loads(${builtins.toJSON autoRouterNodesJson})
    LOCAL_CTX_CACHE_TTL = 60.0
    _node_ctx_cache: dict[str, tuple[float, int]] = {}
    ROUTED_MODELS = ("auto", "auto-private", "local", "cloud")
    COMPLEXITY_RE = re.compile(r"\b(EASY|BALANCED|DEEP)\b", re.IGNORECASE)
    SENSITIVITY_RE = re.compile(r"\b(PUBLIC|PRIVATE)\b", re.IGNORECASE)
    VOICE_TRANSCRIPT_RE = re.compile(
        r"<untrusted-voice-transcript>\s*(.*?)\s*</untrusted-voice-transcript>",
        re.IGNORECASE | re.DOTALL,
    )
    ATTACHMENT_NOISE_RE = re.compile(
        r"\[User sent [^\]]*\]|MEDIA:\S+",
        re.IGNORECASE,
    )
    SECRET_RE = re.compile(
        r"("
        r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"
        r"|\bsk-[A-Za-z0-9_-]{16,}"
        r"|\bAKIA[0-9A-Z]{16}\b"
        r"|\bgh[pousr]_[A-Za-z0-9]{20,}\b"
        r"|\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+"
        r"|\b[A-Z0-9_]*(?:API_KEY|MASTER_KEY|SECRET|PASSWORD|TOKEN)\s*=\s*\S+"
        r"|\.ts\.net\b"
        r")",
        re.IGNORECASE,
    )

    DEEP_KEYWORDS = (
        "architecture",
        "concurrency",
        "distributed",
        "deadlock",
        "race condition",
        "threat model",
        "system design",
        "migration plan",
    )
    BALANCED_KEYWORDS = (
        "def ",
        "fn ",
        "func ",
        "class ",
        "import ",
        "refactor",
        "unit test",
        "debug",
        "stack trace",
        "traceback",
        "fix bug",
        "implement",
        "analyze",
        "analyse",
        "review",
        "compare",
        "tradeoff",
        "trade-off",
        "```",
    )
    PRIVATE_KEYWORDS = (
        "confidential",
        "internal only",
        "nda",
        "salary",
        "passport",
        "iban",
        "bank account",
        "medical",
        "patient",
        "ssn",
    )


    def _extract_prompt(data: dict) -> str:
        messages = data.get("messages")
        if isinstance(messages, list):
            for msg in reversed(messages):
                if not isinstance(msg, dict) or msg.get("role") != "user":
                    continue
                content = msg.get("content")
                if isinstance(content, str):
                    return content
                if isinstance(content, list):
                    parts = [
                        item.get("text", "")
                        for item in content
                        if isinstance(item, dict) and item.get("type") == "text"
                    ]
                    text = "\n".join(p for p in parts if p)
                    if text:
                        return text
        inp = data.get("input")
        return inp if isinstance(inp, str) else ""


    def _node_slot_ctx_sync(node_name: str) -> int:
        node = LOCAL_NODES.get(node_name)
        if not node:
            return 0
        now = time.monotonic()
        cached = _node_ctx_cache.get(node_name)
        if cached and (now - cached[0]) < LOCAL_CTX_CACHE_TTL:
            return cached[1]
        ctx = int(node["default_slot_ctx"])
        try:
            req = urllib.request.Request(
                f"{node['base_url']}/v1/models",
                headers={"Authorization": "Bearer local"},
                method="GET",
            )
            with urllib.request.urlopen(req, timeout=1.0) as resp:
                body = json.loads(resp.read().decode("utf-8"))
            for item in body.get("data") or []:
                meta = item.get("meta") if isinstance(item, dict) else None
                n_ctx = meta.get("n_ctx") if isinstance(meta, dict) else None
                if isinstance(n_ctx, int) and n_ctx > 0:
                    ctx = n_ctx
                    break
        except Exception:
            pass
        _node_ctx_cache[node_name] = (now, ctx)
        return ctx


    def _max_input_tokens(slot_ctx: int) -> int:
        # Reserve 15% (clamped to [1024, 8192]) for generation output.
        reserve = max(1024, min(8192, int(slot_ctx * 0.15)))
        return max(0, slot_ctx - reserve)


    def _pick_local_fit(preferred: str, est_tokens: int) -> tuple[str, int]:
        order = {
            "local-fast": ("local-fast", "local-balanced", "local-deep"),
            "local-balanced": ("local-balanced", "local-deep"),
            "local-deep": ("local-deep", "local-balanced"),
        }.get(preferred, (preferred,))
        best = (preferred, 0)
        for name in order:
            max_in = _max_input_tokens(_node_slot_ctx_sync(name))
            if est_tokens <= max_in:
                return name, max_in
            if max_in >= best[1]:
                best = (name, max_in)
        return best


    def _estimate_tokens(data: dict) -> int:
        chars = 0
        for key in ("messages", "tools", "input"):
            val = data.get(key)
            if not val:
                continue
            if isinstance(val, str):
                chars += len(val)
            else:
                try:
                    chars += len(json.dumps(val, ensure_ascii=False))
                except Exception:
                    chars += len(str(val))
        return chars // 4


    def _clean_for_classifier(text: str) -> str:
        transcripts = [m.strip() for m in VOICE_TRANSCRIPT_RE.findall(text) if m.strip()]
        if transcripts:
            return " ".join(transcripts)
        cleaned = ATTACHMENT_NOISE_RE.sub(" ", text)
        return " ".join(cleaned.split()).strip()


    def _heuristic_complexity(text: str, has_tools: bool) -> str:
        lower = text.lower()
        if len(text) > 4000 or any(k in lower for k in DEEP_KEYWORDS):
            return "DEEP"
        if has_tools or len(text) > 800 or any(k in lower for k in BALANCED_KEYWORDS):
            return "BALANCED"
        return "EASY"


    def _heuristic_private(text: str) -> bool:
        lower = text.lower()
        return any(k in lower for k in PRIVATE_KEYWORDS)


    def _classify_sync(text: str) -> tuple[str | None, bool]:
        payload = json.dumps(
            {
                "model": FAST_MODEL,
                "messages": [
                    {
                        "role": "system",
                        "content": (
                            "Classify the request into TWO words: <COMPLEXITY> <SENSITIVITY>.\n"
                            "COMPLEXITY: EASY, BALANCED, or DEEP.\n"
                            "- EASY: simple Q&A, commit message, regex, short summary.\n"
                            "- BALANCED: coding, debugging, tests, doc review, explanation, tool loops.\n"
                            "- DEEP: deep architecture, concurrency bugs, complex system design.\n"
                            "SENSITIVITY: PUBLIC or PRIVATE.\n"
                            "- PRIVATE: personal data, credentials, private/work/NDA/internal info.\n"
                            "- PUBLIC: general technical questions, OSS code, public concepts.\n"
                            "Reply ONLY two words, e.g.: BALANCED PUBLIC"
                        ),
                    },
                    {"role": "user", "content": text[:1500]},
                ],
                "max_tokens": 8,
                "temperature": 0.0,
                "chat_template_kwargs": {"enable_thinking": False},
            }
        ).encode("utf-8")
        req = urllib.request.Request(
            FAST_URL,
            data=payload,
            headers={
                "Content-Type": "application/json",
                "Authorization": "Bearer local",
            },
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=2.0) as resp:
            body = json.loads(resp.read().decode("utf-8"))
        choices = body.get("choices") or []
        if not choices:
            return None, False
        content = ((choices[0].get("message") or {}).get("content") or "").strip()
        c_match = COMPLEXITY_RE.search(content)
        s_match = SENSITIVITY_RE.search(content)
        complexity = c_match.group(1).upper() if c_match else None
        is_private = bool(s_match and s_match.group(1).upper() == "PRIVATE")
        return complexity, is_private


    class TailnetAutoRouter(CustomLogger):
        async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
            if not isinstance(data, dict):
                return data
            model = data.get("model")
            if model not in ROUTED_MODELS:
                return data

            text = _extract_prompt(data)
            classify_text = _clean_for_classifier(text)
            has_tools = bool(data.get("tools"))
            est_tokens = _estimate_tokens(data)
            secret_hit = bool(text and SECRET_RE.search(text))

            complexity = None
            classified_private = False
            classifier_ok = False
            if classify_text:
                try:
                    complexity, classified_private = await asyncio.to_thread(
                        _classify_sync, classify_text
                    )
                    classifier_ok = complexity is not None
                except Exception:
                    complexity = None

            if complexity is None:
                complexity = _heuristic_complexity(classify_text or text, has_tools)
                classified_private = _heuristic_private(classify_text or text)

            slot_max = 0
            if model == "local" or (secret_hit and model != "cloud"):
                # Strictly local Tailnet GPUs (also forced when obvious secrets/keys are detected).
                if complexity == "DEEP":
                    preferred = "local-deep"
                elif complexity == "BALANCED":
                    preferred = "local-balanced"
                else:
                    preferred = "local-fast" if classifier_ok else "local-balanced"
                target, slot_max = await asyncio.to_thread(_pick_local_fit, preferred, est_tokens)
            elif model == "cloud":
                # Free cloud tiers first; paid frontier only for DEEP.
                if complexity == "DEEP":
                    target = "cloud-deep"
                elif complexity == "BALANCED":
                    target = "cloud-balanced"
                else:
                    target = "cloud-fast"
            else:
                # One-way sensitivity guardrail: `auto` may escalate to private, never downgrade `auto-private`.
                is_private = model == "auto-private" or classified_private
                if complexity == "DEEP":
                    target = "cloud-deep"
                elif complexity == "BALANCED":
                    # TODO: restore `cloud-code` for non-private once OpenCode Go ($10/mo) is subscribed.
                    target, slot_max = await asyncio.to_thread(
                        _pick_local_fit, "local-balanced", est_tokens
                    )
                elif is_private:
                    preferred = "local-fast" if classifier_ok else "local-balanced"
                    target, slot_max = await asyncio.to_thread(
                        _pick_local_fit, preferred, est_tokens
                    )
                elif classifier_ok:
                    fast_max = _max_input_tokens(await asyncio.to_thread(_node_slot_ctx_sync, "local-fast"))
                    if est_tokens <= fast_max:
                        target, slot_max = "local-fast", fast_max
                    else:
                        target = "cloud-fast"
                else:
                    target = "cloud-fast"

            logger.info(
                "route %s -> %s (complexity=%s private=%s clf_ok=%s est_tok=%d slot_max=%d tools=%s secret=%s)",
                model,
                target,
                complexity,
                classified_private,
                classifier_ok,
                est_tokens,
                slot_max,
                has_tools,
                secret_hit,
            )
            data["model"] = target
            return data


    router_hook = TailnetAutoRouter()
  '';

  autoRouterFile = "${autoRouterDir}/auto_router.py";

  localDescriptions = {
    local-fast = "Local fast tier (zephyrus, Qwen3.5 9B, €0 Tailnet-only)";
    local-balanced = "Local balanced tier (legion, Qwen3.6 35B-A3B MoE, €0 Tailnet-only)";
    local-deep = "Local deep tier (macbook-pro, Gemma 4 31B MLX, €0 Tailnet-only)";
  };

  localNodeEntries = lib.mapAttrsToList (name: node: {
    model_name = name;
    litellm_params = {
      model = "openai/${node.model}";
      api_base = "http://${node.host}:${toString node.port}/v1";
      api_key = "local";
    };
    model_info = {
      description = localDescriptions.${name} or "Local Tailnet inference node";
    };
  }) cfg.nodes;

  hubSettings = {
    model_list =
      localNodeEntries
      # --- CLOUD FAST (free high-TPS models) ---
      ++ [
        {
          model_name = "cloud-fast";
          litellm_params = {
            model = "groq/llama-3.3-70b-versatile";
            api_key = "os.environ/GROQ_API_KEY";
          };
          model_info.description = "Cloud fast tier: free high-throughput models (non-sensitive only)";
        }
      ]
      ++ (map
        (m: {
          model_name = "cloud-fast";
          litellm_params = {
            model = "openai/${m}";
            api_base = "https://router.bynara.id/v1";
            api_key = "os.environ/NARAROUTER_API_KEY";
          };
          model_info.description = "Cloud fast tier: free high-throughput models (non-sensitive only)";
        })
        [
          "glm-5.3-flash-free"
          "mistral-medium-free"
        ]
      )
      ++ (map
        (m: {
          model_name = "cloud-fast";
          litellm_params = {
            model = "openai/${m}";
            api_base = "https://zenmux.ai/api/v1";
            api_key = "os.environ/ZENMUX_API_KEY";
          };
          model_info.description = "Cloud fast tier: free high-throughput models (non-sensitive only)";
        })
        [
          "deepseek/deepseek-v4-flash"
          "z-ai/glm-4.7-flash-free"
        ]
      )
      # --- CLOUD BALANCED (strong free coding & reasoning models) ---
      ++ (map
        (m: {
          model_name = "cloud-balanced";
          litellm_params = {
            model = "openrouter/${m}";
            api_key = "os.environ/OPENROUTER_API_KEY";
          };
          model_info.description = "Cloud balanced tier: strong free models (non-sensitive only)";
        })
        [
          "z-ai/glm-5.3:free"
          "nvidia/nemotron-3-ultra-550b-a55b:free"
          "prime-intellect/intellect-4:free"
          "google/gemma-4-31b-it:free"
          "recursive/flint-v1.1:free"
        ]
      )
      ++ (map
        (m: {
          model_name = "cloud-balanced";
          litellm_params = {
            model = "openai/${m}";
            api_base = "https://router.bynara.id/v1";
            api_key = "os.environ/NARAROUTER_API_KEY";
          };
          model_info.description = "Cloud balanced tier: strong free models (non-sensitive only)";
        })
        [
          "deepseek-v4.1-flash"
          "gpt-6-luna-free"
        ]
      )
      ++ [
        {
          model_name = "cloud-balanced";
          litellm_params = {
            model = "openai/deepseek/deepseek-v4-pro-0813-free";
            api_base = "https://api.tokenrouter.com/v1";
            api_key = "os.environ/TOKENROUTER_API_KEY";
          };
          model_info.description = "Cloud balanced tier: strong free models (non-sensitive only)";
        }
        {
          model_name = "cloud-balanced";
          litellm_params = {
            model = "openai/deepseek/deepseek-v4.1-flash";
            api_base = "https://zenmux.ai/api/v1";
            api_key = "os.environ/ZENMUX_API_KEY";
          };
          model_info.description = "Cloud balanced tier: strong free models (non-sensitive only)";
        }
      ]
      # TODO(subscription): OpenCode Go ($10/mo) is not subscribed yet, so
      # `cloud-code` is disabled to avoid failed requests on every fallback.
      # Once subscribed, add OPENCODE_API_KEY to Bitwarden (`ai-agents-secrets`),
      # run `ai-secrets-sync --restart`, and uncomment this block (plus the
      # `cloud-code` references in `auto_router.py` and `fallbacks`).
      # ++ (map
      #   (m: {
      #     model_name = "cloud-code";
      #     litellm_params = {
      #       model = "opencode_go/${m}";
      #       api_key = "os.environ/OPENCODE_API_KEY";
      #     };
      #     model_info.description = "Cloud coding tier (OpenCode Go subscription)";
      #   })
      #   [
      #     "kimi-k3"
      #     "kimi-k3.1-pro"
      #     "kimi-k2.7-code"
      #     "minimax-m3"
      #     "minimax-m3.1-flash"
      #     "glm-5.3"
      #     "glm-5.3-flash"
      #     "deepseek-v4-pro"
      #     "deepseek-v4.1-flash"
      #     "qwen3.8-max"
      #     "qwen3.8-flash"
      #     "grok-4.7"
      #     "gpt-6-luna"
      #     "mimo-v2.6-pro"
      #   ]
      # )
      ++ [
        # --- CLOUD DEEP / FRONTIER (paid, direct aliases + cost-ordered pool) ---
        {
          model_name = "cloud-neon";
          litellm_params = {
            model = "gemini/gemini-4-neon";
            api_key = "os.environ/GEMINI_API_KEY";
          };
          model_info.description = "Direct paid alias: Gemini 4 Neon (AI Studio)";
        }
        {
          model_name = "cloud-carbon";
          litellm_params = {
            model = "gemini/gemini-4-carbon";
            api_key = "os.environ/GEMINI_API_KEY";
          };
          model_info.description = "Direct paid alias: Gemini 4 Carbon (AI Studio)";
        }
        {
          model_name = "cloud-sonnet";
          litellm_params = {
            model = "openrouter/anthropic/claude-sonnet-5.6";
            api_key = "os.environ/OPENROUTER_API_KEY";
          };
          model_info.description = "Direct paid alias: Claude Sonnet 5.6 (OpenRouter)";
        }
        {
          model_name = "cloud-opus";
          litellm_params = {
            model = "openrouter/anthropic/claude-opus-5.6";
            api_key = "os.environ/OPENROUTER_API_KEY";
          };
          model_info.description = "Direct paid alias: Claude Opus 5.6 (OpenRouter)";
        }
        {
          # Deterministic cost order via fallbacks: Neon -> Carbon -> Sonnet -> Opus -> local-balanced.
          model_name = "cloud-deep";
          litellm_params = {
            model = "gemini/gemini-4-neon";
            api_key = "os.environ/GEMINI_API_KEY";
          };
          model_info.description = "Cloud deep tier: paid frontier, cost-ordered (Gemini -> Sonnet -> Opus)";
        }

        # --- TOP-LEVEL CATEGORY & SMART ROUTED ENTRYPOINTS ---
        {
          model_name = "local";
          litellm_params = {
            model = "openai/${balancedNode.model}";
            api_base = "http://${balancedNode.host}:${toString balancedNode.port}/v1";
            api_key = "local";
          };
          model_info.description = "Top-level local router: picks local-fast/balanced/deep (strictly Tailnet, €0)";
        }
        {
          model_name = "cloud";
          litellm_params = {
            model = "groq/llama-3.3-70b-versatile";
            api_key = "os.environ/GROQ_API_KEY";
          };
          model_info.description = "Top-level cloud router: picks cloud-fast/balanced/deep (free tiers first)";
        }
        {
          # TODO: switch default fallback target to opencode_go/kimi-k3 once OpenCode Go is subscribed.
          model_name = "auto";
          litellm_params = {
            model = "openai/${balancedNode.model}";
            api_base = "http://${balancedNode.host}:${toString balancedNode.port}/v1";
            api_key = "local";
          };
          model_info.description = "Smart router: picks best cost/capability tier with automatic sensitivity escalation";
        }
        {
          model_name = "auto-private";
          litellm_params = {
            model = "openai/${balancedNode.model}";
            api_base = "http://${balancedNode.host}:${toString balancedNode.port}/v1";
            api_key = "local";
          };
          model_info.description = "Private smart router: local + trusted paid cloud only (skips 3rd-party free routers)";
        }

        # --- WILDCARD PASSTHROUGH (direct provider/model calls, e.g. from Hermes) ---
        {
          model_name = "openrouter/*";
          litellm_params = {
            model = "openrouter/*";
            api_key = "os.environ/OPENROUTER_API_KEY";
          };
          model_info.description = "Wildcard passthrough to OpenRouter models";
        }
        {
          model_name = "groq/*";
          litellm_params = {
            model = "groq/*";
            api_key = "os.environ/GROQ_API_KEY";
          };
          model_info.description = "Wildcard passthrough to Groq models";
        }
        {
          model_name = "gemini/*";
          litellm_params = {
            model = "gemini/*";
            api_key = "os.environ/GEMINI_API_KEY";
          };
          model_info.description = "Wildcard passthrough to Google Gemini models";
        }
      ];

    litellm_settings = {
      callbacks = [ "auto_router.router_hook" ];
      telemetry = false;
      drop_params = true;
      num_retries = 2;
      request_timeout = 120;
      fallbacks = [
        # Local tiers stay strictly on Tailnet (€0, never leak to cloud).
        { local-fast = [ "local-balanced" ]; }
        {
          local-balanced = [
            "local-deep"
            # TODO: re-add "cloud-code" once OpenCode Go is subscribed (non-private callers only).
          ];
        }
        { local-deep = [ "local-balanced" ]; }
        { local = [ "local-balanced" ]; }

        # Free cloud tiers cross-fallback before touching local GPU.
        {
          cloud-fast = [
            "cloud-balanced"
            "local-fast"
          ];
        }
        {
          cloud-balanced = [
            "cloud-fast"
            "local-balanced"
            # TODO: re-add "cloud-code" once OpenCode Go is subscribed.
          ];
        }
        # TODO: uncomment once OpenCode Go is subscribed.
        # {
        #   # Fall back to local rather than silently burning paid OpenRouter frontier credits.
        #   cloud-code = [ "local-balanced" ];
        # }
        {
          cloud = [
            "cloud-balanced"
            "cloud-fast"
            "local-balanced"
          ];
        }

        # Direct paid aliases stay within their vendor family.
        { cloud-neon = [ "cloud-carbon" ]; }
        { cloud-carbon = [ "cloud-neon" ]; }
        { cloud-sonnet = [ "cloud-opus" ]; }
        { cloud-opus = [ "cloud-sonnet" ]; }

        # Cost-ordered frontier chain: Gemini first -> Sonnet -> Opus -> local.
        {
          cloud-deep = [
            "cloud-carbon"
            "cloud-sonnet"
            "cloud-opus"
            "local-balanced"
          ];
        }
      ];
    };
  }
  // (
    if cfg.hub.masterKey != null then
      { general_settings.master_key = cfg.hub.masterKey; }
    else
      {
        # Tailnet + loopback only (enforced by firewall and Caddy remote_ip).
        # LITELLM_MASTER_KEY from secrets.env is still enforced when provided.
        general_settings.dangerously_permit_weak_or_unset_master_key = true;
      }
  );

  hubConfigFile = settingsFormat.generate "litellm.yaml" cfg.hub.settings;

  mkTailnetProxy = port: backendPort: ''
    :${toString port} {
      @outside not remote_ip ${internal}
      handle @outside {
        abort
      }
      reverse_proxy 127.0.0.1:${toString backendPort} {
        flush_interval -1
      }
    }
  '';
in
{
  options.services.local-ai = {
    enable = mkEnableOption "local Tailnet AI node (llama-server / MLX + optional LiteLLM hub and Whisper STT)";

    role = mkOption {
      type = types.enum [
        "coder"
        "reason"
        "fast"
      ];
      description = "Role of this host in the 3-node Tailnet AI cluster.";
    };

    engine = mkOption {
      type = types.enum [
        "llama-cpp"
        "mlx"
      ];
      default = "llama-cpp";
      description = "Inference backend used on this host.";
    };

    port = mkOption {
      type = types.port;
      default =
        {
          coder = 8081;
          reason = 8082;
          fast = 8083;
        }
        .${cfg.role};
      description = "Tailnet-only Caddy port exposing this node's OpenAI-compatible API.";
    };

    backendPort = mkOption {
      type = types.port;
      default = cfg.port + 1000;
      description = "Loopback port the local inference server listens on.";
    };

    llamaCpp = mkOption {
      type = types.package;
      default = pkgs.llama-cpp;
      defaultText = lib.literalExpression "pkgs.llama-cpp";
      description = "llama.cpp package providing llama-server.";
    };

    modelDir = mkOption {
      type = types.str;
      description = "Directory where GGUF model files are stored (set per platform).";
    };

    model = {
      alias = mkOption {
        type = types.str;
        default = "local-${cfg.role}";
        description = "Model alias served by the local inference server.";
      };
      repo = mkOption {
        type = types.str;
        default = defaultModels.${cfg.role}.repo;
        description = "Hugging Face repository for the GGUF model.";
      };
      file = mkOption {
        type = types.str;
        default = defaultModels.${cfg.role}.file;
        description = "GGUF filename inside model.repo.";
      };
      mlxModel = mkOption {
        type = types.nullOr types.str;
        default = defaultModels.${cfg.role}.mlxModel;
        description = "Hugging Face MLX model ID when engine = \"mlx\".";
      };
      contextSize = mkOption {
        type = types.ints.positive;
        default = roleDefaults.${cfg.role}.contextSize;
        description = "Context window size in tokens.";
      };
      parallel = mkOption {
        type = types.ints.positive;
        default = roleDefaults.${cfg.role}.parallel;
        description = "Maximum concurrent decoding slots for llama-server (ctx-size is split evenly across slots).";
      };
      extraArgs = mkOption {
        type = types.listOf types.str;
        default = defaultModels.${cfg.role}.extraArgs;
        description = "Extra command-line arguments passed to llama-server.";
      };
    };

    nodes = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            host = mkOption { type = types.str; };
            port = mkOption { type = types.port; };
            model = mkOption { type = types.str; };
            contextSize = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
            };
            parallel = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
            };
          };
        }
      );
      default = nodeDefaults;
      description = "Local Tailnet inference nodes wired into LiteLLM's model_list.";
    };

    hub = {
      enable = mkEnableOption "LiteLLM unified Tailnet AI hub";
      port = mkOption {
        type = types.port;
        default = 4000;
        description = "Tailnet-only Caddy port for the LiteLLM hub.";
      };
      backendPort = mkOption {
        type = types.port;
        default = 5000;
        description = "Loopback port LiteLLM listens on.";
      };
      masterKey = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Optional LiteLLM proxy master key (when null, LiteLLM reads LITELLM_MASTER_KEY from the environment or runs without auth over the tailnet).";
      };
      environmentFile = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Optional runtime env file with cloud provider API keys.";
      };
      settings = mkOption {
        inherit (settingsFormat) type;
        readOnly = true;
        internal = true;
        default = hubSettings;
        description = "Generated LiteLLM configuration.";
      };
      configFile = mkOption {
        type = types.path;
        readOnly = true;
        internal = true;
        default = hubConfigFile;
        description = "Path to the generated LiteLLM YAML config.";
      };
      autoRouterFile = mkOption {
        type = types.path;
        readOnly = true;
        internal = true;
        default = autoRouterFile;
        description = "Path to the generated auto_router.py LiteLLM callback.";
      };
    };

    router = {
      port = mkOption {
        type = types.port;
        readOnly = true;
        default = cfg.hub.port;
        description = "Port of the LiteLLM hub (alias for hub.port).";
      };
      masterKey = mkOption {
        type = types.nullOr types.str;
        readOnly = true;
        default = cfg.hub.masterKey;
        description = "Master key of the LiteLLM hub (alias for hub.masterKey).";
      };
    };

    stt = {
      enable = mkEnableOption "local Whisper speech-to-text server (whisper.cpp, exposed via Caddy at /whisper)";
      backendPort = mkOption {
        type = types.port;
        default = 9090;
        description = "Loopback port whisper-server listens on.";
      };
      modelPath = mkOption {
        type = types.str;
        default = "${cfg.modelDir}/ggml-large-v3-turbo.bin";
        description = "Path to the GGML Whisper model file.";
      };
    };

    pullCommand = mkOption {
      type = types.package;
      readOnly = true;
      internal = true;
      default = pullCommand;
      description = "Downloads the configured GGUF model (and Whisper model if enabled) into modelDir.";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = lib.optional (cfg.engine == "llama-cpp") cfg.llamaCpp;

    services.reverse-proxy = {
      enable = true;
      extraSites =
        mkTailnetProxy cfg.port cfg.backendPort
        + lib.optionalString cfg.hub.enable (mkTailnetProxy cfg.hub.port cfg.hub.backendPort);
      routes."/whisper" = mkIf cfg.stt.enable {
        to = "127.0.0.1:${toString cfg.stt.backendPort}";
        strip = true;
      };
    };
  };
}
