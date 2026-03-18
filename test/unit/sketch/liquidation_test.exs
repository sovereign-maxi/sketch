defmodule Sketch.LiquidationTest do
  use ExUnit.Case, async: true

  alias Sketch.Liquidation

  defp long_position(overrides \\ %{}) do
    Map.merge(
      %{
        side: :long,
        stake: 100_000,
        size: 1_000_000,
        leverage: 10,
        entry_price: Decimal.new("100000")
      },
      overrides
    )
  end

  defp short_position(overrides \\ %{}) do
    Map.merge(
      %{
        side: :short,
        stake: 100_000,
        size: 1_000_000,
        leverage: 10,
        entry_price: Decimal.new("100000")
      },
      overrides
    )
  end

  describe "calculate/3" do
    test "solvent liquidation has remaining equity" do
      # 5% drop on 10x long = 50% loss = 50k remaining
      result = Liquidation.calculate(long_position(), Decimal.new("95000"))

      assert result.remaining_equity == 50_000
      assert result.bankrupt == false
      assert result.deficit == 0
      assert result.skim > 0
      assert result.liquidation_fee > 0
    end

    test "bankrupt position has zero equity (loss capped at stake)" do
      # 15% drop on 10x long = raw -150k, but capped at -stake = -100k
      # remaining_equity = 100k + (-100k) = 0
      result = Liquidation.calculate(long_position(), Decimal.new("85000"))

      assert result.remaining_equity == 0
      assert result.bankrupt == true
      assert result.deficit == 0
      assert result.skim == 0
      assert result.liquidation_fee == 0
    end

    test "exactly at bankruptcy price" do
      # 10% drop = exactly stake loss for 10x leverage
      result = Liquidation.calculate(long_position(), Decimal.new("90000"))

      assert result.remaining_equity == 0
      assert result.bankrupt == true
      assert result.deficit == 0
    end

    test "short position liquidation" do
      # 5% rise on 10x short = 50% loss
      result = Liquidation.calculate(short_position(), Decimal.new("105000"))

      assert result.remaining_equity == 50_000
      assert result.bankrupt == false
    end

    test "skim defaults to 2% of stake" do
      result = Liquidation.calculate(long_position(), Decimal.new("95000"))
      # 2% of 100_000 = 2_000
      assert result.skim == 2_000
    end

    test "custom skim rate" do
      result =
        Liquidation.calculate(long_position(), Decimal.new("95000"), skim_rate: Decimal.new("0.05"))

      # 5% of 100_000 = 5_000
      assert result.skim == 5_000
    end

    test "skim + fee don't exceed remaining equity" do
      # Very small remaining equity
      # 9.5% drop on 10x = 95% loss = 5k remaining
      result = Liquidation.calculate(long_position(), Decimal.new("90500"))

      assert result.skim + result.liquidation_fee <= result.remaining_equity
    end
  end

  describe "skim/2" do
    test "default 2% rate" do
      assert Liquidation.skim(100_000) == 2_000
    end

    test "custom rate" do
      assert Liquidation.skim(100_000, Decimal.new("0.05")) == 5_000
    end

    test "rounds down" do
      # 2% of 999 = 19.98 -> 19
      assert Liquidation.skim(999) == 19
    end
  end

  describe "partial/3" do
    test "healthy position needs no reduction" do
      # At entry price, no loss, stake ratio is very healthy
      {:ok, result} = Liquidation.partial(long_position(), Decimal.new("100000"))

      assert result.close_size == 0
      assert result.new_size == 1_000_000
    end

    test "at-risk position gets reduced" do
      # 8% drop on 10x = 80% loss = 20k equity on 1M size
      # stake_ratio = 20_000 / 5_000 = 4.0 (maintenance = 1M * 0.005)
      # Actually 8% drop: pnl = -80_000, equity = 20_000
      # Target ratio 2.0: new_size <= 20_000 / (2.0 * 0.005) = 2_000_000
      # Since 2M > 1M, no reduction needed at 8% drop

      # Try 9% drop: pnl = -90_000, equity = 10_000
      # Target ratio 2.0: new_size <= 10_000 / 0.01 = 1_000_000
      # Still borderline, try 9.5%: pnl = -95_000, equity = 5_000
      # new_size <= 5_000 / 0.01 = 500_000
      {:ok, result} = Liquidation.partial(long_position(), Decimal.new("90500"))

      assert result.close_size > 0
      assert result.new_size < 1_000_000
      assert result.new_size + result.close_size == 1_000_000
    end

    test "bankrupt position returns full_liquidation" do
      result = Liquidation.partial(long_position(), Decimal.new("85000"))
      assert result == :full_liquidation
    end

    test "exactly zero equity returns full_liquidation" do
      result = Liquidation.partial(long_position(), Decimal.new("90000"))
      assert result == :full_liquidation
    end

    test "custom target ratio" do
      # 9.5% drop, equity = 5_000
      # Target ratio 3.0: new_size <= 5_000 / 0.015 = 333_333
      {:ok, result} =
        Liquidation.partial(long_position(), Decimal.new("90500"), target_ratio: 3.0)

      assert result.new_size <= 333_333
    end
  end

  describe "default_skim_rate/0" do
    test "returns 2%" do
      assert Liquidation.default_skim_rate() == Decimal.new("0.02")
    end
  end

  describe "default_liquidation_fee_rate/0" do
    test "returns 0.5%" do
      assert Liquidation.default_liquidation_fee_rate() == Decimal.new("0.005")
    end
  end
end
