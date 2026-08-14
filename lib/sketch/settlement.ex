defmodule Sketch.Settlement do
  @moduledoc """
  P2P settlement math.

  Pure functions for computing PnL, payouts, and fees when settling position
  pairs. Agnostic to *when* settlement happens — the parent app decides if
  that's every 24 hours, every block, or on demand.

  ## P2P Invariants

  - Every trade has exactly one long and one short
  - Winner's profit = Loser's loss (zero-sum before fees)
  - Profit capped at counterparty's stake (can't win more than they put in)
  - Loss capped at own stake (can't lose more than you put in)
  """

  @type pnl_result :: %{
          long_pnl: integer(),
          short_pnl: integer()
        }

  @type payout_result :: %{
          long_payout: non_neg_integer(),
          short_payout: non_neg_integer(),
          long_fee: non_neg_integer(),
          short_fee: non_neg_integer(),
          total_fees: non_neg_integer()
        }

  @type settle_result :: %{
          long_pnl: integer(),
          short_pnl: integer(),
          long_payout: non_neg_integer(),
          short_payout: non_neg_integer(),
          long_fee: non_neg_integer(),
          short_fee: non_neg_integer(),
          total_fees: non_neg_integer(),
          exit_price: Decimal.t()
        }

  @doc """
  Settles a position pair at an exit price.

  Computes zero-sum PnL, fees, and final payouts in a single call.

  ## Parameters

  - `long_pos` — map with `:stake`, `:size`, `:entry_price`, `:leverage`
  - `short_pos` — map with `:stake`, `:size`, `:entry_price`, `:leverage`
  - `exit_price` — `Decimal.t()` settlement price
  - `opts`:
    - `:fee_rate` — trading fee as decimal (default: `Decimal.new("0.001")`)
    - `:liquidation_fee_rate` — extra fee for liquidation trigger (default: 0)
    - `:trigger` — `:user | :daily | :liquidation` (default: `:user`)

  ## Returns

  Map with PnL, payouts, and fees for both sides.
  """
  @spec settle_pair(map(), map(), Decimal.t(), keyword()) :: settle_result()
  def settle_pair(long_pos, short_pos, exit_price, opts \\ []) do
    fee_rate = Keyword.get(opts, :fee_rate, Decimal.new("0.001"))
    liq_fee_rate = Keyword.get(opts, :liquidation_fee_rate, Decimal.new("0"))
    trigger = Keyword.get(opts, :trigger, :user)

    %{long_pnl: long_pnl, short_pnl: short_pnl} =
      calculate_zero_sum_pnl(long_pos, short_pos, exit_price)

    payouts =
      calculate_payouts(long_pos, short_pos, long_pnl, short_pnl,
        fee_rate: fee_rate,
        liquidation_fee_rate: liq_fee_rate,
        trigger: trigger
      )

    Map.merge(payouts, %{
      long_pnl: long_pnl,
      short_pnl: short_pnl,
      exit_price: exit_price
    })
  end

  @doc """
  Calculates zero-sum PnL between a long and short position.

  Long's profit is capped at short's stake, and vice versa.
  Ensures `long_pnl + short_pnl == 0` always.

  ## Parameters

  - `long_pos` — map with `:stake`, `:size`, `:entry_price`
  - `short_pos` — map with `:stake`, `:size`, `:entry_price`
  - `exit_price` — `Decimal.t()` settlement price
  """
  @spec calculate_zero_sum_pnl(map(), map(), Decimal.t()) :: pnl_result()
  def calculate_zero_sum_pnl(long_pos, short_pos, exit_price) do
    long_stake = pos_stake(long_pos)
    short_stake = pos_stake(short_pos)
    long_size = pos_size(long_pos)
    short_size = pos_size(short_pos)

    # PnL is derived from the long's perspective only — a pair whose
    # sides disagree on notional would settle silently wrong, so the
    # precondition is enforced rather than documented.
    if long_size != short_size do
      raise ArgumentError,
            "settlement pair size mismatch: long_size=#{long_size}, short_size=#{short_size} — " <>
              "a pair must be one long and one short of equal notional"
    end

    # Calculate from long's perspective
    raw_long_pnl = raw_pnl(long_pos.entry_price, exit_price, :long, long_size, long_stake)

    if raw_long_pnl >= 0 do
      # Long wins — cap at short's stake
      capped = min(raw_long_pnl, short_stake)
      %{long_pnl: capped, short_pnl: -capped}
    else
      # Short wins — cap long's loss at long's stake
      capped_loss = max(raw_long_pnl, -long_stake)
      profit = min(-capped_loss, long_stake)
      %{long_pnl: -profit, short_pnl: profit}
    end
  end

  @doc """
  Calculates payouts after fees.

  Each side gets back: `stake + pnl - fees`, floored at 0.

  ## Options

  - `:fee_rate` — trading fee rate (split equally between both sides)
  - `:liquidation_fee_rate` — extra fee charged to the losing side on liquidation
  - `:trigger` — settlement trigger (`:liquidation` enables liquidation fee)
  """
  @spec calculate_payouts(map(), map(), integer(), integer(), keyword()) :: payout_result()
  def calculate_payouts(long_pos, short_pos, long_pnl, short_pnl, opts \\ []) do
    fee_rate = Keyword.get(opts, :fee_rate, Decimal.new("0.001"))
    liq_fee_rate = Keyword.get(opts, :liquidation_fee_rate, Decimal.new("0"))
    trigger = Keyword.get(opts, :trigger, :user)

    long_stake = pos_stake(long_pos)
    short_stake = pos_stake(short_pos)

    # Trading fee on total volume, split equally
    total_volume = long_stake + short_stake
    trading_fee = decimal_mult(total_volume, fee_rate)
    half_fee = div(trading_fee, 2)

    # Liquidation fee on losing side's stake
    liq_fee =
      if trigger == :liquidation do
        losing_stake = if long_pnl < 0, do: long_stake, else: short_stake
        decimal_mult(losing_stake, liq_fee_rate)
      else
        0
      end

    long_fee = clamp_fee(half_fee + loser_fee(long_pnl, liq_fee), long_stake, long_pnl)
    short_fee = clamp_fee(half_fee + loser_fee(short_pnl, liq_fee), short_stake, short_pnl)

    long_payout = max(long_stake + long_pnl - long_fee, 0)
    short_payout = max(short_stake + short_pnl - short_fee, 0)

    %{
      long_payout: long_payout,
      short_payout: short_payout,
      long_fee: long_fee,
      short_fee: short_fee,
      total_fees: long_fee + short_fee
    }
  end

  @doc """
  Settles a batch of position pairs at a single exit price.

  Returns a list of settle results and aggregate statistics.

  ## Parameters

  - `pairs` — list of `{long_pos, short_pos}` tuples
  - `exit_price` — `Decimal.t()` settlement price
  - `opts` — same options as `settle_pair/4`
  """
  @spec settle_batch([{map(), map()}], Decimal.t(), keyword()) ::
          %{
            results: [settle_result()],
            total_volume: non_neg_integer(),
            total_fees: non_neg_integer(),
            settled_count: non_neg_integer()
          }
  def settle_batch(pairs, exit_price, opts \\ []) do
    results = Enum.map(pairs, fn {long, short} -> settle_pair(long, short, exit_price, opts) end)

    total_volume =
      Enum.reduce(pairs, 0, fn {long, short}, acc ->
        acc + pos_stake(long) + pos_stake(short)
      end)

    total_fees = Enum.reduce(results, 0, &(&1.total_fees + &2))

    %{
      results: results,
      total_volume: total_volume,
      total_fees: total_fees,
      settled_count: length(results)
    }
  end

  # --- Private ---

  defp pos_stake(pos), do: pos.stake
  defp pos_size(pos), do: pos[:size] || pos_stake(pos) * pos.leverage

  defp loser_fee(pnl, liq_fee), do: if(pnl < 0, do: liq_fee, else: 0)

  # A cleaned-out balance can't cover its fee — clamp to what's
  # actually collectible so total_fees never books phantom revenue
  # and payouts + fees always conserve the stakes paid in.
  defp clamp_fee(fee, stake, pnl), do: min(fee, max(stake + pnl, 0))

  defp raw_pnl(entry_price, mark_price, :long, size, stake) do
    price_change = Decimal.div(Decimal.sub(mark_price, entry_price), entry_price)

    result =
      size
      |> Decimal.new()
      |> Decimal.mult(price_change)
      # Floor, matching Margin.unrealized_pnl/5 — the risk view and
      # the settlement payout for the same position must agree to
      # the unit.
      |> Decimal.round(0, :floor)
      |> Decimal.to_integer()

    max(result, -stake)
  end

  defp decimal_mult(amount, rate) do
    amount
    |> Decimal.new()
    |> Decimal.mult(rate)
    |> Decimal.round(0, :floor)
    |> Decimal.to_integer()
  end
end
