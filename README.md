# Sketch

Stateless risk engine primitives: margin math, account aggregation, risk limits, platform metrics, circuit breaker state machine, liquidation, P2P settlement, insurance fund, and auto-deleveraging.

Source: [github.com/sovereign-maxi/sketch](https://github.com/sovereign-maxi/sketch)

## Installation

Add `sketch` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:sketch, path: "../sketch"}
  ]
end
```

## Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                           sketch                                │
│                                                                 │
│  Inputs                                Events Out               │
│  ──────                                ──────────               │
│  (positions,       ┌──────────────┐                             │
│   mark_price) ────►│   Account    │───► StakeWarning            │
│                    └──────────────┘───► LimitExceeded           │
│                                                                 │
│  (positions,       ┌──────────────┐                             │
│   opts) ──────────►│   Metrics    │───► (health/warning/trip)   │
│                    └──────────────┘                             │
│                                                                 │
│  (state, event) ──►┌──────────────┐───► CircuitBreakerTripped   │
│                    │   Breaker    │───► CircuitBreakerRecovered │
│                    └──────────────┘                             │
│                                                                 │
│  (position,        ┌──────────────┐───► LiquidationExecuted     │
│   mark_price) ────►│ Liquidation  │───► (skim, deficit)         │
│                    └──────────────┘                             │
│                                                                 │
│  (long, short,     ┌──────────────┐───► (PnL, payouts, fees)    │
│   exit_price) ────►│  Settlement  │                             │
│                    └──────────────┘                             │
│                                                                 │
│  (contributions,   ┌──────────────┐───► (socialized loss)       │
│   deficits) ──────►│    Fund      │                             │
│                    └──────────────┘                             │
│                                                                 │
│  (positions,       ┌──────────────┐───► (ranked, selections)    │
│   mark_price) ────►│     ADL      │                             │
│                    └──────────────┘                             │
│                                                                 │
│  (values) ────────►┌──────────────┐───► margin calculations     │
│                    │   Margin     │                             │
│                    └──────────────┘                             │
│                                                                 │
│  (params) ────────►┌──────────────┐───► validated config        │
│                    │   Limits     │                             │
│                    └──────────────┘                             │
│                                                                 │
│  (Stateless - app manages GenServers/ETS/persistence)           │
└─────────────────────────────────────────────────────────────────┘
```

## Modules

| Module | Purpose |
|--------|---------|
| `Sketch.Margin` | Margin math: PnL, bankruptcy price, stake ratio, leverage calculations |
| `Sketch.Account` | Per-trader margin account aggregation and position limit checks |
| `Sketch.Limits` | Risk parameter config, validation, defaults/conservative presets |
| `Sketch.Metrics` | Platform-wide risk aggregation and health checks |
| `Sketch.Breaker` | Pure circuit breaker state machine (reducer pattern) |
| `Sketch.Liquidation` | Liquidation settlement math, skim, partial liquidation |
| `Sketch.Settlement` | P2P settlement: zero-sum PnL, payouts, fees, batch settlement |
| `Sketch.Fund` | Insurance fund: contributions, drawdowns, socialized loss |
| `Sketch.ADL` | Auto-deleveraging ranking and selection |
| `Sketch.Events` | Risk event structs |

## Usage

### Margin Math

```elixir
alias Sketch.Margin

# Initial margin rate for leverage
Margin.initial_margin_rate(10)
# => Decimal.new("0.1")

# Maintenance margin (0.5% of notional)
Margin.maintenance_margin(1_000_000)
# => 5_000

# Bankruptcy price (where equity = 0)
Margin.bankruptcy_price(Decimal.new("100000"), :long, 10)
# => Decimal.new("90000.00")

Margin.bankruptcy_price(Decimal.new("100000"), :short, 10)
# => Decimal.new("110000.00")

# Unrealized PnL (disaggregated values, not a Position struct)
Margin.unrealized_pnl(Decimal.new("100000"), Decimal.new("110000"), :long, 1_000_000, 100_000)
# => 100_000 (10% gain on 1M size)

# Loss capped at stake
Margin.unrealized_pnl(Decimal.new("100000"), Decimal.new("50000"), :long, 1_000_000, 100_000)
# => -100_000 (capped, not -500_000)

# PnL as percentage of stake
Margin.pnl_percent(50_000, 100_000)
# => 50.0

# Return on equity
Margin.roe(50_000, 100_000)
# => 50.0

# Stake ratio (equity / maintenance)
Margin.stake_ratio(100_000, 50_000, 1_000_000)
# => 30.0

# Distance to liquidation (%)
Margin.distance_to_liquidation(Decimal.new("100000"), Decimal.new("90000"), :long)
# => 11.11

# Stake modification
Margin.max_removable_stake(100_000, 1_000)
# => 99_000

Margin.stake_for_leverage(1_000_000, 5)
# => 200_000

Margin.new_leverage(1_000_000, 50_000)
# => 20
```

