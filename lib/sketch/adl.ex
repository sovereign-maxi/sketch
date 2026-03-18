defmodule Sketch.ADL do
  @moduledoc """
  Auto-deleveraging (ADL) ranking and selection.

  When the insurance fund can't cover a bankrupt position's deficit,
  the most profitable counterparties are forcibly deleveraged. This module
  provides the ranking and selection logic — pure functions over position lists.

  ## Ranking

  Positions are ranked by ROE (return on equity = PnL / stake). Higher ROE
  positions are deleveraged first, as they've extracted the most profit
  relative to their risk.

  ## Selection

  Given a deficit to cover, positions are selected from the top of the
  ranking until the deficit is filled. The last selected position may be
  partially deleveraged.
  """

  alias Sketch.Margin

  @type ranked :: %{
          trader_id: String.t(),
          position_id: String.t(),
          side: :long | :short,
          stake: pos_integer(),
          size: pos_integer(),
          pnl: integer(),
          roe: float()
        }

  @doc """
  Ranks positions by ROE (PnL / stake) descending.

  Positions must be maps with `:trader_id`, `:position_id`, `:side`, `:stake`,
  `:size`, `:entry_price`. Mark price is used to calculate unrealized PnL.

  Only profitable positions (PnL > 0) are included in ranking.
  """
  @spec rank([map()], Decimal.t()) :: [ranked()]
  def rank(positions, mark_price) do
    positions
    |> Enum.map(fn pos ->
      stake = pos.stake
      size = pos[:size] || stake * pos.leverage
      pnl = Margin.unrealized_pnl(pos.entry_price, mark_price, pos.side, size, stake)
      roe = if stake > 0, do: Float.round(pnl / stake * 100, 2), else: 0.0

      %{
        trader_id: pos.trader_id,
        position_id: pos.position_id,
        side: pos.side,
        stake: stake,
        size: size,
        pnl: pnl,
        roe: roe
      }
    end)
    |> Enum.filter(&(&1.pnl > 0))
    |> Enum.sort_by(& &1.roe, :desc)
  end

  @doc """
  Selects positions to deleverage to cover a deficit.

  Walks the ranked list from highest ROE, accumulating until the deficit
  is covered. The last position may be partially deleveraged.

  Returns a list of `{ranked_position, deleverage_amount}` tuples where
  `deleverage_amount` is the PnL clawed back from each position.

  ## Parameters

  - `ranked` — output of `rank/2`
  - `deficit` — amount to cover

  ## Returns

  `{selections, covered, remaining}` where:
  - `selections` — list of `{position, clawback_amount}`
  - `covered` — total amount covered
  - `remaining` — uncovered deficit (0 if fully covered)
  """
  @spec select([ranked()], pos_integer()) ::
          {[{ranked(), pos_integer()}], non_neg_integer(), non_neg_integer()}
  def select(ranked, deficit) when is_integer(deficit) and deficit > 0 do
    do_select(ranked, deficit, [], 0)
  end

  def select(_ranked, 0), do: {[], 0, 0}

  defp do_select([], remaining, acc, covered) do
    {Enum.reverse(acc), covered, remaining}
  end

  defp do_select(_ranked, 0, acc, covered) do
    {Enum.reverse(acc), covered, 0}
  end

  defp do_select([pos | rest], remaining, acc, covered) do
    clawback = min(pos.pnl, remaining)
    new_remaining = remaining - clawback
    do_select(rest, new_remaining, [{pos, clawback} | acc], covered + clawback)
  end

  @doc """
  Checks if ADL is needed (deficit > 0 and fund can't cover).

  Convenience function combining fund check with ADL trigger decision.
  """
  @spec needed?(non_neg_integer(), non_neg_integer()) :: boolean()
  def needed?(deficit, fund_balance) when is_integer(deficit) and is_integer(fund_balance) do
    deficit > 0 and fund_balance < deficit
  end
end
