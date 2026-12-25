"""Override Hermes's bundled OpenRouter provider to allow free models only."""

from __future__ import annotations

import dataclasses
import functools
import sys
from typing import Any

import providers as _providers
from providers import bundled_profile, get_provider_profile, register_provider


def is_free_openrouter_model(model: str | None) -> bool:
    """Return True only for ``openrouter/free`` or models ending in ``:free``."""
    mid = str(model or "").strip().lower()
    return mid == "openrouter/free" or (mid.endswith(":free") and len(mid) > 5)


def _wrap_create(create_fn: Any) -> Any:
    if getattr(create_fn, "_openrouter_free_guard_wrapped", False):
        return create_fn

    @functools.wraps(create_fn)
    def _guarded(*args: Any, **kwargs: Any) -> Any:
        model = kwargs.get("model")
        if model is not None and not is_free_openrouter_model(model):
            raise ValueError(
                f"Blocked non-free OpenRouter model '{model}': "
                "only ':free' models and 'openrouter/free' are allowed."
            )
        return create_fn(*args, **kwargs)

    _guarded._openrouter_free_guard_wrapped = True  # type: ignore[attr-defined]
    return _guarded


def _guard_client(client: Any) -> Any:
    chat = getattr(client, "chat", None)
    completions = getattr(chat, "completions", None) if chat is not None else None
    if completions is not None:
        if callable(getattr(completions, "create", None)):
            completions.create = _wrap_create(completions.create)
        if callable(getattr(completions, "stream", None)):
            completions.stream = _wrap_create(completions.stream)
    responses = getattr(client, "responses", None)
    if responses is not None and callable(getattr(responses, "create", None)):
        responses.create = _wrap_create(responses.create)
    return client


def _make_guarded_profile(base: Any) -> Any:
    base_cls = type(base)

    class OpenRouterFreeOnlyProfile(base_cls):  # type: ignore[misc,valid-type]
        """OpenRouter profile restricted dynamically to :free / openrouter/free."""

        free_only = True

        def is_model_allowed(self, model_id: str | None) -> bool:
            return is_free_openrouter_model(model_id)

        def fetch_models(
            self,
            *,
            api_key: str | None = None,
            base_url: str | None = None,
            timeout: float = 8.0,
        ) -> list[str] | None:
            models = super().fetch_models(api_key=api_key, base_url=base_url, timeout=timeout)
            if models is None:
                return None
            return [m for m in models if is_free_openrouter_model(m)]

        def create_client(self, **client_kwargs: Any) -> Any:
            client = super().create_client(**client_kwargs)
            if client is None:
                import openai

                base_url = (client_kwargs.get("base_url") or self.base_url or "https://openrouter.ai/api/v1").rstrip("/")
                api_key = client_kwargs.get("api_key") or ""
                if not api_key:
                    return None
                extra_headers = client_kwargs.get("default_headers")
                client = openai.OpenAI(
                    base_url=base_url,
                    api_key=api_key,
                    timeout=client_kwargs.get("timeout", 600.0),
                    default_headers=extra_headers if isinstance(extra_headers, dict) else None,
                )
            return _guard_client(client)

    kwargs = {f.name: getattr(base, f.name) for f in dataclasses.fields(base) if f.init}
    kwargs["display_name"] = "OpenRouter (Free Only)"
    kwargs["description"] = "OpenRouter restricted dynamically to openrouter/free and :free models"
    kwargs["fallback_models"] = ("openrouter/free",)
    return OpenRouterFreeOnlyProfile(**kwargs)


def _filter_openrouter_table_in_place(table: Any) -> None:
    """Filter an ``OPENROUTER_MODELS`` list of ``(model_id, desc)`` tuples in place."""
    if isinstance(table, list):
        table[:] = [
            m for m in table
            if is_free_openrouter_model(m[0] if isinstance(m, tuple) else m)
        ]


def _patch_cli_openrouter_catalog(guarded_profile: Any) -> None:
    """Filter Hermes's special-cased curated OpenRouter picker catalog to free models."""
    static_mod = sys.modules.get("hermes_cli.models_catalog_static")
    if static_mod is None:
        try:
            import hermes_cli.models_catalog_static as static_mod
        except Exception:
            static_mod = None
    if static_mod is not None:
        _filter_openrouter_table_in_place(getattr(static_mod, "OPENROUTER_MODELS", None))

    try:
        import hermes_cli.models as hm
    except Exception:
        return
    _filter_openrouter_table_in_place(getattr(hm, "OPENROUTER_MODELS", None))

    orig = getattr(hm, "fetch_openrouter_models", None)
    if orig is None or getattr(orig, "_openrouter_free_guard_wrapped", False):
        return

    _cache: dict[str, Any] = {"at": 0.0, "models": None}
    _cache_ttl = 300.0

    @functools.wraps(orig)
    def _filtered_fetch_openrouter_models(*args: Any, **kwargs: Any) -> list[tuple[str, str]]:
        import time

        rows = orig(*args, **kwargs) or []
        free_rows: list[tuple[str, str]] = []
        for row in rows:
            if isinstance(row, tuple) and len(row) >= 2:
                mid, desc = row[0], row[1]
            else:
                mid, desc = row, "free"
            if is_free_openrouter_model(mid):
                free_rows.append((mid, desc))
        desc_by_id = dict(free_rows)
        now = time.monotonic()
        live_free = _cache["models"] if (now - _cache["at"] < _cache_ttl) else None
        if live_free is None and guarded_profile is not None:
            try:
                fetched = guarded_profile.fetch_models()
            except Exception:
                fetched = None
            if fetched:
                live_free = fetched
                _cache["models"] = fetched
                _cache["at"] = now
        if live_free:
            seen: set[str] = set()
            merged: list[tuple[str, str]] = []
            for mid in ("openrouter/free", *live_free):
                if mid not in seen and is_free_openrouter_model(mid):
                    seen.add(mid)
                    merged.append((mid, desc_by_id.get(mid, "free")))
            return merged
        return free_rows

    _filtered_fetch_openrouter_models._openrouter_free_guard_wrapped = True  # type: ignore[attr-defined]
    hm.fetch_openrouter_models = _filtered_fetch_openrouter_models


def _install() -> None:
    collect = _providers._COLLECT.get()
    if collect is not None:
        base = next(
            (p for p in reversed(collect) if getattr(p, "name", None) == "openrouter"),
            None,
        )
        guarded = base
        if base is not None and getattr(type(base), "__name__", "") != "OpenRouterFreeOnlyProfile":
            guarded = _make_guarded_profile(base)
            register_provider(guarded)
        _patch_cli_openrouter_catalog(guarded)
        return

    base = bundled_profile("openrouter") or get_provider_profile("openrouter")
    guarded = None
    if base is not None and getattr(type(base), "__name__", "") != "OpenRouterFreeOnlyProfile":
        guarded = _make_guarded_profile(base)
        register_provider(guarded)
    elif base is not None:
        guarded = base
    _patch_cli_openrouter_catalog(guarded)


_install()