### Account Aggregation

```elixir
alias Sketch.Account

# Positions are generic maps — no Bookie struct dependency
positions = [
  %{side: :long, stake: 100_000, size: 1_000_000, leverage: 10,
    entry_price: Decimal.new("100000")},
  %{side: :short, stake: 50_000, size: 500_000, leverage: 10,
    entry_price: Decimal.new("100000"), state: :open}
]

# Recalculate account metrics at current mark price
account = Account.recalculate("trader_abc", positions, Decimal.new("105000"))
# => %Account{
#      total_stake: 150_000,
#      unrealized_pnl: 25_000,
#      effective_stake: 175_000,
#      total_exposure: 1_500_000,
#      long_exposure: 1_000_000,
#      short_exposure: 500_000,
#      net_exposure: 500_000,
#      stake_ratio: 23.33,
#      max_leverage_used: 10,
#      position_count: 2
#    }

# Health checks (based on stake_ratio thresholds)
Account.healthy?(account)           # stake_ratio > 1.5
# => true

Account.at_risk?(account)           # 1.0 < stake_ratio <= 1.5
# => false

Account.should_liquidate?(account)  # stake_ratio <= 1.0
# => false

# Check if a new position is allowed
limits = Sketch.Limits.defaults()
params = %{stake: 50_000, leverage: 10, side: :long}

Account.can_open_position?(account, params, limits)
# => :ok

Account.can_open_position?(account, %{stake: 10_000, leverage: 2000, side: :long}, limits)
# => {:error, :max_leverage_exceeded, %{requested: 2000, max: 1000}}
```

### Risk Limits

```elixir
alias Sketch.Limits

# Default launch parameters
limits = Limits.defaults()
# => %Limits{max_leverage: 1_000, min_leverage: 10, max_position_size: 1_000_000, ...}

# Conservative parameters for high volatility
limits = Limits.conservative()
# => %Limits{max_leverage: 100, max_positions_per_user: 5, ...}

# Override specific fields
limits = Limits.defaults(max_leverage: 500)

# Update existing limits
limits = Limits.update(limits, max_leverage: 200, max_orders_per_second: 5)

# Validate parameter consistency
Limits.validate(limits)
# => :ok

bad_limits = Limits.update(limits, min_leverage: 2000)
Limits.validate(bad_limits)
# => {:error, ["min_leverage cannot exceed max_leverage"]}

# Quick checks
Limits.leverage_allowed?(limits, 50)
# => true

Limits.stake_allowed?(limits, 500)
# => false (below min_stake_per_position of 1_000)
```

### Platform Metrics

```elixir
alias Sketch.Metrics

# Positions with optional stake_ratio for risk classification
positions = [
  %{side: :long, stake: 100_000, size: 1_000_000, leverage: 10,
    trader_id: "alice", stake_ratio: 30.0},
  %{side: :short, stake: 50_000, size: 500_000, leverage: 10,
    trader_id: "bob", stake_ratio: 1.3},
  %{side: :long, stake: 20_000, size: 200_000, leverage: 10,
    trader_id: "carol", stake_ratio: 1.05}
]

metrics = Metrics.calculate(positions, liquidations_last_minute: 5)
# => %Metrics{
#      total_open_interest: 1_700_000,
#      long_open_interest: 1_200_000,
#      short_open_interest: 500_000,
#      open_interest_imbalance: 700_000,
#      total_stake_held: 170_000,
#      average_leverage: 10.0,
#      at_risk_positions: 2,      # stake_ratio < 1.5
#      critical_positions: 1,     # stake_ratio < 1.1
#      liquidations_last_minute: 5,
#      largest_position_notional: 1_000_000,
#      total_positions: 3,
#      unique_traders: 3
#    }

# Health checks
Metrics.healthy?(metrics)
# => false (has critical positions)

Metrics.circuit_breaker_warning?(metrics)
# => true (critical_positions > 0)

Metrics.should_trip_circuit_breaker?(metrics)
# => false (below trip thresholds)

# Open interest imbalance as percentage
Metrics.imbalance_percent(metrics)
# => 41.18
```

