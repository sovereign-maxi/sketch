defmodule Sketch.MarginTest do
  use ExUnit.Case, async: true

  alias Sketch.Margin

  describe "maintenance_rate/0" do
    test "returns 0.5%" do
      assert Margin.maintenance_rate() == Decimal.new("0.005")
    end
  end

  describe "initial_margin_rate/1" do
    test "10x leverage -> 10% margin" do
      assert Margin.initial_margin_rate(10) == Decimal.new("0.1")
    end

    test "100x leverage -> 1% margin" do
      assert Margin.initial_margin_rate(100) == Decimal.new("0.01")
    end

    test "1x leverage -> 100% margin" do
      assert Margin.initial_margin_rate(1) == Decimal.new("1")
    end
  end

  describe "maintenance_margin/1" do
    test "0.5% of notional size" do
      assert Margin.maintenance_margin(1_000_000) == 5_000
    end

    test "rounds down" do
      # 999 * 0.005 = 4.995 -> 4
      assert Margin.maintenance_margin(999) == 4
    end

    test "zero size returns zero" do
      assert Margin.maintenance_margin(0) == 0
    end
  end

  describe "bankruptcy_price/3" do
    test "long: entry * (1 - 1/leverage)" do
      entry = Decimal.new("100000")
      result = Margin.bankruptcy_price(entry, :long, 10)
      assert result == Decimal.new("90000.00")
    end

    test "short: entry * (1 + 1/leverage)" do
      entry = Decimal.new("100000")
      result = Margin.bankruptcy_price(entry, :short, 10)
      assert result == Decimal.new("110000.00")
    end

    test "high leverage narrows the gap" do
      entry = Decimal.new("100000")
      result = Margin.bankruptcy_price(entry, :long, 100)
      assert result == Decimal.new("99000.00")
    end
  end

  describe "unrealized_pnl/5" do
    test "long profit: price goes up" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("110000"),
          :long,
          1_000_000,
          100_000
        )

      assert pnl == 100_000
    end

    test "long loss: price goes down" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("90000"),
          :long,
          1_000_000,
          100_000
        )

      assert pnl == -100_000
    end

    test "short profit: price goes down" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("90000"),
          :short,
          1_000_000,
          100_000
        )

      assert pnl == 100_000
    end

    test "short loss: price goes up" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("110000"),
          :short,
          1_000_000,
          100_000
        )

      assert pnl == -100_000
    end

    test "loss is capped at -stake" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("50000"),
          :long,
          1_000_000,
          100_000
        )

      # Raw would be -500_000 but capped at -100_000
      assert pnl == -100_000
    end

    test "no price change returns zero" do
      pnl =
        Margin.unrealized_pnl(
          Decimal.new("100000"),
          Decimal.new("100000"),
          :long,
          1_000_000,
          100_000
        )

      assert pnl == 0
    end
  end

  describe "pnl_percent/2" do
    test "50% gain" do
      assert Margin.pnl_percent(50_000, 100_000) == 50.0
    end

    test "100% loss" do
      assert Margin.pnl_percent(-100_000, 100_000) == -100.0
    end

    test "zero stake returns 0.0" do
      assert Margin.pnl_percent(50_000, 0) == 0.0
    end
  end

  describe "roe/2" do
    test "positive ROE" do
      assert Margin.roe(50_000, 100_000) == 50.0
    end

    test "negative ROE" do
      assert Margin.roe(-25_000, 100_000) == -25.0
    end

    test "zero stake returns 0.0" do
      assert Margin.roe(50_000, 0) == 0.0
    end
  end

  describe "stake_ratio/3" do
    test "healthy position" do
      # equity = 100_000 + 50_000 = 150_000
      # maintenance = 1_000_000 * 0.005 = 5_000
      # ratio = 150_000 / 5_000 = 30.0
      assert Margin.stake_ratio(100_000, 50_000, 1_000_000) == 30.0
    end

    test "at-risk position" do
      # equity = 10_000 + (-2_000) = 8_000
      # maintenance = 1_000_000 * 0.005 = 5_000
      # ratio = 8_000 / 5_000 = 1.6
      assert Margin.stake_ratio(10_000, -2_000, 1_000_000) == 1.6
    end

    test "zero size returns 0.0" do
      assert Margin.stake_ratio(100_000, 0, 0) == 0.0
    end
  end

  describe "distance_to_liquidation/3" do
    test "long with buffer" do
      result =
        Margin.distance_to_liquidation(
          Decimal.new("100000"),
          Decimal.new("90000"),
          :long
        )

      assert result == 11.11
    end

    test "short with buffer" do
      result =
        Margin.distance_to_liquidation(
          Decimal.new("100000"),
          Decimal.new("110000"),
          :short
        )

      assert result == 9.09
    end

    test "at liquidation returns 0.0" do
      result =
        Margin.distance_to_liquidation(
          Decimal.new("90000"),
          Decimal.new("90000"),
          :long
        )

      assert result == 0.0
    end
  end

  describe "max_removable_stake/2" do
    test "can remove down to minimum" do
      assert Margin.max_removable_stake(100_000, 1_000) == 99_000
    end

    test "cannot remove below minimum" do
      assert Margin.max_removable_stake(500, 1_000) == 0
    end
  end

  describe "stake_for_leverage/2" do
    test "calculates stake for target leverage" do
      assert Margin.stake_for_leverage(1_000_000, 5) == 200_000
    end

    test "1x leverage needs full size" do
      assert Margin.stake_for_leverage(1_000_000, 1) == 1_000_000
    end
  end

  describe "new_leverage/2" do
    test "halving stake doubles leverage" do
      assert Margin.new_leverage(1_000_000, 50_000) == 20
    end

    test "zero stake returns 1" do
      assert Margin.new_leverage(1_000_000, 0) == 1
    end
  end
end
