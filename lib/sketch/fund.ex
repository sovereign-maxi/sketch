defmodule Sketch.Fund do
  @moduledoc """
  Insurance fund math.

  A value object representing the state of an insurance fund. Tracks
  contributions from liquidation skims, drawdowns when positions go bankrupt,
  and socialized loss distribution when the fund is empty.

  The parent application manages persistence and lifecycle.
  """

  defstruct balance: 0,
            total_contributed: 0,
            total_drawn: 0,
            total_socialized: 0,
            contribution_count: 0,
            drawdown_count: 0

  @type t :: %__MODULE__{
          balance: non_neg_integer(),
          total_contributed: non_neg_integer(),
          total_drawn: non_neg_integer(),
          total_socialized: non_neg_integer(),
          contribution_count: non_neg_integer(),
          drawdown_count: non_neg_integer()
        }

  @doc "Creates a new empty fund."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Creates a fund with an initial balance.

  ## Examples

      iex> Sketch.Fund.new(100_000)
      %Sketch.Fund{balance: 100_000}
  """
  @spec new(non_neg_integer()) :: t()
  def new(initial_balance) when is_integer(initial_balance) and initial_balance >= 0 do
    %__MODULE__{balance: initial_balance}
  end

  @doc """
  Adds a contribution to the fund (e.g., from a liquidation skim).

  ## Examples

      iex> fund = Sketch.Fund.new()
      iex> Sketch.Fund.contribute(fund, 2_000).balance
      2_000
  """
  @spec contribute(t(), pos_integer()) :: t()
  def contribute(%__MODULE__{} = fund, amount) when is_integer(amount) and amount > 0 do
    %{
      fund
      | balance: fund.balance + amount,
        total_contributed: fund.total_contributed + amount,
        contribution_count: fund.contribution_count + 1
    }
  end

  @doc """
  Draws down from the fund to cover a deficit (bankrupt position).

  Returns `{updated_fund, covered, remaining_deficit}`.

  - If fund has enough: covers the full deficit
  - If fund is insufficient: covers what it can, returns remaining deficit

  ## Examples

      iex> fund = Sketch.Fund.new(10_000)
      iex> {fund, covered, remaining} = Sketch.Fund.draw_down(fund, 5_000)
      iex> {fund.balance, covered, remaining}
      {5_000, 5_000, 0}

      iex> fund = Sketch.Fund.new(3_000)
      iex> {fund, covered, remaining} = Sketch.Fund.draw_down(fund, 5_000)
      iex> {fund.balance, covered, remaining}
      {0, 3_000, 2_000}
  """
  @spec draw_down(t(), pos_integer()) :: {t(), non_neg_integer(), non_neg_integer()}
  def draw_down(%__MODULE__{} = fund, deficit) when is_integer(deficit) and deficit > 0 do
    covered = min(fund.balance, deficit)
    remaining = deficit - covered

    updated = %{
      fund
      | balance: fund.balance - covered,
        total_drawn: fund.total_drawn + covered,
        drawdown_count: fund.drawdown_count + 1
    }

    {updated, covered, remaining}
  end

  @doc """
  Calculates socialized loss distribution across profitable positions.

  When the insurance fund can't cover a deficit, the loss is distributed
  proportionally among profitable counterparties based on their profit.

  Returns a list of `{trader_id, loss_share}` tuples.

  ## Parameters

  - `deficit` — uncovered deficit to socialize
  - `profitable_positions` — list of maps with `:trader_id` and `:profit`

  ## Examples

      iex> positions = [
      ...>   %{trader_id: "alice", profit: 75_000},
      ...>   %{trader_id: "bob", profit: 25_000}
      ...> ]
      iex> Sketch.Fund.socialize(1_000, positions)
      [{"alice", 750}, {"bob", 250}]
  """
  @spec socialize(pos_integer(), [map()]) :: [{String.t(), non_neg_integer()}]
  def socialize(deficit, profitable_positions) when is_integer(deficit) and deficit > 0 do
    # Only genuinely profitable entries may share the loss. A zero or
    # negative profit would compute a non-positive share — a credit,
    # not a clawback — and over-charge the genuinely profitable rest.
    profitable = Enum.filter(profitable_positions, &(&1.profit > 0))
    total_profit = Enum.reduce(profitable, 0, &(&1.profit + &2))

    if total_profit <= 0 do
      []
    else
      shares =
        Enum.map(profitable, fn pos ->
          share = div(deficit * pos.profit, total_profit)
          {pos.trader_id, share}
        end)

      distribute_remainder(shares, deficit)
    end
  end

  def socialize(_deficit, []), do: []

  defp distribute_remainder(shares, deficit) do
    distributed = Enum.reduce(shares, 0, fn {_, s}, acc -> acc + s end)
    remainder = deficit - distributed

    if remainder > 0 and shares != [] do
      {max_trader, max_share} = Enum.max_by(shares, fn {_, s} -> s end)
      List.keyreplace(shares, max_trader, 0, {max_trader, max_share + remainder})
    else
      shares
    end
  end

  @doc """
  Records socialized loss in the fund's tracking.

  Call this after `socialize/2` to update the fund's totals.
  """
  @spec record_socialized(t(), non_neg_integer()) :: t()
  def record_socialized(%__MODULE__{} = fund, amount) when is_integer(amount) and amount >= 0 do
    %{fund | total_socialized: fund.total_socialized + amount}
  end

  @doc "Whether the fund has any balance."
  @spec solvent?(t()) :: boolean()
  def solvent?(%__MODULE__{balance: b}), do: b > 0

  @doc "Whether the fund can cover a given deficit."
  @spec can_cover?(t(), pos_integer()) :: boolean()
  def can_cover?(%__MODULE__{balance: b}, deficit), do: b >= deficit
end