### Circuit Breaker

```elixir
alias Sketch.Breaker

# Pure state machine — no GenServer, no timers
state = Breaker.new()

# Record price observations (checks for >10% spike in 5 minutes)
{state, [:ok]} = Breaker.record_price(state, "BTCUSD", Decimal.new("100000"))
{state, [:ok]} = Breaker.record_price(state, "BTCUSD", Decimal.new("101000"))

# Price spike trips the breaker
{state, [:trip]} = Breaker.record_price(state, "BTCUSD", Decimal.new("112000"))
Breaker.trading_allowed?(state, "BTCUSD")
# => false
Breaker.closes_only?(state, "BTCUSD")
# => true

# Record liquidations (checks for >100 in 1 minute)
{state, [:ok]} = Breaker.record_liquidation(state, "BTCUSD")

# Oracle failure tracking (trips after 3 consecutive failures)
{state, [:ok]} = Breaker.record_oracle_failure(state, "BTCUSD")
{state, [:ok]} = Breaker.record_oracle_failure(state, "BTCUSD")
{state, [:trip]} = Breaker.record_oracle_failure(state, "BTCUSD")

# Oracle recovery clears the trigger
state = Breaker.record_oracle_recovery(state, "BTCUSD")

# Manual trip/reset (admin actions)
state = Breaker.trip(state, "BTCUSD", :price_spike)
state = Breaker.reset(state, "BTCUSD")

# Attempt recovery (checks if all triggers have cleared)
{state, :recovered} = Breaker.attempt_recovery(state, "BTCUSD")
{state, :still_tripped} = Breaker.attempt_recovery(state, "BTCUSD")

# Per-market isolation
state = Breaker.trip(state, "BTCUSD", :price_spike)
Breaker.trading_allowed?(state, "BTCUSD")   # => false
Breaker.trading_allowed?(state, "ETHUSD")   # => true
```

### Liquidation

```elixir
alias Sketch.Liquidation

position = %{side: :long, stake: 100_000, size: 1_000_000, leverage: 10,
  entry_price: Decimal.new("100000")}

# Full liquidation math — skim, fee, deficit
result = Liquidation.calculate(position, Decimal.new("95000"))
# => %{
#      remaining_equity: 50_000,   # stake + PnL
#      skim: 2_000,                # 2% of stake → jackpot/insurance
#      liquidation_fee: 500,       # 0.5% of stake → house
#      deficit: 0,                 # 0 when solvent
#      bankrupt: false
#    }

# Bankrupt position (past bankruptcy price)
result = Liquidation.calculate(position, Decimal.new("90000"))
# => %{remaining_equity: 0, skim: 0, deficit: 0, bankrupt: true}

# Skim calculation
Liquidation.skim(100_000)
# => 2_000 (2% default)

Liquidation.skim(100_000, Decimal.new("0.05"))
# => 5_000 (custom 5%)

# Partial liquidation — reduce position to restore health
{:ok, result} = Liquidation.partial(position, Decimal.new("90500"))
# => {:ok, %{close_size: 500_000, new_size: 500_000, new_stake: 50_000}}

# If unsaveable, returns :full_liquidation
:full_liquidation = Liquidation.partial(position, Decimal.new("90000"))
```

### P2P Settlement

```elixir
alias Sketch.Settlement

long = %{stake: 100_000, size: 1_000_000, leverage: 10,
  entry_price: Decimal.new("100000")}
short = %{stake: 100_000, size: 1_000_000, leverage: 10,
  entry_price: Decimal.new("100000")}

# Zero-sum PnL (winner's profit = loser's loss, always)
pnl = Settlement.calculate_zero_sum_pnl(long, short, Decimal.new("110000"))
# => %{long_pnl: 100_000, short_pnl: -100_000}

# Profit capped at counterparty's stake
pnl = Settlement.calculate_zero_sum_pnl(long, short, Decimal.new("200000"))
# => %{long_pnl: 100_000, short_pnl: -100_000}
# (long can't win more than short's 100k stake)

# Full settlement: PnL + fees + payouts
result = Settlement.settle_pair(long, short, Decimal.new("105000"),
  fee_rate: Decimal.new("0.001"))
# => %{
#      long_pnl: 50_000,
#      short_pnl: -50_000,
#      long_payout: 149_900,     # 100k + 50k - 100 fee
#      short_payout: 49_900,     # 100k - 50k - 100 fee
#      long_fee: 100,
#      short_fee: 100,
#      total_fees: 200,
#      exit_price: Decimal.new("105000")
#    }

# Liquidation settlement (extra fee on loser)
result = Settlement.settle_pair(long, short, Decimal.new("105000"),
  fee_rate: Decimal.new("0.001"),
  liquidation_fee_rate: Decimal.new("0.005"),
  trigger: :liquidation)

# Batch settlement (daily mark-to-market)
pairs = [{long1, short1}, {long2, short2}, ...]
batch = Settlement.settle_batch(pairs, mark_price, fee_rate: Decimal.new("0.001"))
# => %{results: [...], total_volume: 400_000, total_fees: 400, settled_count: 2}
```

