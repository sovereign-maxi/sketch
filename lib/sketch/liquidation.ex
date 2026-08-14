defmodule Sketch.Liquidation do
  @moduledoc """
  Liquidation settlement math.

  Computes skim, insurance/jackpot contributions, remaining equity, and
  partial liquidation amounts. All functions are stateless.

  ## Full Liquidation

  When a position hits liquidation (stake_ratio <= 1.0), the remaining equity
  is distributed:

  1. Skim (configurable %) goes to insurance fund / jackpot
  2. Remainder is the liquidation fee (house revenue)
  3. A position at or past bankruptcy has no remaining equity

  ## Deficits by design

  Sketch's P2P model caps a position's loss at its stake
  (`Margin.unrealized_pnl/5` floors at `-stake`), so a deficit can
  never occur: `remaining_equity` bottoms out at 0 and `deficit` is
  always 0. The field — and the Fund/ADL machinery downstream of it —
  exists for embedders that relax the cap (e.g. an order-book venue
  where a gap move can push a position past its stake before the
  liquidation executes).

  ## Partial Liquidation

  Instead of liquidating the whole position, reduce it until the stake ratio
  is healthy. This prevents cascades by keeping positions alive at lower risk.
  """

  alias Sketch.Margin

  @default_skim_rate Decimal.new("0.02")
  @default_liquidation_fee_rate Decimal.new("0.005")

  @type side :: :long | :short

  @type result :: %{
          remaining_equity: integer(),
          skim: non_neg_integer(),
          liquidation_fee: non_neg_integer(),
          deficit: non_neg_integer(),
          bankrupt: boolean()
        }

  @doc """
  Calculates the full liquidation result for a position.

  ## Parameters

  - `position` — map with `:stake`, `:size`, `:side`, `:entry_price`, `:leverage`
  - `mark_price` — current mark price
  - `opts` — optional overrides:
    - `:skim_rate` — fraction skimmed for insurance/jackpot (default: 0.02)
    - `:liquidation_fee_rate` — fee on liquidated stake (default: 0.005)

  ## Returns

  Map with:
  - `:remaining_equity` — stake + unrealized PnL (can be negative if bankrupt)
  - `:skim` — amount going to insurance/jackpot
  - `:liquidation_fee` — house fee on liquidated stake
  - `:deficit` — shortfall if bankrupt (0 if solvent)
  - `:bankrupt` — whether position is past bankruptcy price
  """
  @spec calculate(map(), Decimal.t(), keyword()) :: result()
  def calculate(position, mark_price, opts \\ []) do
    skim_rate = Keyword.get(opts, :skim_rate, @default_skim_rate)
    liq_fee_rate = Keyword.get(opts, :liquidation_fee_rate, @default_liquidation_fee_rate)

    stake = position.stake
    size = position[:size] || stake * position.leverage

    pnl = Margin.unrealized_pnl(position.entry_price, mark_price, position.side, size, stake)
    remaining_equity = stake + pnl

    bankrupt = remaining_equity <= 0

    # Skim and fee only apply when there's remaining equity
    {skim, liq_fee} =
      if remaining_equity > 0 do
        s = decimal_mult(stake, skim_rate)
        f = decimal_mult(stake, liq_fee_rate)
        # Don't take more than remaining equity
        total = min(s + f, remaining_equity)
        skim_share = min(s, total)
        fee_share = total - skim_share
        {skim_share, fee_share}
      else
        {0, 0}
      end

    deficit = if bankrupt, do: abs(remaining_equity), else: 0

    %{
      remaining_equity: remaining_equity,
      skim: skim,
      liquidation_fee: liq_fee,
      deficit: deficit,
      bankrupt: bankrupt
    }
  end

  @doc """
  Calculates skim amount from a liquidated stake.

  ## Examples

      iex> Sketch.Liquidation.skim(100_000)
      2_000

      iex> Sketch.Liquidation.skim(100_000, Decimal.new("0.05"))
      5_000
  """
  @spec skim(pos_integer(), Decimal.t()) :: non_neg_integer()
  def skim(stake, rate \\ @default_skim_rate) do
    decimal_mult(stake, rate)
  end

  @doc """
  Calculates how much size to close to restore a healthy stake ratio.

  Given a position that's at risk or underwater, returns the notional size
  that should be closed to bring the stake ratio back to `target_ratio`.

  Returns `{close_size, new_size, new_stake}` or `:full_liquidation` if
  partial reduction can't save the position.

  ## Parameters

  - `position` — map with `:stake`, `:size`, `:side`, `:entry_price`, `:leverage`
  - `mark_price` — current mark price
  - `opts`:
    - `:target_ratio` — target stake ratio after partial liquidation (default: 2.0)
  """
  @spec partial(map(), Decimal.t(), keyword()) ::
          {:ok,
           %{close_size: pos_integer(), new_size: non_neg_integer(), new_stake: non_neg_integer()}}
          | :full_liquidation
  def partial(position, mark_price, opts \\ []) do
    target_ratio = Keyword.get(opts, :target_ratio, 2.0)

    stake = position.stake
    size = position[:size] || stake * position.leverage

    pnl = Margin.unrealized_pnl(position.entry_price, mark_price, position.side, size, stake)
    equity = stake + pnl

    if equity <= 0 do
      :full_liquidation
    else
      compute_partial(equity, stake, size, target_ratio)
    end
  end

  defp compute_partial(equity, stake, size, target_ratio) do
    # Target: equity / (new_size * 0.005) >= target_ratio
    # => new_size <= equity / (target_ratio * 0.005)
    max_size =
      equity
      |> Decimal.new()
      |> Decimal.div(Decimal.mult(Decimal.from_float(target_ratio), Margin.maintenance_rate()))
      |> Decimal.round(0, :floor)
      |> Decimal.to_integer()
      |> max(0)

    cond do
      max_size >= size ->
        {:ok, %{close_size: 0, new_size: size, new_stake: stake}}

      max_size == 0 ->
        :full_liquidation

      true ->
        new_stake = div(stake * max_size, size)
        if new_stake == 0, do: :full_liquidation, else: partial_result(size, max_size, new_stake)
    end
  end

  defp partial_result(size, max_size, new_stake) do
    {:ok, %{close_size: size - max_size, new_size: max_size, new_stake: new_stake}}
  end

  @doc "Returns the default skim rate (2%)."
  @spec default_skim_rate() :: Decimal.t()
  def default_skim_rate, do: @default_skim_rate

  @doc "Returns the default liquidation fee rate (0.5%)."
  @spec default_liquidation_fee_rate() :: Decimal.t()
  def default_liquidation_fee_rate, do: @default_liquidation_fee_rate

  # --- Private ---

  defp decimal_mult(amount, rate) do
    amount
    |> Decimal.new()
    |> Decimal.mult(rate)
    |> Decimal.round(0, :floor)
    |> Decimal.to_integer()
  end
end
