defmodule Sketch.Margin do
  @moduledoc """
  Pure margin math for P2P perpetual futures.

  All functions are stateless and side-effect free. Amounts are integers
  (unit-of-account agnostic), prices are `Decimal.t()`.

  ## Key Formulas

  - Initial margin rate = 1 / leverage
  - Maintenance margin = notional * 0.5%
  - Bankruptcy price (long) = entry * (1 - 1/leverage)
  - Bankruptcy price (short) = entry * (1 + 1/leverage)
  - Unrealized PnL = size * (mark - entry) / entry * direction, capped at -stake
  """

  @type side :: :long | :short

  @maintenance_rate Decimal.new("0.005")

  @doc "Returns the maintenance rate constant (0.5%)."
  @spec maintenance_rate() :: Decimal.t()
  def maintenance_rate, do: @maintenance_rate

  @doc """
  Initial margin rate for a given leverage.

  ## Examples

      iex> Sketch.Margin.initial_margin_rate(10)
      Decimal.new("0.1")
  """
  @spec initial_margin_rate(pos_integer()) :: Decimal.t()
  def initial_margin_rate(leverage) when is_integer(leverage) and leverage > 0 do
    Decimal.div(Decimal.new(1), Decimal.new(leverage))
  end

  @doc """
  Maintenance margin requirement for a given notional size.

  Maintenance = size * 0.5%. This is the minimum equity to avoid liquidation.

  ## Examples

      iex> Sketch.Margin.maintenance_margin(1_000_000)
      5000
  """
  @spec maintenance_margin(pos_integer()) :: non_neg_integer()
  def maintenance_margin(size) when is_integer(size) and size > 0 do
    size
    |> Decimal.new()
    |> Decimal.mult(@maintenance_rate)
    |> Decimal.round(0, :floor)
    |> Decimal.to_integer()
  end

  def maintenance_margin(0), do: 0

  @doc """
  Bankruptcy price where equity reaches zero.

  For long: entry * (1 - 1/leverage)
  For short: entry * (1 + 1/leverage)

  ## Examples

      iex> Sketch.Margin.bankruptcy_price(Decimal.new("100000"), :long, 10)
      Decimal.new("90000.00")
  """
  @spec bankruptcy_price(Decimal.t(), side(), pos_integer()) :: Decimal.t()
  def bankruptcy_price(entry_price, side, leverage)
      when is_integer(leverage) and leverage > 0 do
    im = Decimal.div(Decimal.new(1), Decimal.new(leverage))

    case side do
      :long ->
        entry_price
        |> Decimal.mult(Decimal.sub(Decimal.new(1), im))
        |> Decimal.round(2)

      :short ->
        entry_price
        |> Decimal.mult(Decimal.add(Decimal.new(1), im))
        |> Decimal.round(2)
    end
  end

  @doc """
  Unrealized PnL at a given mark price.

  PnL = size * (mark - entry) / entry * direction, capped at -stake.
  Takes disaggregated values rather than a Position struct.

  ## Examples

      iex> Sketch.Margin.unrealized_pnl(Decimal.new("100000"), Decimal.new("110000"), :long, 1_000_000, 100_000)
      100_000
  """
  @spec unrealized_pnl(Decimal.t(), Decimal.t(), side(), pos_integer(), non_neg_integer()) ::
          integer()
  def unrealized_pnl(entry_price, mark_price, side, size, stake) do
    price_change = Decimal.div(Decimal.sub(mark_price, entry_price), entry_price)
    direction = if side == :long, do: Decimal.new(1), else: Decimal.new(-1)

    raw_pnl =
      size
      |> Decimal.new()
      |> Decimal.mult(price_change)
      |> Decimal.mult(direction)
      |> Decimal.round(0, :floor)
      |> Decimal.to_integer()

    max(raw_pnl, -stake)
  end

  @doc """
  PnL as percentage of stake.

  ## Examples

      iex> Sketch.Margin.pnl_percent(50_000, 100_000)
      50.0
  """
  @spec pnl_percent(integer(), pos_integer()) :: float()
  def pnl_percent(pnl, stake) when is_integer(stake) and stake > 0 do
    Float.round(pnl / stake * 100, 2)
  end

  def pnl_percent(_pnl, _stake), do: 0.0

  @doc """
  Return on equity: (realized_pnl / stake) * 100.

  ## Examples

      iex> Sketch.Margin.roe(50_000, 100_000)
      50.0
  """
  @spec roe(integer(), pos_integer()) :: float()
  def roe(realized_pnl, stake) when is_integer(stake) and stake > 0 do
    Float.round(realized_pnl / stake * 100, 2)
  end

  def roe(_realized_pnl, _stake), do: 0.0

  @doc """
  Stake ratio: current equity / maintenance requirement.

  Ratio > 1.0 = safe, ratio <= 1.0 = liquidation territory.

  ## Examples

      iex> Sketch.Margin.stake_ratio(100_000, 50_000, 1_000_000)
      30.0
  """
  @spec stake_ratio(non_neg_integer(), integer(), pos_integer()) :: float()
  def stake_ratio(stake, unrealized_pnl, size) when is_integer(size) and size > 0 do
    equity = stake + unrealized_pnl
    maintenance = maintenance_margin(size)

    if maintenance > 0 do
      Float.round(equity / maintenance, 2)
    else
      0.0
    end
  end

  def stake_ratio(_stake, _unrealized_pnl, _size), do: 0.0

  @doc """
  Distance to liquidation as percentage.

  Positive = safe buffer, zero/negative = at or past liquidation.

  ## Examples

      iex> Sketch.Margin.distance_to_liquidation(Decimal.new("100000"), Decimal.new("90000"), :long)
      11.11
  """
  @spec distance_to_liquidation(Decimal.t(), Decimal.t(), side()) :: float()
  def distance_to_liquidation(mark_price, liquidation_price, :long) do
    Decimal.sub(mark_price, liquidation_price)
    |> Decimal.div(liquidation_price)
    |> Decimal.mult(Decimal.new(100))
    |> Decimal.round(2)
    |> Decimal.to_float()
  end

  def distance_to_liquidation(mark_price, liquidation_price, :short) do
    Decimal.sub(liquidation_price, mark_price)
    |> Decimal.div(liquidation_price)
    |> Decimal.mult(Decimal.new(100))
    |> Decimal.round(2)
    |> Decimal.to_float()
  end

  @doc """
  Maximum stake that can be removed while staying above minimum.

  ## Examples

      iex> Sketch.Margin.max_removable_stake(100_000, 1_000)
      99_000
  """
  @spec max_removable_stake(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def max_removable_stake(current, min) do
    max(0, current - min)
  end

  @doc """
  Stake required to reach a target leverage.

  ## Examples

      iex> Sketch.Margin.stake_for_leverage(1_000_000, 5)
      200_000
  """
  @spec stake_for_leverage(pos_integer(), pos_integer()) :: pos_integer()
  def stake_for_leverage(size, target_leverage)
      when is_integer(target_leverage) and target_leverage > 0 do
    div(size, target_leverage)
  end

  @doc """
  New leverage after a stake change.

  ## Examples

      iex> Sketch.Margin.new_leverage(1_000_000, 50_000)
      20
  """
  @spec new_leverage(pos_integer(), pos_integer()) :: pos_integer()
  def new_leverage(size, new_stake) when is_integer(new_stake) and new_stake > 0 do
    ceil(size / new_stake)
  end

  def new_leverage(_size, _new_stake), do: 1
end