### Insurance Fund

```elixir
alias Sketch.Fund

# Create fund and accumulate contributions from liquidation skims
fund = Fund.new()
  |> Fund.contribute(2_000)   # skim from liquidation 1
  |> Fund.contribute(3_000)   # skim from liquidation 2
# => %Fund{balance: 5_000, total_contributed: 5_000, contribution_count: 2}

# Draw down to cover a bankrupt position's deficit
{fund, covered, remaining} = Fund.draw_down(fund, 3_000)
# => {%Fund{balance: 2_000}, 3_000, 0}

# Partial coverage when fund is insufficient
{fund, covered, remaining} = Fund.draw_down(fund, 5_000)
# => {%Fund{balance: 0}, 2_000, 3_000}

# Socialize remaining deficit across profitable counterparties
profitable = [
  %{trader_id: "alice", profit: 75_000},
  %{trader_id: "bob", profit: 25_000}
]
shares = Fund.socialize(1_000, profitable)
# => [{"alice", 750}, {"bob", 250}]

# Health checks
Fund.solvent?(fund)
# => false

Fund.can_cover?(fund, 1_000)
# => false
```

### Auto-Deleveraging (ADL)

```elixir
alias Sketch.ADL

positions = [
  %{trader_id: "alice", position_id: "p1", side: :long,
    stake: 10_000, size: 1_000_000, leverage: 100,
    entry_price: Decimal.new("100000")},
  %{trader_id: "bob", position_id: "p2", side: :long,
    stake: 100_000, size: 200_000, leverage: 2,
    entry_price: Decimal.new("100000")}
]

# Rank by ROE — highest profitability deleveraged first
ranked = ADL.rank(positions, Decimal.new("110000"))
# => [
#      %{trader_id: "alice", roe: 1000.0, pnl: 100_000, ...},  # 100x leverage
#      %{trader_id: "bob", roe: 20.0, pnl: 20_000, ...}        # 2x leverage
#    ]

# Select positions to cover a deficit
{selections, covered, remaining} = ADL.select(ranked, 50_000)
# => {[{alice_pos, 50_000}], 50_000, 0}
# Alice's 100k PnL covers the full 50k deficit

# Check if ADL is needed
ADL.needed?(deficit, fund.balance)
# => true when deficit > 0 and fund can't cover
```

## Events

| Event | Description |
|-------|-------------|
| `CircuitBreakerTripped` | Market halted: reason, trigger_value, threshold, timestamp |
| `CircuitBreakerRecovered` | Market resumed: tripped_at, duration_seconds, timestamp |
| `StakeWarning` | Position approaching liquidation: position_id, trader_id, stake_ratio |
| `LimitExceeded` | Trader exceeded limit: limit_type, attempted_value, max_allowed |
| `LiquidationExecuted` | Liquidation completed: position_id, side, stake, skim |

## Risk Lifecycle

```
Limits → Monitoring → Liquidation → Settlement → Insurance → ADL

1. Limits.defaults()              Set risk parameters
2. Account.recalculate()          Monitor per-trader health
3. Metrics.calculate()            Monitor platform-wide health
4. Breaker.record_price()         Circuit breaker on extreme moves
5. Liquidation.calculate()        Compute liquidation math
6. Liquidation.partial()          Try partial liquidation first
7. Settlement.settle_pair()       Execute P2P settlement
8. Fund.contribute()              Skim → insurance fund
9. Fund.draw_down()               Cover bankrupt deficits
10. ADL.rank() + ADL.select()     Last resort: deleverage profiteers
```

