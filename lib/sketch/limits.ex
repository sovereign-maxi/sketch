defmodule Sketch.Limits do
  @moduledoc """
  Risk parameter configuration and validation.

  Defines operational limits for the trading platform. These are value objects —
  the parent application decides how to persist and distribute them.
  """

  defstruct [
    # Position limits
    max_position_size: 1_000_000,
    max_leverage: 1_000,
    min_leverage: 10,
    max_positions_per_user: 10,
    max_exposure_per_user: 5_000_000,

    # Stake limits
    max_stake_per_position: 1_000_000,
    min_stake_per_position: 1_000,
    initial_margin_rate: nil,
    maintenance_margin_rate: nil,

    # Fee rates
    liquidation_fee_rate: nil,
    skim_rate: nil,

    # Circuit breaker thresholds
    max_price_change_1m: nil,
    max_liquidations_per_minute: 100,
    oracle_stale_threshold_ms: 30_000,

    # Rate limits
    max_orders_per_second: 10,
    max_orders_per_minute: 100,

    # State
    active: true,
    updated_at: nil
  ]

  @type t :: %__MODULE__{
          max_position_size: pos_integer(),
          max_leverage: pos_integer(),
          min_leverage: pos_integer(),
          max_positions_per_user: pos_integer(),
          max_exposure_per_user: pos_integer(),
          max_stake_per_position: pos_integer(),
          min_stake_per_position: pos_integer(),
          initial_margin_rate: Decimal.t() | nil,
          maintenance_margin_rate: Decimal.t() | nil,
          liquidation_fee_rate: Decimal.t() | nil,
          skim_rate: Decimal.t() | nil,
          max_price_change_1m: Decimal.t() | nil,
          max_liquidations_per_minute: pos_integer(),
          oracle_stale_threshold_ms: pos_integer(),
          max_orders_per_second: pos_integer(),
          max_orders_per_minute: pos_integer(),
          active: boolean(),
          updated_at: DateTime.t() | nil
        }

  @doc """
  Returns default risk parameters for launch.
  """
  @spec defaults(keyword()) :: t()
  def defaults(opts \\ []) do
    %__MODULE__{
      max_position_size: 1_000_000,
      max_leverage: 1_000,
      min_leverage: 10,
      max_positions_per_user: 10,
      max_exposure_per_user: 5_000_000,
      max_stake_per_position: 1_000_000,
      min_stake_per_position: 1_000,
      initial_margin_rate: Decimal.new("0.001"),
      maintenance_margin_rate: Decimal.new("0.005"),
      liquidation_fee_rate: Decimal.new("0.005"),
      skim_rate: Decimal.new("0.02"),
      max_price_change_1m: Decimal.new("0.05"),
      max_liquidations_per_minute: 100,
      oracle_stale_threshold_ms: 30_000,
      max_orders_per_second: 10,
      max_orders_per_minute: 100,
      active: true,
      updated_at: DateTime.utc_now()
    }
    |> maybe_apply_overrides(opts)
  end

  @doc """
  Returns conservative parameters for high volatility conditions.
  """
  @spec conservative(keyword()) :: t()
  def conservative(opts \\ []) do
    %__MODULE__{
      max_position_size: 500_000,
      max_leverage: 100,
      min_leverage: 10,
      max_positions_per_user: 5,
      max_exposure_per_user: 2_000_000,
      max_stake_per_position: 500_000,
      min_stake_per_position: 1_000,
      initial_margin_rate: Decimal.new("0.01"),
      maintenance_margin_rate: Decimal.new("0.005"),
      liquidation_fee_rate: Decimal.new("0.005"),
      skim_rate: Decimal.new("0.02"),
      max_price_change_1m: Decimal.new("0.03"),
      max_liquidations_per_minute: 50,
      oracle_stale_threshold_ms: 15_000,
      max_orders_per_second: 5,
      max_orders_per_minute: 50,
      active: true,
      updated_at: DateTime.utc_now()
    }
    |> maybe_apply_overrides(opts)
  end

  @doc """
  Updates specific parameters while keeping others unchanged.

  ## Examples

      iex> limits = Sketch.Limits.defaults()
      iex> Sketch.Limits.update(limits, max_leverage: 500).max_leverage
      500
  """
  @spec update(t(), keyword()) :: t()
  def update(%__MODULE__{} = limits, changes) do
    known = Map.keys(Map.from_struct(%__MODULE__{}))
    unknown = Keyword.keys(changes) -- known

    if unknown != [] do
      raise ArgumentError,
            "unknown Sketch.Limits keys: #{inspect(unknown)} — " <>
              "a typo'd risk override must never vanish silently"
    end

    limits
    |> Map.from_struct()
    |> Map.merge(Map.new(changes))
    |> Map.put(:updated_at, DateTime.utc_now())
    |> then(&struct(__MODULE__, &1))
  end

  @doc """
  Validates that parameters are internally consistent.

  Returns `:ok` or `{:error, reasons}`.
  """
  @spec validate(t()) :: :ok | {:error, [String.t()]}
  def validate(%__MODULE__{} = limits) do
    errors =
      []
      |> validate_leverage_range(limits)
      |> validate_stake_range(limits)
      |> validate_exposure_vs_position(limits)
      |> validate_rates(limits)

    case errors do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  @doc """
  Checks if leverage is within allowed range.
  """
  @spec leverage_allowed?(t(), pos_integer()) :: boolean()
  def leverage_allowed?(%__MODULE__{} = limits, leverage) do
    leverage >= limits.min_leverage and leverage <= limits.max_leverage
  end

  @doc """
  Checks if stake is within allowed range.
  """
  @spec stake_allowed?(t(), pos_integer()) :: boolean()
  def stake_allowed?(%__MODULE__{} = limits, stake) do
    stake >= limits.min_stake_per_position and stake <= limits.max_stake_per_position
  end

  # --- Private ---

  defp maybe_apply_overrides(limits, []), do: limits

  defp maybe_apply_overrides(limits, opts) do
    Enum.reduce(opts, limits, fn {key, value}, acc ->
      if Map.has_key?(acc, key), do: %{acc | key => value}, else: acc
    end)
  end

  defp validate_leverage_range(errors, limits) do
    if limits.min_leverage > limits.max_leverage do
      ["min_leverage cannot exceed max_leverage" | errors]
    else
      errors
    end
  end

  defp validate_stake_range(errors, limits) do
    if limits.min_stake_per_position > limits.max_stake_per_position do
      ["min_stake_per_position cannot exceed max_stake_per_position" | errors]
    else
      errors
    end
  end

  defp validate_exposure_vs_position(errors, limits) do
    if limits.max_position_size > limits.max_exposure_per_user do
      ["max_position_size cannot exceed max_exposure_per_user" | errors]
    else
      errors
    end
  end

  defp validate_rates(errors, limits) do
    rates = [
      {:maintenance_margin_rate, limits.maintenance_margin_rate},
      {:liquidation_fee_rate, limits.liquidation_fee_rate},
      {:skim_rate, limits.skim_rate},
      {:max_price_change_1m, limits.max_price_change_1m}
    ]

    Enum.reduce(rates, errors, fn {name, rate}, acc ->
      cond do
        is_nil(rate) ->
          acc

        Decimal.compare(rate, Decimal.new(0)) == :lt ->
          ["#{name} cannot be negative" | acc]

        Decimal.compare(rate, Decimal.new(1)) == :gt ->
          ["#{name} cannot exceed 1.0 (100%)" | acc]

        true ->
          acc
      end
    end)
  end
end
