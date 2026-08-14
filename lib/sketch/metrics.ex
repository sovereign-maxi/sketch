defmodule Sketch.Metrics do
  @moduledoc """
  Platform-wide risk aggregation.

  A point-in-time snapshot of system-wide risk metrics. Positions are generic
  maps with `:side`, `:stake`, `:size`, `:leverage`, `:trader_id`, and
  optionally `:stake_ratio` and `:state`.
  """

  alias Sketch.Account

  defstruct total_open_interest: 0,
            long_open_interest: 0,
            short_open_interest: 0,
            open_interest_imbalance: 0,
            total_stake_held: 0,
            average_leverage: 0.0,
            at_risk_positions: 0,
            critical_positions: 0,
            liquidations_last_minute: 0,
            largest_position_notional: 0,
            total_positions: 0,
            unique_traders: 0,
            calculated_at: nil

  @type t :: %__MODULE__{
          total_open_interest: non_neg_integer(),
          long_open_interest: non_neg_integer(),
          short_open_interest: non_neg_integer(),
          open_interest_imbalance: integer(),
          total_stake_held: non_neg_integer(),
          average_leverage: float(),
          at_risk_positions: non_neg_integer(),
          critical_positions: non_neg_integer(),
          liquidations_last_minute: non_neg_integer(),
          largest_position_notional: non_neg_integer(),
          total_positions: non_neg_integer(),
          unique_traders: non_neg_integer(),
          calculated_at: DateTime.t() | nil
        }

  @doc "Creates an empty metrics snapshot."
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    %__MODULE__{calculated_at: now}
  end

  @doc """
  Calculates risk metrics from a list of positions.

  Positions are maps with:
  - `:side` — `:long` or `:short`
  - `:stake` — position stake (integer)
  - `:size` — position notional (or calculated from stake * leverage)
  - `:leverage` — position leverage
  - `:trader_id` — trader identifier
  - `:stake_ratio` — optional current stake ratio
  - `:state` — optional, only `:open` or `nil` positions are counted

  ## Options

  - `:liquidations_last_minute` — count of recent liquidations (default: 0)
  - `:now` — override current time
  """
  @spec calculate([map()], keyword()) :: t()
  def calculate(positions, opts \\ []) do
    liquidations = Keyword.get(opts, :liquidations_last_minute, 0)
    now = Keyword.get(opts, :now, DateTime.utc_now())

    open = Enum.filter(positions, &(&1[:state] == :open || is_nil(&1[:state])))

    {long_oi, short_oi, total_stake, max_notional} =
      Enum.reduce(open, {0, 0, 0, 0}, fn pos, {long, short, stake, max_n} ->
        size = pos_size(pos)
        s = pos_stake(pos)

        case pos.side do
          :long -> {long + size, short, stake + s, max(max_n, size)}
          :short -> {long, short + size, stake + s, max(max_n, size)}
        end
      end)

    total_oi = long_oi + short_oi

    avg_leverage =
      if total_stake > 0 do
        Float.round(total_oi / total_stake, 2)
      else
        0.0
      end

    {at_risk, critical} =
      Enum.reduce(open, {0, 0}, fn pos, {ar, crit} ->
        ratio = pos[:stake_ratio]

        cond do
          is_nil(ratio) -> {ar, crit}
          ratio < Account.critical_ratio() -> {ar + 1, crit + 1}
          ratio < Account.at_risk_ratio() -> {ar + 1, crit}
          true -> {ar, crit}
        end
      end)

    unique =
      open
      |> Enum.map(& &1.trader_id)
      |> Enum.uniq()
      |> length()

    %__MODULE__{
      total_open_interest: total_oi,
      long_open_interest: long_oi,
      short_open_interest: short_oi,
      open_interest_imbalance: long_oi - short_oi,
      total_stake_held: total_stake,
      average_leverage: avg_leverage,
      at_risk_positions: at_risk,
      critical_positions: critical,
      liquidations_last_minute: liquidations,
      largest_position_notional: max_notional,
      total_positions: length(open),
      unique_traders: unique,
      calculated_at: now
    }
  end

  @doc """
  Platform is healthy: no critical positions, <10% at risk, <10 liquidations/min.
  """
  @spec healthy?(t()) :: boolean()
  def healthy?(%__MODULE__{} = m) do
    m.critical_positions == 0 and
      m.liquidations_last_minute < 10 and
      (m.total_positions == 0 or m.at_risk_positions / m.total_positions < 0.1)
  end

  @doc """
  Warning conditions: critical > 0, >20% at risk, or >=10 liquidations/min.
  """
  @spec circuit_breaker_warning?(t()) :: boolean()
  def circuit_breaker_warning?(%__MODULE__{} = m) do
    m.critical_positions > 0 or
      m.liquidations_last_minute >= 10 or
      (m.total_positions > 0 and m.at_risk_positions / m.total_positions >= 0.2)
  end

  @doc """
  Trip conditions: critical > 10, >50% at risk, or >=50 liquidations/min.
  """
  @spec should_trip_circuit_breaker?(t()) :: boolean()
  def should_trip_circuit_breaker?(%__MODULE__{} = m) do
    m.critical_positions > 10 or
      m.liquidations_last_minute >= 50 or
      (m.total_positions > 0 and m.at_risk_positions / m.total_positions >= 0.5)
  end

  @doc "Open interest imbalance as percentage. Positive = more longs."
  @spec imbalance_percent(t()) :: float()
  def imbalance_percent(%__MODULE__{total_open_interest: 0}), do: 0.0

  def imbalance_percent(%__MODULE__{} = m) do
    Float.round(m.open_interest_imbalance / m.total_open_interest * 100, 2)
  end

  # --- Private ---

  defp pos_stake(pos), do: pos.stake
  defp pos_size(pos), do: pos[:size] || pos[:stake] * pos.leverage
end