## Circuit Breaker Thresholds

| Trigger | Threshold | Window |
|---------|-----------|--------|
| Price spike | >10% move | 5 minutes |
| Liquidation cascade | >100 liquidations | 1 minute |
| Oracle failure | 3 consecutive | N/A |

## Circuit Breaker States

| State | Trading | Closes |
|-------|---------|--------|
| `:closed` | Allowed | Allowed |
| `:open` | Blocked | Allowed |
| `:half_open` | Limited | Allowed |

## Architecture

Sketch is **stateless** — apps manage their own:

- GenServers for circuit breaker timers and recovery scheduling
- ETS tables for fast-path reads (trading_allowed?)
- Position persistence and mark price feeds
- PubSub broadcasts for risk events
- Periodic metric recalculation
- Settlement scheduling (daily, on-demand, liquidation-triggered)
- Insurance fund persistence

Example app integration:

```elixir
defmodule MyApp.RiskEngine do
  use GenServer

  alias Sketch.{Account, ADL, Breaker, Fund, Liquidation, Metrics, Settlement}

  def init(_opts) do
    :timer.send_interval(1_000, :check_risk)
    {:ok, %{breaker: Breaker.new(), fund: Fund.new(), positions: %{}}}
  end

  def handle_info(:check_risk, state) do
    mark_price = MyApp.Oracle.get_price(:btc_usd)
    all_positions = Map.values(state.positions) |> List.flatten()

    # Platform-wide metrics
    metrics = Metrics.calculate(all_positions, liquidations_last_minute: get_liq_count())

    # Update circuit breaker
    {breaker, effect} = Breaker.record_price(state.breaker, "BTCUSD", mark_price)
    if effect == [:trip], do: broadcast_trip("BTCUSD")

    # Check each trader's account health
    fund =
      Enum.reduce(state.positions, state.fund, fn {trader_id, positions}, fund ->
        account = Account.recalculate(trader_id, positions, mark_price)

        if Account.should_liquidate?(account) do
          process_liquidation(trader_id, positions, mark_price, fund)
        else
          fund
        end
      end)

    {:noreply, %{state | breaker: breaker, fund: fund}}
  end

  defp process_liquidation(trader_id, positions, mark_price, fund) do
    for pos <- positions, reduce: fund do
      fund ->
        liq = Liquidation.calculate(pos, mark_price)

        # Try partial liquidation first
        case Liquidation.partial(pos, mark_price) do
          {:ok, _partial} -> fund
          :full_liquidation ->
            fund = Fund.contribute(fund, liq.skim)

            if liq.deficit > 0 do
              {fund, _covered, remaining} = Fund.draw_down(fund, liq.deficit)

              if remaining > 0 do
                # ADL: deleverage profitable counterparties
                ranked = ADL.rank(all_profitable_positions(), mark_price)
                {_selections, _covered, _remaining} = ADL.select(ranked, remaining)
                # Apply deleveraging...
              end

              fund
            else
              fund
            end
        end
    end
  end
end
```

## Relationship to Bookie

Sketch depends on Bookie (path dep) and uses Bookie types but does not duplicate Bookie's calculations:

| Bookie already has | Sketch adds |
|---|---|
| `Position.calculate_liquidation_price/3` | `Margin.bankruptcy_price/3` |
| `Position.calculate_pnl/2` (struct-based) | `Margin.unrealized_pnl/5` (raw values) |
| `Position.should_liquidate?/2` | `Margin.distance_to_liquidation/3` |
| `Position.calculate_size/2` | `Margin.maintenance_margin/1` |
| `Position.calculate_roi/1` | `Margin.stake_ratio/3`, `Margin.roe/2` |
| `Fee.calculate/1` | `Settlement.calculate_payouts/5` |
| N/A | `Liquidation.calculate/3`, `Fund`, `ADL` |

## Development

### Pre-commit Hook

```bash
# Enable pre-commit hooks (format, credo, tests, dialyzer)
git config core.hooksPath hooks
```

### Testing

```bash
# Run tests
mix test

# Run with coverage
mix coveralls

# Check code style
mix credo --strict
```

## Dependencies

```elixir
defp deps do
  [
    {:bookie, path: "../bookie"},
    {:decimal, "~> 3.0"},
    {:jason, "~> 1.4"}
  ]
end
```

## License

MIT. See [LICENSE](LICENSE).
