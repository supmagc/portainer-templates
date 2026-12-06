"""
title: Cost per reply
description: Shows tokens and the Requesty cost (usage.cost) as a status line on every reply.
version: 0.1.0
"""

import logging
from typing import Optional

from pydantic import BaseModel, Field

log = logging.getLogger(__name__)


class Filter:
    class Valves(BaseModel):
        priority: int = Field(default=100, description="Lower runs first; leave as is")
        eur_per_usd: float = Field(
            default=0.0,
            description="0 = show $ (like the Requesty dashboard); otherwise convert to € at this rate",
        )
        debug: bool = Field(
            default=False,
            description="Log each reply's raw usage (no content); turn on for the first test",
        )

    def __init__(self):
        self.valves = self.Valves()

    async def inlet(self, body: dict) -> dict:
        # Requesty sends usage (incl. cost) on a stream only when asked for it.
        if body.get("stream"):
            opts = body.get("stream_options") or {}
            opts["include_usage"] = True
            body["stream_options"] = opts
        return body

    async def outlet(self, body: dict, __event_emitter__=None) -> dict:
        try:
            await self._report(body, __event_emitter__)
        except Exception as e:  # an outlet exception would drop every outlet filter's changes
            log.warning("cost_status: %s", e)
        return body

    async def _report(self, body: dict, emit) -> None:
        messages = body.get("messages") or []
        reply = next((m for m in messages if m.get("id") == body.get("id")), None)
        if reply is None and messages and messages[-1].get("role") == "assistant":
            reply = messages[-1]
        usage = (reply or {}).get("usage") or {}
        if self.valves.debug:
            log.info("cost_status usage: %s", usage)
        if not usage or not emit:
            return

        tokens_in = usage.get("prompt_tokens", usage.get("input_tokens"))
        tokens_out = usage.get("completion_tokens", usage.get("output_tokens"))
        parts = []
        if tokens_in is not None and tokens_out is not None:
            parts.append(f"{_int(tokens_in)} in · {_int(tokens_out)} out")
        parts.append(self._money(usage.get("cost")))

        await emit(
            {
                "type": "status",
                "data": {"description": " · ".join(parts), "done": True, "hidden": False},
            }
        )

    def _money(self, usd: Optional[float]) -> str:
        if not isinstance(usd, (int, float)):
            return "cost unknown"
        if self.valves.eur_per_usd > 0:
            return f"€{usd * self.valves.eur_per_usd:.4f}"
        return f"${usd:.4f}"


def _int(n) -> str:
    try:
        return f"{int(n):,}"
    except (TypeError, ValueError):
        return "?"
