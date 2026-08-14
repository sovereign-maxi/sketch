defmodule Sketch.Breaker do
  @moduledoc """
  Pure circuit breaker state machine.

  Reducer pattern: `(state, event) -> {new_state, effect}`. No GenServer, no
  timers, no ETS. The parent application manages scheduling and persistence.

  ## States (per market)

  - `:closed` — normal operation, trading allowed
  - `:open` — trading halted, only closes allowed
  - `:half_open` — testing if safe to resume

  ## Triggers

  - `:price_spike` — >10% move in 5 minutes
  - `:liquidation_cascade` — >100 liquidations in 1 minute
  - `:oracle_failure` — 3 consecutive oracle failures

  ## Thresholds

  Configurable via module attributes. The parent app can override by wrapping
  functions or using Limits.
  """

  @type breaker_state :: :closed | :open | :half_open
  @type trigger :: :price_spike | :liquidation_cascade | :oracle_failure

  @type market_state :: %{
          breaker_state: breaker_state(),
          active_triggers: [trigger()],
          tripped_at: DateTime.t() | nil,
          price_history: [{Decimal.t(), DateTime.t()}],
          liquidation_times: [DateTime.t()],
          oracle_failures: non_neg_integer()
        }

  @type state :: %{String.t() => market_state()}

  # Thresholds
  @price_spike_threshold Decimal.new("0.10")
  @liquidation_rate_threshold 100
  @oracle_failure_threshold 3
  @price_window_seconds 300
  @liquidation_window_seconds 60

  @doc "Creates an empty breaker state (no markets tracked)."
  @spec new() :: state()
  def new, do: %{}

  @doc "Creates a fresh market state."
  @spec new_market() :: market_state()
  def new_market do
    %{
      breaker_state: :closed,
      active_triggers: [],
      tripped_at: nil,
      price_history: [],
      liquidation_times: [],
      oracle_failures: 0
    }
  end

  @doc """
  Records a price observation. Prunes history beyond 5 minutes, checks for spike.

  Returns `{state, [:trip]}` if spike detected, `{state, [:ok]}` otherwise.

  ## Options

  - `:now` — override current time
  """
  @spec record_price(state(), String.t(), Decimal.t(), keyword()) :: {state(), [:trip | :ok]}
  def record_price(state, market, price, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    ms = get_market(state, market)

    history = [{price, now} | ms.price_history]
    cutoff = DateTime.add(now, -@price_window_seconds, :second)
    pruned = Enum.filter(history, fn {_p, ts} -> DateTime.compare(ts, cutoff) == :gt end)

    ms = %{ms | price_history: pruned}
    state = put_market(state, market, ms)

    if price_spike?(pruned) do
      state = trip(state, market, :price_spike, opts)
      {state, [:trip]}
    else
      {state, [:ok]}
    end
  end

  @doc """
  Records a liquidation event. Prunes beyond 1 minute, checks for cascade.

  Returns `{state, [:trip]}` if cascade detected, `{state, [:ok]}` otherwise.

  ## Options

  - `:now` — override current time
  """
  @spec record_liquidation(state(), String.t(), keyword()) :: {state(), [:trip | :ok]}
  def record_liquidation(state, market, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    ms = get_market(state, market)

    times = [now | ms.liquidation_times]
    cutoff = DateTime.add(now, -@liquidation_window_seconds, :second)
    pruned = Enum.filter(times, fn ts -> DateTime.compare(ts, cutoff) == :gt end)

    ms = %{ms | liquidation_times: pruned}
    state = put_market(state, market, ms)

    if length(pruned) >= @liquidation_rate_threshold do
      state = trip(state, market, :liquidation_cascade, opts)
      {state, [:trip]}
    else
      {state, [:ok]}
    end
  end

  @doc """
  Records an oracle failure. Trips if >= 3 consecutive failures.

  Returns `{state, [:trip]}` if threshold reached, `{state, [:ok]}` otherwise.
  """
  @spec record_oracle_failure(state(), String.t()) :: {state(), [:trip | :ok]}
  def record_oracle_failure(state, market) do
    ms = get_market(state, market)
    failures = ms.oracle_failures + 1
    ms = %{ms | oracle_failures: failures}
    state = put_market(state, market, ms)

    if failures >= @oracle_failure_threshold do
      state = trip(state, market, :oracle_failure)
      {state, [:trip]}
    else
      {state, [:ok]}
    end
  end

  @doc "Records oracle recovery, resetting failure count and clearing trigger."
  @spec record_oracle_recovery(state(), String.t()) :: state()
  def record_oracle_recovery(state, market) do
    ms = get_market(state, market)
    ms = %{ms | oracle_failures: 0}
    state = put_market(state, market, ms)

    if :oracle_failure in ms.active_triggers do
      clear_trigger(state, market, :oracle_failure)
    else
      state
    end
  end

  @doc """
  Trips the circuit breaker for a market with a given trigger.

  ## Options

  - `:now` — override current time
  """
  @spec trip(state(), String.t(), trigger(), keyword()) :: state()
  def trip(state, market, trigger, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    ms = get_market(state, market)

    tripped_at = if ms.breaker_state == :closed, do: now, else: ms.tripped_at

    ms = %{
      ms
      | breaker_state: :open,
        active_triggers: Enum.uniq([trigger | ms.active_triggers]),
        tripped_at: tripped_at
    }

    put_market(state, market, ms)
  end

  @doc "Resets the circuit breaker for a market to closed."
  @spec reset(state(), String.t()) :: state()
  def reset(state, market) do
    ms = get_market(state, market)

    ms = %{
      ms
      | breaker_state: :closed,
        active_triggers: [],
        tripped_at: nil
    }

    put_market(state, market, ms)
  end

  @doc """
  Attempts recovery: checks if all triggers have cleared.

  Returns `{state, :recovered}` if all conditions normalized, or
  `{state, :still_tripped}` if any trigger remains active.
  """
  @spec attempt_recovery(state(), String.t(), keyword()) :: {state(), :recovered | :still_tripped}
  def attempt_recovery(state, market, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    ms = get_market(state, market)

    if ms.breaker_state == :closed do
      {state, :recovered}
    else
      # Prune the rolling windows against `now` before evaluating —
      # they only advance inside the record_* functions, so a halted
      # market that stops receiving prices would otherwise see its
      # own stale spike forever and never recover.
      price_cutoff = DateTime.add(now, -@price_window_seconds, :second)
      liq_cutoff = DateTime.add(now, -@liquidation_window_seconds, :second)

      ms = %{
        ms
        | price_history:
            Enum.filter(ms.price_history, fn {_p, ts} ->
              DateTime.compare(ts, price_cutoff) == :gt
            end),
          liquidation_times:
            Enum.filter(ms.liquidation_times, fn ts -> DateTime.compare(ts, liq_cutoff) == :gt end)
      }

      state = put_market(state, market, ms)

      can_recover =
        not price_spike?(ms.price_history) and
          length(ms.liquidation_times) < @liquidation_rate_threshold and
          ms.oracle_failures == 0

      if can_recover do
        {reset(state, market), :recovered}
      else
        {state, :still_tripped}
      end
    end
  end

  @doc "Whether trading is allowed for a market (breaker is closed)."
  @spec trading_allowed?(state(), String.t()) :: boolean()
  def trading_allowed?(state, market) do
    get_market(state, market).breaker_state == :closed
  end

  @doc "Whether only closes are allowed (breaker is open)."
  @spec closes_only?(state(), String.t()) :: boolean()
  def closes_only?(state, market) do
    get_market(state, market).breaker_state == :open
  end

  # --- Private ---

  defp get_market(state, market), do: Map.get(state, market, new_market())
  defp put_market(state, market, ms), do: Map.put(state, market, ms)

  defp clear_trigger(state, market, trigger) do
    ms = get_market(state, market)
    new_triggers = List.delete(ms.active_triggers, trigger)

    if new_triggers == [] do
      reset(state, market)
    else
      put_market(state, market, %{ms | active_triggers: new_triggers})
    end
  end

  defp price_spike?([]), do: false
  defp price_spike?([_]), do: false

  defp price_spike?(history) do
    {oldest_price, _} = List.last(history)
    {newest_price, _} = List.first(history)

    change =
      newest_price
      |> Decimal.sub(oldest_price)
      |> Decimal.div(oldest_price)
      |> Decimal.abs()

    Decimal.compare(change, @price_spike_threshold) == :gt
  end
end
