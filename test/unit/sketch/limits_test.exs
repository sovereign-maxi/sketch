defmodule Sketch.LimitsTest do
  use ExUnit.Case, async: true

  alias Sketch.Limits

  describe "defaults/1" do
    test "returns default parameters" do
      limits = Limits.defaults()

      assert limits.max_leverage == 1_000
      assert limits.min_leverage == 10
      assert limits.max_position_size == 1_000_000
      assert limits.max_positions_per_user == 10
      assert limits.max_exposure_per_user == 5_000_000
      assert limits.max_stake_per_position == 1_000_000
      assert limits.min_stake_per_position == 1_000
      assert limits.active == true
      assert limits.updated_at != nil
    end

    test "accepts overrides" do
      limits = Limits.defaults(max_leverage: 500)
      assert limits.max_leverage == 500
    end
  end

  describe "conservative/1" do
    test "returns tighter parameters" do
      limits = Limits.conservative()

      assert limits.max_leverage == 100
      assert limits.max_positions_per_user == 5
      assert limits.max_exposure_per_user == 2_000_000
      assert limits.max_orders_per_second == 5
    end
  end

  describe "update/2" do
    test "updates specific fields" do
      limits = Limits.defaults() |> Limits.update(max_leverage: 500)
      assert limits.max_leverage == 500
      assert limits.min_leverage == 10
    end

    test "raises on unknown keys instead of dropping them" do
      assert_raise ArgumentError, ~r/unknown Sketch.Limits keys/, fn ->
        Limits.defaults() |> Limits.update(max_leveraje: 500)
      end
    end

    test "updates timestamp" do
      limits = Limits.defaults()
      updated = Limits.update(limits, max_leverage: 500)
      assert DateTime.compare(updated.updated_at, limits.updated_at) in [:gt, :eq]
    end
  end

  describe "validate/1" do
    test "valid defaults pass" do
      assert Limits.validate(Limits.defaults()) == :ok
    end

    test "valid conservative pass" do
      assert Limits.validate(Limits.conservative()) == :ok
    end

    test "detects min_leverage > max_leverage" do
      limits = Limits.defaults(min_leverage: 2000, max_leverage: 100)
      assert {:error, errors} = Limits.validate(limits)
      assert "min_leverage cannot exceed max_leverage" in errors
    end

    test "detects min_stake > max_stake" do
      limits = Limits.defaults(min_stake_per_position: 2_000_000, max_stake_per_position: 1_000)
      assert {:error, errors} = Limits.validate(limits)
      assert "min_stake_per_position cannot exceed max_stake_per_position" in errors
    end

    test "detects position_size > exposure" do
      limits = Limits.defaults(max_position_size: 10_000_000, max_exposure_per_user: 5_000_000)
      assert {:error, errors} = Limits.validate(limits)
      assert "max_position_size cannot exceed max_exposure_per_user" in errors
    end

    test "detects negative rate" do
      limits = Limits.defaults() |> Limits.update(skim_rate: Decimal.new("-0.01"))
      assert {:error, errors} = Limits.validate(limits)
      assert "skim_rate cannot be negative" in errors
    end

    test "detects rate > 100%" do
      limits = Limits.defaults() |> Limits.update(skim_rate: Decimal.new("1.5"))
      assert {:error, errors} = Limits.validate(limits)
      assert "skim_rate cannot exceed 1.0 (100%)" in errors
    end
  end

  describe "leverage_allowed?/2" do
    test "within range" do
      limits = Limits.defaults()
      assert Limits.leverage_allowed?(limits, 50) == true
    end

    test "below minimum" do
      limits = Limits.defaults()
      assert Limits.leverage_allowed?(limits, 5) == false
    end

    test "above maximum" do
      limits = Limits.defaults()
      assert Limits.leverage_allowed?(limits, 2000) == false
    end
  end

  describe "stake_allowed?/2" do
    test "within range" do
      limits = Limits.defaults()
      assert Limits.stake_allowed?(limits, 50_000) == true
    end

    test "below minimum" do
      limits = Limits.defaults()
      assert Limits.stake_allowed?(limits, 500) == false
    end

    test "above maximum" do
      limits = Limits.defaults()
      assert Limits.stake_allowed?(limits, 2_000_000) == false
    end
  end
end
