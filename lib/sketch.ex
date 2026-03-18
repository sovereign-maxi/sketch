defmodule Sketch do
  @moduledoc """
  Stateless risk engine primitives for P2P perpetual futures trading.

  Pure functions for margin math, account aggregation, risk limits, platform
  metrics, circuit breaker state machines, liquidation, settlement, insurance
  fund, and auto-deleveraging. No GenServers, no ETS, no state management.
  The parent application manages all persistence and process lifecycle.

  Depends on Bookie for types but does not duplicate Bookie's calculations.

  ## Modules

  | Module | Purpose |
  |--------|---------|
  | `Sketch.Margin` | Margin math: PnL, bankruptcy, stake ratio, leverage |
  | `Sketch.Account` | Per-trader margin account aggregation |
  | `Sketch.Limits` | Risk parameter config and validation |
  | `Sketch.Metrics` | Platform-wide risk aggregation |
  | `Sketch.Breaker` | Pure circuit breaker state machine |
  | `Sketch.Liquidation` | Liquidation settlement math, skim, partial liquidation |
  | `Sketch.Settlement` | P2P settlement: zero-sum PnL, payouts, fees |
  | `Sketch.Fund` | Insurance fund: contributions, drawdowns, socialized loss |
  | `Sketch.ADL` | Auto-deleveraging ranking and selection |
  | `Sketch.Events` | Risk event structs |
  """
end
