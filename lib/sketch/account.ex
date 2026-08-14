defmodule Sketch.Account do
  @moduledoc """
  Per-trader margin account aggregation.

  A point-in-time snapshot of a trader's margin state across all positions.
  Positions are generic maps with `:side`, `:stake`, `:size`, `:leverage`,
  `:entry_price`, and optionally `:state`.
  """

  alias Sketch.Margin

  @enforce_keys [:trader_id]
  defstruct [
    :trader_id,
    total_stake: 0,
    available_stake: 0,
    unrealized_pnl: 0,
    effective_stake: 0,
    total_exposure: 0,
    long_exposure: 0,
    short_exposure: 0,
    net_exposure: 0,
    stake_ratio: 0.0,
    max_leverage_used: 1,
    position_count: 0,
    calculated_at: nil
  ]

  @type t :: %__MODULE__{
          trader_id: String.t(),
          total_stake: non_neg_integer(),
          available_stake: non_neg_integer(),
          unrealized_pnl: integer(),
          effective_stake: integer(),
          total_exposure: non_neg_integer(),
          long_exposure: non_neg_integer(),
          short_exposure: non_neg_integer(),
          net_exposure: integer(),
          stake_ratio: float(),
          max_leverage_used: pos_integer(),
          position_count: non_neg_integer(),
          calculated_at: DateTime.t() | nil
        }

  @doc """
  Creates a new empty account for a trader.
  """
  @spec new(String.t(), keyword()) :: t()
  def new(trader_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    %__MODULE__{trader_id: trader_id, calculated_at: now}
  end

  @doc """
  Recalculates all margin metrics from positions and mark price.

  Positions are maps with:
  - `:side` — `:long` or `:short`
  - `:stake` — position stake (integer)
  - `:size` — position notional (integer, or calculated from stake * leverage)
  - `:leverage` — position leverage
  - `:entry_price` — `Decimal.t()` entry price
  - `:state` — optional, only `:open` or `nil` positions are counted

  ## Options

  - `:now` — override current time (default: `DateTime.utc_now()`)
  """
  @spec recalculate(String.t(), [map()], Decimal.t(), keyword()) :: t()
  def recalculate(trader_id, positions, mark_price, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    open = Enum.filter(positions, &(&1[:state] == :open || is_nil(&1[:state])))

    total_stake = Enum.reduce(open, 0, &(pos_stake(&1) + &2))

    {long_exp, short_exp} =
      Enum.reduce(open, {0, 0}, fn pos, {long, short} ->
        size = pos_size(pos)

        case pos.side do
          :long -> {long + size, short}
          :short -> {long, short + size}
        end
      end)

    unrealized_pnl =
      Enum.reduce(open, 0, fn pos, acc ->
        pnl =
          Margin.unrealized_pnl(
            pos.entry_price,
            mark_price,
            pos.side,
            pos_size(pos),
            pos_stake(pos)
          )

        acc + pnl
      end)

    effective = total_stake + unrealized_pnl
    total_exposure = long_exp + short_exp
    maintenance = Margin.maintenance_margin(total_exposure)

    ratio =
      if maintenance > 0 do
        Float.round(effective / maintenance, 2)
      else
        0.0
      end

    max_lev =
      case open do
        [] -> 1
        _ -> Enum.max_by(open, & &1.leverage).leverage
      end

    %__MODULE__{
      trader_id: trader_id,
      total_stake: total_stake,
      # Equity above the maintenance requirement — the conservative
      # free-collateral figure. Risk predicates compare in integer
      # space; this field exists so callers don't recompute it.
      available_stake: max(effective - maintenance, 0),
      unrealized_pnl: unrealized_pnl,
      effective_stake: effective,
      total_exposure: total_exposure,
      long_exposure: long_exp,
      short_exposure: short_exp,
      net_exposure: long_exp - short_exp,
      stake_ratio: ratio,
      max_leverage_used: max_lev,
      position_count: length(open),
      calculated_at: now
    }
  end

  @doc """
  Checks if a new position can be opened given current account state and limits.

  Returns `:ok` or `{:error, reason, details}`.

  Position params is a map with `:stake`, `:leverage`, `:side`.
  """
  @spec can_open_position?(t(), map(), Sketch.Limits.t()) :: :ok | {:error, atom(), map()}
  def can_open_position?(account, position_params, limits) do
    new_stake = position_params.stake
    new_leverage = position_params.leverage
    new_size = new_stake * new_leverage

    with :ok <- check_position_limits(account, new_stake, new_leverage, new_size, limits) do
      check_affordability(account, new_stake)
    end
  end

  defp check_position_limits(account, new_stake, new_leverage, new_size, limits) do
    cond do
      account.position_count >= limits.max_positions_per_user ->
        {:error, :max_positions_exceeded,
         %{current: account.position_count, max: limits.max_positions_per_user}}

      account.total_exposure + new_size > limits.max_exposure_per_user ->
        {:error, :max_exposure_exceeded,
         %{current: account.total_exposure, new: new_size, max: limits.max_exposure_per_user}}

      new_leverage > limits.max_leverage ->
        {:error, :max_leverage_exceeded, %{requested: new_leverage, max: limits.max_leverage}}

      new_leverage < limits.min_leverage ->
        {:error, :min_leverage_not_met, %{requested: new_leverage, min: limits.min_leverage}}

      new_size > limits.max_position_size ->
        {:error, :max_position_size_exceeded, %{requested: new_size, max: limits.max_position_size}}

      new_stake > limits.max_stake_per_position ->
        {:error, :max_stake_exceeded, %{requested: new_stake, max: limits.max_stake_per_position}}

      new_stake < limits.min_stake_per_position ->
        {:error, :min_stake_not_met, %{requested: new_stake, min: limits.min_stake_per_position}}

      true ->
        :ok
    end
  end

  # Runs last by design: limit violations are the more actionable
  # error, so they surface first.
  defp check_affordability(account, new_stake) do
    if new_stake > account.available_stake do
      {:error, :insufficient_available_stake,
       %{requested: new_stake, available: account.available_stake}}
    else
      :ok
    end
  end

  @doc "Liquidation threshold: equity at or below maintenance (ratio 1.0)."
  @spec liquidation_ratio() :: float()
  def liquidation_ratio, do: 1.0

  @doc "Critical threshold: within 10% above maintenance (ratio 1.1)."
  @spec critical_ratio() :: float()
  def critical_ratio, do: 1.1

  @doc "At-risk threshold: equity within 1.5x maintenance."
  @spec at_risk_ratio() :: float()
  def at_risk_ratio, do: 1.5

  @doc """
  Account is healthy: equity is above the at-risk band.

  Predicates compare in integer space (equity vs. maintenance), not
  on the display-rounded `stake_ratio` float — a 2dp rounding near
  the boundary must never decide a liquidation.
  """
  @spec healthy?(t()) :: boolean()
  def healthy?(%__MODULE__{} = account) do
    maintenance = maintenance_requirement(account)
    maintenance > 0 and account.effective_stake * 2 > maintenance * 3
  end

  @doc "Account is at risk: equity above maintenance but within 1.5x of it."
  @spec at_risk?(t()) :: boolean()
  def at_risk?(%__MODULE__{} = account) do
    maintenance = maintenance_requirement(account)

    maintenance > 0 and account.effective_stake > maintenance and
      account.effective_stake * 2 <= maintenance * 3
  end

  @doc """
  Account should be liquidated: equity at or below the maintenance
  requirement. An account with zero equity and open exposure IS
  liquidatable — the exposure guard only exempts empty accounts.
  """
  @spec should_liquidate?(t()) :: boolean()
  def should_liquidate?(%__MODULE__{} = account) do
    maintenance = maintenance_requirement(account)
    maintenance > 0 and account.effective_stake <= maintenance
  end

  # --- Private ---

  defp maintenance_requirement(%__MODULE__{total_exposure: exposure}) do
    Margin.maintenance_margin(exposure)
  end

  defp pos_stake(pos), do: pos.stake
  defp pos_size(pos), do: pos[:size] || pos_stake(pos) * pos.leverage
end
